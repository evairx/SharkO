const std = @import("std");

const HINTERNET = *anyopaque;
const HMODULE = *anyopaque;

extern "kernel32" fn LoadLibraryW(name: [*:0]const u16) callconv(.winapi) ?HMODULE;
extern "kernel32" fn GetProcAddress(module: HMODULE, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;

const Api = struct {
    open: *const fn ([*:0]const u16, u32, ?[*:0]const u16, ?[*:0]const u16, u32) callconv(.winapi) ?HINTERNET,
    set_timeouts: *const fn (HINTERNET, i32, i32, i32, i32) callconv(.winapi) i32,
    connect: *const fn (HINTERNET, [*:0]const u16, u16, u32) callconv(.winapi) ?HINTERNET,
    open_request: *const fn (HINTERNET, [*:0]const u16, [*:0]const u16, ?[*:0]const u16, ?[*:0]const u16, ?*const ?[*:0]const u16, u32) callconv(.winapi) ?HINTERNET,
    send_request: *const fn (HINTERNET, ?[*]const u16, u32, ?*anyopaque, u32, u32, usize) callconv(.winapi) i32,
    receive_response: *const fn (HINTERNET, ?*anyopaque) callconv(.winapi) i32,
    query_headers: *const fn (HINTERNET, u32, ?[*:0]const u16, ?*anyopaque, *u32, ?*u32) callconv(.winapi) i32,
    set_option: *const fn (HINTERNET, u32, *const anyopaque, u32) callconv(.winapi) i32,
    read_data: *const fn (HINTERNET, [*]u8, u32, *u32) callconv(.winapi) i32,
    close_handle: *const fn (HINTERNET) callconv(.winapi) i32,
};

var api: ?Api = null;

fn loadApi() ?Api {
    if (api) |a| return a;
    const dll = LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("winhttp.dll")) orelse return null;
    api = .{
        .open = @ptrCast(GetProcAddress(dll, "WinHttpOpen") orelse return null),
        .set_timeouts = @ptrCast(GetProcAddress(dll, "WinHttpSetTimeouts") orelse return null),
        .connect = @ptrCast(GetProcAddress(dll, "WinHttpConnect") orelse return null),
        .open_request = @ptrCast(GetProcAddress(dll, "WinHttpOpenRequest") orelse return null),
        .send_request = @ptrCast(GetProcAddress(dll, "WinHttpSendRequest") orelse return null),
        .receive_response = @ptrCast(GetProcAddress(dll, "WinHttpReceiveResponse") orelse return null),
        .query_headers = @ptrCast(GetProcAddress(dll, "WinHttpQueryHeaders") orelse return null),
        .set_option = @ptrCast(GetProcAddress(dll, "WinHttpSetOption") orelse return null),
        .read_data = @ptrCast(GetProcAddress(dll, "WinHttpReadData") orelse return null),
        .close_handle = @ptrCast(GetProcAddress(dll, "WinHttpCloseHandle") orelse return null),
    };
    return api;
}

const WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY: u32 = 4;
const WINHTTP_ACCESS_TYPE_DEFAULT_PROXY: u32 = 0;
const WINHTTP_FLAG_SECURE: u32 = 0x00800000;
const WINHTTP_FLAG_REFRESH: u32 = 0x00000100;
const WINHTTP_QUERY_STATUS_CODE: u32 = 19;
const WINHTTP_QUERY_FLAG_NUMBER: u32 = 0x20000000;
const WINHTTP_OPTION_REDIRECT_POLICY: u32 = 88;
const WINHTTP_OPTION_REDIRECT_POLICY_DISALLOW_HTTPS_TO_HTTP: u32 = 1;
const WINHTTP_OPTION_MAX_HTTP_AUTOMATIC_REDIRECTS: u32 = 89;

pub const Error = error{
    Offline,
    HttpUnavailable,
    Gone,
    NotFound,
    HttpStatus,
    BadAnswer,
    TooLarge,
    WriteFailed,
    SizeMismatch,
};

pub var last_status: u32 = 0;

