//! What an agent sends as its plan, read into the one shape the chat draws:
//! {"plan":[{"step":"...","status":"..."}]}. The chat shows the whole list
//! from the start, a spinner on the step at work and a check on the ones
//! done (developer, 2026-12-21), so an unreadable plan is never taken as an
//! empty one and a call that names a few steps never shortens the list.

const std = @import("std");
const wire = @import("wire.zig");

pub const Outcome = union(enum) {
    /// The whole plan (the caller frees it).
    plan: []u8,
    /// Nothing in it reads as a step.
    empty,
    /// One step the plan at work does not have: the rest is missing.
    partial,
};

/// How a plan call ended, for the answer the agent gets.
pub const Result = enum {
    ok,
    /// Taken, with a single step.
    single,
    empty,
    partial,

    pub fn accepted(self: Result) bool {
        return self == .ok or self == .single;
    }

    pub fn reply(self: Result) []const u8 {
        return switch (self) {
            .ok => "Plan updated",
            .single => "Plan updated. It has one step: if the job has more, call update_plan again now with every step of it, because the user sees the whole list from the start.",
            .empty => "The plan had no steps, so the user sees no list. Call update_plan again now with every step, exactly in this shape: " ++ example,
            .partial => "The plan did not change: this call names one step that is not in it. Always send the complete list, every step with its status, exactly in this shape: " ++ example,
        };
    }
};

pub const example = "{\"plan\":[{\"step\":\"Portada\",\"status\":\"in_progress\"},{\"step\":\"Beneficios\",\"status\":\"pending\"},{\"step\":\"Cierre\",\"status\":\"pending\"}]}";

const Status = enum { pending, in_progress, completed };
const Item = struct { step: []const u8, status: Status = .pending };
const Items = std.ArrayListUnmanaged(Item);
const Oom = std.mem.Allocator.Error;

const list_keys = [_][]const u8{ "plan", "steps", "todos", "entries", "items", "tasks" };
const text_keys = [_][]const u8{ "step", "content", "text", "title", "name", "description", "task" };
const max_depth = 3;

/// The plan after a call: `args` read, over the plan at work (`old`).
pub fn next(a: std.mem.Allocator, old: ?[]const u8, args: []const u8) Oom!Outcome {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ar = arena.allocator();
    var new = try read(ar, args);
    if (new.items.len == 0) return .empty;
    const was = if (old) |text| try read(ar, text) else Items{};
    if (new.items.len < was.items.len) {
        var known: usize = 0;
        for (new.items) |it| {
            if (find(was.items, it.step) != null) known += 1;
        }
        if (known == new.items.len) {
            merge(was.items, new.items);
            new = was;
        } else if (new.items.len == 1) return .partial;
    }
    startNext(new.items);
    return .{ .plan = try write(a, new.items) };
}

pub fn count(a: std.mem.Allocator, args: []const u8) Oom!usize {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    return (try read(arena.allocator(), args)).items.len;
}

fn read(ar: std.mem.Allocator, args: []const u8) Oom!Items {
    var out = Items{};
    const value = std.json.parseFromSliceLeaky(std.json.Value, ar, args, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return out,
    };
    try collect(ar, value, &out, 0);
    return out;
}

/// The steps of a list, of an object that holds one under a usual name, or
/// of a text that is that JSON or one step per line.
fn collect(ar: std.mem.Allocator, value: std.json.Value, out: *Items, depth: usize) Oom!void {
    if (depth > max_depth) return;
    switch (value) {
        .array => |list| for (list.items) |item| {
            if (itemOf(item)) |it| try out.append(ar, it);
        },
        .object => |o| for (list_keys) |key| {
            try collect(ar, o.get(key) orelse continue, out, depth + 1);
            if (out.items.len > 0) return;
        },
        .string => |text| {
            const inner = std.json.parseFromSliceLeaky(std.json.Value, ar, text, .{}) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return lines(ar, text, out),
            };
            try collect(ar, inner, out, depth + 1);
        },
        else => {},
    }
}

fn lines(ar: std.mem.Allocator, text: []const u8, out: *Items) Oom!void {
    var it = std.mem.tokenizeAny(u8, text, "\r\n");
    while (it.next()) |raw| {
        const trimmed = std.mem.trim(u8, raw, " \t");
        var at: usize = 0;
        while (at < trimmed.len and std.ascii.isDigit(trimmed[at])) at += 1;
        const numbered = at > 0 and at < trimmed.len and (trimmed[at] == '.' or trimmed[at] == ')');
        const step = std.mem.trim(u8, if (numbered) trimmed[at + 1 ..] else trimmed, " \t-*");
        if (step.len > 0) try out.append(ar, .{ .step = step });
    }
}

fn itemOf(value: std.json.Value) ?Item {
    switch (value) {
        .string => |text| {
            const step = std.mem.trim(u8, text, " \t\r\n");
            return if (step.len > 0) .{ .step = step } else null;
        },
        .object => |o| for (text_keys) |key| {
            const text = switch (o.get(key) orelse continue) {
                .string => |t| std.mem.trim(u8, t, " \t\r\n"),
                else => continue,
            };
            if (text.len > 0) return .{ .step = text, .status = statusOf(o) };
        },
        else => {},
    }
    return null;
}

