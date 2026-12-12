//! Unified media loader (inline SVG, file path, base64/data URI, HTTPS/HTTP)
//! and native Windows raster image decoder (PNG, JPEG, BMP, GIF, TIFF, ICO)
//! using only system DLLs loaded dynamically (`winhttp.dll`, `shlwapi.dll`,
//! `gdiplus.dll`) — zero third-party libraries.
const std = @import("std");
const w = @import("win32.zig");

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
    /// Premultiplied BGRA8 pixels (`w * h * 4` bytes).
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

const max_media_bytes: usize = 32 << 20;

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

/// Loads media bytes from inline SVG, data URI, raw base64, local file path, or
/// HTTP/HTTPS URL. If `session_slot` is non-null, stores the active WinHTTP
/// session handle so another thread can abort it with `cancelHttp`.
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

/// Aborts an in-flight `loadBytes` HTTP request cleanly.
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
    // Recognize common base64 magic prefixes for PNG, JPEG, GIF, BMP, WebP, SVG, XML.
    const prefixes = [_][]const u8{
        "iVBORw0KGgo", // PNG
        "/9j/", // JPEG
        "R0lGOD", // GIF
        "Qk", // BMP
        "UklGR", // WEBP/RIFF
        "PHN2Zy", // <svg
        "PD94bWw", // <?xml
    };
    for (prefixes) |p| {
        if (std.mem.startsWith(u8, s, p) and s.len >= 16) {
            // Ensure no path separators typical of local paths (except '/' which is valid base64).
            if (std.mem.indexOfScalar(u8, s, '\\') != null) return false;
            return true;
        }
    }
    return false;
}

// ---- WinHTTP dynamic bindings (system DLL winhttp.dll) ----

const HINTERNET = *anyopaque;

const URL_COMPONENTSW = extern struct {
    dwStructSize: u32,
    lpszScheme: ?[*]u16 = null,
    dwSchemeLength: u32 = 0,
    nScheme: i32 = 0,
    lpszHostName: ?[*]u16 = null,
    dwHostNameLength: u32 = 0,
    nPort: u16 = 0,
    lpszUserName: ?[*]u16 = null,
    dwUserNameLength: u32 = 0,
    lpszPassword: ?[*]u16 = null,
    dwPasswordLength: u32 = 0,
    lpszUrlPath: ?[*]u16 = null,
    dwUrlPathLength: u32 = 0,
    lpszExtraInfo: ?[*]u16 = null,
    dwExtraInfoLength: u32 = 0,
};

const WinHttpApi = struct {
    open: *const fn ([*:0]const u16, u32, ?[*:0]const u16, ?[*:0]const u16, u32) callconv(.winapi) ?HINTERNET,
    set_timeouts: *const fn (HINTERNET, i32, i32, i32, i32) callconv(.winapi) i32,
    crack_url: *const fn ([*]const u16, u32, u32, *URL_COMPONENTSW) callconv(.winapi) i32,
    connect: *const fn (HINTERNET, [*:0]const u16, u16, u32) callconv(.winapi) ?HINTERNET,
    open_request: *const fn (HINTERNET, [*:0]const u16, [*:0]const u16, ?[*:0]const u16, ?[*:0]const u16, ?*const ?[*:0]const u16, u32) callconv(.winapi) ?HINTERNET,
    send_request: *const fn (HINTERNET, ?[*:0]const u16, u32, ?*anyopaque, u32, u32, usize) callconv(.winapi) i32,
    receive_response: *const fn (HINTERNET, ?*anyopaque) callconv(.winapi) i32,
    query_headers: *const fn (HINTERNET, u32, ?[*:0]const u16, ?*anyopaque, *u32, ?*u32) callconv(.winapi) i32,
    query_data_avail: *const fn (HINTERNET, *u32) callconv(.winapi) i32,
    read_data: *const fn (HINTERNET, [*]u8, u32, *u32) callconv(.winapi) i32,
    close_handle: *const fn (HINTERNET) callconv(.winapi) i32,
};

