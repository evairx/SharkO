const std = @import("std");

pub const Role = enum { user, assistant };

pub const Message = struct {
    role: Role,
    text: []u8,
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
};

pub const Settings = struct {
    model: []const u8,
    effort: []const u8,
    instructions: []const u8,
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

fn writeMessage(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, role: Role, text: []const u8) !void {
    try out.appendSlice(a, "{\"type\":\"message\",\"role\":");
    try out.appendSlice(a, if (role == .user) "\"user\"" else "\"assistant\"");
    try out.appendSlice(a, ",\"content\":[{\"type\":");
    try out.appendSlice(a, if (role == .user) "\"input_text\"" else "\"output_text\"");
    try out.appendSlice(a, ",\"text\":");
    try writeJsonString(out, a, text);
    try out.appendSlice(a, "}]}");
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
        if (!first) try out.append(a, ',');
        first = false;
        try writeMessage(&out, a, m.role, m.text);
    }
    if (extra_user) |text| {
        if (!first) try out.append(a, ',');
        first = false;
        try writeMessage(&out, a, .user, text);
    }
    if (first) try writeMessage(&out, a, .user, "");
    try out.appendSlice(a, "],\"tools\":[],\"tool_choice\":\"auto\",\"parallel_tool_calls\":false,\"store\":false,\"stream\":true,\"reasoning\":{\"effort\":");
    try writeJsonString(&out, a, settings.effort);
    try out.appendSlice(a, "}}");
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
    }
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

    fn on(raw: *anyopaque, event: Event) void {
        const self: *Collector = @ptrCast(@alignCast(raw));
        switch (event) {
            .delta => |d| self.text.appendSlice(testing.allocator, d) catch {},
            .completed => |u| self.usage = u,
            .failed => |m| self.failed = if (std.mem.eql(u8, m, "context_length_exceeded")) "overflow" else "failed",
        }
    }
};

test "request body carries model, instructions, history, store false and stream" {
    const a = testing.allocator;
    var user = "Hola \"mundo\"\n".*;
    var reply = "¡Hola!".*;
    const messages = [_]Message{ .{ .role = .user, .text = &user }, .{ .role = .assistant, .text = &reply } };
    const body = try buildRequest(a, .{ .model = "gpt-5.6-sol", .effort = "high", .instructions = "Sé breve." }, &messages, null);
    defer a.free(body);
    const expected =
        \\{"model":"gpt-5.6-sol","instructions":"Sé breve.","input":[{"type":"message","role":"user","content":[{"type":"input_text","text":"Hola \"mundo\"\n"}]},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"¡Hola!"}]}],"tools":[],"tool_choice":"auto","parallel_tool_calls":false,"store":false,"stream":true,"reasoning":{"effort":"high"}}
    ;
    try testing.expectEqualStrings(expected, body);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, body, .{});
    parsed.deinit();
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
