const std = @import("std");
const w = @import("../win32.zig");
const media = @import("../media.zig");
const LoadedBytes = media.LoadedBytes;
const MediaError = media.MediaError;
const max_media_bytes = media.max_media_bytes;
const looksLikeSvgBytes = media.looksLikeSvgBytes;
const endsWithIgnoreCase = media.endsWithIgnoreCase;
const indexOfIgnoreCase = media.indexOfIgnoreCase;

pub const HINTERNET = *anyopaque;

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

pub fn loadWinHttp() ?WinHttpApi {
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

pub fn fetchHttp(a: std.mem.Allocator, url: []const u8, session_slot: ?*std.atomic.Value(?*anyopaque)) !LoadedBytes {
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

    var status_code: u32 = 0;
    var status_len: u32 = @sizeOf(u32);
    if (api.query_headers(h_req, 19 | 0x20000000, null, &status_code, &status_len, null) != 0) {
        if (status_code < 200 or status_code >= 300) return MediaError.HttpStatusError;
    }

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
