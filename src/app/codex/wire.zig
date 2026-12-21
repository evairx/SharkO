const std = @import("std");
const compact = @import("compact.zig");

pub const Role = enum { user, assistant, tool_call, tool_output, reasoning };

/// What an assistant message is for, as the Responses API marks it: a note
/// before or between tool calls (a preamble), or the turn's answer. Older
/// models leave it out.
pub const Phase = enum { none, commentary, final_answer };

pub fn phaseOf(s: []const u8) Phase {
    if (std.mem.eql(u8, s, "commentary")) return .commentary;
    if (std.mem.eql(u8, s, "final_answer")) return .final_answer;
    return .none;
}

pub const PartKind = enum { image, text };

pub const Part = struct {
    kind: PartKind,
    mime: []const u8 = "",
    data: []u8,
};

pub const FileRef = struct {
    name: []const u8,
    path: []const u8,
};

pub const Message = struct {
    role: Role,
    text: []u8,
    parts: []Part = &.{},
    call_id: []const u8 = "",
    name: []const u8 = "",
    /// Assistant messages: commentary or final answer.
    phase: Phase = .none,

    pub fn deinit(self: Message, a: std.mem.Allocator) void {
        for (self.parts) |part| a.free(part.data);
        if (self.parts.len > 0) a.free(self.parts);
        a.free(self.text);
        a.free(self.call_id);
        a.free(self.name);
    }

    pub fn estimateChars(self: Message) usize {
        var total = self.text.len + self.call_id.len + self.name.len;
        for (self.parts) |part| total += if (part.kind == .image) compact.image_chars else part.data.len;
        return total;
    }
};

pub const Call = struct {
    call_id: []const u8,
    name: []const u8,
    arguments: []const u8,
};

pub const Usage = struct {
    input_tokens: u64 = 0,
    output_tokens: u64 = 0,

    pub fn total(self: Usage) u64 {
        return self.input_tokens + self.output_tokens;
    }
};

pub const Event = union(enum) {
    delta: []const u8,
    completed: Usage,
    failed: []const u8,
    call: Call,
    /// An assistant message starts (output_item.added).
    message_added,
    /// The assistant message whose deltas came before is complete.
    message_done: Phase,
    /// Reasoning summary text, streamed.
    reasoning_delta: []const u8,
    /// A new part of the reasoning summary starts.
    reasoning_part,
    /// A finished reasoning item, as the JSON input item to send back
    /// (summary + encrypted content), valid only during the call.
    reasoning_item: []const u8,
};

pub const Settings = struct {
    model: []const u8,
    instructions: []const u8,
    tools: []const u8 = "[]",
    tool_choice: []const u8 = "auto",
    /// Ask for reasoning summaries and the encrypted reasoning items, and
    /// send those items back (as the Codex CLI does with store:false).
    reasoning: bool = false,
};

pub fn writeJsonString(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, s: []const u8) !void {
    try out.append(a, '"');
    for (s) |c| {
        switch (c) {
            '"' => try out.appendSlice(a, "\\\""),
            '\\' => try out.appendSlice(a, "\\\\"),
            '\n' => try out.appendSlice(a, "\\n"),
            '\r' => try out.appendSlice(a, "\\r"),
            '\t' => try out.appendSlice(a, "\\t"),
            0...8, 11, 12, 14...0x1F => {
                const hex = "0123456789abcdef";
                try out.appendSlice(a, "\\u00");
                try out.append(a, hex[c >> 4]);
                try out.append(a, hex[c & 0xF]);
            },
            else => try out.append(a, c),
        }
    }
    try out.append(a, '"');
}

fn writeTextPart(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, role: Role, text: []const u8) !void {
    try out.appendSlice(a, "{\"type\":");
    try out.appendSlice(a, if (role == .user) "\"input_text\"" else "\"output_text\"");
    try out.appendSlice(a, ",\"text\":");
    try writeJsonString(out, a, text);
    try out.append(a, '}');
}

