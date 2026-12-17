const std = @import("std");
const w = @import("win32.zig");
const gdiplus = @import("media/gdiplus.zig");
const http = @import("media/http.zig");

pub const SourceKind = enum {
    inline_svg,
    data_uri,
    http_url,
    raw_base64,
    file_path,
};

pub const LoadedBytes = struct {
    data: []u8,
    is_svg: bool,
};

pub const DecodedBitmap = struct {
    w: i32,
    h: i32,
    bgra: []u8,
};

pub const MediaError = error{
    EmptySource,
    InvalidDataUri,
    InvalidBase64,
    InvalidUrl,
    HttpDllUnavailable,
    HttpFailed,
    HttpStatusError,
    ResponseTooLarge,
    GdiPlusUnavailable,
    ImageDecodeFailed,
    OutOfMemory,
};

pub const max_media_bytes: usize = 32 << 20;

pub fn classifySource(raw: []const u8) SourceKind {
    const s = std.mem.trim(u8, raw, " \t\r\n");
    if (s.len == 0) return .file_path;
    if (startsWithIgnoreCase(s, "<svg") or startsWithIgnoreCase(s, "<?xml")) return .inline_svg;
    if (startsWithIgnoreCase(s, "data:")) return .data_uri;
    if (startsWithIgnoreCase(s, "https://") or startsWithIgnoreCase(s, "http://")) return .http_url;
    if (looksLikeRawBase64(s)) return .raw_base64;
    return .file_path;
}

pub fn looksLikeSvgBytes(bytes: []const u8) bool {
    const s = std.mem.trimLeft(u8, bytes, " \t\r\n\xEF\xBB\xBF");
    if (startsWithIgnoreCase(s, "<svg")) return true;
    if (startsWithIgnoreCase(s, "<?xml") or startsWithIgnoreCase(s, "<!--")) {
        const probe = s[0..@min(s.len, 512)];
        return indexOfIgnoreCase(probe, "<svg") != null;
    }
    return false;
}

pub fn loadBytes(
    a: std.mem.Allocator,
    src_in: []const u8,
    session_slot: ?*std.atomic.Value(?*anyopaque),
) !LoadedBytes {
    const src = std.mem.trim(u8, src_in, " \t\r\n");
    if (src.len == 0) return MediaError.EmptySource;

    switch (classifySource(src)) {
        .inline_svg => {
            const copy = try a.dupe(u8, src);
            return .{ .data = copy, .is_svg = true };
        },
        .data_uri => return loadDataUri(a, src),
        .raw_base64 => {
            const decoded = try decodeBase64Clean(a, src);
            return .{ .data = decoded, .is_svg = looksLikeSvgBytes(decoded) };
        },
        .http_url => return fetchHttp(a, src, session_slot),
        .file_path => {
            const data = try readFileWin32(a, src);
            errdefer a.free(data);
            const is_svg = endsWithIgnoreCase(src, ".svg") or looksLikeSvgBytes(data);
            return .{ .data = data, .is_svg = is_svg };
        },
    }
}

fn readFileWin32(a: std.mem.Allocator, path: []const u8) ![]u8 {
    const path_w = std.unicode.utf8ToUtf16LeAllocZ(a, path) catch return MediaError.InvalidUrl;
    defer a.free(path_w);
    const h_raw = w.CreateFileW(path_w, w.GENERIC_READ, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, w.FILE_ATTRIBUTE_NORMAL, null);
    if (h_raw == w.INVALID_HANDLE_VALUE) return MediaError.ImageDecodeFailed;
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(h_raw)));
    defer _ = w.CloseHandle(h);

    var sz: w.LARGE_INTEGER = undefined;
    if (w.GetFileSizeEx(h, &sz) == 0 or sz.QuadPart <= 0 or sz.QuadPart > max_media_bytes) {
        return MediaError.ResponseTooLarge;
    }
    const total: usize = @intCast(sz.QuadPart);
    const buf = try a.alloc(u8, total);
    errdefer a.free(buf);
    var off: usize = 0;
    while (off < total) {
        const chunk: u32 = @intCast(@min(total - off, 1 << 24));
        var got: u32 = 0;
        if (w.ReadFile(h, buf.ptr + off, chunk, &got, null) == 0 or got == 0) {
            return MediaError.ImageDecodeFailed;
        }
        off += got;
    }
    return buf;
}

