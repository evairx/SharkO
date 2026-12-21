//! Messages the user sends while the agent works (developer, 2026-12-21:
//! the user keeps control and never waits for the agent). Each one is shown
//! in the chat at once and handed to the same agent in the same turn: it
//! rides on the reply of the agent's next slide tool call, so the agent reads
//! it within moments and acts on it before it goes on. A turn that ends
//! before another tool call gets the messages as the next message instead.

const std = @import("std");
const wire = @import("../codex/wire.zig");
const attach = @import("../codex/attach.zig");

pub const note =
    "The user wrote this in the chat while you were working. Read it now and do what it asks first (it may be about another slide: use the slide numbers it gives, or user_slide, the slide the user is looking at). " ++
    "Then go back to the work you were doing and finish it, unless the message tells you to stop or to change the plan. Say in a short line of your reply text that you got it.";

pub const Inbox = struct {
    a: std.mem.Allocator,
    /// The prompts waiting, oldest first, each as the agent gets it.
    prompts: std.ArrayListUnmanaged([]u8) = .{},
    files: std.ArrayListUnmanaged(wire.FileRef) = .{},

    pub fn init(a: std.mem.Allocator) Inbox {
        return .{ .a = a };
    }

    pub fn deinit(self: *Inbox) void {
        self.clear();
        self.prompts.deinit(self.a);
        self.files.deinit(self.a);
    }

    pub fn isEmpty(self: *const Inbox) bool {
        return self.prompts.items.len == 0;
    }

    pub fn clear(self: *Inbox) void {
        for (self.prompts.items) |p| self.a.free(p);
        self.prompts.clearRetainingCapacity();
        for (self.files.items) |f| {
            self.a.free(f.name);
            self.a.free(f.path);
        }
        self.files.clearRetainingCapacity();
    }

    pub fn add(self: *Inbox, prompt: []const u8, files: []const wire.FileRef) !void {
        const own = try self.a.dupe(u8, prompt);
        errdefer self.a.free(own);
        const refs = try attach.dupeRefs(self.a, files);
        defer if (refs.len > 0) self.a.free(refs);
        try self.files.ensureUnusedCapacity(self.a, refs.len);
        try self.prompts.append(self.a, own);
        self.files.appendSliceAssumeCapacity(refs);
    }

    /// `result` (a tool's JSON reply, freed here) with the waiting messages
    /// added as "new_user_message"; the inbox is empty afterwards.
    pub fn deliverInto(self: *Inbox, result: []u8, user_slide: usize) ![]u8 {
        if (self.isEmpty()) return result;
        const out = try withMessages(self.a, result, self.prompts.items, self.files.items, user_slide);
        self.a.free(result);
        self.clear();
        return out;
    }

    /// Every waiting message as one prompt, and the files in it; the caller
    /// owns both (free the files with attach.freeRefs).
    pub fn takeAll(self: *Inbox) !struct { text: []u8, files: []wire.FileRef } {
        const text = try std.mem.join(self.a, "\n\n", self.prompts.items);
        errdefer self.a.free(text);
        const files = try self.files.toOwnedSlice(self.a);
        for (self.prompts.items) |p| self.a.free(p);
        self.prompts.clearRetainingCapacity();
        return .{ .text = text, .files = files };
    }
};

/// Starts `out` with a tool's JSON reply left open, so more fields can
/// follow (the caller closes it); a reply that is no object goes in "result".
pub fn reopen(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, result: []const u8) !void {
    const body = std.mem.trimRight(u8, result, " \t\r\n");
    if (body.len > 0 and body[body.len - 1] == '}') {
        try out.appendSlice(a, body[0 .. body.len - 1]);
        if (std.mem.trimRight(u8, body[0 .. body.len - 1], " \t\r\n").len > 1) try out.append(a, ',');
        return;
    }
    try out.appendSlice(a, "{\"result\":");
    try wire.writeJsonString(out, a, result);
    try out.append(a, ',');
}

/// The tool reply with the user's messages in it, still one JSON object.
pub fn withMessages(a: std.mem.Allocator, result: []const u8, prompts: []const []const u8, files: []const wire.FileRef, user_slide: usize) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try reopen(&out, a, result);
    try out.appendSlice(a, "\"new_user_message\":{\"note\":");
    try wire.writeJsonString(&out, a, note);
    try out.appendSlice(a, ",\"messages\":[");
    for (prompts, 0..) |p, i| {
        if (i > 0) try out.append(a, ',');
        try wire.writeJsonString(&out, a, p);
    }
    try out.append(a, ']');
    if (files.len > 0) {
        try out.appendSlice(a, ",\"attached_files\":[");
        for (files, 0..) |f, i| {
            if (i > 0) try out.append(a, ',');
            try wire.writeJsonString(&out, a, f.path);
        }
        try out.append(a, ']');
    }
    if (user_slide > 0) try out.writer(a).print(",\"user_slide\":{d}", .{user_slide});
    try out.appendSlice(a, "}}");
    return out.toOwnedSlice(a);
}

const testing = std.testing;

test "the user's message rides on the tool reply as valid JSON" {
    const a = testing.allocator;
    const files = [_]wire.FileRef{.{ .name = "ref.png", .path = "C:\\x\\ref.png" }};
    const out = try withMessages(a, "{\"ok\":true,\"slide\":4}", &.{ "cambia \"esta\" imagen", "y el título" }, &files, 1);
    defer a.free(out);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, out, .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    try testing.expect(root.get("ok").?.bool);
    const msg = root.get("new_user_message").?.object;
    try testing.expectEqualStrings("cambia \"esta\" imagen", msg.get("messages").?.array.items[0].string);
    try testing.expectEqual(@as(i64, 1), msg.get("user_slide").?.integer);
    try testing.expectEqualStrings("C:\\x\\ref.png", msg.get("attached_files").?.array.items[0].string);
}

test "an empty object and a reply that is not an object stay valid" {
    const a = testing.allocator;
    for ([_][]const u8{ "{}", "texto suelto" }) |reply| {
        const out = try withMessages(a, reply, &.{"hola"}, &.{}, 0);
        defer a.free(out);
        const parsed = try std.json.parseFromSlice(std.json.Value, a, out, .{});
        defer parsed.deinit();
        try testing.expect(parsed.value.object.get("new_user_message") != null);
    }
}

test "the inbox hands its messages over once" {
    const a = testing.allocator;
    var box = Inbox.init(a);
    defer box.deinit();
    try box.add("uno", &.{});
    try box.add("dos", &.{.{ .name = "a.png", .path = "C:\\a.png" }});
    const reply = try a.dupe(u8, "{\"ok\":true}");
    const out = try box.deliverInto(reply, 2);
    defer a.free(out);
    try testing.expect(box.isEmpty());
    try testing.expect(std.mem.indexOf(u8, out, "\"dos\"") != null);
    try box.add("tres", &.{});
    const all = try box.takeAll();
    defer a.free(all.text);
    defer attach.freeRefs(a, all.files);
    try testing.expectEqualStrings("tres", all.text);
    try testing.expect(box.isEmpty());
}