fn loadWinHttp() ?WinHttpApi {
    const dll = w.LoadLibraryW(w.utf16z("winhttp.dll")) orelse return null;
    return .{
        .open = @ptrCast(w.GetProcAddress(dll, "WinHttpOpen") orelse return null),
        .set_timeouts = @ptrCast(w.GetProcAddress(dll, "WinHttpSetTimeouts") orelse return null),
        .crack_url = @ptrCast(w.GetProcAddress(dll, "WinHttpCrackUrl") orelse return null),
        .connect = @ptrCast(w.GetProcAddress(dll, "WinHttpConnect") orelse return null),
        .open_request = @ptrCast(w.GetProcAddress(dll, "WinHttpOpenRequest") orelse return null),
        .send_request = @ptrCast(w.GetProcAddress(dll, "WinHttpSendRequest") orelse return null),
        .receive_response = @ptrCast(w.GetProcAddress(dll, "WinHttpReceiveResponse") orelse return null),
        .query_headers = @ptrCast(w.GetProcAddress(dll, "WinHttpQueryHeaders") orelse return null),
        .query_data_avail = @ptrCast(w.GetProcAddress(dll, "WinHttpQueryDataAvailable") orelse return null),
        .read_data = @ptrCast(w.GetProcAddress(dll, "WinHttpReadData") orelse return null),
        .close_handle = @ptrCast(w.GetProcAddress(dll, "WinHttpCloseHandle") orelse return null),
    };
}

fn fetchHttp(a: std.mem.Allocator, url: []const u8, session_slot: ?*std.atomic.Value(?*anyopaque)) !LoadedBytes {
    const api = loadWinHttp() orelse return MediaError.HttpDllUnavailable;

    const url_w = std.unicode.utf8ToUtf16LeAllocZ(a, url) catch return MediaError.InvalidUrl;
    defer a.free(url_w);

    var host_buf: [512]u16 = undefined;
    var path_buf: [2048]u16 = undefined;
    var extra_buf: [2048]u16 = undefined;
    var comps = URL_COMPONENTSW{
        .dwStructSize = @sizeOf(URL_COMPONENTSW),
        .lpszHostName = &host_buf,
        .dwHostNameLength = host_buf.len - 1,
        .lpszUrlPath = &path_buf,
        .dwUrlPathLength = path_buf.len - 1,
        .lpszExtraInfo = &extra_buf,
        .dwExtraInfoLength = extra_buf.len - 1,
    };
    if (api.crack_url(url_w.ptr, @intCast(url_w.len), 0, &comps) == 0 or comps.dwHostNameLength == 0) {
        return MediaError.InvalidUrl;
    }
    host_buf[comps.dwHostNameLength] = 0;

    // Combine UrlPath + ExtraInfo (query string).
    var full_path: [4096]u16 = undefined;
    const plen: usize = comps.dwUrlPathLength;
    const elen: usize = comps.dwExtraInfoLength;
    if (plen + elen + 1 > full_path.len) return MediaError.InvalidUrl;
    if (plen == 0) {
        full_path[0] = '/';
        @memcpy(full_path[1 .. 1 + elen], extra_buf[0..elen]);
        full_path[1 + elen] = 0;
    } else {
        @memcpy(full_path[0..plen], path_buf[0..plen]);
        @memcpy(full_path[plen .. plen + elen], extra_buf[0..elen]);
        full_path[plen + elen] = 0;
    }

    const WINHTTP_ACCESS_TYPE_DEFAULT_PROXY: u32 = 0;
    const WINHTTP_FLAG_SECURE: u32 = 0x00800000;
    const INTERNET_SCHEME_HTTPS: i32 = 2;

    const h_session = api.open(w.utf16z("golayout/1.0"), WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, null, null, 0) orelse return MediaError.HttpFailed;
    if (session_slot) |slot| slot.store(h_session, .release);
    defer {
        if (session_slot) |slot| {
            if (slot.swap(null, .acq_rel)) |h| _ = api.close_handle(h);
        } else {
            _ = api.close_handle(h_session);
        }
    }
    _ = api.set_timeouts(h_session, 5000, 5000, 5000, 10000);

    const h_connect = api.connect(h_session, @ptrCast(&host_buf), comps.nPort, 0) orelse return MediaError.HttpFailed;
    defer _ = api.close_handle(h_connect);

    const req_flags: u32 = if (comps.nScheme == INTERNET_SCHEME_HTTPS) WINHTTP_FLAG_SECURE else 0;
    const h_req = api.open_request(h_connect, w.utf16z("GET"), @ptrCast(&full_path), null, null, null, req_flags) orelse return MediaError.HttpFailed;
    defer _ = api.close_handle(h_req);

    if (api.send_request(h_req, null, 0, null, 0, 0, 0) == 0) return MediaError.HttpFailed;
    if (api.receive_response(h_req, null) == 0) return MediaError.HttpFailed;

    // Check HTTP status code (WINHTTP_QUERY_STATUS_CODE = 19, WINHTTP_QUERY_FLAG_NUMBER = 0x20000000).
    var status_code: u32 = 0;
    var status_len: u32 = @sizeOf(u32);
    if (api.query_headers(h_req, 19 | 0x20000000, null, &status_code, &status_len, null) != 0) {
        if (status_code < 200 or status_code >= 300) return MediaError.HttpStatusError;
    }

    // Optional Content-Type check (WINHTTP_QUERY_CONTENT_TYPE = 1).
    var ct_buf: [128]u16 = undefined;
    var ct_bytes: u32 = @sizeOf(@TypeOf(ct_buf)) - 2;
    var ct_svg = false;
    if (api.query_headers(h_req, 1, null, &ct_buf, &ct_bytes, null) != 0) {
        const ct_u16 = ct_buf[0 .. ct_bytes / 2];
        var ct_ascii: [128]u8 = undefined;
        const n = @min(ct_u16.len, ct_ascii.len);
        for (0..n) |i| ct_ascii[i] = if (ct_u16[i] < 128) @intCast(ct_u16[i]) else '?';
        ct_svg = indexOfIgnoreCase(ct_ascii[0..n], "svg") != null;
    }

    var body = std.ArrayListUnmanaged(u8){};
    errdefer body.deinit(a);

    while (true) {
        var avail: u32 = 0;
        if (api.query_data_avail(h_req, &avail) == 0) return MediaError.HttpFailed;
        if (avail == 0) break;
        if (body.items.len + avail > max_media_bytes) return MediaError.ResponseTooLarge;
        const old_len = body.items.len;
        try body.resize(a, old_len + avail);
        var got: u32 = 0;
        if (api.read_data(h_req, body.items.ptr + old_len, avail, &got) == 0) return MediaError.HttpFailed;
        body.shrinkRetainingCapacity(old_len + got);
        if (got == 0) break;
    }

    const slice = try body.toOwnedSlice(a);
    const is_svg = ct_svg or endsWithIgnoreCase(url, ".svg") or looksLikeSvgBytes(slice);
    return .{ .data = slice, .is_svg = is_svg };
}

