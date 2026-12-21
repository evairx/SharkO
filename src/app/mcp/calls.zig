const std = @import("std");
const codex = @import("../codex.zig");

pub const Result = struct {
    text: []u8,
    is_error: bool,

    pub fn deinit(self: Result, a: std.mem.Allocator) void {
        a.free(self.text);
    }
};

const Kind = enum { plan, ask, deck, guide };

const stopped = "{\"ok\":false,\"error\":\"The user stopped the turn.\"}";
const refused = "{\"ok\":false,\"error\":\"SharkO is not running a turn for this agent right now.\"}";
const unknown = "{\"ok\":false,\"error\":\"Unknown tool. Use a tool listed by tools/list.\"}";
const not_run = "{\"ok\":false,\"error\":\"The editor did not answer the tool call.\"}";
const ask_invalid = "{\"ok\":false,\"error\":\"request_user_input requires one to three questions, each with a question and non-empty options\"}";

/// The calls of one model reply reach the server at the same time, on
/// several connections (the CLI sends them together). They run one at a
/// time, in the order of their JSON-RPC ids, which is the order the model
/// wrote them: a shape meant to sit behind a text is drawn first. A call
/// waits a moment after it arrives so the ones written before it can come in.
pub const Order = struct {
    mutex: std.Thread.Mutex = .{},
    cond: std.Thread.Condition = .{},
    waiting: [max_waiting]i64 = undefined,
    n: usize = 0,
    busy: bool = false,
    settle_ns: u64 = 20 * std.time.ns_per_ms,

    pub const max_waiting = 256;
    const step_ns: u64 = 4 * std.time.ns_per_ms;

    pub fn enter(self: *Order, id: i64) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.n < max_waiting) {
            self.waiting[self.n] = id;
            self.n += 1;
        }
        var timer = std.time.Timer.start() catch null;
        while (true) {
            const settled = if (timer) |*t| t.read() >= self.settle_ns else true;
            if (!self.busy and settled and self.first(id)) break;
            self.cond.timedWait(&self.mutex, step_ns) catch {};
        }
        self.remove(id);
        self.busy = true;
    }

    pub fn leave(self: *Order) void {
        self.mutex.lock();
        self.busy = false;
        self.mutex.unlock();
        self.cond.broadcast();
    }

    fn first(self: *const Order, id: i64) bool {
        for (self.waiting[0..self.n]) |other| {
            if (other < id) return false;
        }
        return true;
    }

    fn remove(self: *Order, id: i64) void {
        for (self.waiting[0..self.n], 0..) |other, i| {
            if (other != id) continue;
            self.waiting[i] = self.waiting[self.n - 1];
            self.n -= 1;
            return;
        }
    }
};

/// A call without a numeric id waits behind every numbered one.
pub const no_order: i64 = std.math.maxInt(i64);

pub const Gate = struct {
    order: Order = .{},
    lock: std.Thread.Mutex = .{},
    target: ?*codex.Codex = null,
    /// How many times a CLI asked for the tools (tools/list): one that never
    /// did works without them.
    listed: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),

    pub fn setTarget(self: *Gate, engine: ?*codex.Codex) void {
        self.lock.lock();
        defer self.lock.unlock();
        self.target = engine;
    }

    pub fn wake(self: *Gate) void {
        self.lock.lock();
        const engine = self.target;
        self.lock.unlock();
        const e = engine orelse return;
        e.bridge.abort();
        e.questions.abort();
    }

    fn current(self: *Gate) ?*codex.Codex {
        self.lock.lock();
        defer self.lock.unlock();
        return self.target;
    }

    pub fn run(self: *Gate, a: std.mem.Allocator, name: []const u8, arguments: []const u8) std.mem.Allocator.Error!Result {
        return self.runOrdered(a, no_order, name, arguments);
    }

    /// Runs one call after the calls with a lower `order` (the JSON-RPC id).
    pub fn runOrdered(self: *Gate, a: std.mem.Allocator, order: i64, name: []const u8, arguments: []const u8) std.mem.Allocator.Error!Result {
        const kind = kindOf(name) orelse return fail(a, unknown);
        self.order.enter(order);
        defer self.order.leave();
        const engine = self.current() orelse return fail(a, refused);
        if (!engine.isBusy()) return fail(a, refused);
        return switch (kind) {
            .plan => runPlan(a, engine, arguments),
            .ask => runAsk(a, engine, arguments),
            .deck => runDeck(a, engine, name, arguments),
            .guide => Result{ .text = try codex.tools.guideReply(a, arguments), .is_error = false },
        };
    }
};

fn kindOf(name: []const u8) ?Kind {
    if (std.mem.eql(u8, name, codex.tools.plan_tool)) return .plan;
    if (std.mem.eql(u8, name, codex.tools.ask_tool)) return .ask;
    if (std.mem.eql(u8, name, codex.tools.guide_tool)) return .guide;
    if (codex.tools.isDeckTool(name)) return .deck;
    return null;
}

fn fail(a: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!Result {
    return .{ .text = try a.dupe(u8, text), .is_error = true };
}

fn runPlan(a: std.mem.Allocator, engine: *codex.Codex, arguments: []const u8) std.mem.Allocator.Error!Result {
    const result = engine.setPlan(arguments);
    return .{ .text = try a.dupe(u8, result.reply()), .is_error = !result.accepted() };
}

fn runAsk(a: std.mem.Allocator, engine: *codex.Codex, arguments: []const u8) std.mem.Allocator.Error!Result {
    var req = codex.ask.parse(a, arguments) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Invalid => return fail(a, ask_invalid),
    };
    defer req.deinit();
    const step = engine.addAction(codex.tools.ask_tool, arguments);
    engine.setPhase(.asking);
    const reply = engine.questions.submit(&req) catch {
        if (step) |at| engine.finishAction(at, false);
        engine.setPhase(.thinking);
        return fail(a, stopped);
    };
    defer reply.deinit(engine.a);
    if (step) |at| {
        engine.setActionArgs(at, reply.summary);
        engine.finishAction(at, true);
    }
    engine.setPhase(.thinking);
    return .{ .text = try a.dupe(u8, reply.result), .is_error = false };
}

