const std = @import("std");
const motor = @import("motor");
const oauth = @import("oauth.zig");
const w = motor.win32;

const SOCKET = usize;
const invalid_socket: SOCKET = ~@as(SOCKET, 0);
const af_inet: u16 = 2;
const af_inet6: u16 = 23;
const sock_stream: i32 = 1;
const ipproto_tcp: i32 = 6;
const sol_socket: i32 = 0xFFFF;
const so_rcvtimeo: i32 = 0x1006;
const so_exclusiveaddruse: i32 = ~@as(i32, 4);
const wsaeaddrinuse: i32 = 10048;

const SockAddrIn = extern struct {
    family: u16 = af_inet,
    port: u16,
    addr: [4]u8 = .{ 127, 0, 0, 1 },
    zero: [8]u8 = [_]u8{0} ** 8,
};

const SockAddrIn6 = extern struct {
    family: u16 = af_inet6,
    port: u16,
    flowinfo: u32 = 0,
    addr: [16]u8 = [_]u8{0} ** 15 ++ [_]u8{1},
    scope_id: u32 = 0,
};

const FdSet = extern struct {
    count: u32 = 0,
    sockets: [64]SOCKET = undefined,
};

const TimeVal = extern struct { sec: i32, usec: i32 };

const Api = struct {
    startup: *const fn (u16, *[512]u8) callconv(.winapi) i32,
    cleanup: *const fn () callconv(.winapi) i32,
    socket: *const fn (i32, i32, i32) callconv(.winapi) SOCKET,
    bind: *const fn (SOCKET, *const anyopaque, i32) callconv(.winapi) i32,
    listen: *const fn (SOCKET, i32) callconv(.winapi) i32,
    select: *const fn (i32, ?*FdSet, ?*FdSet, ?*FdSet, ?*const TimeVal) callconv(.winapi) i32,
    accept: *const fn (SOCKET, ?*anyopaque, ?*i32) callconv(.winapi) SOCKET,
    recv: *const fn (SOCKET, [*]u8, i32, i32) callconv(.winapi) i32,
    send: *const fn (SOCKET, [*]const u8, i32, i32) callconv(.winapi) i32,
    setsockopt: *const fn (SOCKET, i32, i32, *const anyopaque, i32) callconv(.winapi) i32,
    closesocket: *const fn (SOCKET) callconv(.winapi) i32,
    last_error: *const fn () callconv(.winapi) i32,
};

fn load() ?Api {
    const dll = w.LoadLibraryW(w.utf16z("ws2_32.dll")) orelse return null;
    return .{
        .startup = @ptrCast(w.GetProcAddress(dll, "WSAStartup") orelse return null),
        .cleanup = @ptrCast(w.GetProcAddress(dll, "WSACleanup") orelse return null),
        .socket = @ptrCast(w.GetProcAddress(dll, "socket") orelse return null),
        .bind = @ptrCast(w.GetProcAddress(dll, "bind") orelse return null),
        .listen = @ptrCast(w.GetProcAddress(dll, "listen") orelse return null),
        .select = @ptrCast(w.GetProcAddress(dll, "select") orelse return null),
        .accept = @ptrCast(w.GetProcAddress(dll, "accept") orelse return null),
        .recv = @ptrCast(w.GetProcAddress(dll, "recv") orelse return null),
        .send = @ptrCast(w.GetProcAddress(dll, "send") orelse return null),
        .setsockopt = @ptrCast(w.GetProcAddress(dll, "setsockopt") orelse return null),
        .closesocket = @ptrCast(w.GetProcAddress(dll, "closesocket") orelse return null),
        .last_error = @ptrCast(w.GetProcAddress(dll, "WSAGetLastError") orelse return null),
    };
}

fn htons(v: u16) u16 {
    return std.mem.nativeToBig(u16, v);
}

pub const Error = error{ Unavailable, PortBusy, Canceled, TimedOut, Denied, StateMismatch, OutOfMemory };

pub const Callback = struct {
    client: SOCKET,
    code: []u8,
};

