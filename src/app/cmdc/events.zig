const std = @import("std");
const codex = @import("../codex.zig");
const titles = @import("thinking.zig");

const sharko_prefix = "mcp__sharko__";
const todo_tool = "todo_write";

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
    /// The model is writing text the user sees (a pause then means it is
    /// writing a tool call, which the CLI does not stream).
    writing: bool = false,
    thinking: std.ArrayListUnmanaged(u8) = .{},
    /// Where the search for the reasoning's next title starts.
    title_from: usize = 0,
    result: Result = .{},

    pub fn init(a: std.mem.Allocator) EventState {
        return .{ .a = a };
    }

    pub fn deinit(self: *EventState) void {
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

/// The plan with every step completed (the turn ended well, so nothing it
/// listed is still waiting or in progress). Null when `json` holds no steps.
/// During the turn the model ticks its own steps with update_plan, once the
/// slide's screenshot shows it is right (developer, 2026-12-21).
pub fn completedPlan(a: std.mem.Allocator, json: []const u8) ?[]u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, a, json, .{}) catch return null;
    defer parsed.deinit();
    const root = objectOf(parsed.value) orelse return null;
    const list = switch (root.get("plan") orelse return null) {
        .array => |items| items.items,
        else => return null,
    };
    var out: std.ArrayListUnmanaged(u8) = .{};
    defer out.deinit(a);
    var count: usize = 0;
    out.appendSlice(a, "{\"plan\":[") catch return null;
    for (list) |item| {
        const obj = objectOf(item) orelse continue;
        const step = textOf(obj, "step") orelse continue;
        if (count > 0) out.append(a, ',') catch return null;
        count += 1;
        out.appendSlice(a, "{\"step\":") catch return null;
        codex.wire.writeJsonString(&out, a, step) catch return null;
        out.appendSlice(a, ",\"status\":\"completed\"}") catch return null;
    }
    out.appendSlice(a, "]}") catch return null;
    if (count == 0) return null;
    return out.toOwnedSlice(a) catch null;
}

fn applyEvent(state: *EventState, engine: *codex.Codex, event: std.json.ObjectMap) void {
    const kind = textOf(event, "type") orelse return;
    if (std.mem.eql(u8, kind, "text_delta")) {
        const delta = textOf(event, "delta") orelse return;
        engine.appendReply(delta);
        state.writing = true;
    } else if (std.mem.eql(u8, kind, "message_start")) {
        // A new round with the model: what it wrote before is a note of its
        // own, never glued to what comes next.
        pause(state, engine);
    } else if (std.mem.eql(u8, kind, "model_request_start")) {
        pause(state, engine);
    } else if (std.mem.eql(u8, kind, "thinking_start")) {
        // Only real reasoning says "Pensando", with this block's own heading.
        pause(state, engine);
        state.thinking.clearRetainingCapacity();
        state.title_from = 0;
        engine.setHeading("");
        engine.setPhase(.thinking);
    } else if (std.mem.eql(u8, kind, "thinking_end")) {
        engine.setPhase(.composing);
    } else if (std.mem.eql(u8, kind, "thinking_delta")) {
        const delta = textOf(event, "delta") orelse return;
        state.thinking.appendSlice(state.a, delta) catch return;
        if (titles.nextTitle(state.thinking.items, &state.title_from)) |title| engine.setHeading(title);
    } else if (std.mem.eql(u8, kind, "tool_queued")) {
        toolQueued(state, engine, event);
    } else if (std.mem.eql(u8, kind, "run_error")) {
        const message = errorText(event.get("error")) orelse return;
        replaceOwned(state.a, &state.result.run_error, message) catch {};
    }
}

/// The text being written ends here: it becomes a note and the status
/// ("Trabajando" and its seconds) shows until the model writes again or
/// starts to reason.
pub fn pause(state: *EventState, engine: *codex.Codex) void {
    state.writing = false;
    if (hasOpenReply(engine)) engine.sealNote();
    switch (engine.phase.load(.acquire)) {
        .editing, .asking, .done, .failed => {},
        else => engine.setPhase(.working),
    }
}

/// Nothing came from the CLI for a while after text: the model is writing a
/// tool call (the CLI does not stream those), so the chat shows the status
/// under the text instead of a frozen sentence. The text stays open: if it
/// was the final answer, it ends the turn as the answer.
pub fn idle(state: *EventState, engine: *codex.Codex) void {
    if (!state.writing) return;
    state.writing = false;
    engine.setPhase(.composing);
}

/// The CLI's own tools (codemode, search_tools, reading files...) are how it
/// works, not what it did for the user: the chat shows no row for them, only
/// the plan (todo_write) and the slide tools, whose rows the MCP server adds.
fn toolQueued(state: *EventState, engine: *codex.Codex, event: std.json.ObjectMap) void {
    const name = textOf(event, "toolName") orelse return;
    pause(state, engine);
    if (std.mem.startsWith(u8, name, sharko_prefix)) return;
    if (std.mem.eql(u8, name, todo_tool)) {
        const json = planJson(state.a, event.get("input")) catch return;
        defer state.a.free(json);
        engine.offerPlan(json);
    }
}