fn writeImagePart(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, part: Part) !void {
    const encoder = std.base64.standard.Encoder;
    try out.appendSlice(a, "{\"type\":\"input_image\",\"image_url\":\"data:");
    try out.appendSlice(a, part.mime);
    try out.appendSlice(a, ";base64,");
    const size = encoder.calcSize(part.data.len);
    try out.ensureUnusedCapacity(a, size + 2);
    _ = encoder.encode(out.addManyAsSliceAssumeCapacity(size), part.data);
    try out.appendSlice(a, "\"}");
}

fn writeMessage(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, role: Role, text: []const u8, parts: []const Part) !void {
    return writeMessagePhase(out, a, role, text, parts, .none);
}

fn writeMessagePhase(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, role: Role, text: []const u8, parts: []const Part, phase: Phase) !void {
    try out.appendSlice(a, "{\"type\":\"message\",\"role\":");
    try out.appendSlice(a, if (role == .user) "\"user\"" else "\"assistant\"");
    try out.appendSlice(a, ",\"content\":[");
    var wrote = false;
    if (text.len > 0 or parts.len == 0) {
        try writeTextPart(out, a, role, text);
        wrote = true;
    }
    for (parts) |part| {
        if (wrote) try out.append(a, ',');
        wrote = true;
        switch (part.kind) {
            .image => try writeImagePart(out, a, part),
            .text => try writeTextPart(out, a, role, part.data),
        }
    }
    try out.append(a, ']');
    switch (phase) {
        .none => {},
        .commentary => try out.appendSlice(a, ",\"phase\":\"commentary\""),
        .final_answer => try out.appendSlice(a, ",\"phase\":\"final_answer\""),
    }
    try out.append(a, '}');
}

fn writeItem(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, m: Message) !void {
    switch (m.role) {
        .user => try writeMessage(out, a, m.role, m.text, m.parts),
        .assistant => try writeMessagePhase(out, a, m.role, m.text, m.parts, m.phase),
        .reasoning => try out.appendSlice(a, m.text),
        .tool_call => {
            try out.appendSlice(a, "{\"type\":\"function_call\",\"call_id\":");
            try writeJsonString(out, a, m.call_id);
            try out.appendSlice(a, ",\"name\":");
            try writeJsonString(out, a, m.name);
            try out.appendSlice(a, ",\"arguments\":");
            try writeJsonString(out, a, m.text);
            try out.append(a, '}');
        },
        .tool_output => {
            try out.appendSlice(a, "{\"type\":\"function_call_output\",\"call_id\":");
            try writeJsonString(out, a, m.call_id);
            try out.appendSlice(a, ",\"output\":");
            if (m.parts.len == 0) {
                try writeJsonString(out, a, m.text);
            } else {
                try out.append(a, '[');
                try writeTextPart(out, a, .user, m.text);
                for (m.parts) |part| {
                    try out.append(a, ',');
                    switch (part.kind) {
                        .image => try writeImagePart(out, a, part),
                        .text => try writeTextPart(out, a, .user, part.data),
                    }
                }
                try out.append(a, ']');
            }
            try out.append(a, '}');
        },
    }
}

pub fn buildRequest(a: std.mem.Allocator, settings: Settings, messages: []const Message, extra_user: ?[]const u8) ![]u8 {
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    try out.appendSlice(a, "{\"model\":");
    try writeJsonString(&out, a, settings.model);
    try out.appendSlice(a, ",\"instructions\":");
    try writeJsonString(&out, a, settings.instructions);
    try out.appendSlice(a, ",\"input\":[");
    var first = true;
    for (messages) |m| {
        if (m.role == .reasoning and !settings.reasoning) continue;
        if (!first) try out.append(a, ',');
        first = false;
        try writeItem(&out, a, m);
    }
    if (extra_user) |text| {
        if (!first) try out.append(a, ',');
        first = false;
        try writeMessage(&out, a, .user, text, &.{});
    }
    if (first) try writeMessage(&out, a, .user, "", &.{});
    try out.appendSlice(a, "],\"tools\":");
    try out.appendSlice(a, settings.tools);
    try out.appendSlice(a, ",\"tool_choice\":");
    try writeJsonString(&out, a, settings.tool_choice);
    try out.appendSlice(a, ",\"parallel_tool_calls\":false");
    if (settings.reasoning) try out.appendSlice(a, ",\"reasoning\":{\"summary\":\"auto\"},\"include\":[\"reasoning.encrypted_content\"]");
    try out.appendSlice(a, ",\"store\":false,\"stream\":true}");
    return out.toOwnedSlice(a);
}