fn runDeck(a: std.mem.Allocator, engine: *codex.Codex, name: []const u8, arguments: []const u8) std.mem.Allocator.Error!Result {
    const step = engine.addAction(name, arguments);
    engine.setPhase(.editing);
    const batch = [_]codex.wire.Call{.{ .call_id = "mcp", .name = name, .arguments = arguments }};
    const got = engine.bridge.submit(&batch) catch {
        if (step) |at| engine.finishAction(at, false);
        engine.setPhase(.thinking);
        return fail(a, stopped);
    };
    defer codex.bridge.freeResults(engine.a, got);
    if (got.len != 1) {
        if (step) |at| engine.finishAction(at, false);
        engine.setPhase(.thinking);
        return fail(a, not_run);
    }
    const ok = std.mem.indexOf(u8, got[0], "\"ok\":false") == null;
    if (step) |at| engine.finishAction(at, ok);
    engine.setPhase(.thinking);
    return .{ .text = try a.dupe(u8, got[0]), .is_error = !ok };
}

const Ui = struct {
    engine: *codex.Codex,

    fn serve(self: *Ui) void {
        while (true) {
            const taken = self.engine.bridge.take() orelse {
                std.time.sleep(std.time.ns_per_ms);
                continue;
            };
            const out = self.engine.a.alloc([]u8, taken.len) catch unreachable;
            for (out) |*slot| slot.* = self.engine.a.dupe(u8, "{\"ok\":true}") catch unreachable;
            _ = self.engine.bridge.complete(out);
            return;
        }
    }
};

test "update_plan lands in the open turn and is refused when no turn runs" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var gate = Gate{};
    gate.setTarget(&engine);
    const idle = try gate.run(a, codex.tools.plan_tool, "{\"plan\":[]}");
    defer idle.deinit(a);
    try std.testing.expect(idle.is_error);
    try std.testing.expectEqualStrings(refused, idle.text);
    try std.testing.expectEqual(@as(usize, 0), engine.steps.items.len);
    engine.busy.store(true, .release);
    const planned = try gate.run(a, codex.tools.plan_tool, codex.plan.example);
    defer planned.deinit(a);
    try std.testing.expect(!planned.is_error);
    try std.testing.expectEqualStrings("Plan updated", planned.text);
    const unread = try gate.run(a, codex.tools.plan_tool, "{\"plan\":[]}");
    defer unread.deinit(a);
    try std.testing.expect(unread.is_error);
    try std.testing.expect(std.mem.indexOf(u8, unread.text, codex.plan.example) != null);
    try std.testing.expectEqual(codex.StepKind.plan, engine.steps.items[0].kind);
}

test "a slide tool runs in the editor and the editor's answer is the result" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    engine.busy.store(true, .release);
    var gate = Gate{};
    gate.setTarget(&engine);
    var ui = Ui{ .engine = &engine };
    const thread = try std.Thread.spawn(.{}, Ui.serve, .{&ui});
    const result = try gate.run(a, "add_text", "{\"text\":\"Hola\"}");
    thread.join();
    defer result.deinit(a);
    try std.testing.expect(!result.is_error);
    try std.testing.expectEqualStrings("{\"ok\":true}", result.text);
    try std.testing.expectEqual(codex.StepState.ok, engine.steps.items[0].state);
}

test "request_user_input refuses a question without options and an unknown tool never reaches the editor" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    engine.busy.store(true, .release);
    var gate = Gate{};
    gate.setTarget(&engine);
    const invalid = try gate.run(a, codex.tools.ask_tool, "{\"questions\":[]}");
    defer invalid.deinit(a);
    try std.testing.expect(invalid.is_error);
    try std.testing.expectEqualStrings(ask_invalid, invalid.text);
    const missing = try gate.run(a, "rm_rf", "{}");
    defer missing.deinit(a);
    try std.testing.expect(missing.is_error);
    try std.testing.expectEqualStrings(unknown, missing.text);
}

const Probe = struct {
    order: *Order,
    seen: *[3]i64,
    count: *std.atomic.Value(usize),

    fn go(self: Probe, id: i64) void {
        self.order.enter(id);
        const at = self.count.fetchAdd(1, .acq_rel);
        self.seen[at] = id;
        self.order.leave();
    }
};

test "calls sent together run in the order the model wrote them" {
    var order = Order{ .settle_ns = 200 * std.time.ns_per_ms };
    var seen: [3]i64 = undefined;
    var count = std.atomic.Value(usize).init(0);
    const probe = Probe{ .order = &order, .seen = &seen, .count = &count };
    const t3 = try std.Thread.spawn(.{}, Probe.go, .{ probe, 13 });
    const t2 = try std.Thread.spawn(.{}, Probe.go, .{ probe, 12 });
    const t1 = try std.Thread.spawn(.{}, Probe.go, .{ probe, 11 });
    t1.join();
    t2.join();
    t3.join();
    try std.testing.expectEqualSlices(i64, &.{ 11, 12, 13 }, &seen);
}