// ---- GDI+ + SHCreateMemStream native raster image decoder ----

const IStreamVTable = extern struct {
    QueryInterface: *const fn (*IStream, *const anyopaque, *?*anyopaque) callconv(.winapi) i32,
    AddRef: *const fn (*IStream) callconv(.winapi) u32,
    Release: *const fn (*IStream) callconv(.winapi) u32,
};

const IStream = extern struct {
    vtable: *const IStreamVTable,
};

const GdiplusStartupInput = extern struct {
    GdiplusVersion: u32 = 1,
    DebugEventCallback: ?*anyopaque = null,
    SuppressBackgroundThread: i32 = 0,
    SuppressExternalCodecs: i32 = 0,
};

const GpRect = extern struct {
    X: i32,
    Y: i32,
    Width: i32,
    Height: i32,
};

const GpBitmapData = extern struct {
    Width: u32 = 0,
    Height: u32 = 0,
    Stride: i32 = 0,
    PixelFormat: i32 = 0,
    Scan0: ?[*]u8 = null,
    Reserved: usize = 0,
};

const GpPropertyItem = extern struct {
    id: u32,
    length: u32,
    type: u16,
    value: ?*anyopaque,
};

const GdiPlusApi = struct {
    shl: w.HINSTANCE,
    gp: w.HINSTANCE,
    create_mem_stream: *const fn ([*]const u8, u32) callconv(.winapi) ?*IStream,
    startup: *const fn (*usize, *const GdiplusStartupInput, ?*anyopaque) callconv(.winapi) i32,
    shutdown: *const fn (usize) callconv(.winapi) void,
    create_bitmap_from_stream: *const fn (*IStream, *?*anyopaque) callconv(.winapi) i32,
    get_image_width: *const fn (*anyopaque, *u32) callconv(.winapi) i32,
    get_image_height: *const fn (*anyopaque, *u32) callconv(.winapi) i32,
    lock_bits: *const fn (*anyopaque, *const GpRect, u32, i32, *GpBitmapData) callconv(.winapi) i32,
    unlock_bits: *const fn (*anyopaque, *GpBitmapData) callconv(.winapi) i32,
    dispose_image: *const fn (*anyopaque) callconv(.winapi) i32,
    get_property_item_size: *const fn (*anyopaque, u32, *u32) callconv(.winapi) i32,
    get_property_item: *const fn (*anyopaque, u32, u32, *GpPropertyItem) callconv(.winapi) i32,
    rotate_flip: *const fn (*anyopaque, i32) callconv(.winapi) i32,
};