pub const Handler = struct {
    ctx: *anyopaque,
    on_event: *const fn (*anyopaque, Event) void,
};

pub const SseParser = struct {
    pending: std.ArrayListUnmanaged(u8) = .{},
    data: std.ArrayListUnmanaged(u8) = .{},

    pub fn deinit(self: *SseParser, a: std.mem.Allocator) void {
        self.pending.deinit(a);
        self.data.deinit(a);
    }

    pub fn feed(self: *SseParser, a: std.mem.Allocator, chunk: []const u8, handler: Handler) !void {
        for (chunk) |c| {
            if (c != '\r') try self.pending.append(a, c);
        }
        while (std.mem.indexOf(u8, self.pending.items, "\n\n")) |end| {
            try self.dispatch(a, self.pending.items[0..end], handler);
            const rest = self.pending.items.len - (end + 2);
            std.mem.copyForwards(u8, self.pending.items[0..rest], self.pending.items[end + 2 ..]);
            self.pending.shrinkRetainingCapacity(rest);
        }
    }

    fn dispatch(self: *SseParser, a: std.mem.Allocator, block: []const u8, handler: Handler) !void {
        self.data.clearRetainingCapacity();
        var lines = std.mem.splitScalar(u8, block, '\n');
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, "data:")) continue;
            var value = line[5..];
            if (value.len > 0 and value[0] == ' ') value = value[1..];
            if (self.data.items.len > 0) try self.data.append(a, '\n');
            try self.data.appendSlice(a, value);
        }
        const payload = std.mem.trim(u8, self.data.items, " \t");
        if (payload.len == 0 or std.mem.eql(u8, payload, "[DONE]")) return;
        try interpret(a, payload, handler);
    }
};

fn field(value: std.json.Value, name: []const u8) ?std.json.Value {
    return switch (value) {
        .object => |o| o.get(name),
        else => null,
    };
}

fn stringField(value: std.json.Value, name: []const u8) ?[]const u8 {
    const v = field(value, name) orelse return null;
    return switch (v) {
        .string => |s| s,
        else => null,
    };
}

fn intField(value: std.json.Value, name: []const u8) u64 {
    const v = field(value, name) orelse return 0;
    return switch (v) {
        .integer => |i| if (i > 0) @intCast(i) else 0,
        else => 0,
    };
}

fn errorMessage(value: std.json.Value) []const u8 {
    if (field(value, "response")) |response| {
        if (field(response, "error")) |err| {
            if (stringField(err, "message")) |m| return m;
        }
    }
    if (field(value, "error")) |err| {
        if (stringField(err, "message")) |m| return m;
    }
    if (stringField(value, "message")) |m| return m;
    return "";
}

