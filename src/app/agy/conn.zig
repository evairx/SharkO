const std = @import("std");
const motor = @import("motor");
const proc = @import("../cmdc/proc.zig");
const state = @import("../cmdc/state.zig");
const rpc = @import("rpc.zig");
const wire = @import("../codex/wire.zig");
const ToolsWait = @import("tools_wait.zig").ToolsWait;

const w = motor.win32;
const HANDLE = w.HANDLE;

/// Quiet this long after text means the model is writing a tool call.
pub const idle_ns: u64 = 1200 * std.time.ns_per_ms;
const stderr_chunk = 4096;
const label_out = "[antigravity] salida: ";
const label_err = "[antigravity] stderr: ";
const label_in = "[antigravity] envío: ";

const env = [_]proc.Env{
    .{ .name = "NO_COLOR", .value = "1" },
    .{ .name = "FORCE_COLOR", .value = "0" },
};

/// Where the agent's notifications go while a turn runs (the reader
/// thread calls it).
pub const Sink = struct {
    ctx: *anyopaque,
    message: *const fn (ctx: *anyopaque, root: std.json.ObjectMap) void,
    idle: *const fn (ctx: *anyopaque) void,
};

/// One `agy acp` process, kept alive between turns: the official
/// Antigravity CLI, unmodified, spoken to over its documented Agent Client
/// Protocol (JSON-RPC lines on stdin and stdout). A reader thread takes
/// every line: answers to our requests wake the waiting turn, the agent's
/// notifications go to the turn's sink, and its permission requests are
/// answered here.
pub const Conn = struct {
    a: std.mem.Allocator,
    spawner: proc.Spawner = .{},
    /// The newest bytes of the CLI's stderr, for a failure's detail.
    tail: state.Tail = .{},
    /// Every line to and from the CLI, for the dev console (dev builds).
    capture: state.Capture = .{},
    keep_capture: bool,
    mutex: std.Thread.Mutex = .{},
    cond: std.Thread.Condition = .{},
    child: ?proc.Child = null,
    stdin: ?HANDLE = null,
    reader: ?std.Thread = null,
    drain: ?std.Thread = null,
    alive: bool = false,
    next_id: i64 = 1,
    waiting: i64 = 0,
    reply: ?[]u8 = null,
    write_mutex: std.Thread.Mutex = .{},
    sink_mutex: std.Thread.Mutex = .{},
    sink: ?Sink = null,
    can_load: bool = false,
    /// Counts the processes started: a session opened in an earlier one must
    /// be loaded again (agy/conversation.zig).
    generation: u64 = 0,
    /// Whether this process already asked SharkO's MCP server for its tools.
    tools: ToolsWait = .{},
    /// Takes the process as soon as it runs, so a cancel also ends one that
    /// never answers the hello.
    guard: ?*proc.Guard = null,

    pub fn init(a: std.mem.Allocator, keep_capture: bool) Conn {
        return .{ .a = a, .keep_capture = keep_capture };
    }

    pub fn deinit(self: *Conn) void {
        self.stop();
        self.capture.deinit(self.a);
    }

    pub fn captureOf(self: *Conn) ?*state.Capture {
        return if (self.keep_capture) &self.capture else null;
    }

    pub fn isAlive(self: *Conn) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.alive;
    }

    /// The job object of the running process, so a stopped turn ends it.
    pub fn job(self: *Conn) ?HANDLE {
        const child = self.child orelse return null;
        return child.job;
    }

    /// Starts `agy acp` in `dir` and says hello, unless it already runs.
    pub fn ensure(self: *Conn, exe: []const u8, dir: []const u8, version: []const u8) !void {
        if (self.isAlive()) return;
        self.stop();
        self.can_load = false;
        self.generation += 1;
        try self.start(exe, dir);
        errdefer self.stop();
        if (self.guard) |guard| {
            if (self.job()) |job_handle| guard.attach(job_handle);
        }
        const params = try std.fmt.allocPrint(self.a, "{{\"protocolVersion\":1,\"clientCapabilities\":{{\"fs\":{{\"readTextFile\":false,\"writeTextFile\":false}},\"terminal\":false}},\"clientInfo\":{{\"name\":\"SharkO\",\"version\":\"{s}\"}}}}", .{version});
        defer self.a.free(params);
        const line = try self.request("initialize", params);
        defer self.a.free(line);
        const parsed = try std.json.parseFromSlice(std.json.Value, self.a, line, .{});
        defer parsed.deinit();
        const root = rpc.objectOf(parsed.value) orelse return error.BadReply;
        if (rpc.failureOf(root) != null) return error.BadReply;
        const result = rpc.childObject(root, "result") orelse return error.BadReply;
        const caps = rpc.childObject(result, "agentCapabilities") orelse return;
        self.can_load = switch (caps.get("loadSession") orelse std.json.Value{ .bool = false }) {
            .bool => |flag| flag,
            else => false,
        };
    }

    fn start(self: *Conn, exe: []const u8, dir: []const u8) !void {
        const args = [_][]const u8{"acp"};
        var child = try self.spawner.spawn(self.a, .{
            .exe = exe,
            .args = &args,
            .cwd = dir,
            .env = &env,
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .pipe,
            .job = true,
        });
        if (!child.start()) {
            child.killTree();
            child.close();
            return error.SpawnFailed;
        }
        self.stdin = child.stdin;
        child.stdin = null;
        const err_handle = child.stderr;
        child.stderr = null;
        self.child = child;
        self.mutex.lock();
        self.alive = true;
        self.mutex.unlock();
        self.drain = std.Thread.spawn(.{}, drainStderr, .{ self, err_handle }) catch blk: {
            if (err_handle) |h| _ = w.CloseHandle(h);
            break :blk null;
        };
        self.reader = std.Thread.spawn(.{}, readLoop, .{ self, child.stdout, child.process }) catch {
            self.stop();
            return error.SpawnFailed;
        };
    }

    /// Ends the process and its threads (a turn can start it again).
    pub fn stop(self: *Conn) void {
        if (self.child) |*child| child.killTree();
        if (self.reader) |thread| thread.join();
        self.reader = null;
        if (self.drain) |thread| thread.join();
        self.drain = null;
        if (self.child) |*child| child.close();
        self.child = null;
        if (self.stdin) |h| _ = w.CloseHandle(h);
        self.stdin = null;
        self.mutex.lock();
        defer self.mutex.unlock();
        self.alive = false;
        if (self.reply) |bytes| self.a.free(bytes);
        self.reply = null;
        self.waiting = 0;
    }

    pub fn setSink(self: *Conn, sink: ?Sink) void {
        self.sink_mutex.lock();
        defer self.sink_mutex.unlock();
        self.sink = sink;
    }

    /// Sends one request and waits for its answer line (the caller frees
    /// it). Fails once the process ended, also when a stopped turn ended it.
    pub fn request(self: *Conn, method: []const u8, params: []const u8) ![]u8 {
        self.mutex.lock();
        if (!self.alive) {
            self.mutex.unlock();
            return error.Closed;
        }
        const id = self.next_id;
        self.next_id += 1;
        self.waiting = id;
        if (self.reply) |bytes| self.a.free(bytes);
        self.reply = null;
        self.mutex.unlock();
        const line = try rpc.requestLine(self.a, id, method, params);
        defer self.a.free(line);
        self.note(label_in, line);
        self.write(line);
        self.mutex.lock();
        defer self.mutex.unlock();
        while (self.reply == null and self.alive) self.cond.wait(&self.mutex);
        const got = self.reply orelse return error.Closed;
        self.reply = null;
        self.waiting = 0;
        return got;
    }

    /// ACP's stop: the agent ends the session's running prompt with the
    /// stopReason "cancelled" and keeps the process and the session alive.
    /// False when no process runs or the line could not be built.
    pub fn cancel(self: *Conn, session_id: []const u8) bool {
        if (!self.isAlive()) return false;
        var params: std.ArrayListUnmanaged(u8) = .{};
        defer params.deinit(self.a);
        params.appendSlice(self.a, "{\"sessionId\":") catch return false;
        wire.writeJsonString(&params, self.a, session_id) catch return false;
        params.append(self.a, '}') catch return false;
        const line = rpc.notificationLine(self.a, "session/cancel", params.items) catch return false;
        defer self.a.free(line);
        self.note(label_in, line);
        self.write(line);
        return true;
    }

    fn write(self: *Conn, bytes: []const u8) void {
        self.write_mutex.lock();
        defer self.write_mutex.unlock();
        const h = self.stdin orelse return;
        w.writeAllHandle(h, bytes);
    }

    fn note(self: *Conn, label: []const u8, text: []const u8) void {
        const c = self.captureOf() orelse return;
        c.line(self.a, label, std.mem.trimRight(u8, text, "\r\n"));
    }

    fn readLoop(self: *Conn, stdout: ?HANDLE, process: HANDLE) void {
        var lines = proc.Lines.init(stdout, process);
        defer lines.deinit(self.a);
        while (true) {
            switch (lines.poll(self.a, idle_ns)) {
                .line => |line| self.handle(line),
                .idle => self.idle(),
                .end => break,
            }
        }
        self.mutex.lock();
        self.alive = false;
        self.cond.broadcast();
        self.mutex.unlock();
    }

    fn idle(self: *Conn) void {
        self.sink_mutex.lock();
        defer self.sink_mutex.unlock();
        const sink = self.sink orelse return;
        sink.idle(sink.ctx);
    }

    fn handle(self: *Conn, line: []const u8) void {
        const trimmed = std.mem.trim(u8, line, " \t\r\n");
        if (trimmed.len == 0 or trimmed[0] != '{') return;
        self.note(label_out, trimmed);
        const parsed = std.json.parseFromSlice(std.json.Value, self.a, trimmed, .{}) catch return;
        defer parsed.deinit();
        const root = rpc.objectOf(parsed.value) orelse return;
        switch (rpc.kindOf(root)) {
            .response => |id| {
                self.mutex.lock();
                defer self.mutex.unlock();
                if (id != self.waiting or self.reply != null) return;
                self.reply = self.a.dupe(u8, trimmed) catch return;
                self.cond.broadcast();
            },
            .request => |method| self.answer(root, method),
            .notification => {
                self.sink_mutex.lock();
                defer self.sink_mutex.unlock();
                const sink = self.sink orelse return;
                sink.message(sink.ctx, root);
            },
            .other => {},
        }
    }

    /// The agent asks something of SharkO. A permission request is granted
    /// once with the option the agent offers for it (developer, 2026-12-21:
    /// Antigravity runs with the user's own Antigravity permissions, with no
    /// lock of SharkO's). SharkO offers no files and no terminal, so any
    /// other request is answered as an unknown method.
    fn answer(self: *Conn, root: std.json.ObjectMap, method: []const u8) void {
        const id = std.json.stringifyAlloc(self.a, root.get("id").?, .{}) catch return;
        defer self.a.free(id);
        const line = blk: {
            if (std.mem.eql(u8, method, "session/request_permission")) {
                const result = permissionResult(self.a, root) catch return;
                defer self.a.free(result);
                break :blk rpc.resultLine(self.a, id, result) catch return;
            }
            break :blk rpc.errorLine(self.a, id, rpc.method_not_found, "Method not found") catch return;
        };
        defer self.a.free(line);
        self.note(label_in, line);
        self.write(line);
    }

    fn drainStderr(self: *Conn, pipe: ?HANDLE) void {
        const h = pipe orelse return;
        var buf: [stderr_chunk]u8 = undefined;
        while (true) {
            var got: u32 = 0;
            if (w.ReadFile(h, &buf, stderr_chunk, &got, null) == 0 or got == 0) break;
            self.tail.append(buf[0..got]);
            const text = std.mem.trimRight(u8, buf[0..got], " \t\r\n");
            if (text.len > 0) self.note(label_err, text);
        }
        _ = w.CloseHandle(h);
    }
};

