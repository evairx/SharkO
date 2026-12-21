const std = @import("std");
const codex = @import("../codex.zig");
const calls = @import("calls.zig");

pub const server_name = "sharko";
const server_version = "1.0.0";
const default_protocol = "2025-06-18";
const supported_protocols = [_][]const u8{ "2025-06-18", "2025-03-26", "2024-11-05" };
const instructions = "These tools edit the presentation open in SharkO. Call get_deck before editing: it gives the slide size, coordinates, fonts and every element. Slides are 1280x720 units. After each slide, look at it with get_slide_screenshot and fix it before the next one. Use update_plan for multi-step work and request_user_input only for real ambiguity.";
const invalid_params = "Invalid params";

const code_parse: i32 = -32700;
const code_invalid: i32 = -32600;
const code_method: i32 = -32601;
const code_params: i32 = -32602;

pub const Context = struct {
    tools: []const u8,
    gate: *calls.Gate,
};

pub const BuildError = std.mem.Allocator.Error || error{InvalidTools};

pub fn buildTools(a: std.mem.Allocator) BuildError![]u8 {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ar = arena.allocator();
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, ar, codex.tools.tools_json, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidTools,
    };
    const items = switch (parsed) {
        .array => |list| list.items,
        else => return error.InvalidTools,
    };
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    try out.append(a, '[');
    for (items, 0..) |item, i| {
        const obj = switch (item) {
            .object => |o| o,
            else => return error.InvalidTools,
        };
        const name = stringOf(obj, "name") orelse return error.InvalidTools;
        const description = stringOf(obj, "description") orelse return error.InvalidTools;
        const schema = obj.get("parameters") orelse return error.InvalidTools;
        if (i > 0) try out.append(a, ',');
        try out.appendSlice(a, "{\"name\":");
        try codex.wire.writeJsonString(&out, a, name);
        try out.appendSlice(a, ",\"description\":");
        try codex.wire.writeJsonString(&out, a, description);
        try out.appendSlice(a, ",\"inputSchema\":");
        try std.json.stringify(schema, .{}, out.writer(a));
        try out.append(a, '}');
    }
    try out.append(a, ']');
    return out.toOwnedSlice(a);
}

pub fn handle(a: std.mem.Allocator, ctx: Context, body: []const u8) std.mem.Allocator.Error!?[]u8 {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ar = arena.allocator();
    const root = std.json.parseFromSliceLeaky(std.json.Value, ar, body, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return try errorReply(a, null, code_parse, "Parse error"),
    };
    const obj = switch (root) {
        .object => |o| o,
        else => return try errorReply(a, null, code_invalid, "Invalid Request"),
    };
    const id = obj.get("id") orelse return null;
    if (!validId(id)) return try errorReply(a, null, code_invalid, "Invalid Request");
    const method = stringOf(obj, "method") orelse return try errorReply(a, id, code_invalid, "Invalid Request");
    const params = obj.get("params");
    if (std.mem.eql(u8, method, "initialize")) return try initialize(a, id, params);
    if (std.mem.eql(u8, method, "ping")) return try plainResult(a, id, "{}");
    if (std.mem.eql(u8, method, "tools/list")) {
        const reply = try toolsList(a, id, ctx.tools);
        _ = ctx.gate.listed.fetchAdd(1, .acq_rel);
        return reply;
    }
    if (std.mem.eql(u8, method, "tools/call")) return try toolsCall(a, id, params, ctx.gate);
    return try errorReply(a, id, code_method, "Method not found");
}

fn initialize(a: std.mem.Allocator, id: std.json.Value, params: ?std.json.Value) std.mem.Allocator.Error![]u8 {
    var version: []const u8 = default_protocol;
    if (objectOf(params)) |obj| {
        if (stringOf(obj, "protocolVersion")) |requested| {
            for (supported_protocols) |known| {
                if (std.mem.eql(u8, known, requested)) version = known;
            }
        }
    }
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    try begin(&out, a, id);
    try out.appendSlice(a, "{\"protocolVersion\":\"");
    try out.appendSlice(a, version);
    try out.appendSlice(a, "\",\"capabilities\":{\"tools\":{\"listChanged\":false}},\"serverInfo\":{\"name\":\"" ++ server_name ++ "\",\"version\":\"" ++ server_version ++ "\"},\"instructions\":\"" ++ instructions ++ "\"}}");
    return out.toOwnedSlice(a);
}