pub fn interpret(a: std.mem.Allocator, payload: []const u8, handler: Handler) !void {
    const parsed = std.json.parseFromSlice(std.json.Value, a, payload, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return,
    };
    defer parsed.deinit();
    const root = parsed.value;
    const kind = stringField(root, "type") orelse return;
    if (std.mem.eql(u8, kind, "response.output_text.delta")) {
        const delta = stringField(root, "delta") orelse return;
        handler.on_event(handler.ctx, .{ .delta = delta });
    } else if (std.mem.eql(u8, kind, "response.completed") or std.mem.eql(u8, kind, "response.incomplete")) {
        var usage = Usage{};
        if (field(root, "response")) |response| {
            if (field(response, "usage")) |u| {
                usage.input_tokens = intField(u, "input_tokens");
                usage.output_tokens = intField(u, "output_tokens");
            }
        }
        handler.on_event(handler.ctx, .{ .completed = usage });
    } else if (std.mem.eql(u8, kind, "response.failed") or std.mem.eql(u8, kind, "error")) {
        handler.on_event(handler.ctx, .{ .failed = if (std.mem.indexOf(u8, payload, "context_length_exceeded") != null) "context_length_exceeded" else errorMessage(root) });
    } else if (std.mem.eql(u8, kind, "response.reasoning_summary_text.delta")) {
        const delta = stringField(root, "delta") orelse return;
        handler.on_event(handler.ctx, .{ .reasoning_delta = delta });
    } else if (std.mem.eql(u8, kind, "response.reasoning_summary_part.added")) {
        handler.on_event(handler.ctx, .reasoning_part);
    } else if (std.mem.eql(u8, kind, "response.output_item.added")) {
        const item = field(root, "item") orelse return;
        const item_type = stringField(item, "type") orelse return;
        if (std.mem.eql(u8, item_type, "message")) handler.on_event(handler.ctx, .message_added);
    } else if (std.mem.eql(u8, kind, "response.output_item.done")) {
        const item = field(root, "item") orelse return;
        const item_type = stringField(item, "type") orelse return;
        if (std.mem.eql(u8, item_type, "message")) {
            handler.on_event(handler.ctx, .{ .message_done = phaseOf(stringField(item, "phase") orelse "") });
            return;
        }
        if (std.mem.eql(u8, item_type, "reasoning")) {
            const json = try reasoningItem(a, item) orelse return;
            defer a.free(json);
            handler.on_event(handler.ctx, .{ .reasoning_item = json });
            return;
        }
        if (!std.mem.eql(u8, item_type, "function_call")) return;
        const name = stringField(item, "name") orelse return;
        const call_id = stringField(item, "call_id") orelse return;
        handler.on_event(handler.ctx, .{ .call = .{ .call_id = call_id, .name = name, .arguments = stringField(item, "arguments") orelse "" } });
    }
}

/// The input item that sends a reasoning item back: its summary and its
/// encrypted content (null when it has none, as there is nothing to keep).
fn reasoningItem(a: std.mem.Allocator, item: std.json.Value) !?[]u8 {
    const enc = stringField(item, "encrypted_content") orelse return null;
    if (enc.len == 0) return null;
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    try out.appendSlice(a, "{\"type\":\"reasoning\",\"summary\":");
    if (field(item, "summary")) |summary| switch (summary) {
        .array => try std.json.stringify(summary, .{}, out.writer(a)),
        else => try out.appendSlice(a, "[]"),
    } else try out.appendSlice(a, "[]");
    try out.appendSlice(a, ",\"encrypted_content\":");
    try writeJsonString(&out, a, enc);
    try out.append(a, '}');
    return try out.toOwnedSlice(a);
}

/// The first **bold** heading of a reasoning summary, as the Codex CLI
/// shows it while the model thinks ("**Planning the slides**" ->
/// "Planning the slides"). Null until a closed one arrived.
pub fn firstBold(s: []const u8) ?[]const u8 {
    const open = std.mem.indexOf(u8, s, "**") orelse return null;
    const rest = s[open + 2 ..];
    const close = std.mem.indexOf(u8, rest, "**") orelse return null;
    const inner = std.mem.trim(u8, rest[0..close], " \t\r\n");
    return if (inner.len > 0) inner else null;
}

pub fn errorDetail(a: std.mem.Allocator, body: []const u8) ?[]u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, a, body, .{}) catch return null;
    defer parsed.deinit();
    const message = errorMessage(parsed.value);
    if (message.len == 0) {
        const detail = stringField(parsed.value, "detail") orelse return null;
        return a.dupe(u8, detail[0..@min(detail.len, 300)]) catch null;
    }
    return a.dupe(u8, message[0..@min(message.len, 300)]) catch null;
}

const testing = std.testing;

const Collector = struct {
    text: std.ArrayListUnmanaged(u8) = .{},
    usage: ?Usage = null,
    failed: ?[]const u8 = null,
    calls: usize = 0,
    messages: usize = 0,
    added: usize = 0,
    parts: usize = 0,
    items: usize = 0,
    last_phase: Phase = .none,
    reasoning: std.ArrayListUnmanaged(u8) = .{},

    fn on(raw: *anyopaque, event: Event) void {
        const self: *Collector = @ptrCast(@alignCast(raw));
        switch (event) {
            .delta => |d| self.text.appendSlice(testing.allocator, d) catch {},
            .completed => |u| self.usage = u,
            .failed => |m| self.failed = if (std.mem.eql(u8, m, "context_length_exceeded")) "overflow" else "failed",
            .call => |c| {
                self.calls += 1;
                for ([_][]const u8{ c.call_id, "|", c.name, "|", c.arguments }) |part| self.text.appendSlice(testing.allocator, part) catch {};
            },
            .message_done => |ph| {
                self.messages += 1;
                self.last_phase = ph;
            },
            .message_added => self.added += 1,
            .reasoning_delta => |d| self.reasoning.appendSlice(testing.allocator, d) catch {},
            .reasoning_part => self.parts += 1,
            .reasoning_item => |j| {
                self.items += 1;
                self.reasoning.appendSlice(testing.allocator, j) catch {};
            },
        }
    }
};