/// The answer to a permission request: the option that allows it once (or
/// any allow option), else the request is cancelled.
pub fn permissionResult(a: std.mem.Allocator, root: std.json.ObjectMap) ![]u8 {
    const params = rpc.childObject(root, "params") orelse return a.dupe(u8, cancelled);
    var pick: ?[]const u8 = null;
    for (rpc.arrayOf(params, "options")) |item| {
        const option = rpc.objectOf(item) orelse continue;
        const kind = rpc.textOf(option, "kind") orelse continue;
        const id = rpc.textOf(option, "optionId") orelse continue;
        if (std.mem.eql(u8, kind, "allow_once")) {
            pick = id;
            break;
        }
        if (pick == null and std.mem.startsWith(u8, kind, "allow")) pick = id;
    }
    const chosen = pick orelse return a.dupe(u8, cancelled);
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, "{\"outcome\":{\"outcome\":\"selected\",\"optionId\":");
    try wire.writeJsonString(&out, a, chosen);
    try out.appendSlice(a, "}}");
    return out.toOwnedSlice(a);
}

const cancelled = "{\"outcome\":{\"outcome\":\"cancelled\"}}";

test "a permission request is granted once" {
    const a = std.testing.allocator;
    const line = "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/request_permission\",\"params\":{\"sessionId\":\"s\",\"toolCall\":{\"toolCallId\":\"t\"},\"options\":[{\"optionId\":\"always\",\"name\":\"Always\",\"kind\":\"allow_always\"},{\"optionId\":\"once\",\"name\":\"Allow\",\"kind\":\"allow_once\"},{\"optionId\":\"no\",\"name\":\"Deny\",\"kind\":\"reject_once\"}]}}";
    const parsed = try std.json.parseFromSlice(std.json.Value, a, line, .{});
    defer parsed.deinit();
    const result = try permissionResult(a, parsed.value.object);
    defer a.free(result);
    try std.testing.expectEqualStrings("{\"outcome\":{\"outcome\":\"selected\",\"optionId\":\"once\"}}", result);
}

test "a permission request without an allow option is cancelled" {
    const a = std.testing.allocator;
    const line = "{\"id\":1,\"method\":\"session/request_permission\",\"params\":{\"options\":[{\"optionId\":\"no\",\"kind\":\"reject_once\"}]}}";
    const parsed = try std.json.parseFromSlice(std.json.Value, a, line, .{});
    defer parsed.deinit();
    const result = try permissionResult(a, parsed.value.object);
    defer a.free(result);
    try std.testing.expectEqualStrings(cancelled, result);
}
