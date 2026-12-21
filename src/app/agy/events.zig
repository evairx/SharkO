const std = @import("std");
const codex = @import("../codex.zig");
const cmdc_events = @import("../cmdc/events.zig");
const titles = @import("../cmdc/thinking.zig");
const rpc = @import("rpc.zig");

/// How SharkO's MCP tools are named for the agent: the server is "sharko"
/// and its tools are registered up front (mcp_<server>_<tool>).
pub const sharko_prefix = "mcp_sharko_";

/// The chat's side of one turn: what the agent's session/update
/// notifications mean for the engine.
pub const EventState = struct {
    a: std.mem.Allocator,
    /// The model is writing text the user sees.
    writing: bool = false,
    /// The model is reasoning (its thought chunks keep coming).
    thinking_now: bool = false,
    /// A tool call came since the model last wrote or reasoned: the next
    /// words or thoughts start a new round with the model.
    after_tools: bool = false,
    /// This round changed the presentation after its last update_plan.
    edited: bool = false,
    thinking: std.ArrayListUnmanaged(u8) = .{},
    title_from: usize = 0,

    pub fn init(a: std.mem.Allocator) EventState {
        return .{ .a = a };
    }

    pub fn deinit(self: *EventState) void {
        self.thinking.deinit(self.a);
    }
};

pub fn apply(state: *EventState, engine: *codex.Codex, root: std.json.ObjectMap) void {
    const method = rpc.textOf(root, "method") orelse return;
    if (!std.mem.eql(u8, method, "session/update")) return;
    const params = rpc.childObject(root, "params") orelse return;
    const update = rpc.childObject(params, "update") orelse return;
    const kind = rpc.textOf(update, "sessionUpdate") orelse return;
    if (std.mem.eql(u8, kind, "agent_message_chunk")) {
        const text = chunkText(update) orelse return;
        newRound(state, engine);
        state.thinking_now = false;
        engine.appendReply(text);
        state.writing = true;
    } else if (std.mem.eql(u8, kind, "agent_thought_chunk")) {
        const text = chunkText(update) orelse return;
        newRound(state, engine);
        thought(state, engine, text);
    } else if (std.mem.eql(u8, kind, "tool_call")) {
        state.thinking_now = false;
        pause(state, engine);
        state.after_tools = true;
        toolCall(state, update);
    } else if (std.mem.eql(u8, kind, "plan")) {
        const json = planJson(state.a, update) catch return;
        defer state.a.free(json);
        engine.setPlan(json);
    }
}

/// Only real reasoning says "Pensando", with the newest bold title of its
/// thoughts as the heading.
fn thought(state: *EventState, engine: *codex.Codex, text: []const u8) void {
    if (!state.thinking_now) {
        pause(state, engine);
        state.thinking.clearRetainingCapacity();
        state.title_from = 0;
        state.thinking_now = true;
        engine.setHeading("");
        engine.setPhase(.thinking);
    } else if (engine.phase.load(.acquire) != .thinking) {
        engine.setPhase(.thinking);
    }
    state.thinking.appendSlice(state.a, text) catch return;
    if (titles.nextTitle(state.thinking.items, &state.title_from)) |title| engine.setHeading(title);
}

/// The text being written ends here: it becomes a note and the status shows
/// until the model writes again or reasons.
pub fn pause(state: *EventState, engine: *codex.Codex) void {
    state.writing = false;
    if (cmdc_events.hasOpenReply(engine)) engine.sealNote();
    switch (engine.phase.load(.acquire)) {
        .editing, .asking, .done, .failed => {},
        else => engine.setPhase(.working),
    }
}

/// Nothing came for a while after text or thoughts: the model is writing a
/// tool call, so the chat shows the status instead of a frozen sentence.
pub fn idle(state: *EventState, engine: *codex.Codex) void {
    if (!state.writing and !state.thinking_now) return;
    state.writing = false;
    engine.setPhase(.composing);
}

/// The model came back after its tool calls: when that round changed the
/// presentation, its step is done and the next one starts (SharkO ticks the
/// plan by itself, as with Command Code).
fn newRound(state: *EventState, engine: *codex.Codex) void {
    if (!state.after_tools) return;
    state.after_tools = false;
    if (!state.edited) return;
    state.edited = false;
    const json = engine.copyPlan(state.a) orelse return;
    defer state.a.free(json);
    const next = cmdc_events.advancedPlan(state.a, json) orelse return;
    defer state.a.free(next);
    engine.setPlan(next);
}

fn toolCall(state: *EventState, update: std.json.ObjectMap) void {
    const name = sharkoTool(update) orelse return;
    if (std.mem.eql(u8, name, codex.tools.plan_tool)) {
        state.edited = false;
    } else if (codex.tools.isDeckTool(name) and !std.mem.eql(u8, name, "get_deck")) {
        state.edited = true;
    }
}

/// The SharkO tool a tool call runs, read from its title (mcp_sharko_<tool>
/// or the bare tool name), or null for any other tool.
pub fn sharkoTool(update: std.json.ObjectMap) ?[]const u8 {
    const title = rpc.textOf(update, "title") orelse return null;
    if (std.mem.indexOf(u8, title, sharko_prefix)) |at| {
        const rest = title[at + sharko_prefix.len ..];
        var end: usize = 0;
        while (end < rest.len and (std.ascii.isAlphanumeric(rest[end]) or rest[end] == '_')) end += 1;
        if (end > 0) return knownName(rest[0..end]);
    }
    return knownName(std.mem.trim(u8, title, " "));
}

