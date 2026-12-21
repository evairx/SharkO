const std = @import("std");
const motor = @import("motor");
const w = motor.win32;

pub const Socket = usize;
pub const invalid_socket: Socket = ~@as(Socket, 0);
pub const wsaetimedout: i32 = 10060;
pub const sd_both: i32 = 2;
const af_inet: i32 = 2;
const sock_stream: i32 = 1;
const ipproto_tcp: i32 = 6;
const tcp_nodelay: i32 = 1;
const sol_socket: i32 = 0xFFFF;
const so_rcvtimeo: i32 = 0x1006;
const so_sndtimeo: i32 = 0x1005;
const recv_timeout_ms: i32 = 250;
const send_timeout_ms: i32 = 10_000;
const somaxconn: i32 = 0x7FFFFFFF;
const handle_flag_inherit: u32 = 0x1;
extern "kernel32" fn SetHandleInformation(h: ?*anyopaque, mask: u32, flags: u32) callconv(.winapi) i32;

pub const SockAddrIn = extern struct {
    family: u16 = 2,
    port: u16 = 0,
    addr: [4]u8 = .{ 127, 0, 0, 1 },
    zero: [8]u8 = [_]u8{0} ** 8,
};

pub const FdSet = extern struct {
    count: u32 = 0,
    sockets: [64]Socket = undefined,
};

pub const TimeVal = extern struct { sec: i32, usec: i32 };

pub const Api = struct {
    startup: *const fn (u16, *[512]u8) callconv(.winapi) i32,
    cleanup: *const fn () callconv(.winapi) i32,
    socket: *const fn (i32, i32, i32) callconv(.winapi) Socket,
    bind: *const fn (Socket, *const anyopaque, i32) callconv(.winapi) i32,
    listen: *const fn (Socket, i32) callconv(.winapi) i32,
    getsockname: *const fn (Socket, *anyopaque, *i32) callconv(.winapi) i32,
    select: *const fn (i32, ?*FdSet, ?*FdSet, ?*FdSet, ?*const TimeVal) callconv(.winapi) i32,
    accept: *const fn (Socket, ?*anyopaque, ?*i32) callconv(.winapi) Socket,
    recv: *const fn (Socket, [*]u8, i32, i32) callconv(.winapi) i32,
    send: *const fn (Socket, [*]const u8, i32, i32) callconv(.winapi) i32,
    setsockopt: *const fn (Socket, i32, i32, *const anyopaque, i32) callconv(.winapi) i32,
    shutdown: *const fn (Socket, i32) callconv(.winapi) i32,
    closesocket: *const fn (Socket) callconv(.winapi) i32,
    last_error: *const fn () callconv(.winapi) i32,
};

pub fn load() ?Api {
    const dll = w.LoadLibraryW(w.utf16z("ws2_32.dll")) orelse return null;
    return .{
        .startup = @ptrCast(w.GetProcAddress(dll, "WSAStartup") orelse return null),
        .cleanup = @ptrCast(w.GetProcAddress(dll, "WSACleanup") orelse return null),
        .socket = @ptrCast(w.GetProcAddress(dll, "socket") orelse return null),
        .bind = @ptrCast(w.GetProcAddress(dll, "bind") orelse return null),
        .listen = @ptrCast(w.GetProcAddress(dll, "listen") orelse return null),
        .getsockname = @ptrCast(w.GetProcAddress(dll, "getsockname") orelse return null),
        .select = @ptrCast(w.GetProcAddress(dll, "select") orelse return null),
        .accept = @ptrCast(w.GetProcAddress(dll, "accept") orelse return null),
        .recv = @ptrCast(w.GetProcAddress(dll, "recv") orelse return null),
        .send = @ptrCast(w.GetProcAddress(dll, "send") orelse return null),
        .setsockopt = @ptrCast(w.GetProcAddress(dll, "setsockopt") orelse return null),
        .shutdown = @ptrCast(w.GetProcAddress(dll, "shutdown") orelse return null),
        .closesocket = @ptrCast(w.GetProcAddress(dll, "closesocket") orelse return null),
        .last_error = @ptrCast(w.GetProcAddress(dll, "WSAGetLastError") orelse return null),
    };
}

pub const Opened = struct {
    sock: Socket,
    port: u16,
};

pub fn noInherit(sock: Socket) void {
    if (sock == invalid_socket) return;
    const handle: ?*anyopaque = @ptrFromInt(sock);
    _ = SetHandleInformation(handle, handle_flag_inherit, 0);
}

pub fn openLoopback(api: Api) ?Opened {
    const sock = api.socket(af_inet, sock_stream, ipproto_tcp);
    if (sock == invalid_socket) return null;
    noInherit(sock);
    const local = SockAddrIn{ .port = 0 };
    if (api.bind(sock, &local, @sizeOf(SockAddrIn)) != 0 or api.listen(sock, somaxconn) != 0) {
        _ = api.closesocket(sock);
        return null;
    }
    var bound = SockAddrIn{ .port = 0 };
    var len: i32 = @sizeOf(SockAddrIn);
    if (api.getsockname(sock, &bound, &len) != 0) {
        _ = api.closesocket(sock);
        return null;
    }
    return .{ .sock = sock, .port = std.mem.bigToNative(u16, bound.port) };
}

pub fn tune(api: Api, sock: Socket) void {
    const nodelay: i32 = 1;
    const recv_ms: i32 = recv_timeout_ms;
    const send_ms: i32 = send_timeout_ms;
    _ = api.setsockopt(sock, ipproto_tcp, tcp_nodelay, &nodelay, @sizeOf(i32));
    _ = api.setsockopt(sock, sol_socket, so_rcvtimeo, &recv_ms, @sizeOf(i32));
    _ = api.setsockopt(sock, sol_socket, so_sndtimeo, &send_ms, @sizeOf(i32));
}

pub fn sendAll(api: Api, sock: Socket, bytes: []const u8) bool {
    var off: usize = 0;
    while (off < bytes.len) {
        const sent = api.send(sock, bytes[off..].ptr, @intCast(bytes.len - off), 0);
        if (sent <= 0) return false;
        off += @intCast(sent);
    }
    return true;
}
