//! The presentation is shared by the user and the assistant (developer,
//! 2026-12-21): both see it and edit it at any time. Every agent gets, with
//! each message, where the user is and what they changed; and, while it
//! works, the same with its next slide tool reply when the user edits.

const std = @import("std");
const chat_steer = @import("chat_steer.zig");

const List = std.ArrayListUnmanaged(u8);

/// What the user is doing in the editor, slides numbered from 1.
pub const View = struct {
    slide: usize,
    count: usize,
    selected: []const u32 = &.{},
    changed: []const usize = &.{},
    many_changed: bool = false,
    renumbered: bool = false,

    pub fn hasNews(self: View) bool {
        return self.changed.len > 0 or self.many_changed or self.renumbered;
    }
};

const reply_note = "The user edits this presentation at the same time as you. Slides they changed are in user_changed_slides: read one again with get_deck before you edit it, and keep what they did.";
const renumbered_note = " They also added, removed or moved slides, so slide numbers changed: call get_deck before your next edit.";

/// The user's message with the state of the shared presentation after it.
pub fn promptAlloc(a: std.mem.Allocator, prompt: []const u8, view: View) ![]u8 {
    var out: List = .{};
    errdefer out.deinit(a);
    const w = out.writer(a);
    try out.appendSlice(a, prompt);
    if (prompt.len > 0) try out.appendSlice(a, "\n\n");
    try w.print("<shared_presentation>\nThe presentation is open and shared: you and the user both see it and edit it at any time, and your slide tools work on it now. It has {d} slide(s). The user is looking at slide {d}", .{ view.count, view.slide });
    if (view.selected.len > 0) {
        try out.appendSlice(a, " where element id(s) ");
        try writeNumbers(&out, a, view.selected);
        try out.appendSlice(a, " are selected");
    }
    try out.appendSlice(a, ".");
    if (view.many_changed) {
        try out.appendSlice(a, " The user changed many slides since you last looked: read them again before you edit.");
    } else if (view.changed.len > 0) {
        try out.appendSlice(a, " Slide(s) changed by the user since you last looked: ");
        try writeNumbers(&out, a, view.changed);
        try out.appendSlice(a, ". Read them again before you edit them.");
    }
    if (view.renumbered) try out.appendSlice(a, " Slides were added, removed or moved since then.");
    try out.appendSlice(a, " Keep the user's work: change or delete it only when they ask.\n</shared_presentation>");
    return out.toOwnedSlice(a);
}

/// A tool's JSON reply with "shared_presentation" added; still one object.
pub fn replyAlloc(a: std.mem.Allocator, result: []const u8, view: View) ![]u8 {
    var out: List = .{};
    errdefer out.deinit(a);
    const w = out.writer(a);
    try chat_steer.reopen(&out, a, result);
    try out.appendSlice(a, "\"shared_presentation\":{");
    if (view.hasNews()) {
        try out.appendSlice(a, "\"note\":\"" ++ reply_note);
        if (view.renumbered) try out.appendSlice(a, renumbered_note);
        try out.appendSlice(a, "\",");
    }
    try w.print("\"user_slide\":{d},\"slide_count\":{d},\"user_selected\":[", .{ view.slide, view.count });
    try writeNumbers(&out, a, view.selected);
    try out.append(a, ']');
    if (view.hasNews()) {
        try out.appendSlice(a, ",\"user_changed_slides\":");
        if (view.many_changed) {
            try out.appendSlice(a, "\"many\"");
        } else {
            try out.append(a, '[');
            try writeNumbers(&out, a, view.changed);
            try out.append(a, ']');
        }
    }
    try out.appendSlice(a, "}}");
    return out.toOwnedSlice(a);
}

fn writeNumbers(out: *List, a: std.mem.Allocator, numbers: anytype) !void {
    for (numbers, 0..) |n, i| {
        if (i > 0) try out.append(a, ',');
        try out.writer(a).print("{d}", .{n});
    }
}

test "a message tells the agent where the user is and what they changed" {
    const a = std.testing.allocator;
    const text = try promptAlloc(a, "hazla igual con peces", .{ .slide = 2, .count = 4, .selected = &.{ 7, 9 }, .changed = &.{ 1, 2 } });
    defer a.free(text);
    try std.testing.expect(std.mem.startsWith(u8, text, "hazla igual con peces\n\n<shared_presentation>"));
    try std.testing.expect(std.mem.indexOf(u8, text, "looking at slide 2 where element id(s) 7,9 are selected.") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "since you last looked: 1,2.") != null);
}

test "a tool reply stays one JSON object with the user's view in it" {
    const a = std.testing.allocator;
    const out = try replyAlloc(a, "{\"ok\":true}", .{ .slide = 1, .count = 3, .selected = &.{5}, .changed = &.{1}, .renumbered = true });
    defer a.free(out);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, out, .{});
    defer parsed.deinit();
    const shared = parsed.value.object.get("shared_presentation").?.object;
    try std.testing.expectEqual(@as(i64, 1), shared.get("user_slide").?.integer);
    try std.testing.expectEqual(@as(i64, 5), shared.get("user_selected").?.array.items[0].integer);
    try std.testing.expectEqual(@as(i64, 1), shared.get("user_changed_slides").?.array.items[0].integer);
    try std.testing.expect(std.mem.indexOf(u8, shared.get("note").?.string, "slide numbers changed") != null);
}

test "without news the reply carries only the user's view" {
    const a = std.testing.allocator;
    const out = try replyAlloc(a, "{}", .{ .slide = 1, .count = 1 });
    defer a.free(out);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, out, .{});
    defer parsed.deinit();
    const shared = parsed.value.object.get("shared_presentation").?.object;
    try std.testing.expect(shared.get("note") == null and shared.get("user_changed_slides") == null);
}