fn plainResult(a: std.mem.Allocator, id: std.json.Value, json: []const u8) std.mem.Allocator.Error![]u8 {
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    try begin(&out, a, id);
    try out.appendSlice(a, json);
    try out.append(a, '}');
    return out.toOwnedSlice(a);
}

fn toolsList(a: std.mem.Allocator, id: std.json.Value, tools: []const u8) std.mem.Allocator.Error![]u8 {
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    try begin(&out, a, id);
    try out.appendSlice(a, "{\"tools\":");
    try out.appendSlice(a, tools);
    try out.appendSlice(a, "}}");
    return out.toOwnedSlice(a);
}

fn toolsCall(a: std.mem.Allocator, id: std.json.Value, params: ?std.json.Value, gate: *calls.Gate) std.mem.Allocator.Error![]u8 {
    const obj = objectOf(params) orelse return errorReply(a, id, code_params, invalid_params);
    const name = stringOf(obj, "name") orelse return errorReply(a, id, code_params, invalid_params);
    const arguments: std.json.Value = obj.get("arguments") orelse .null;
    switch (arguments) {
        .object, .null => {},
        else => return errorReply(a, id, code_params, invalid_params),
    }
    const args_text = try argumentsJson(a, arguments);
    defer a.free(args_text);
    const order: i64 = switch (id) {
        .integer => |n| n,
        else => calls.no_order,
    };
    const result = try gate.runOrdered(a, order, name, args_text);
    defer result.deinit(a);
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    try begin(&out, a, id);
    try out.appendSlice(a, "{\"content\":[{\"type\":\"text\",\"text\":");
    if (codex.shot.split(result.text)) |picture| {
        const body = try codex.shot.text(a, picture);
        defer a.free(body);
        try codex.wire.writeJsonString(&out, a, body);
        try out.appendSlice(a, "},{\"type\":\"image\",\"mimeType\":\"" ++ codex.shot.mime ++ "\",\"data\":\"");
        try out.appendSlice(a, picture.data);
        try out.append(a, '"');
    } else {
        try codex.wire.writeJsonString(&out, a, result.text);
    }
    try out.appendSlice(a, "}],\"isError\":");
    try out.appendSlice(a, if (result.is_error) "true}}" else "false}}");
    return out.toOwnedSlice(a);
}

fn argumentsJson(a: std.mem.Allocator, value: std.json.Value) std.mem.Allocator.Error![]u8 {
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    switch (value) {
        .object => try std.json.stringify(value, .{}, out.writer(a)),
        else => try out.appendSlice(a, "{}"),
    }
    return out.toOwnedSlice(a);
}

fn begin(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, id: std.json.Value) std.mem.Allocator.Error!void {
    try out.appendSlice(a, "{\"jsonrpc\":\"2.0\",\"id\":");
    try std.json.stringify(id, .{}, out.writer(a));
    try out.appendSlice(a, ",\"result\":");
}

fn errorReply(a: std.mem.Allocator, id: ?std.json.Value, code: i32, message: []const u8) std.mem.Allocator.Error![]u8 {
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    try out.appendSlice(a, "{\"jsonrpc\":\"2.0\",\"id\":");
    if (id) |value| {
        try std.json.stringify(value, .{}, out.writer(a));
    } else {
        try out.appendSlice(a, "null");
    }
    try out.writer(a).print(",\"error\":{{\"code\":{d},\"message\":\"{s}\"}}}}", .{ code, message });
    return out.toOwnedSlice(a);
}

fn validId(value: std.json.Value) bool {
    return switch (value) {
        .null, .integer, .float, .number_string, .string => true,
        else => false,
    };
}

fn stringOf(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .string => |s| s,
        else => null,
    };
}

fn objectOf(value: ?std.json.Value) ?std.json.ObjectMap {
    const v = value orelse return null;
    return switch (v) {
        .object => |o| o,
        else => null,
    };
}

const testing = std.testing;

