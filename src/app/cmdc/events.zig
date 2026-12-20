const std = @import("std");
const codex = @import("../codex.zig");

const sharko_prefix = "mcp__sharko__";
const todo_tool = "todo_write";
const empty_args = "{}";

pub const Subtype = enum { none, success, max_turns, failed };

pub const Result = struct {
    subtype: Subtype = .none,
    session_id: ?[]u8 = null,
    final_text: ?[]u8 = null,
    error_text: ?[]u8 = null,
    run_error: ?[]u8 = null,

    pub fn deinit(self: *Result, a: std.mem.Allocator) void {
        freeSlot(a, self.session_id);
        freeSlot(a, self.final_text);
        freeSlot(a, self.error_text);
        freeSlot(a, self.run_error);
    }
};

pub const EventState = struct {
    a: std.mem.Allocator,
    tools: std.StringHashMapUnmanaged(usize) = .{},
    thinking: std.ArrayListUnmanaged(u8) = .{},
    result: Result = .{},

    pub fn init(a: std.mem.Allocator) EventState {
        return .{ .a = a };
    }

    pub fn deinit(self: *EventState) void {
        var keys = self.tools.keyIterator();
        while (keys.next()) |key| self.a.free(key.*);
        self.tools.deinit(self.a);
        self.thinking.deinit(self.a);
        self.result.deinit(self.a);
    }
};

pub fn apply(state: *EventState, engine: *codex.Codex, line: []const u8) void {
    const trimmed = std.mem.trim(u8, line, " \t\r\n");
    if (trimmed.len == 0 or trimmed[0] != '{') return;
    const parsed = std.json.parseFromSlice(std.json.Value, state.a, trimmed, .{}) catch return;
    defer parsed.deinit();
    const root = objectOf(parsed.value) orelse return;
    const kind = textOf(root, "type") orelse return;
    if (std.mem.eql(u8, kind, "event")) {
        const event = objectOf(root.get("event") orelse return) orelse return;
        applyEvent(state, engine, event);
    } else if (std.mem.eql(u8, kind, "result")) {
        applyResult(state, root);
    }
}

pub fn hasOpenReply(engine: *codex.Codex) bool {
    engine.mutex.lock();
    defer engine.mutex.unlock();
    return std.mem.trim(u8, engine.reply.items, " \t\r\n").len > 0;
}

pub fn hasOutput(engine: *codex.Codex) bool {
    engine.mutex.lock();
    defer engine.mutex.unlock();
    return engine.steps.items.len > 0 or std.mem.trim(u8, engine.reply.items, " \t\r\n").len > 0;
}

pub fn planJson(a: std.mem.Allocator, input: ?std.json.Value) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, "{\"plan\":[");
    var first = true;
    for (todoItems(input)) |item| {
        const todo = objectOf(item) orelse continue;
        const content = textOf(todo, "content") orelse continue;
        const status = textOf(todo, "status") orelse "pending";
        if (!first) try out.append(a, ',');
        first = false;
        try out.appendSlice(a, "{\"step\":");
        try codex.wire.writeJsonString(&out, a, content);
        try out.appendSlice(a, ",\"status\":");
        try codex.wire.writeJsonString(&out, a, status);
        try out.append(a, '}');
    }
    try out.appendSlice(a, "]}");
    return out.toOwnedSlice(a);
}

fn applyEvent(state: *EventState, engine: *codex.Codex, event: std.json.ObjectMap) void {
    const kind = textOf(event, "type") orelse return;
    if (std.mem.eql(u8, kind, "text_delta")) {
        const delta = textOf(event, "delta") orelse return;
        engine.appendReply(delta);
    } else if (std.mem.eql(u8, kind, "thinking_start")) {
        state.thinking.clearRetainingCapacity();
    } else if (std.mem.eql(u8, kind, "thinking_delta")) {
        const delta = textOf(event, "delta") orelse return;
        state.thinking.appendSlice(state.a, delta) catch return;
        if (codex.wire.firstBold(state.thinking.items)) |heading| engine.setHeading(heading);
    } else if (std.mem.eql(u8, kind, "tool_queued")) {
        toolQueued(state, engine, event);
    } else if (std.mem.eql(u8, kind, "tool_completed")) {
        finishTool(state, engine, event, true);
    } else if (std.mem.eql(u8, kind, "tool_errored") or std.mem.eql(u8, kind, "tool_denied")) {
        finishTool(state, engine, event, false);
    } else if (std.mem.eql(u8, kind, "run_error")) {
        const message = errorText(event.get("error")) orelse return;
        replaceOwned(state.a, &state.result.run_error, message) catch {};
    }
}