test "request body carries model, instructions, history, store false and stream" {
    const a = testing.allocator;
    var user = "Hola \"mundo\"\n".*;
    var reply = "¡Hola!".*;
    const messages = [_]Message{ .{ .role = .user, .text = &user }, .{ .role = .assistant, .text = &reply } };
    const body = try buildRequest(a, .{ .model = "gpt-6-luna", .instructions = "Sé breve." }, &messages, null);
    defer a.free(body);
    const expected =
        \\{"model":"gpt-6-luna","instructions":"Sé breve.","input":[{"type":"message","role":"user","content":[{"type":"input_text","text":"Hola \"mundo\"\n"}]},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"¡Hola!"}]}],"tools":[],"tool_choice":"auto","parallel_tool_calls":false,"store":false,"stream":true}
    ;
    try testing.expectEqualStrings(expected, body);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, body, .{});
    parsed.deinit();
}

test "user images go out as input_image data urls after the text" {
    const a = testing.allocator;
    var user = "Mira".*;
    var png = "\x89PNG".*;
    var note = "Archivo notas.txt".*;
    var parts = [_]Part{
        .{ .kind = .image, .mime = "image/png", .data = &png },
        .{ .kind = .text, .data = &note },
    };
    const messages = [_]Message{.{ .role = .user, .text = &user, .parts = &parts }};
    const body = try buildRequest(a, .{ .model = "m", .instructions = "i" }, &messages, null);
    defer a.free(body);
    const expected =
        \\{"model":"m","instructions":"i","input":[{"type":"message","role":"user","content":[{"type":"input_text","text":"Mira"},{"type":"input_image","image_url":"data:image/png;base64,iVBORw=="},{"type":"input_text","text":"Archivo notas.txt"}]}],"tools":[],"tool_choice":"auto","parallel_tool_calls":false,"store":false,"stream":true}
    ;
    try testing.expectEqualStrings(expected, body);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, body, .{});
    parsed.deinit();
}

test "a message with only an image skips the empty text part" {
    const a = testing.allocator;
    var png = "ab".*;
    var parts = [_]Part{.{ .kind = .image, .mime = "image/jpeg", .data = &png }};
    const messages = [_]Message{.{ .role = .user, .text = @constCast(""), .parts = &parts }};
    const body = try buildRequest(a, .{ .model = "m", .instructions = "i" }, &messages, null);
    defer a.free(body);
    try testing.expect(std.mem.indexOf(u8, body, "\"content\":[{\"type\":\"input_image\",\"image_url\":\"data:image/jpeg;base64,YWI=\"}]") != null);
}

test "message deinit frees parts and an image counts as a fixed size" {
    const a = testing.allocator;
    const parts = try a.alloc(Part, 2);
    parts[0] = .{ .kind = .image, .mime = "image/png", .data = try a.alloc(u8, 5_000_000) };
    parts[1] = .{ .kind = .text, .data = try a.dupe(u8, "hola") };
    const message = Message{ .role = .user, .text = try a.dupe(u8, "x"), .parts = parts };
    try testing.expectEqual(@as(usize, 1 + compact.image_chars + 4), message.estimateChars());
    message.deinit(a);
}

test "control characters are escaped as unicode" {
    const a = testing.allocator;
    var out = std.ArrayListUnmanaged(u8){};
    defer out.deinit(a);
    try writeJsonString(&out, a, "a\x01b\x1f");
    try testing.expectEqualStrings("\"a\\u0001b\\u001f\"", out.items);
}