fn loadGdiPlus() ?GdiPlusApi {
    const shl = w.LoadLibraryW(w.utf16z("shlwapi.dll")) orelse return null;
    const gp = w.LoadLibraryW(w.utf16z("gdiplus.dll")) orelse {
        _ = w.FreeLibrary(shl);
        return null;
    };
    if (bindGdiPlus(shl, gp)) |api| return api;
    _ = w.FreeLibrary(gp);
    _ = w.FreeLibrary(shl);
    return null;
}

fn bindGdiPlus(shl: w.HINSTANCE, gp: w.HINSTANCE) ?GdiPlusApi {
    return .{
        .shl = shl,
        .gp = gp,
        .create_mem_stream = @ptrCast(w.GetProcAddress(shl, "SHCreateMemStream") orelse return null),
        .startup = @ptrCast(w.GetProcAddress(gp, "GdiplusStartup") orelse return null),
        .shutdown = @ptrCast(w.GetProcAddress(gp, "GdiplusShutdown") orelse return null),
        .create_bitmap_from_stream = @ptrCast(w.GetProcAddress(gp, "GdipCreateBitmapFromStream") orelse return null),
        .get_image_width = @ptrCast(w.GetProcAddress(gp, "GdipGetImageWidth") orelse return null),
        .get_image_height = @ptrCast(w.GetProcAddress(gp, "GdipGetImageHeight") orelse return null),
        .lock_bits = @ptrCast(w.GetProcAddress(gp, "GdipBitmapLockBits") orelse return null),
        .unlock_bits = @ptrCast(w.GetProcAddress(gp, "GdipBitmapUnlockBits") orelse return null),
        .dispose_image = @ptrCast(w.GetProcAddress(gp, "GdipDisposeImage") orelse return null),
        .get_property_item_size = @ptrCast(w.GetProcAddress(gp, "GdipGetPropertyItemSize") orelse return null),
        .get_property_item = @ptrCast(w.GetProcAddress(gp, "GdipGetPropertyItem") orelse return null),
        .rotate_flip = @ptrCast(w.GetProcAddress(gp, "GdipImageRotateFlip") orelse return null),
    };
}

var gdiplus_mu: std.Thread.Mutex = .{};

const PixelFormat32bppPARGB: i32 = 0x000E200B;
const ImageLockModeRead: u32 = 1;

