//! The assistant's edits reach the editor one at a time, a beat apart, so
//! the user watches the presentation being built: each element appears (and
//! fades in), a new slide shows up and the editor moves to it, then its
//! elements come in. Reading the deck takes no time. The batch the model
//! sent is copied, so nothing depends on the request thread while it plays;
//! if the turn is stopped, the rest is dropped.

const std = @import("std");
const wire = @import("../codex/wire.zig");

/// The pause after a call before the next one runs (ms).
pub fn gapAfter(name: []const u8) i64 {
    if (std.mem.eql(u8, name, "get_deck")) return 0;
    if (std.mem.eql(u8, name, "add_slide") or std.mem.eql(u8, name, "duplicate_slide") or
        std.mem.eql(u8, name, "select_slide")) return 420;
    if (std.mem.eql(u8, name, "undo") or std.mem.eql(u8, name, "redo")) return 260;
    return 230;
}

pub const Pace = struct {
    a: std.mem.Allocator = undefined,
    calls: []wire.Call = &.{},
    results: [][]u8 = &.{},
    next: usize = 0,
    /// When the last call ran (ns).
    last_ns: i64 = 0,
    active: bool = false,

    /// Takes a copy of the batch; the results are filled one by one.
    pub fn start(self: *Pace, a: std.mem.Allocator, calls: []const wire.Call) std.mem.Allocator.Error!void {
        self.drop();
        const own = try a.alloc(wire.Call, calls.len);
        var made: usize = 0;
        errdefer {
            for (own[0..made]) |c| freeCall(a, c);
            a.free(own);
        }
        for (calls) |c| {
            const name = try a.dupe(u8, c.name);
            errdefer a.free(name);
            const args = try a.dupe(u8, c.arguments);
            own[made] = .{ .call_id = "", .name = name, .arguments = args };
            made += 1;
        }
        const results = try a.alloc([]u8, calls.len);
        self.* = .{ .a = a, .calls = own, .results = results, .active = true };
    }

    /// The call to run now, or null while the pause after the last one
    /// lasts (or when every call ran).
    pub fn due(self: *const Pace, now: i64) ?wire.Call {
        if (!self.active or self.next >= self.calls.len) return null;
        if (self.next > 0) {
            const gap = gapAfter(self.calls[self.next - 1].name) * std.time.ns_per_ms;
            if (now - self.last_ns < gap) return null;
        }
        return self.calls[self.next];
    }

    pub fn ran(self: *Pace, result: []u8, now: i64) void {
        self.results[self.next] = result;
        self.next += 1;
        self.last_ns = now;
    }

    pub fn finished(self: *const Pace) bool {
        return self.active and self.next >= self.calls.len;
    }

    /// Hands the results over (the caller owns them now) and forgets the
    /// batch.
    pub fn takeResults(self: *Pace) [][]u8 {
        const out = self.results;
        self.results = &.{};
        self.next = 0;
        self.drop();
        return out;
    }

    /// Forgets the batch and every result made so far.
    pub fn drop(self: *Pace) void {
        if (!self.active) return;
        for (self.results[0..self.next]) |r| self.a.free(r);
        if (self.results.len > 0) self.a.free(self.results);
        for (self.calls) |c| freeCall(self.a, c);
        self.a.free(self.calls);
        self.* = .{};
    }
};

fn freeCall(a: std.mem.Allocator, c: wire.Call) void {
    a.free(c.name);
    a.free(c.arguments);
}

test "edits play a beat apart while reading the deck runs at once" {
    const a = std.testing.allocator;
    var p = Pace{};
    defer p.drop();
    const calls = [_]wire.Call{
        .{ .call_id = "1", .name = "get_deck", .arguments = "{}" },
        .{ .call_id = "2", .name = "add_text", .arguments = "{\"text\":\"Hola\"}" },
        .{ .call_id = "3", .name = "add_slide", .arguments = "{}" },
    };
    try p.start(a, &calls);
    const ms = std.time.ns_per_ms;
    try std.testing.expectEqualStrings("get_deck", p.due(0).?.name);
    p.ran(try a.dupe(u8, "{\"ok\":true}"), 0);
    try std.testing.expectEqualStrings("add_text", p.due(0).?.name);
    p.ran(try a.dupe(u8, "{\"ok\":true}"), 0);
    try std.testing.expect(p.due(100 * ms) == null);
    try std.testing.expectEqualStrings("add_slide", p.due(230 * ms).?.name);
    p.ran(try a.dupe(u8, "{\"ok\":true}"), 230 * ms);
    try std.testing.expect(p.finished());
    const results = p.takeResults();
    defer {
        for (results) |r| a.free(r);
        a.free(results);
    }
    try std.testing.expectEqual(@as(usize, 3), results.len);
    try std.testing.expect(!p.active);
}

test "a stopped turn drops the results made so far" {
    const a = std.testing.allocator;
    var p = Pace{};
    const calls = [_]wire.Call{
        .{ .call_id = "1", .name = "add_text", .arguments = "{}" },
        .{ .call_id = "2", .name = "add_text", .arguments = "{}" },
    };
    try p.start(a, &calls);
    p.ran(try a.dupe(u8, "{\"ok\":true}"), 0);
    p.drop();
    try std.testing.expect(!p.active);
}
