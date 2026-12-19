const std = @import("std");
const motor = @import("motor");
const w = motor.win32;

const HINTERNET = *anyopaque;

const Api = struct {
    open: *const fn ([*:0]const u16, u32, ?[*:0]const u16, ?[*:0]const u16, u32) callconv(.winapi) ?HINTERNET,
    set_timeouts: *const fn (HINTERNET, i32, i32, i32, i32) callconv(.winapi) i32,
    connect: *const fn (HINTERNET, [*:0]const u16, u16, u32) callconv(.winapi) ?HINTERNET,
    open_request: *const fn (HINTERNET, [*:0]const u16, [*:0]const u16, ?[*:0]const u16, ?[*:0]const u16, ?*const ?[*:0]const u16, u32) callconv(.winapi) ?HINTERNET,
    send_request: *const fn (HINTERNET, ?[*]const u16, u32, ?*const anyopaque, u32, u32, usize) callconv(.winapi) i32,
    receive_response: *const fn (HINTERNET, ?*anyopaque) callconv(.winapi) i32,
    query_headers: *const fn (HINTERNET, u32, ?[*:0]const u16, ?*anyopaque, *u32, ?*u32) callconv(.winapi) i32,
    read_data: *const fn (HINTERNET, [*]u8, u32, *u32) callconv(.winapi) i32,
    close_handle: *const fn (HINTERNET) callconv(.winapi) i32,
};

fn load() ?Api {
    const dll = w.LoadLibraryW(w.utf16z("winhttp.dll")) orelse return null;
    return .{
        .open = @ptrCast(w.GetProcAddress(dll, "WinHttpOpen") orelse return null),
        .set_timeouts = @ptrCast(w.GetProcAddress(dll, "WinHttpSetTimeouts") orelse return null),
        .connect = @ptrCast(w.GetProcAddress(dll, "WinHttpConnect") orelse return null),
        .open_request = @ptrCast(w.GetProcAddress(dll, "WinHttpOpenRequest") orelse return null),
        .send_request = @ptrCast(w.GetProcAddress(dll, "WinHttpSendRequest") orelse return null),
        .receive_response = @ptrCast(w.GetProcAddress(dll, "WinHttpReceiveResponse") orelse return null),
        .query_headers = @ptrCast(w.GetProcAddress(dll, "WinHttpQueryHeaders") orelse return null),
        .read_data = @ptrCast(w.GetProcAddress(dll, "WinHttpReadData") orelse return null),
        .close_handle = @ptrCast(w.GetProcAddress(dll, "WinHttpCloseHandle") orelse return null),
    };
}

pub const Error = error{ HttpUnavailable, Canceled, Network, TooLarge, OutOfMemory };

const max_body = 4 * 1024 * 1024;
const flag_secure: u32 = 0x00800000;
const query_status_number: u32 = 19 | 0x20000000;
const headers_null_terminated: u32 = 0xFFFFFFFF;

pub const Cancel = struct {
    request: std.atomic.Value(?*anyopaque) = std.atomic.Value(?*anyopaque).init(null),
    canceled: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    pub fn arm(self: *Cancel) void {
        self.canceled.store(false, .release);
    }

    pub fn cancel(self: *Cancel) void {
        self.canceled.store(true, .release);
        self.closeRequest();
    }

    pub fn isCanceled(self: *Cancel) bool {
        return self.canceled.load(.acquire);
    }

    fn closeRequest(self: *Cancel) void {
        const handle = self.request.swap(null, .acq_rel) orelse return;
        const api = load() orelse return;
        _ = api.close_handle(@ptrCast(handle));
    }
};

pub const Sink = struct {
    ctx: *anyopaque,
    chunk: *const fn (*anyopaque, []const u8) bool,
};

pub const Request = struct {
    host: []const u8,
    path: []const u8,
    headers: []const u8,
    body: []const u8,
    receive_timeout_ms: i32 = 30_000,
};

pub fn post(a: std.mem.Allocator, req: Request, cancel: *Cancel, sink: ?Sink, body: *std.ArrayListUnmanaged(u8)) Error!u32 {
    if (cancel.isCanceled()) return error.Canceled;
    const api = load() orelse return error.HttpUnavailable;
    const host_w = std.unicode.utf8ToUtf16LeAllocZ(a, req.host) catch return error.OutOfMemory;
    defer a.free(host_w);
    const path_w = std.unicode.utf8ToUtf16LeAllocZ(a, req.path) catch return error.OutOfMemory;
    defer a.free(path_w);
    const headers_w = std.unicode.utf8ToUtf16LeAllocZ(a, req.headers) catch return error.OutOfMemory;
    defer a.free(headers_w);

    const session = api.open(w.utf16z("app-html"), 0, null, null, 0) orelse return error.Network;
    defer _ = api.close_handle(session);
    _ = api.set_timeouts(session, 10_000, 15_000, 30_000, req.receive_timeout_ms);
    const connection = api.connect(session, host_w.ptr, 443, 0) orelse return failure(cancel);
    defer _ = api.close_handle(connection);
    const request = api.open_request(connection, w.utf16z("POST"), path_w.ptr, null, null, null, flag_secure) orelse return failure(cancel);
    cancel.request.store(request, .release);
    defer if (cancel.request.swap(null, .acq_rel)) |handle| {
        _ = api.close_handle(@ptrCast(handle));
    };
    if (cancel.isCanceled()) return error.Canceled;

    const length: u32 = @intCast(req.body.len);
    if (api.send_request(request, headers_w.ptr, headers_null_terminated, @ptrCast(req.body.ptr), length, length, 0) == 0) return failure(cancel);
    if (api.receive_response(request, null) == 0) return failure(cancel);
    var status: u32 = 0;
    var status_size: u32 = @sizeOf(u32);
    if (api.query_headers(request, query_status_number, null, &status, &status_size, null) == 0) return failure(cancel);

    const streams = sink != null and status >= 200 and status < 300;
    var buf: [16 * 1024]u8 = undefined;
    while (true) {
        var got: u32 = 0;
        if (api.read_data(request, &buf, buf.len, &got) == 0) return failure(cancel);
        if (got == 0) break;
        const chunk = buf[0..got];
        if (streams) {
            if (!sink.?.chunk(sink.?.ctx, chunk)) break;
            continue;
        }
        if (body.items.len + chunk.len > max_body) return error.TooLarge;
        body.appendSlice(a, chunk) catch return error.OutOfMemory;
    }
    return status;
}

fn failure(cancel: *Cancel) Error {
    return if (cancel.isCanceled()) error.Canceled else error.Network;
}