/// An image decoded by GDI+ from memory. `open` holds the GDI+ lock until `close`.
const GdipBitmap = struct {
    api: GdiPlusApi,
    token: usize,
    stream: *IStream,
    bitmap: *anyopaque,
    w: u32,
    h: u32,

    fn open(bytes: []const u8) MediaError!GdipBitmap {
        if (bytes.len == 0 or bytes.len > max_media_bytes) return MediaError.ImageDecodeFailed;
        const api = loadGdiPlus() orelse return MediaError.GdiPlusUnavailable;
        errdefer {
            _ = w.FreeLibrary(api.gp);
            _ = w.FreeLibrary(api.shl);
        }
        gdiplus_mu.lock();
        errdefer gdiplus_mu.unlock();

        var token: usize = 0;
        const input = GdiplusStartupInput{};
        if (api.startup(&token, &input, null) != 0) return MediaError.GdiPlusUnavailable;
        errdefer api.shutdown(token);

        const stream = api.create_mem_stream(bytes.ptr, @intCast(bytes.len)) orelse return MediaError.ImageDecodeFailed;
        errdefer _ = stream.vtable.Release(stream);

        var bitmap: ?*anyopaque = null;
        if (api.create_bitmap_from_stream(stream, &bitmap) != 0 or bitmap == null) {
            return MediaError.ImageDecodeFailed;
        }
        var self = GdipBitmap{ .api = api, .token = token, .stream = stream, .bitmap = bitmap.?, .w = 0, .h = 0 };
        errdefer _ = api.dispose_image(self.bitmap);
        try self.readSize();
        return self;
    }

    fn close(self: *GdipBitmap) void {
        _ = self.api.dispose_image(self.bitmap);
        _ = self.stream.vtable.Release(self.stream);
        self.api.shutdown(self.token);
        gdiplus_mu.unlock();
        _ = w.FreeLibrary(self.api.gp);
        _ = w.FreeLibrary(self.api.shl);
    }

    fn readSize(self: *GdipBitmap) MediaError!void {
        if (self.api.get_image_width(self.bitmap, &self.w) != 0 or self.api.get_image_height(self.bitmap, &self.h) != 0) {
            return MediaError.ImageDecodeFailed;
        }
        if (self.w == 0 or self.h == 0 or self.w > 16384 or self.h > 16384) return MediaError.ImageDecodeFailed;
    }

    /// Turns the image upright as its EXIF orientation tag asks, as photo viewers do.
    fn applyExifOrientation(self: *GdipBitmap) MediaError!void {
        const tag_orientation: u32 = 0x0112;
        const tag_type_short: u16 = 3;
        var size: u32 = 0;
        if (self.api.get_property_item_size(self.bitmap, tag_orientation, &size) != 0) return;
        var buf: [64]u8 align(@alignOf(GpPropertyItem)) = undefined;
        if (size < @sizeOf(GpPropertyItem) + 2 or size > buf.len) return;
        const item: *GpPropertyItem = @ptrCast(&buf);
        if (self.api.get_property_item(self.bitmap, tag_orientation, size, item) != 0) return;
        if (item.type != tag_type_short or item.length < 2) return;
        const value_ptr = item.value orelse return;
        const orientation = @as(*align(1) const u16, @ptrCast(value_ptr)).*;
        // GDI+ RotateFlipType for each EXIF orientation (1 is already upright).
        const rotate_flip: i32 = switch (orientation) {
            2 => 4,
            3 => 2,
            4 => 6,
            5 => 5,
            6 => 1,
            7 => 7,
            8 => 3,
            else => return,
        };
        if (self.api.rotate_flip(self.bitmap, rotate_flip) != 0) return MediaError.ImageDecodeFailed;
        try self.readSize();
    }

    fn lock(self: *GdipBitmap, rect: GpRect, bd: *GpBitmapData) MediaError!void {
        bd.* = .{};
        if (self.api.lock_bits(self.bitmap, &rect, ImageLockModeRead, PixelFormat32bppPARGB, bd) != 0 or bd.Scan0 == null) {
            return MediaError.ImageDecodeFailed;
        }
    }

    fn unlock(self: *GdipBitmap, bd: *GpBitmapData) void {
        _ = self.api.unlock_bits(self.bitmap, bd);
    }
};

/// Row `y` of locked bitmap data. A negative stride means the rows run bottom-up.
fn lockedRow(bd: *const GpBitmapData, rows: u32, y: usize) [*]const u8 {
    const scan0 = bd.Scan0.?;
    if (bd.Stride >= 0) return scan0 + y * @as(usize, @intCast(bd.Stride));
    return scan0 + (@as(usize, rows) - 1 - y) * @as(usize, @intCast(-bd.Stride));
}

/// Decodes PNG, JPEG, BMP, GIF, TIFF or ICO bytes into premultiplied BGRA8.
pub fn decodeRasterImage(a: std.mem.Allocator, bytes: []const u8) !DecodedBitmap {
    var bitmap = try GdipBitmap.open(bytes);
    defer bitmap.close();

    const uw = bitmap.w;
    const uh = bitmap.h;
    var bd: GpBitmapData = undefined;
    try bitmap.lock(.{ .X = 0, .Y = 0, .Width = @intCast(uw), .Height = @intCast(uh) }, &bd);
    defer bitmap.unlock(&bd);

    const row_bytes: usize = @as(usize, uw) * 4;
    const out = try a.alloc(u8, row_bytes * @as(usize, uh));
    errdefer a.free(out);
    for (0..uh) |y| {
        @memcpy(out[y * row_bytes .. (y + 1) * row_bytes], lockedRow(&bd, uh, y)[0..row_bytes]);
    }
    return .{ .w = @intCast(uw), .h = @intCast(uh), .bgra = out };
}