pub fn cancelHttp(session_slot: *std.atomic.Value(?*anyopaque)) void {
    const h = session_slot.swap(null, .acq_rel) orelse return;
    if (loadWinHttp()) |api| {
        _ = api.close_handle(h);
    }
}

fn loadDataUri(a: std.mem.Allocator, uri: []const u8) !LoadedBytes {
    const comma = std.mem.indexOfScalar(u8, uri, ',') orelse return MediaError.InvalidDataUri;
    const header = uri[5..comma];
    const payload = uri[comma + 1 ..];

    const is_base64 = indexOfIgnoreCase(header, ";base64") != null;
    const header_svg = indexOfIgnoreCase(header, "image/svg+xml") != null;

    const data = if (is_base64)
        try decodeBase64Clean(a, payload)
    else
        try decodePercent(a, payload);

    return .{ .data = data, .is_svg = header_svg or looksLikeSvgBytes(data) };
}

fn decodeBase64Clean(a: std.mem.Allocator, raw: []const u8) ![]u8 {
    var clean = std.ArrayListUnmanaged(u8){};
    defer clean.deinit(a);
    try clean.ensureTotalCapacity(a, raw.len);
    for (raw) |c| {
        if (c == ' ' or c == '\t' or c == '\r' or c == '\n') continue;
        try clean.append(a, c);
    }
    if (clean.items.len == 0) return MediaError.InvalidBase64;
    while (clean.items.len % 4 != 0) {
        try clean.append(a, '=');
    }
    const dec_len = std.base64.standard.Decoder.calcSizeForSlice(clean.items) catch return MediaError.InvalidBase64;
    const out = try a.alloc(u8, dec_len);
    errdefer a.free(out);
    std.base64.standard.Decoder.decode(out, clean.items) catch return MediaError.InvalidBase64;
    return out;
}

fn decodePercent(a: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    try out.ensureTotalCapacity(a, raw.len);
    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] == '%' and i + 2 < raw.len) {
            const hi = hexNibble(raw[i + 1]);
            const lo = hexNibble(raw[i + 2]);
            if (hi != null and lo != null) {
                try out.append(a, hi.? * 16 + lo.?);
                i += 3;
                continue;
            }
        }
        try out.append(a, raw[i]);
        i += 1;
    }
    return out.toOwnedSlice(a);
}

fn hexNibble(c: u8) ?u8 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    return null;
}

fn looksLikeRawBase64(s: []const u8) bool {
    const prefixes = [_][]const u8{
        "iVBORw0KGgo",
        "/9j/",
        "R0lGOD",
        "Qk",
        "UklGR",
        "PHN2Zy",
        "PD94bWw",
    };
    for (prefixes) |p| {
        if (std.mem.startsWith(u8, s, p) and s.len >= 16) {
            if (std.mem.indexOfScalar(u8, s, '\\') != null) return false;
            return true;
        }
    }
    return false;
}

const loadWinHttp = http.loadWinHttp;
const fetchHttp = http.fetchHttp;

pub const decodeRasterImage = gdiplus.decodeRasterImage;
pub const decodeRasterThumbnail = gdiplus.decodeRasterThumbnail;
pub const decodeRasterFit = gdiplus.decodeRasterFit;
pub const fitSize = gdiplus.fitSize;

fn startsWithIgnoreCase(s: []const u8, prefix: []const u8) bool {
    if (s.len < prefix.len) return false;
    return std.ascii.eqlIgnoreCase(s[0..prefix.len], prefix);
}

pub fn endsWithIgnoreCase(s: []const u8, suffix: []const u8) bool {
    if (s.len < suffix.len) return false;
    return std.ascii.eqlIgnoreCase(s[s.len - suffix.len ..], suffix);
}

pub fn indexOfIgnoreCase(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0 or haystack.len < needle.len) return null;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return i;
    }
    return null;
}
