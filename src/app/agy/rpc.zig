const std = @import("std");
const wire = @import("../codex/wire.zig");

/// One JSON-RPC 2.0 request line of the Agent Client Protocol (newline
/// delimited over the agent's stdin). `params` is a JSON object.
pub fn requestLine(a: std.mem.Allocator, id: i64, method: []const u8, params: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.writer(a).print("{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":", .{id});
    try wire.writeJsonString(&out, a, method);
    try out.appendSlice(a, ",\"params\":");
    try out.appendSlice(a, params);
    try out.appendSlice(a, "}\n");
    return out.toOwnedSlice(a);
}

/// One JSON-RPC 2.0 notification line (no id, no answer).
pub fn notificationLine(a: std.mem.Allocator, method: []const u8, params: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, "{\"jsonrpc\":\"2.0\",\"method\":");
    try wire.writeJsonString(&out, a, method);
    try out.appendSlice(a, ",\"params\":");
    try out.appendSlice(a, params);
    try out.appendSlice(a, "}\n");
    return out.toOwnedSlice(a);
}

/// The answer to one of the agent's own requests: `id` is its id as JSON,
/// `result` a JSON value.
pub fn resultLine(a: std.mem.Allocator, id: []const u8, result: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{s}}}\n", .{ id, result });
}

pub fn errorLine(a: std.mem.Allocator, id: []const u8, code: i64, message: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.writer(a).print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":{d},\"message\":", .{ id, code });
    try wire.writeJsonString(&out, a, message);
    try out.appendSlice(a, "}}\n");
    return out.toOwnedSlice(a);
}

pub const method_not_found: i64 = -32601;
pub const auth_required: i64 = -32000;
pub const session_not_found: i64 = -32002;

/// What one line from the agent is.
pub const Kind = union(enum) {
    /// The answer to our request number `id`.
    response: i64,
    /// A request of the agent that waits for our answer.
    request: []const u8,
    notification: []const u8,
    other,
};

pub fn kindOf(root: std.json.ObjectMap) Kind {
    if (textOf(root, "method")) |method| {
        if (root.get("id") != null) return .{ .request = method };
        return .{ .notification = method };
    }
    const id = root.get("id") orelse return .other;
    return switch (id) {
        .integer => |n| .{ .response = n },
        else => .other,
    };
}

pub const Failure = struct {
    code: i64,
    message: []const u8,
};

/// The error of a response, if it failed.
pub fn failureOf(root: std.json.ObjectMap) ?Failure {
    const value = root.get("error") orelse return null;
    const object = objectOf(value) orelse return .{ .code = 0, .message = "" };
    const code: i64 = switch (object.get("code") orelse std.json.Value{ .integer = 0 }) {
        .integer => |n| n,
        else => 0,
    };
    return .{ .code = code, .message = textOf(object, "message") orelse "" };
}

/// Whether a failure says the account is not signed in.
pub fn isAuthFailure(failure: Failure) bool {
    if (failure.code == auth_required and std.ascii.indexOfIgnoreCase(failure.message, "auth") != null) return true;
    return std.ascii.indexOfIgnoreCase(failure.message, "authentication required") != null or
        std.ascii.indexOfIgnoreCase(failure.message, "not logged") != null;
}

pub fn objectOf(value: std.json.Value) ?std.json.ObjectMap {
    return switch (value) {
        .object => |object| object,
        else => null,
    };
}

pub fn textOf(object: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = object.get(key) orelse return null;
    return switch (value) {
        .string => |text| text,
        else => null,
    };
}

pub fn arrayOf(object: std.json.ObjectMap, key: []const u8) []const std.json.Value {
    const value = object.get(key) orelse return &.{};
    return switch (value) {
        .array => |list| list.items,
        else => &.{},
    };
}

pub fn childObject(object: std.json.ObjectMap, key: []const u8) ?std.json.ObjectMap {
    return objectOf(object.get(key) orelse return null);
}

test "requests are one JSON-RPC line with the id, method and params" {
    const a = std.testing.allocator;
    const line = try requestLine(a, 7, "session/new", "{\"cwd\":\"C:\\\\d\",\"mcpServers\":[]}");
    defer a.free(line);
    try std.testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/new\",\"params\":{\"cwd\":\"C:\\\\d\",\"mcpServers\":[]}}\n", line);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, line, .{});
    defer parsed.deinit();
}

test "a notification line has a method and params but no id" {
    const a = std.testing.allocator;
    const line = try notificationLine(a, "session/cancel", "{\"sessionId\":\"s\"}");
    defer a.free(line);
    try std.testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"method\":\"session/cancel\",\"params\":{\"sessionId\":\"s\"}}\n", line);
}

test "lines from the agent are responses, requests or notifications" {
    const a = std.testing.allocator;
    const samples = [_][]const u8{
        "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{}}",
        "{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"session/request_permission\",\"params\":{}}",
        "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{}}",
    };
    var kinds: [3]Kind = undefined;
    for (samples, 0..) |sample, i| {
        const parsed = try std.json.parseFromSlice(std.json.Value, a, sample, .{});
        defer parsed.deinit();
        kinds[i] = switch (kindOf(parsed.value.object)) {
            .response => |id| .{ .response = id },
            .request => .{ .request = "" },
            .notification => .{ .notification = "" },
            .other => .other,
        };
    }
    try std.testing.expectEqual(@as(i64, 3), kinds[0].response);
    try std.testing.expect(kinds[1] == .request);
    try std.testing.expect(kinds[2] == .notification);
}

test "a missing sign-in is told apart from other failures" {
    try std.testing.expect(isAuthFailure(.{ .code = -32000, .message = "Authentication required" }));
    try std.testing.expect(isAuthFailure(.{ .code = 1, .message = "You are not logged into Antigravity." }));
    try std.testing.expect(!isAuthFailure(.{ .code = -32002, .message = "Session not found: x" }));
}
