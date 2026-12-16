//! HTTP for the engine: one GET of `/` on the Worker "versiones", driven by headers (`v`, `f`,
//! `env`). WinHTTP (winhttp.dll, a system DLL) is loaded on first use; the body streams through a
//! fixed buffer into a sink, nothing is allocated. The host is `name.workers.dev` (HTTPS, port
//! 443) or, for local tests, `http://127.0.0.1:<port>`.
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

pub const Error = error{
    /// No connection to the Worker (no network, DNS, timeout): the only error that means offline.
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

/// Where the Worker is, from the configured host.
pub const Target = struct {
    host: [256:0]u16 = undefined,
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
        }
        if (std.mem.indexOfScalar(u8, rest, '/')) |i| rest = rest[0..i];
        if (std.mem.lastIndexOfScalar(u8, rest, ':')) |i| {
            t.port = std.fmt.parseInt(u16, rest[i + 1 ..], 10) catch return null;
            rest = rest[0..i];
        }
        if (rest.len == 0 or rest.len >= t.host.len) return null;
        for (rest, 0..) |c, i| t.host[i] = c;
        t.host[rest.len] = 0;
        return t;
    }
};

var chunk: [64 * 1024]u8 = undefined;

/// One GET of `/` on `target` with `headers` (CRLF-separated ASCII). Streams the body into
/// `sink.write(bytes)`.
pub fn get(target: *const Target, agent: [*:0]const u16, headers: []const u8, sink: anytype) (Error || @TypeOf(sink.*).WriteError)!void {
    const a = loadApi() orelse return error.HttpUnavailable;
    var hw: [512]u16 = undefined;
    if (headers.len > hw.len) return error.BadAnswer;
    for (headers, 0..) |c, i| hw[i] = c;

    const session = a.open(agent, WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, null, null, 0) orelse
        a.open(agent, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, null, null, 0) orelse return error.Offline;
    defer _ = a.close_handle(session);
    // Name resolution, connect, send and each receive: a dead network must not hold the launch.
    _ = a.set_timeouts(session, 5_000, 5_000, 10_000, 20_000);
    const conn = a.connect(session, @ptrCast(&target.host), target.port, 0) orelse return error.Offline;
    defer _ = a.close_handle(conn);
    const flags = WINHTTP_FLAG_REFRESH | (if (target.secure) WINHTTP_FLAG_SECURE else 0);
    const req = a.open_request(conn, std.unicode.utf8ToUtf16LeStringLiteral("GET"), std.unicode.utf8ToUtf16LeStringLiteral("/"), null, null, null, flags) orelse return error.Offline;
    defer _ = a.close_handle(req);
    if (a.send_request(req, &hw, @intCast(headers.len), null, 0, 0, 0) == 0) return error.Offline;
    if (a.receive_response(req, null) == 0) return error.Offline;

    var status: u32 = 0;
    var status_len: u32 = @sizeOf(u32);
    if (a.query_headers(req, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, null, &status, &status_len, null) == 0) return error.Offline;
    switch (status) {
        200 => {},
        404 => return error.NotFound,
        410 => return error.Gone,
        else => {
            last_status = status;
            return error.HttpStatus;
        },
    }
    while (true) {
        var got: u32 = 0;
        // A connection that breaks mid-body is a broken download, not offline.
        if (a.read_data(req, &chunk, chunk.len, &got) == 0) return error.SizeMismatch;
        if (got == 0) break;
        try sink.write(chunk[0..got]);
    }
}

test "targets" {
    const t = Target.parse("http://127.0.0.1:8765").?;
    try std.testing.expect(!t.secure and t.port == 8765 and t.host[0] == '1');
    const u = Target.parse("versiones.example.workers.dev").?;
    try std.testing.expect(u.secure and u.port == 443);
}