test "sse deltas split across chunks join into the reply and completion gives usage" {
    const a = testing.allocator;
    var parser = SseParser{};
    defer parser.deinit(a);
    var got = Collector{};
    defer got.text.deinit(a);
    const handler = Handler{ .ctx = &got, .on_event = Collector.on };
    const stream =
        "event: response.output_text.delta\r\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"Hol\"}\r\n\r\n" ++
        "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"a ñ\"}\n\n" ++
        "data: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"input_tokens\":120,\"output_tokens\":7}}}\n\n" ++
        "data: [DONE]\n\n";
    var i: usize = 0;
    while (i < stream.len) : (i += 7) try parser.feed(a, stream[i..@min(i + 7, stream.len)], handler);
    try testing.expectEqualStrings("Hola ñ", got.text.items);
    try testing.expectEqual(@as(u64, 127), got.usage.?.total());
    try testing.expect(got.failed == null);
}

test "failed responses and context overflow are reported" {
    const a = testing.allocator;
    var parser = SseParser{};
    defer parser.deinit(a);
    var got = Collector{};
    defer got.text.deinit(a);
    const handler = Handler{ .ctx = &got, .on_event = Collector.on };
    try parser.feed(a, "data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"message\":\"boom\"}}}\n\n", handler);
    try testing.expectEqualStrings("failed", got.failed.?);
    try parser.feed(a, "data: {\"type\":\"error\",\"code\":\"context_length_exceeded\",\"message\":\"too long\"}\n\n", handler);
    try testing.expectEqualStrings("overflow", got.failed.?);
}

test "error detail reads the API message" {
    const a = testing.allocator;
    const detail = errorDetail(a, "{\"error\":{\"message\":\"Rate limit reached\"}}").?;
    defer a.free(detail);
    try testing.expectEqualStrings("Rate limit reached", detail);
    try testing.expect(errorDetail(a, "not json") == null);
}

test "request body sends tools and echoes function calls with their outputs" {
    const a = testing.allocator;
    var user = "Pon un título".*;
    var args = "{\"text\":\"Hola\"}".*;
    var result = "{\"ok\":true}".*;
    const messages = [_]Message{
        .{ .role = .user, .text = &user },
        .{ .role = .tool_call, .text = &args, .call_id = "call_1", .name = "add_text" },
        .{ .role = .tool_output, .text = &result, .call_id = "call_1" },
    };
    const tools = "[{\"type\":\"function\",\"name\":\"get_deck\",\"description\":\"d\",\"strict\":false,\"parameters\":{\"type\":\"object\",\"properties\":{}}}]";
    const body = try buildRequest(a, .{ .model = "m", .instructions = "i", .tools = tools, .tool_choice = "none" }, &messages, null);
    defer a.free(body);
    const expected =
        \\{"model":"m","instructions":"i","input":[{"type":"message","role":"user","content":[{"type":"input_text","text":"Pon un título"}]},{"type":"function_call","call_id":"call_1","name":"add_text","arguments":"{\"text\":\"Hola\"}"},{"type":"function_call_output","call_id":"call_1","output":"{\"ok\":true}"}],"tools":[{"type":"function","name":"get_deck","description":"d","strict":false,"parameters":{"type":"object","properties":{}}}],"tool_choice":"none","parallel_tool_calls":false,"store":false,"stream":true}
    ;
    try testing.expectEqualStrings(expected, body);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, body, .{});
    parsed.deinit();
}

test "a function call output item becomes a call event and other items are ignored" {
    const a = testing.allocator;
    var parser = SseParser{};
    defer parser.deinit(a);
    var got = Collector{};
    defer got.text.deinit(a);
    const handler = Handler{ .ctx = &got, .on_event = Collector.on };
    const stream =
        "data: {\"type\":\"response.output_item.added\",\"item\":{\"type\":\"function_call\",\"call_id\":\"x\",\"name\":\"n\",\"arguments\":\"\"}}\n\n" ++
        "data: {\"type\":\"response.output_item.done\",\"item\":{\"type\":\"message\",\"role\":\"assistant\"}}\n\n" ++
        "data: {\"type\":\"response.output_item.done\",\"item\":{\"type\":\"function_call\",\"id\":\"fc_1\",\"call_id\":\"call_9\",\"name\":\"add_slide\",\"arguments\":\"{\\\"after\\\":2}\"}}\n\n";
    var i: usize = 0;
    while (i < stream.len) : (i += 11) try parser.feed(a, stream[i..@min(i + 11, stream.len)], handler);
    try testing.expectEqual(@as(usize, 1), got.calls);
    try testing.expectEqualStrings("call_9|add_slide|{\"after\":2}", got.text.items);
}