test "tools/list offers the eighteen slide tools, update_plan, request_user_input and the design guides" {
    const a = testing.allocator;
    const tools = try buildTools(a);
    defer a.free(tools);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, tools, .{});
    defer parsed.deinit();
    const list = parsed.value.array.items;
    try testing.expectEqual(@as(usize, 21), list.len);
    var add_text: ?std.json.Value = null;
    var names_plan = false;
    var names_ask = false;
    var names_guide = false;
    for (list) |item| {
        const name = item.object.get("name").?.string;
        if (std.mem.eql(u8, name, "add_text")) add_text = item.object.get("inputSchema").?;
        if (std.mem.eql(u8, name, codex.tools.plan_tool)) names_plan = true;
        if (std.mem.eql(u8, name, codex.tools.ask_tool)) names_ask = true;
        if (std.mem.eql(u8, name, codex.tools.guide_tool)) names_guide = true;
    }
    try testing.expect(names_plan and names_ask and names_guide);
    try testing.expectEqualStrings("object", add_text.?.object.get("type").?.string);
}

test "initialize answers with a known protocol version and echoes the id" {
    const a = testing.allocator;
    var gate = calls.Gate{};
    const ctx = Context{ .tools = "[]", .gate = &gate };
    const known = (try handle(a, ctx, "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\"}}")).?;
    defer a.free(known);
    try testing.expect(std.mem.startsWith(u8, known, "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"protocolVersion\":\"2024-11-05\","));
    const fallback = (try handle(a, ctx, "{\"id\":\"abc\",\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"1999-01-01\"}}")).?;
    defer a.free(fallback);
    try testing.expect(std.mem.startsWith(u8, fallback, "{\"jsonrpc\":\"2.0\",\"id\":\"abc\",\"result\":{\"protocolVersion\":\"2025-06-18\","));
}

test "notifications get no answer, broken json gets -32700 with a null id, unknown methods -32601" {
    const a = testing.allocator;
    var gate = calls.Gate{};
    const ctx = Context{ .tools = "[]", .gate = &gate };
    try testing.expect((try handle(a, ctx, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}")) == null);
    const broken = (try handle(a, ctx, "{nope")).?;
    defer a.free(broken);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}", broken);
    const unknown = (try handle(a, ctx, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"resources/list\"}")).?;
    defer a.free(unknown);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":-32601,\"message\":\"Method not found\"}}", unknown);
    const pong = (try handle(a, ctx, "{\"id\":\"p\",\"method\":\"ping\"}")).?;
    defer a.free(pong);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":\"p\",\"result\":{}}", pong);
}

test "tools/call runs update_plan in the open turn and answers with text content" {
    const a = testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    engine.busy.store(true, .release);
    var gate = calls.Gate{};
    gate.setTarget(&engine);
    const ctx = Context{ .tools = "[]", .gate = &gate };
    const reply = (try handle(a, ctx, "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"update_plan\",\"arguments\":{\"plan\":[{\"step\":\"Portada\"},{\"step\":\"Cierre\"}]}}}")).?;
    defer a.free(reply);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"Plan updated\"}],\"isError\":false}}", reply);
    const bad = (try handle(a, ctx, "{\"id\":10,\"method\":\"tools/call\",\"params\":{\"arguments\":{}}}")).?;
    defer a.free(bad);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":10,\"error\":{\"code\":-32602,\"message\":\"Invalid params\"}}", bad);
}

test "tools/call answers get_design_guide with the guide's text" {
    const a = testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    engine.busy.store(true, .release);
    var gate = calls.Gate{};
    gate.setTarget(&engine);
    const ctx = Context{ .tools = "[]", .gate = &gate };
    const reply = (try handle(a, ctx, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"get_design_guide\",\"arguments\":{\"topic\":\"palettes\"}}}")).?;
    defer a.free(reply);
    try testing.expect(std.mem.indexOf(u8, reply, "Guide: palettes") != null);
    try testing.expect(std.mem.indexOf(u8, reply, "\"isError\":false") != null);
}

test "the gate counts every time a CLI asks for the tools" {
    const a = std.testing.allocator;
    var gate = calls.Gate{};
    const ctx = Context{ .tools = "[]", .gate = &gate };
    for ([_][]const u8{ "ping", "tools/list", "tools/list" }) |method| {
        const body = try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"{s}\"}}", .{method});
        defer a.free(body);
        a.free((try handle(a, ctx, body)).?);
    }
    try std.testing.expectEqual(@as(u64, 2), gate.listed.load(.acquire));
}