fn applyResult(state: *EventState, root: std.json.ObjectMap) void {
    const subtype = textOf(root, "subtype") orelse "";
    state.result.subtype = if (std.mem.eql(u8, subtype, "success")) .success else if (std.mem.eql(u8, subtype, "max_turns")) .max_turns else .failed;
    if (textOf(root, "sessionId")) |id| replaceOwned(state.a, &state.result.session_id, id) catch {};
    if (textOf(root, "finalText")) |text| replaceOwned(state.a, &state.result.final_text, text) catch {};
    if (errorText(root.get("error"))) |message| replaceOwned(state.a, &state.result.error_text, message) catch {};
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

test "the CLI's own tools show no row, so codemode and search_tools stay out of the chat" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"tool_queued\",\"toolCallId\":\"c1\",\"toolName\":\"search_tools\",\"input\":{\"query\":\"select:mcp__sharko__get_deck\"}}}");
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"tool_completed\",\"toolCallId\":\"c1\",\"toolName\":\"search_tools\",\"result\":\"ok\"}}");
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"tool_queued\",\"toolCallId\":\"c2\",\"toolName\":\"codemode\",\"input\":{\"code\":\"1\"}}}");
    try std.testing.expectEqual(@as(usize, 0), engine.steps.items.len);
    try std.testing.expectEqual(codex.Phase.working, engine.phase.load(.acquire));
}

test "a new round with the model starts a new paragraph" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"text_delta\",\"delta\":\"Voy a ver la presentación.\"}}");
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"tool_queued\",\"toolCallId\":\"s1\",\"toolName\":\"mcp__sharko__get_deck\",\"input\":{}}}");
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"message_start\"}}");
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"text_delta\",\"delta\":\"Hay una sola diapositiva.\"}}");
    try std.testing.expectEqual(@as(usize, 1), engine.steps.items.len);
    try std.testing.expectEqualStrings("Voy a ver la presentación.", engine.steps.items[0].text);
    try std.testing.expectEqualStrings("Hay una sola diapositiva.", engine.reply.items);
}

test "a silence after text shows the status and keeps the text open" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"text_delta\",\"delta\":\"Ahora la portada.\"}}");
    try std.testing.expectEqual(codex.Phase.streaming, engine.phase.load(.acquire));
    idle(&state, &engine);
    try std.testing.expectEqual(codex.Phase.composing, engine.phase.load(.acquire));
    try std.testing.expectEqual(@as(usize, 0), engine.steps.items.len);
    try std.testing.expectEqualStrings("Ahora la portada.", engine.reply.items);
}

test "a finished turn marks every step of its plan completed" {
    const a = std.testing.allocator;
    const done = completedPlan(a, "{\"plan\":[{\"step\":\"Portada\",\"status\":\"in_progress\"},{\"step\":\"Cierre\",\"status\":\"pending\"}],\"explanation\":\"x\"}").?;
    defer a.free(done);
    try std.testing.expectEqualStrings("{\"plan\":[{\"step\":\"Portada\",\"status\":\"completed\"},{\"step\":\"Cierre\",\"status\":\"completed\"}]}", done);
    try std.testing.expect(completedPlan(a, "{\"plan\":[]}") == null);
    try std.testing.expect(completedPlan(a, "nada") == null);
}

test "the plan stays as the model left it until the turn ends" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    const plan = "{\"plan\":[{\"step\":\"Portada\",\"status\":\"in_progress\"},{\"step\":\"Cierre\",\"status\":\"pending\"}]}";
    _ = engine.setPlan(plan);
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"tool_queued\",\"toolCallId\":\"e\",\"toolName\":\"mcp__sharko__add_text\",\"input\":{}}}");
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"model_request_start\"}}");
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"tool_queued\",\"toolCallId\":\"s\",\"toolName\":\"mcp__sharko__get_slide_screenshot\",\"input\":{}}}");
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"model_request_start\"}}");
    const kept = engine.copyPlan(a).?;
    defer a.free(kept);
    try std.testing.expectEqualStrings(plan, kept);
}

test "tools of the sharko server are left to the server itself" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"tool_queued\",\"toolCallId\":\"s1\",\"toolName\":\"mcp__sharko__add_text\",\"input\":{}}}");
    try std.testing.expectEqual(@as(usize, 0), engine.steps.items.len);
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
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"tool_queued\",\"toolCallId\":\"c2\",\"toolName\":\"mcp__sharko__add_slide\",\"input\":{}}}");
    try std.testing.expectEqual(@as(usize, 1), engine.steps.items.len);
    try std.testing.expectEqual(codex.StepKind.note, engine.steps.items[0].kind);
    try std.testing.expectEqualStrings("Voy a crear la portada.", engine.steps.items[0].text);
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

test "only reasoning says Pensando" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"model_request_start\"}}");
    try std.testing.expectEqual(codex.Phase.working, engine.phase.load(.acquire));
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"thinking_start\"}}");
    try std.testing.expectEqual(codex.Phase.thinking, engine.phase.load(.acquire));
    apply(&state, &engine, "{\"type\":\"event\",\"event\":{\"type\":\"thinking_end\"}}");
    try std.testing.expectEqual(codex.Phase.composing, engine.phase.load(.acquire));
}