fn toolQueued(state: *EventState, engine: *codex.Codex, event: std.json.ObjectMap) void {
    const name = textOf(event, "toolName") orelse return;
    if (std.mem.startsWith(u8, name, sharko_prefix)) return;
    const input = event.get("input");
    if (std.mem.eql(u8, name, todo_tool)) {
        const json = planJson(state.a, input) catch return;
        defer state.a.free(json);
        engine.setPlan(json);
        return;
    }
    if (hasOpenReply(engine)) engine.sealNote();
    const args = argsJson(state.a, input) catch return;
    defer state.a.free(args);
    const index = engine.addAction(name, args) orelse return;
    mapTool(state, event, index);
}

fn mapTool(state: *EventState, event: std.json.ObjectMap, index: usize) void {
    const id = textOf(event, "toolCallId") orelse return;
    if (state.tools.contains(id)) return;
    const key = state.a.dupe(u8, id) catch return;
    state.tools.put(state.a, key, index) catch state.a.free(key);
}

fn finishTool(state: *EventState, engine: *codex.Codex, event: std.json.ObjectMap, ok: bool) void {
    const id = textOf(event, "toolCallId") orelse return;
    const entry = state.tools.fetchRemove(id) orelse return;
    engine.finishAction(entry.value, ok);
    state.a.free(entry.key);
}

fn applyResult(state: *EventState, root: std.json.ObjectMap) void {
    const subtype = textOf(root, "subtype") orelse "";
    state.result.subtype = if (std.mem.eql(u8, subtype, "success")) .success else if (std.mem.eql(u8, subtype, "max_turns")) .max_turns else .failed;
    if (textOf(root, "sessionId")) |id| replaceOwned(state.a, &state.result.session_id, id) catch {};
    if (textOf(root, "finalText")) |text| replaceOwned(state.a, &state.result.final_text, text) catch {};
    if (errorText(root.get("error"))) |message| replaceOwned(state.a, &state.result.error_text, message) catch {};
}

fn argsJson(a: std.mem.Allocator, input: ?std.json.Value) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    if (input) |value| std.json.stringify(value, .{}, out.writer(a)) catch out.clearRetainingCapacity();
    if (out.items.len == 0) try out.appendSlice(a, empty_args);
    return out.toOwnedSlice(a);
}

fn todoItems(input: ?std.json.Value) []const std.json.Value {
    const value = input orelse return &.{};
    const object = objectOf(value) orelse return &.{};
    const todos = object.get("todos") orelse return &.{};
    return switch (todos) {
        .array => |list| list.items,
        else => &.{},
    };
}

fn objectOf(value: std.json.Value) ?std.json.ObjectMap {
    return switch (value) {
        .object => |object| object,
        else => null,
    };
}

fn textOf(object: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = object.get(key) orelse return null;
    return switch (value) {
        .string => |text| text,
        else => null,
    };
}

fn errorText(value: ?std.json.Value) ?[]const u8 {
    const v = value orelse return null;
    return switch (v) {
        .string => |text| text,
        .object => |object| textOf(object, "message"),
        else => null,
    };
}

fn replaceOwned(a: std.mem.Allocator, slot: *?[]u8, text: []const u8) !void {
    const copy = try a.dupe(u8, text);
    if (slot.*) |old| a.free(old);
    slot.* = copy;
}

fn freeSlot(a: std.mem.Allocator, slot: ?[]u8) void {
    if (slot) |bytes| a.free(bytes);
}

test "text deltas fill the reply and a bold thinking line becomes the heading" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"text_delta\",\"delta\":\"Hola\"}}");
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"text_delta\",\"delta\":\" mundo\"}}");
    try std.testing.expectEqualStrings("Hola mundo", engine.reply.items);
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"thinking_delta\",\"delta\":\"**Planning the slides**\"}}");
    try std.testing.expectEqualStrings("Planning the slides", engine.heading[0..engine.heading_len]);
}