pub const Listener = struct {
    api: Api,
    v4: SOCKET,
    v6: SOCKET,

    pub fn open() Error!Listener {
        const api = load() orelse return error.Unavailable;
        var data: [512]u8 align(8) = undefined;
        if (api.startup(0x0202, &data) != 0) return error.Unavailable;
        errdefer _ = api.cleanup();
        const v4 = try bindOne(api, af_inet, &SockAddrIn{ .port = htons(oauth.callback_port) }, @sizeOf(SockAddrIn));
        errdefer _ = api.closesocket(v4);
        const v6 = bindOne(api, af_inet6, &SockAddrIn6{ .port = htons(oauth.callback_port) }, @sizeOf(SockAddrIn6)) catch |err| switch (err) {
            error.PortBusy => return error.PortBusy,
            else => invalid_socket,
        };
        return .{ .api = api, .v4 = v4, .v6 = v6 };
    }

    fn bindOne(api: Api, family: u16, addr: *const anyopaque, len: i32) Error!SOCKET {
        const s = api.socket(family, sock_stream, ipproto_tcp);
        if (s == invalid_socket) return error.Unavailable;
        errdefer _ = api.closesocket(s);
        const one: i32 = 1;
        _ = api.setsockopt(s, sol_socket, so_exclusiveaddruse, &one, @sizeOf(i32));
        if (api.bind(s, addr, len) != 0) {
            return if (api.last_error() == wsaeaddrinuse) error.PortBusy else error.Unavailable;
        }
        if (api.listen(s, 8) != 0) return error.Unavailable;
        return s;
    }

    pub fn close(self: *Listener) void {
        _ = self.api.closesocket(self.v4);
        if (self.v6 != invalid_socket) _ = self.api.closesocket(self.v6);
        _ = self.api.cleanup();
    }

    pub fn waitForCode(self: *Listener, a: std.mem.Allocator, expected_state: []const u8, canceled: *const std.atomic.Value(bool), timeout_ms: u64) Error!Callback {
        const deadline = w.GetTickCount64() + timeout_ms;
        while (true) {
            if (canceled.load(.acquire)) return error.Canceled;
            if (w.GetTickCount64() >= deadline) return error.TimedOut;
            var set = FdSet{};
            set.sockets[0] = self.v4;
            set.count = 1;
            if (self.v6 != invalid_socket) {
                set.sockets[1] = self.v6;
                set.count = 2;
            }
            const wait = TimeVal{ .sec = 0, .usec = 200_000 };
            const ready = self.api.select(0, &set, null, null, &wait);
            if (ready <= 0) continue;
            for (set.sockets[0..set.count]) |listening| {
                const client = self.api.accept(listening, null, null);
                if (client == invalid_socket) continue;
                if (try self.handle(a, client, expected_state)) |code| return .{ .client = client, .code = code };
            }
        }
    }

    fn handle(self: *Listener, a: std.mem.Allocator, client: SOCKET, expected_state: []const u8) Error!?[]u8 {
        var keep = false;
        defer if (!keep) {
            _ = self.api.closesocket(client);
        };
        const timeout: u32 = 5000;
        _ = self.api.setsockopt(client, sol_socket, so_rcvtimeo, &timeout, @sizeOf(u32));
        var buf: [8192]u8 = undefined;
        var len: usize = 0;
        while (len < buf.len and std.mem.indexOf(u8, buf[0..len], "\r\n\r\n") == null) {
            const got = self.api.recv(client, buf[len..].ptr, @intCast(buf.len - len), 0);
            if (got <= 0) break;
            len += @intCast(got);
        }
        const line_end = std.mem.indexOf(u8, buf[0..len], "\r\n") orelse return null;
        var parts = std.mem.splitScalar(u8, buf[0..line_end], ' ');
        _ = parts.next();
        const target = parts.next() orelse return null;
        if (!std.mem.eql(u8, oauth.targetPath(target), oauth.callback_path)) {
            self.respond(client, "404 Not Found", "Not found");
            return null;
        }
        if (oauth.queryValue(target, "error")) |err| {
            self.respond(client, "200 OK", page_canceled);
            return if (std.mem.eql(u8, err, "access_denied")) error.Canceled else error.Denied;
        }
        const state = oauth.queryValue(target, "state") orelse "";
        if (!std.mem.eql(u8, state, expected_state)) {
            self.respond(client, "400 Bad Request", page_failed);
            return error.StateMismatch;
        }
        const raw = oauth.queryValue(target, "code") orelse {
            self.respond(client, "400 Bad Request", page_failed);
            return error.Denied;
        };
        const code = oauth.decodeComponent(a, raw) catch return error.OutOfMemory;
        keep = true;
        return code;
    }

    pub fn finish(self: *Listener, client: SOCKET, ok: bool) void {
        self.respond(client, "200 OK", if (ok) page_success else page_failed);
        _ = self.api.closesocket(client);
    }

    fn respond(self: *Listener, client: SOCKET, status: []const u8, body: []const u8) void {
        var head: [160]u8 = undefined;
        const header = std.fmt.bufPrint(&head, "HTTP/1.1 {s}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{ status, body.len }) catch return;
        sendAll(self.api, client, header);
        sendAll(self.api, client, body);
    }
};

fn sendAll(api: Api, client: SOCKET, bytes: []const u8) void {
    var off: usize = 0;
    while (off < bytes.len) {
        const sent = api.send(client, bytes[off..].ptr, @intCast(bytes.len - off), 0);
        if (sent <= 0) return;
        off += @intCast(sent);
    }
}

fn page(comptime title: []const u8, comptime text: []const u8) []const u8 {
    return "<!doctype html><html lang=\"es\"><head><meta charset=\"utf-8\"><title>" ++ title ++
        "</title></head><body style=\"margin:0;height:100vh;display:flex;align-items:center;justify-content:center;" ++
        "background:#031528;color:#F0F9FF;font-family:Lato,Segoe UI,sans-serif\"><div style=\"text-align:center;max-width:420px\">" ++
        "<h1 style=\"font-size:24px;margin:0 0 12px\">" ++ title ++ "</h1><p style=\"font-size:15px;line-height:1.5;color:#9CC7E0\">" ++
        text ++ "</p></div></body></html>";
}

const page_success = page("Sesión iniciada", "Codex ya está conectado. Puedes cerrar esta pestaña y volver a la app.");
const page_failed = page("No se pudo iniciar sesión", "Algo salió mal al conectar Codex. Vuelve a la app e inténtalo otra vez.");
const page_canceled = page("Inicio de sesión cancelado", "No se conectó Codex. Puedes cerrar esta pestaña y volver a la app.");