fn statusOf(o: std.json.ObjectMap) Status {
    for ([_][]const u8{ "completed", "done" }) |key| {
        const value = o.get(key) orelse continue;
        if (value == .bool and value.bool) return .completed;
    }
    const text = switch (o.get("status") orelse o.get("state") orelse return .pending) {
        .string => |t| t,
        else => return .pending,
    };
    for ([_][]const u8{ "completed", "complete", "done", "finished" }) |word| {
        if (std.ascii.eqlIgnoreCase(text, word)) return .completed;
    }
    for ([_][]const u8{ "in_progress", "in-progress", "in progress", "inprogress", "active", "current", "running" }) |word| {
        if (std.ascii.eqlIgnoreCase(text, word)) return .in_progress;
    }
    return .pending;
}

fn find(items: []const Item, step: []const u8) ?usize {
    for (items, 0..) |it, i| {
        if (std.ascii.eqlIgnoreCase(it.step, step)) return i;
    }
    return null;
}

/// Gives the plan's steps the status of the ones a call names. A new step
/// at work ends the one before it.
fn merge(was: []Item, new: []const Item) void {
    for (new) |it| {
        const at = find(was, it.step) orelse continue;
        if (it.status == .in_progress) {
            for (was, 0..) |*other, i| {
                if (other.status == .in_progress) other.status = if (i < at) .completed else .pending;
            }
        }
        was[at].status = it.status;
    }
}

/// While something is left to do, one step is at work: the first pending
/// one when the call marks none, so the list always shows where it is.
fn startNext(items: []Item) void {
    for (items) |it| {
        if (it.status == .in_progress) return;
    }
    for (items) |*it| {
        if (it.status != .pending) continue;
        it.status = .in_progress;
        return;
    }
}

fn write(a: std.mem.Allocator, items: []const Item) Oom![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, "{\"plan\":[");
    for (items, 0..) |it, i| {
        if (i > 0) try out.append(a, ',');
        try out.appendSlice(a, "{\"step\":");
        try wire.writeJsonString(&out, a, it.step);
        try out.appendSlice(a, ",\"status\":\"");
        try out.appendSlice(a, @tagName(it.status));
        try out.appendSlice(a, "\"}");
    }
    try out.appendSlice(a, "]}");
    return out.toOwnedSlice(a);
}

const testing = std.testing;

fn expectNext(want: []const u8, old: ?[]const u8, args: []const u8) !void {
    const got = try next(testing.allocator, old, args);
    try testing.expect(got == .plan);
    defer testing.allocator.free(got.plan);
    try testing.expectEqualStrings(want, got.plan);
}

const two = "{\"plan\":[{\"step\":\"Portada\",\"status\":\"in_progress\"},{\"step\":\"Cierre\",\"status\":\"pending\"}]}";

test "a plan reads the same however the agent shapes it" {
    try expectNext(two, null, two);
    try expectNext(two, null, "{\"steps\":[\"Portada\",\"Cierre\"]}");
    try expectNext(two, null, "[{\"title\":\"Portada\",\"status\":\"in-progress\"},{\"title\":\"Cierre\"}]");
    try expectNext(two, null, "{\"plan\":{\"steps\":[{\"content\":\"Portada\"},{\"content\":\"Cierre\"}]}}");
    try expectNext(two, null, "{\"plan\":\"[{\\\"step\\\":\\\"Portada\\\"},{\\\"step\\\":\\\"Cierre\\\"}]\"}");
    try expectNext(two, null, "{\"plan\":\"1. Portada\\n2. Cierre\"}");
}

test "a plan with nothing to read is refused, never shown empty" {
    for ([_][]const u8{ "{}", "{\"plan\":[]}", "{\"plan\":[{\"status\":\"pending\"}]}", "{\"plan\":[\"  \"]}", "nada" }) |args| {
        try testing.expect(try next(testing.allocator, two, args) == .empty);
        try testing.expect(try next(testing.allocator, null, args) == .empty);
    }
}

test "a call that names a few steps keeps the whole list" {
    const three = "{\"plan\":[{\"step\":\"Portada\",\"status\":\"in_progress\"},{\"step\":\"Datos\",\"status\":\"pending\"},{\"step\":\"Cierre\",\"status\":\"pending\"}]}";
    const second = "{\"plan\":[{\"step\":\"Portada\",\"status\":\"completed\"},{\"step\":\"Datos\",\"status\":\"in_progress\"},{\"step\":\"Cierre\",\"status\":\"pending\"}]}";
    try expectNext(second, three, "{\"plan\":[{\"step\":\"datos\",\"status\":\"in_progress\"}]}");
    try expectNext(second, three, "{\"plan\":[{\"step\":\"Portada\",\"status\":\"completed\"}]}");
    try testing.expect(try next(testing.allocator, three, "{\"plan\":[{\"step\":\"Genero la luz\",\"status\":\"completed\"}]}") == .partial);
    try expectNext(three, three, two);
    try expectNext("{\"plan\":[{\"step\":\"Intro\",\"status\":\"in_progress\"},{\"step\":\"Cierre\",\"status\":\"pending\"}]}", three, "{\"plan\":[{\"step\":\"Intro\"},{\"step\":\"Cierre\"}]}");
}

test "the list always shows a step at work until every one is done" {
    try expectNext(
        "{\"plan\":[{\"step\":\"Portada\",\"status\":\"completed\"},{\"step\":\"Cierre\",\"status\":\"in_progress\"}]}",
        two,
        "{\"plan\":[{\"step\":\"Portada\",\"status\":\"done\"},{\"step\":\"Cierre\",\"status\":\"pending\"}]}",
    );
    const done = "{\"plan\":[{\"step\":\"Portada\",\"status\":\"completed\"},{\"step\":\"Cierre\",\"status\":\"completed\"}]}";
    try expectNext(done, two, done);
}