test "messages, their phase and reasoning summaries become events; reasoning items go back without ids" {
    const a = testing.allocator;
    var parser = SseParser{};
    defer parser.deinit(a);
    var got = Collector{};
    defer got.text.deinit(a);
    defer got.reasoning.deinit(a);
    const handler = Handler{ .ctx = &got, .on_event = Collector.on };
    const stream =
        "data: {\"type\":\"response.reasoning_summary_part.added\",\"summary_index\":0}\n\n" ++
        "data: {\"type\":\"response.reasoning_summary_text.delta\",\"delta\":\"**Plan\",\"summary_index\":0}\n\n" ++
        "data: {\"type\":\"response.reasoning_summary_text.delta\",\"delta\":\"ning**\",\"summary_index\":0}\n\n" ++
        "data: {\"type\":\"response.output_item.done\",\"item\":{\"type\":\"reasoning\",\"id\":\"rs_1\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"**Planning**\"}],\"encrypted_content\":\"gAAA\"}}\n\n" ++
        "data: {\"type\":\"response.output_item.added\",\"item\":{\"type\":\"message\",\"role\":\"assistant\"}}\n\n" ++
        "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Voy a editar.\"}\n\n" ++
        "data: {\"type\":\"response.output_item.done\",\"item\":{\"type\":\"message\",\"role\":\"assistant\",\"phase\":\"commentary\"}}\n\n";
    try parser.feed(a, stream, handler);
    try testing.expectEqual(@as(usize, 1), got.parts);
    try testing.expectEqual(@as(usize, 1), got.added);
    try testing.expectEqual(@as(usize, 1), got.messages);
    try testing.expectEqual(Phase.commentary, got.last_phase);
    try testing.expectEqualStrings("Voy a editar.", got.text.items);
    try testing.expectEqualStrings("**Planning**{\"type\":\"reasoning\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"**Planning**\"}],\"encrypted_content\":\"gAAA\"}", got.reasoning.items);
}

test "with reasoning on, the request asks for summaries and sends reasoning items and phases back" {
    const a = testing.allocator;
    var user = "Hola".*;
    var item = "{\"type\":\"reasoning\",\"summary\":[],\"encrypted_content\":\"x\"}".*;
    var note = "Voy.".*;
    const messages = [_]Message{
        .{ .role = .user, .text = &user },
        .{ .role = .reasoning, .text = &item },
        .{ .role = .assistant, .text = &note, .phase = .commentary },
    };
    const on = try buildRequest(a, .{ .model = "m", .instructions = "i", .reasoning = true }, &messages, null);
    defer a.free(on);
    try testing.expect(std.mem.indexOf(u8, on, "\"reasoning\":{\"summary\":\"auto\"},\"include\":[\"reasoning.encrypted_content\"]") != null);
    try testing.expect(std.mem.indexOf(u8, on, "{\"type\":\"reasoning\",\"summary\":[],\"encrypted_content\":\"x\"}") != null);
    try testing.expect(std.mem.indexOf(u8, on, "\"phase\":\"commentary\"") != null);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, on, .{});
    parsed.deinit();
    const off = try buildRequest(a, .{ .model = "m", .instructions = "i" }, &messages, null);
    defer a.free(off);
    try testing.expect(std.mem.indexOf(u8, off, "encrypted_content") == null);
    try testing.expect(std.mem.indexOf(u8, off, "\"reasoning\"") == null);
    const parsed_off = try std.json.parseFromSlice(std.json.Value, a, off, .{});
    parsed_off.deinit();
}

test "the reasoning heading is the first closed bold text" {
    try testing.expectEqualStrings("Planning the slides", firstBold("**Planning the slides**\n\nI will...").?);
    try testing.expect(firstBold("**Planning") == null);
    try testing.expect(firstBold("no heading") == null);
    try testing.expect(firstBold("**  **") == null);
}
