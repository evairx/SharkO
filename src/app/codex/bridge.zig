const std = @import("std");
const wire = @import("wire.zig");

pub const Error = error{Canceled};

const Stage = enum { idle, pending, running, done };

pub const Bridge = struct {
    mutex: std.Thread.Mutex = .{},
    cond: std.Thread.Condition = .{},
    stage: Stage = .idle,
    aborted: bool = false,
    calls: []const wire.Call = &.{},
    results: [][]u8 = &.{},

    pub fn reset(self: *Bridge) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.stage = .idle;
        self.aborted = false;
        self.calls = &.{};
        self.results = &.{};
    }

    pub fn abort(self: *Bridge) void {
        self.mutex.lock();
        self.aborted = true;
        self.mutex.unlock();
        self.cond.broadcast();
    }

    pub fn submit(self: *Bridge, calls: []const wire.Call) Error![][]u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.aborted) return error.Canceled;
        self.calls = calls;
        self.results = &.{};
        self.stage = .pending;
        while (self.stage != .done and !self.aborted) self.cond.wait(&self.mutex);
        const results = self.results;
        const done = self.stage == .done;
        self.stage = .idle;
        self.calls = &.{};
        self.results = &.{};
        if (!done) return error.Canceled;
        return results;
    }

    pub fn take(self: *Bridge) ?[]const wire.Call {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.stage != .pending) return null;
        self.stage = .running;
        return self.calls;
    }

    pub fn complete(self: *Bridge, results: [][]u8) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.stage != .running) return false;
        self.results = results;
        self.stage = .done;
        self.cond.signal();
        return true;
    }

    pub fn waiting(self: *Bridge) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.stage == .pending or self.stage == .running;
    }
};

pub fn freeResults(a: std.mem.Allocator, results: [][]u8) void {
    for (results) |r| a.free(r);
    a.free(results);
}

const testing = std.testing;

const Worker = struct {
    bridge: *Bridge,
    calls: []const wire.Call,
    outcome: ?Error![][]u8 = null,

    fn run(self: *Worker) void {
        self.outcome = self.bridge.submit(self.calls);
    }
};

test "the ui thread answers a batch and the worker gets the results" {
    const a = testing.allocator;
    var bridge = Bridge{};
    const calls = [_]wire.Call{.{ .call_id = "c1", .name = "get_deck", .arguments = "{}" }};
    var worker = Worker{ .bridge = &bridge, .calls = &calls };
    const thread = try std.Thread.spawn(.{}, Worker.run, .{&worker});
    var taken: ?[]const wire.Call = null;
    while (taken == null) {
        taken = bridge.take();
        if (taken == null) std.time.sleep(std.time.ns_per_ms);
    }
    try testing.expectEqualStrings("get_deck", taken.?[0].name);
    try testing.expect(bridge.take() == null);
    const results = try a.alloc([]u8, 1);
    results[0] = try a.dupe(u8, "{\"ok\":true}");
    try testing.expect(bridge.complete(results));
    thread.join();
    const got = try worker.outcome.?;
    defer freeResults(a, got);
    try testing.expectEqualStrings("{\"ok\":true}", got[0]);
}

test "aborting wakes a worker that waits for the ui thread" {
    var bridge = Bridge{};
    const calls = [_]wire.Call{.{ .call_id = "c1", .name = "get_deck", .arguments = "{}" }};
    var worker = Worker{ .bridge = &bridge, .calls = &calls };
    const thread = try std.Thread.spawn(.{}, Worker.run, .{&worker});
    while (!bridge.waiting()) std.time.sleep(std.time.ns_per_ms);
    bridge.abort();
    thread.join();
    try testing.expectError(error.Canceled, worker.outcome.?);
    try testing.expect(bridge.take() == null);
    try testing.expectError(error.Canceled, bridge.submit(&calls));
    bridge.reset();
    try testing.expect(!bridge.aborted);
}