test "a tool call becomes an action step that completes ok" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"tool_queued\",\"toolCallId\":\"c1\",\"toolName\":\"read_file\",\"input\":{\"path\":\"a.txt\"}}}");
    try std.testing.expectEqual(@as(usize, 1), engine.steps.items.len);
    try std.testing.expectEqual(codex.StepState.running, engine.steps.items[0].state);
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"tool_completed\",\"toolCallId\":\"c1\",\"toolName\":\"read_file\",\"result\":\"ok\"}}");
    try std.testing.expectEqual(codex.StepKind.action, engine.steps.items[0].kind);
    try std.testing.expectEqual(codex.StepState.ok, engine.steps.items[0].state);
    try std.testing.expectEqualStrings("read_file", engine.steps.items[0].text);
    try std.testing.expectEqualStrings("{\"path\":\"a.txt\"}", engine.steps.items[0].args);
    try std.testing.expectEqual(@as(u32, 0), state.tools.count());
}

test "tools of the sharko server are left to the server itself" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"tool_queued\",\"toolCallId\":\"s1\",\"toolName\":\"mcp__sharko__add_text\",\"input\":{}}}");
    try std.testing.expectEqual(@as(usize, 0), engine.steps.items.len);
    try std.testing.expectEqual(@as(u32, 0), state.tools.count());
}

test "todo_write becomes the plan" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"tool_queued\",\"toolCallId\":\"t1\",\"toolName\":\"todo_write\",\"input\":{\"todos\":[{\"content\":\"Crear portada\",\"status\":\"in_progress\"},{\"content\":\"Revisar textos\",\"status\":\"pending\"}]}}}");
    try std.testing.expectEqual(@as(usize, 1), engine.steps.items.len);
    try std.testing.expectEqual(codex.StepKind.plan, engine.steps.items[0].kind);
    try std.testing.expectEqualStrings("{\"plan\":[{\"step\":\"Crear portada\",\"status\":\"in_progress\"},{\"step\":\"Revisar textos\",\"status\":\"pending\"}]}", engine.steps.items[0].text);
}

test "text before a tool call is sealed as a note" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"text_delta\",\"delta\":\"Voy a crear la portada.\"}}");
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"tool_queued\",\"toolCallId\":\"c2\",\"toolName\":\"read_file\",\"input\":{}}}");
    try std.testing.expectEqual(@as(usize, 2), engine.steps.items.len);
    try std.testing.expectEqual(codex.StepKind.note, engine.steps.items[0].kind);
    try std.testing.expectEqualStrings("Voy a crear la portada.", engine.steps.items[0].text);
    try std.testing.expectEqual(codex.StepKind.action, engine.steps.items[1].kind);
    try std.testing.expectEqual(@as(usize, 0), engine.reply.items.len);
}

test "lines that are not JSON objects are ignored" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    apply(&state, &engine, "hola");
    apply(&state, &engine, "");
    apply(&state, &engine, "[1,2]");
    try std.testing.expectEqual(@as(usize, 0), engine.reply.items.len);
    try std.testing.expectEqual(@as(usize, 0), engine.steps.items.len);
    try std.testing.expectEqual(Subtype.none, state.result.subtype);
}

test "the result line keeps the subtype, session, final text and error" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    apply(&state, &engine, "{\"type\":\"result\",\"subtype\":\"success\",\"sessionId\":\"s-1\",\"finalText\":\"Listo\",\"usage\":{}}");
    try std.testing.expectEqual(Subtype.success, state.result.subtype);
    try std.testing.expectEqualStrings("s-1", state.result.session_id.?);
    try std.testing.expectEqualStrings("Listo", state.result.final_text.?);
    apply(&state, &engine, "{\"type\":\"result\",\"subtype\":\"error\",\"error\":{\"message\":\"boom\"}}");
    try std.testing.expectEqual(Subtype.failed, state.result.subtype);
    try std.testing.expectEqualStrings("boom", state.result.error_text.?);
}
