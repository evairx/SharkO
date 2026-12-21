const std = @import("std");
const wire = @import("wire.zig");

/// The field that ends a slide screenshot's result: the PNG in base64. The
/// MCP server sends it as an image block and Codex as an input image; the
/// rest of the result travels as text.
pub const field = ",\"png_base64\":\"";
pub const mime = "image/png";
const note = ",\"picture\":\"attached\"";

pub const Split = struct {
    /// The result up to the picture, without its closing brace.
    head: []const u8,
    /// The PNG in base64.
    data: []const u8,
    /// What follows the picture: other fields, such as the user's new
    /// message, and the closing brace.
    tail: []const u8,
};

pub fn split(result: []const u8) ?Split {
    const at = std.mem.indexOf(u8, result, field) orelse return null;
    const rest = result[at + field.len ..];
    const end = std.mem.indexOfScalar(u8, rest, '"') orelse return null;
    if (end == 0) return null;
    return .{ .head = result[0..at], .data = rest[0..end], .tail = rest[end + 1 ..] };
}

/// The result's text with the picture left out (it travels as an image).
pub fn text(a: std.mem.Allocator, s: Split) ![]u8 {
    return std.mem.concat(a, u8, &.{ s.head, note, s.tail });
}

/// The PNG's bytes.
pub fn decode(a: std.mem.Allocator, s: Split) ![]u8 {
    const decoder = std.base64.standard.Decoder;
    const size = decoder.calcSizeForSlice(s.data) catch return error.InvalidPicture;
    const out = try a.alloc(u8, size);
    errdefer a.free(out);
    decoder.decode(out, s.data) catch return error.InvalidPicture;
    return out;
}

/// The screenshot's result as one tool output: the text without the
/// picture, and the picture as an image part. Null for any other result.
pub fn output(a: std.mem.Allocator, result: []const u8) !?struct { text: []u8, parts: []wire.Part } {
    const s = split(result) orelse return null;
    const png = try decode(a, s);
    errdefer a.free(png);
    const parts = try a.alloc(wire.Part, 1);
    errdefer a.free(parts);
    parts[0] = .{ .kind = .image, .mime = mime, .data = png };
    const body = try text(a, s);
    return .{ .text = body, .parts = parts };
}

/// Codex sends the whole history with every request: only the newest
/// `keep` screenshots keep their picture, older ones keep only their text.
pub fn dropOld(a: std.mem.Allocator, history: []wire.Message, keep: usize) void {
    var seen: usize = 0;
    var i = history.len;
    while (i > 0) {
        i -= 1;
        const m = &history[i];
        if (m.role != .tool_output or m.parts.len == 0) continue;
        seen += 1;
        if (seen <= keep) continue;
        for (m.parts) |part| a.free(part.data);
        a.free(m.parts);
        m.parts = &.{};
    }
}

test "a screenshot's result splits into its text and its picture" {
    const a = std.testing.allocator;
    const result = "{\"ok\":true,\"slide\":2,\"width\":4,\"height\":2" ++ field ++ "iVBORw0K\"}";
    const s = split(result).?;
    try std.testing.expectEqualStrings("iVBORw0K", s.data);
    const body = try text(a, s);
    defer a.free(body);
    try std.testing.expectEqualStrings("{\"ok\":true,\"slide\":2,\"width\":4,\"height\":2,\"picture\":\"attached\"}", body);
    const png = try decode(a, s);
    defer a.free(png);
    try std.testing.expectEqualSlices(u8, "\x89PNG\r\n", png);
    try std.testing.expect(split("{\"ok\":true}") == null);
}

test "what follows the picture stays in the text" {
    const a = std.testing.allocator;
    const s = split("{\"ok\":true" ++ field ++ "iVBORw0K\",\"new_user_message\":{\"messages\":[\"hola\"]}}").?;
    const body = try text(a, s);
    defer a.free(body);
    try std.testing.expectEqualStrings("{\"ok\":true,\"picture\":\"attached\",\"new_user_message\":{\"messages\":[\"hola\"]}}", body);
}

test "only the newest screenshots keep their picture in the history" {
    const a = std.testing.allocator;
    var history: [3]wire.Message = undefined;
    for (&history) |*m| {
        const got = (try output(a, "{\"ok\":true" ++ field ++ "iVBORw0K\"}")).?;
        m.* = .{ .role = .tool_output, .text = got.text, .parts = got.parts };
    }
    defer for (history) |m| m.deinit(a);
    dropOld(a, &history, 2);
    try std.testing.expectEqual(@as(usize, 0), history[0].parts.len);
    try std.testing.expectEqual(@as(usize, 1), history[1].parts.len);
    try std.testing.expectEqual(@as(usize, 1), history[2].parts.len);
}

test "a screenshot's output reaches Codex as text plus an input image" {
    const a = std.testing.allocator;
    const got = (try output(a, "{\"ok\":true" ++ field ++ "iVBORw0K\"}")).?;
    const id = try a.dupe(u8, "call_1");
    const name = try a.dupe(u8, "");
    const messages = [_]wire.Message{.{ .role = .tool_output, .text = got.text, .parts = got.parts, .call_id = id, .name = name }};
    defer messages[0].deinit(a);
    const body = try wire.buildRequest(a, .{ .model = "m", .instructions = "i" }, &messages, null);
    defer a.free(body);
    const want = "{\"type\":\"function_call_output\",\"call_id\":\"call_1\",\"output\":[{\"type\":\"input_text\",\"text\":\"{\\\"ok\\\":true,\\\"picture\\\":\\\"attached\\\"}\"},{\"type\":\"input_image\",\"image_url\":\"data:image/png;base64,iVBORw0K\"}]}";
    try std.testing.expect(std.mem.indexOf(u8, body, want) != null);
}