/// Decodes PNG, JPEG, BMP, GIF, TIFF or ICO bytes into a square premultiplied BGRA8
/// thumbnail: turned upright by its EXIF orientation, cropped to the centre square and
/// box-filtered down to `side` pixels. Smaller images keep their own size. Only the
/// thumbnail stays allocated.
pub fn decodeRasterThumbnail(a: std.mem.Allocator, bytes: []const u8, side: u32) !DecodedBitmap {
    if (side == 0) return MediaError.ImageDecodeFailed;
    var bitmap = try GdipBitmap.open(bytes);
    defer bitmap.close();
    try bitmap.applyExifOrientation();

    const crop = @min(bitmap.w, bitmap.h);
    const out_side = @min(side, crop);
    var bd: GpBitmapData = undefined;
    try bitmap.lock(.{
        .X = @intCast((bitmap.w - crop) / 2),
        .Y = @intCast((bitmap.h - crop) / 2),
        .Width = @intCast(crop),
        .Height = @intCast(crop),
    }, &bd);
    defer bitmap.unlock(&bd);

    const out = try a.alloc(u8, @as(usize, out_side) * out_side * 4);
    errdefer a.free(out);
    try boxDownscale(a, &bd, crop, out, out_side);
    return .{ .w = @intCast(out_side), .h = @intCast(out_side), .bgra = out };
}

/// Area-averages an `n`x`n` premultiplied BGRA8 square into `m`x`m` (m <= n): each output
/// pixel is the mean of the source area it covers, partial pixels weighted by coverage.
fn boxDownscale(a: std.mem.Allocator, bd: *const GpBitmapData, n: u32, dst: []u8, m: u32) !void {
    const V = @Vector(4, f32);
    const acc = try a.alloc(V, n);
    defer a.free(acc);
    const step = @as(f32, @floatFromInt(n)) / @as(f32, @floatFromInt(m));
    const inv_area: V = @splat(1.0 / (step * step));
    const last: f32 = @floatFromInt(n);

    for (0..m) |oy| {
        @memset(acc, @splat(0));
        const y_lo = @as(f32, @floatFromInt(oy)) * step;
        const y_hi = @min(y_lo + step, last);
        var sy: usize = @intFromFloat(@floor(y_lo));
        while (sy < n and @as(f32, @floatFromInt(sy)) < y_hi) : (sy += 1) {
            const fy = @as(f32, @floatFromInt(sy));
            const weight: V = @splat(@min(fy + 1, y_hi) - @max(fy, y_lo));
            const row = lockedRow(bd, n, sy);
            for (acc, 0..) |*sum, x| {
                const px: @Vector(4, u8) = row[x * 4 ..][0..4].*;
                sum.* += @as(V, @floatFromInt(px)) * weight;
            }
        }

        const out_row = dst[oy * m * 4 ..][0 .. m * 4];
        for (0..m) |ox| {
            const x_lo = @as(f32, @floatFromInt(ox)) * step;
            const x_hi = @min(x_lo + step, last);
            var total: V = @splat(0);
            var sx: usize = @intFromFloat(@floor(x_lo));
            while (sx < n and @as(f32, @floatFromInt(sx)) < x_hi) : (sx += 1) {
                const fx = @as(f32, @floatFromInt(sx));
                total += acc[sx] * @as(V, @splat(@min(fx + 1, x_hi) - @max(fx, x_lo)));
            }
            const mean = @min(@max(total * inv_area + @as(V, @splat(0.5)), @as(V, @splat(0))), @as(V, @splat(255)));
            out_row[ox * 4 ..][0..4].* = @as(@Vector(4, u8), @intFromFloat(mean));
        }
    }
}

fn startsWithIgnoreCase(s: []const u8, prefix: []const u8) bool {
    if (s.len < prefix.len) return false;
    return std.ascii.eqlIgnoreCase(s[0..prefix.len], prefix);
}

fn endsWithIgnoreCase(s: []const u8, suffix: []const u8) bool {
    if (s.len < suffix.len) return false;
    return std.ascii.eqlIgnoreCase(s[s.len - suffix.len ..], suffix);
}

fn indexOfIgnoreCase(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0 or haystack.len < needle.len) return null;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return i;
    }
    return null;
}
