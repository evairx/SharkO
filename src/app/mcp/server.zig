const std = @import("std");
const codex = @import("../codex.zig");
const net = @import("net.zig");
const http = @import("http.zig");
const rpc = @import("rpc.zig");
const calls = @import("calls.zig");

/// One model reply sends all its calls at once, each on its own connection
/// that stays open while the call waits its turn (calls.Order): a reply of 25
/// edits must not find the door shut (16 refused 9 of them as "fetch failed").
const max_conns = calls.Order.max_waiting;
const accept_wait_us: i32 = 200_000;

const Conn = struct {
    server: *Server,
    site: http.Site,
    fd: net.Socket,
    open: bool = true,
    done: bool = false,
    thread: ?std.Thread = null,
};

pub const Server = struct {
    a: std.mem.Allocator,
    api: ?net.Api = null,
    wsa: bool = false,
    listener: net.Socket = net.invalid_socket,
    bound_port: u16 = 0,
    token_hex: [64]u8 = undefined,
    token_len: usize = 0,
    tools: []u8 = &.{},
    gate: calls.Gate = .{},
    stop: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    accept_thread: ?std.Thread = null,
    lock: std.Thread.Mutex = .{},
    conns: std.ArrayListUnmanaged(*Conn) = .{},

    pub fn init(a: std.mem.Allocator) Server {
        return .{ .a = a };
    }

    pub fn port(self: *const Server) u16 {
        return self.bound_port;
    }

    pub fn token(self: *const Server) []const u8 {
        return self.token_hex[0..self.token_len];
    }

    pub fn setTarget(self: *Server, engine: ?*codex.Codex) void {
        self.gate.setTarget(engine);
    }

    pub fn start(self: *Server) bool {
        if (self.api != null) return true;
        const api = net.load() orelse return false;
        self.tools = rpc.buildTools(self.a) catch return false;
        makeToken(&self.token_hex);
        self.token_len = self.token_hex.len;
        var data: [512]u8 align(8) = undefined;
        if (api.startup(0x0202, &data) != 0) return self.abandon(api);
        self.wsa = true;
        const opened = net.openLoopback(api) orelse return self.abandon(api);
        self.listener = opened.sock;
        self.bound_port = opened.port;
        self.accept_thread = std.Thread.spawn(.{}, acceptMain, .{ self, api }) catch return self.abandon(api);
        self.api = api;
        return true;
    }

    pub fn deinit(self: *Server) void {
        const api = self.api orelse return;
        self.stop.store(true, .release);
        if (self.accept_thread) |thread| thread.join();
        self.accept_thread = null;
        self.gate.wake();
        self.lock.lock();
        for (self.conns.items) |conn| closeConn(api, conn);
        self.lock.unlock();
        for (self.conns.items) |conn| {
            if (conn.thread) |thread| thread.join();
            self.a.destroy(conn);
        }
        self.conns.deinit(self.a);
        self.conns = .{};
        _ = api.closesocket(self.listener);
        if (self.wsa) _ = api.cleanup();
        self.api = null;
        self.reset();
    }

    fn abandon(self: *Server, api: net.Api) bool {
        if (self.listener != net.invalid_socket) _ = api.closesocket(self.listener);
        if (self.wsa) _ = api.cleanup();
        self.reset();
        return false;
    }

    fn reset(self: *Server) void {
        self.a.free(self.tools);
        self.tools = &.{};
        self.listener = net.invalid_socket;
        self.wsa = false;
        self.bound_port = 0;
        self.token_len = 0;
        self.stop.store(false, .release);
    }

    fn siteFor(self: *Server, api: net.Api) http.Site {
        return .{ .api = api, .port = self.bound_port, .token = self.token(), .tools = self.tools, .gate = &self.gate, .stop = &self.stop };
    }

    fn adopt(self: *Server, api: net.Api, client: net.Socket) void {
        self.lock.lock();
        defer self.lock.unlock();
        self.reap();
        if (self.conns.items.len >= max_conns) {
            _ = api.closesocket(client);
            return;
        }
        const conn = self.a.create(Conn) catch {
            _ = api.closesocket(client);
            return;
        };
        conn.* = .{ .server = self, .site = self.siteFor(api), .fd = client };
        self.conns.append(self.a, conn) catch {
            self.a.destroy(conn);
            _ = api.closesocket(client);
            return;
        };
        net.tune(api, client);
        conn.thread = std.Thread.spawn(.{}, connMain, .{conn}) catch {
            _ = self.conns.pop();
            self.a.destroy(conn);
            _ = api.closesocket(client);
            return;
        };
    }

    fn reap(self: *Server) void {
        var i: usize = 0;
        while (i < self.conns.items.len) {
            const conn = self.conns.items[i];
            if (!conn.done) {
                i += 1;
                continue;
            }
            if (conn.thread) |thread| thread.join();
            self.a.destroy(conn);
            _ = self.conns.orderedRemove(i);
        }
    }

    fn finish(self: *Server, conn: *Conn) void {
        self.lock.lock();
        defer self.lock.unlock();
        closeConn(conn.site.api, conn);
        conn.done = true;
    }
};

fn acceptMain(self: *Server, api: net.Api) void {
    while (!self.stop.load(.acquire)) {
        var set = net.FdSet{ .count = 1 };
        set.sockets[0] = self.listener;
        const wait = net.TimeVal{ .sec = 0, .usec = accept_wait_us };
        const ready = api.select(0, &set, null, null, &wait);
        if (ready < 0) {
            std.time.sleep(50 * std.time.ns_per_ms);
            continue;
        }
        if (ready == 0) continue;
        const client = api.accept(self.listener, null, null);
        if (client == net.invalid_socket) continue;
        net.noInherit(client);
        self.adopt(api, client);
    }
}

fn connMain(conn: *Conn) void {
    http.serve(conn.server.a, &conn.site, conn.fd);
    conn.server.finish(conn);
}

fn closeConn(api: net.Api, conn: *Conn) void {
    if (!conn.open) return;
    _ = api.shutdown(conn.fd, net.sd_both);
    _ = api.closesocket(conn.fd);
    conn.open = false;
}

fn makeToken(out: *[64]u8) void {
    var raw: [32]u8 = undefined;
    std.crypto.random.bytes(&raw);
    const hex = "0123456789abcdef";
    for (raw, 0..) |byte, i| {
        out[2 * i] = hex[byte >> 4];
        out[2 * i + 1] = hex[byte & 0xF];
    }
}