pub const Target = struct {
    host: [256:0]u16 = undefined,
    path: [1024:0]u16 = undefined,
    port: u16 = 443,
    secure: bool = true,

    pub fn parse(text: []const u8) ?Target {
        var t: Target = .{};
        var rest = text;
        if (std.mem.startsWith(u8, rest, "http://")) {
            t.secure = false;
            t.port = 80;
            rest = rest["http://".len..];
        } else if (std.mem.startsWith(u8, rest, "https://")) {
            rest = rest["https://".len..];
        } else return null;
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
        var host = rest[0..slash];
        const path = if (slash < rest.len) rest[slash..] else "/";
        if (std.mem.lastIndexOfScalar(u8, host, ':')) |i| {
            t.port = std.fmt.parseInt(u16, host[i + 1 ..], 10) catch return null;
            host = host[0..i];
        }
        if (host.len == 0 or host.len >= t.host.len or path.len >= t.path.len) return null;
        for (host, 0..) |c, i| {
            if (c <= ' ' or c >= 0x7f) return null;
            t.host[i] = c;
        }
        t.host[host.len] = 0;
        for (path, 0..) |c, i| {
            if (c <= ' ' or c >= 0x7f) return null;
            t.path[i] = c;
        }
        t.path[path.len] = 0;
        return t;
    }
};

var chunk: [64 * 1024]u8 = undefined;

pub fn get(url: []const u8, agent: [*:0]const u16, sink: anytype) (Error || @TypeOf(sink.*).WriteError)!void {
    return getWith(url, agent, null, sink);
}

/// Same as `get`, with extra ASCII request headers ("Name: value\r\n" lines).
pub fn getWith(url: []const u8, agent: [*:0]const u16, headers: ?[]const u8, sink: anytype) (Error || @TypeOf(sink.*).WriteError)!void {
    var hbuf: [256]u16 = undefined;
    var hlen: u32 = 0;
    if (headers) |h| {
        if (h.len > hbuf.len) return error.BadAnswer;
        for (h, 0..) |c, i| {
            if (c >= 0x7f) return error.BadAnswer;
            hbuf[i] = c;
        }
        hlen = @intCast(h.len);
    }
    const a = loadApi() orelse return error.HttpUnavailable;
    const target = Target.parse(url) orelse return error.BadAnswer;

    const session = a.open(agent, WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, null, null, 0) orelse
        a.open(agent, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, null, null, 0) orelse return error.Offline;
    defer _ = a.close_handle(session);
    _ = a.set_timeouts(session, 5_000, 5_000, 10_000, 20_000);
    const conn = a.connect(session, @ptrCast(&target.host), target.port, 0) orelse return error.Offline;
    defer _ = a.close_handle(conn);
    const flags = WINHTTP_FLAG_REFRESH | (if (target.secure) WINHTTP_FLAG_SECURE else 0);
    const req = a.open_request(conn, std.unicode.utf8ToUtf16LeStringLiteral("GET"), @ptrCast(&target.path), null, null, null, flags) orelse return error.Offline;
    defer _ = a.close_handle(req);
    const policy: u32 = WINHTTP_OPTION_REDIRECT_POLICY_DISALLOW_HTTPS_TO_HTTP;
    _ = a.set_option(req, WINHTTP_OPTION_REDIRECT_POLICY, &policy, @sizeOf(u32));
    const hops: u32 = 5;
    _ = a.set_option(req, WINHTTP_OPTION_MAX_HTTP_AUTOMATIC_REDIRECTS, &hops, @sizeOf(u32));
    if (a.send_request(req, if (hlen != 0) &hbuf else null, hlen, null, 0, 0, 0) == 0) return error.Offline;
    if (a.receive_response(req, null) == 0) return error.Offline;

    var status: u32 = 0;
    var status_len: u32 = @sizeOf(u32);
    if (a.query_headers(req, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, null, &status, &status_len, null) == 0) return error.Offline;
    last_status = status;
    switch (status) {
        200 => {},
        404 => return error.NotFound,
        410 => return error.Gone,
        else => return error.HttpStatus,
    }
    while (true) {
        var got: u32 = 0;
        if (a.read_data(req, &chunk, chunk.len, &got) == 0) return error.SizeMismatch;
        if (got == 0) break;
        try sink.write(chunk[0..got]);
    }
}

test "targets" {
    const t = Target.parse("http://127.0.0.1:8765/a/version.json").?;
    try std.testing.expect(!t.secure and t.port == 8765 and t.host[0] == '1' and t.path[0] == '/' and t.path[1] == 'a');
    const u = Target.parse("https://raw.githubusercontent.com/evairx/SharkO/canary/version.json").?;
    try std.testing.expect(u.secure and u.port == 443 and u.host[0] == 'r');
    try std.testing.expectEqualSlices(u16, std.unicode.utf8ToUtf16LeStringLiteral("/evairx/SharkO/canary/version.json"), std.mem.sliceTo(&u.path, 0));
    const r = Target.parse("https://github.com").?;
    try std.testing.expect(r.path[0] == '/' and r.path[1] == 0);
    try std.testing.expect(Target.parse("raw.githubusercontent.com/x") == null);
    try std.testing.expect(Target.parse("https://bad host/x") == null);
}
