//! The assistant's edits reach the editor one at a time, a beat apart, so
//! the user watches the presentation being built: each element appears (and
//! fades in), a new slide shows up and the editor moves to it, then its
//! elements come in. Reading the deck takes no time. The batch the model
//! sent is copied, so nothing depends on the request thread while it plays;
//! if the turn is stopped, the rest is dropped.
//!
//! The beat also holds between batches: an agent that sends its edits one
//! call at a time (CommandCode through MCP, often from a script that fires
//! them back to back) gets the same rhythm as a batch. And an edit for a
//! slide the user is not looking at first takes the editor there, then waits
//! a moment, so every change lands in view.

const std = @import("std");
const wire = @import("../codex/wire.zig");

/// The pause after a call before the next one runs (ms).
pub fn gapAfter(name: []const u8) i64 {
    if (std.mem.eql(u8, name, "get_deck")) return 0;
    if (std.mem.eql(u8, name, "add_slide") or std.mem.eql(u8, name, "duplicate_slide") or
        std.mem.eql(u8, name, "select_slide")) return 320;
    if (std.mem.eql(u8, name, "undo") or std.mem.eql(u8, name, "redo")) return 200;
    return 160;
}

/// The pause after the editor moved to another slide, before the edit there.
pub const follow_ms: i64 = 260;

/// The tools that edit one slide given by "slide" (the others move between
/// slides themselves).
pub fn editsOneSlide(name: []const u8) bool {
    const names = [_][]const u8{ "add_text", "add_shape", "add_svg", "add_image", "copy_element", "update_element", "delete_element", "reorder_element", "set_slide_background" };
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

/// The 0-based slide a call edits, or null when it names none (it then works
/// on the slide in view), covers every slide or is not a one-slide edit.
pub fn targetSlide(a: std.mem.Allocator, call: wire.Call) ?usize {
    if (!editsOneSlide(call.name)) return null;
    const parsed = std.json.parseFromSlice(std.json.Value, a, call.arguments, .{}) catch return null;
    defer parsed.deinit();
    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return null,
    };
    if (obj.get("all_slides")) |v| switch (v) {
        .bool => |b| if (b) return null,
        else => {},
    };
    const n: i64 = switch (obj.get("slide") orelse return null) {
        .integer => |i| i,
        .float => |f| if (std.math.isFinite(f)) @intFromFloat(@round(f)) else return null,
        else => return null,
    };
    if (n < 1) return null;
    return @intCast(n - 1);
}

pub const Pace = struct {
    a: std.mem.Allocator = undefined,
    calls: []wire.Call = &.{},
    results: [][]u8 = &.{},
    next: usize = 0,
    /// When the last call ran (ns); kept from one batch to the next.
    last_ns: i64 = 0,
    /// The pause owed after the previous batch's last call (ms).
    carry_ms: i64 = 0,
    /// Nothing runs before this time (the editor just moved to a slide).
    hold_until_ns: i64 = 0,
    active: bool = false,

    /// Takes a copy of the batch; the results are filled one by one.
    pub fn start(self: *Pace, a: std.mem.Allocator, calls: []const wire.Call) std.mem.Allocator.Error!void {
        self.drop();
        const last_ns = self.last_ns;
        const carry_ms = self.carry_ms;
        const hold = self.hold_until_ns;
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
        self.* = .{ .a = a, .calls = own, .results = results, .active = true, .last_ns = last_ns, .carry_ms = carry_ms, .hold_until_ns = hold };
    }

    /// The call to run now, or null while the pause after the last one
    /// lasts (or when every call ran).
    pub fn due(self: *const Pace, now: i64) ?wire.Call {
        if (!self.active or self.next >= self.calls.len) return null;
        if (now < self.hold_until_ns) return null;
        const gap_ms = if (self.next > 0) gapAfter(self.calls[self.next - 1].name) else self.carry_ms;
        if (self.last_ns != 0 and now - self.last_ns < gap_ms * std.time.ns_per_ms) return null;
        return self.calls[self.next];
    }

    /// The editor moved to the slide of the next call: it runs after a
    /// moment, once the user sees that slide.
    pub fn holdFor(self: *Pace, now: i64, ms: i64) void {
        self.hold_until_ns = now + ms * std.time.ns_per_ms;
    }

    pub fn ran(self: *Pace, result: []u8, now: i64) void {
        self.carry_ms = gapAfter(self.calls[self.next].name);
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

    /// Forgets the batch and every result made so far (the rhythm stays, so
    /// the next batch keeps the beat).
    pub fn drop(self: *Pace) void {
        if (!self.active) return;
        for (self.results[0..self.next]) |r| self.a.free(r);
        if (self.results.len > 0) self.a.free(self.results);
        for (self.calls) |c| freeCall(self.a, c);
        self.a.free(self.calls);
        self.* = .{ .last_ns = self.last_ns, .carry_ms = self.carry_ms, .hold_until_ns = self.hold_until_ns };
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
    const t0 = 1000 * ms;
    try std.testing.expectEqualStrings("get_deck", p.due(t0).?.name);
    p.ran(try a.dupe(u8, "{\"ok\":true}"), t0);
    try std.testing.expectEqualStrings("add_text", p.due(t0).?.name);
    p.ran(try a.dupe(u8, "{\"ok\":true}"), t0);
    try std.testing.expect(p.due(t0 + 100 * ms) == null);
    try std.testing.expectEqualStrings("add_slide", p.due(t0 + 160 * ms).?.name);
    p.ran(try a.dupe(u8, "{\"ok\":true}"), t0 + 160 * ms);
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

test "calls sent one by one keep the beat between batches" {
    const a = std.testing.allocator;
    var p = Pace{};
    defer p.drop();
    const ms = std.time.ns_per_ms;
    const t0 = 5000 * ms;
    const one = [_]wire.Call{.{ .call_id = "1", .name = "add_text", .arguments = "{}" }};
    try p.start(a, &one);
    p.ran(try a.dupe(u8, "{\"ok\":true}"), t0);
    const first = p.takeResults();
    for (first) |r| a.free(r);
    a.free(first);
    const two = [_]wire.Call{.{ .call_id = "2", .name = "add_shape", .arguments = "{}" }};
    try p.start(a, &two);
    try std.testing.expect(p.due(t0 + 10 * ms) == null);
    try std.testing.expectEqualStrings("add_shape", p.due(t0 + 160 * ms).?.name);
    p.holdFor(t0 + 160 * ms, follow_ms);
    try std.testing.expect(p.due(t0 + 300 * ms) == null);
    try std.testing.expectEqualStrings("add_shape", p.due(t0 + 160 * ms + follow_ms * ms).?.name);
}

test "the slide a call edits comes from its arguments" {
    const a = std.testing.allocator;
    try std.testing.expectEqual(@as(?usize, 2), targetSlide(a, .{ .call_id = "", .name = "add_text", .arguments = "{\"slide\":3,\"text\":\"Hola\"}" }));
    try std.testing.expectEqual(@as(?usize, null), targetSlide(a, .{ .call_id = "", .name = "add_text", .arguments = "{\"text\":\"Hola\"}" }));
    try std.testing.expectEqual(@as(?usize, null), targetSlide(a, .{ .call_id = "", .name = "set_slide_background", .arguments = "{\"slide\":2,\"all_slides\":true}" }));
    try std.testing.expectEqual(@as(?usize, null), targetSlide(a, .{ .call_id = "", .name = "select_slide", .arguments = "{\"slide\":2}" }));
}