fn knownName(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, codex.tools.plan_tool)) return codex.tools.plan_tool;
    if (std.mem.eql(u8, name, codex.tools.ask_tool)) return codex.tools.ask_tool;
    if (std.mem.eql(u8, name, codex.tools.guide_tool)) return codex.tools.guide_tool;
    for (codex.tools.defs) |def| {
        if (std.mem.eql(u8, name, def.name)) return def.name;
    }
    return null;
}

fn chunkText(update: std.json.ObjectMap) ?[]const u8 {
    const content = rpc.childObject(update, "content") orelse return null;
    return rpc.textOf(content, "text");
}

/// The agent's own plan (ACP plan entries) as the chat's plan.
pub fn planJson(a: std.mem.Allocator, update: std.json.ObjectMap) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, "{\"plan\":[");
    var first = true;
    for (rpc.arrayOf(update, "entries")) |item| {
        const entry = rpc.objectOf(item) orelse continue;
        const content = rpc.textOf(entry, "content") orelse continue;
        const status = rpc.textOf(entry, "status") orelse "pending";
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

fn feed(state: *EventState, engine: *codex.Codex, line: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, line, .{});
    defer parsed.deinit();
    apply(state, engine, parsed.value.object);
}

fn wrap(comptime body: []const u8) []const u8 {
    return "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s\",\"update\":" ++ body ++ "}}";
}

test "message chunks fill the reply and thought titles become the heading" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    try feed(&state, &engine, wrap("{\"sessionUpdate\":\"agent_thought_chunk\",\"content\":{\"type\":\"text\",\"text\":\"**Eligiendo la paleta**\\n\"}}"));
    try std.testing.expectEqual(codex.Phase.thinking, engine.phase.load(.acquire));
    try std.testing.expectEqualStrings("Eligiendo la paleta", engine.heading[0..engine.heading_len]);
    try feed(&state, &engine, wrap("{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"Hola\"}}"));
    try feed(&state, &engine, wrap("{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\" mundo\"}}"));
    try std.testing.expectEqualStrings("Hola mundo", engine.reply.items);
}

test "text before a tool call is sealed as a note" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    try feed(&state, &engine, wrap("{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"Empiezo por la portada.\"}}"));
    try feed(&state, &engine, wrap("{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"t1\",\"title\":\"mcp_sharko_add_slide\",\"kind\":\"other\",\"status\":\"pending\"}"));
    try std.testing.expectEqual(@as(usize, 1), engine.steps.items.len);
    try std.testing.expectEqualStrings("Empiezo por la portada.", engine.steps.items[0].text);
    try std.testing.expectEqual(codex.Phase.working, engine.phase.load(.acquire));
}

test "the step at work is ticked when the model comes back after editing" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    engine.setPlan("{\"plan\":[{\"step\":\"Portada\",\"status\":\"in_progress\"},{\"step\":\"Cierre\",\"status\":\"pending\"}]}");
    try feed(&state, &engine, wrap("{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"t1\",\"title\":\"mcp_sharko_get_deck\",\"status\":\"pending\"}"));
    try feed(&state, &engine, wrap("{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"Listo.\"}}"));
    const read_only = engine.copyPlan(a).?;
    defer a.free(read_only);
    try std.testing.expect(std.mem.indexOf(u8, read_only, "\"Portada\",\"status\":\"in_progress\"") != null);
    try feed(&state, &engine, wrap("{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"t2\",\"title\":\"mcp_sharko_add_text\",\"status\":\"pending\"}"));
    try feed(&state, &engine, wrap("{\"sessionUpdate\":\"agent_thought_chunk\",\"content\":{\"type\":\"text\",\"text\":\"ok\"}}"));
    const moved = engine.copyPlan(a).?;
    defer a.free(moved);
    try std.testing.expectEqualStrings("{\"plan\":[{\"step\":\"Portada\",\"status\":\"completed\"},{\"step\":\"Cierre\",\"status\":\"in_progress\"}]}", moved);
}

test "a silence after text shows the status" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    try feed(&state, &engine, wrap("{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"Ahora la portada.\"}}"));
    idle(&state, &engine);
    try std.testing.expectEqual(codex.Phase.composing, engine.phase.load(.acquire));
    try std.testing.expectEqualStrings("Ahora la portada.", engine.reply.items);
}

test "the agent's plan entries become the chat's plan" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var state = EventState.init(a);
    defer state.deinit();
    try feed(&state, &engine, wrap("{\"sessionUpdate\":\"plan\",\"entries\":[{\"content\":\"Portada\",\"priority\":\"high\",\"status\":\"in_progress\"},{\"content\":\"Cierre\",\"priority\":\"low\",\"status\":\"pending\"}]}"));
    const plan = engine.copyPlan(a).?;
    defer a.free(plan);
    try std.testing.expectEqualStrings("{\"plan\":[{\"step\":\"Portada\",\"status\":\"in_progress\"},{\"step\":\"Cierre\",\"status\":\"pending\"}]}", plan);
}

test "tool titles name SharkO's tools with or without the server prefix" {
    const a = std.testing.allocator;
    const samples = [_]struct { title: []const u8, name: ?[]const u8 }{
        .{ .title = "mcp_sharko_add_text", .name = "add_text" },
        .{ .title = "update_plan", .name = "update_plan" },
        .{ .title = "generate_image", .name = null },
        .{ .title = "mcp_other_add_text", .name = null },
    };
    for (samples) |sample| {
        var map = std.json.ObjectMap.init(a);
        defer map.deinit();
        try map.put("title", .{ .string = sample.title });
        const got = sharkoTool(map);
        if (sample.name) |want| {
            try std.testing.expectEqualStrings(want, got.?);
        } else {
            try std.testing.expect(got == null);
        }
    }
}
