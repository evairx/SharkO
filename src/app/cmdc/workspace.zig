const std = @import("std");
const motor = @import("motor");
const prompt = @import("prompt.zig");

pub const folder_name = "commandcode";
const agents_name = "AGENTS.md";
const mcp_name = ".mcp.json";

pub fn path(a: std.mem.Allocator) ![]u8 {
    const data = try motor.deck.store.dataDir(a);
    defer a.free(data);
    return std.fs.path.join(a, &.{ data, folder_name });
}

pub fn ensureDir(dir: []const u8) !void {
    try std.fs.cwd().makePath(dir);
}

pub fn prepare(a: std.mem.Allocator, dir: []const u8, port: u16) !void {
    try ensureDir(dir);
    const agents = try std.fs.path.join(a, &.{ dir, agents_name });
    defer a.free(agents);
    try writeIfChanged(a, agents, prompt.instructions);
    const mcp = try std.fs.path.join(a, &.{ dir, mcp_name });
    defer a.free(mcp);
    const json = try mcpJson(a, port);
    defer a.free(json);
    try writeIfChanged(a, mcp, json);
}

pub fn mcpJson(a: std.mem.Allocator, port: u16) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, "{\"mcpServers\":{\"sharko\":{\"transport\":\"http\",\"url\":\"http://127.0.0.1:");
    try out.writer(a).print("{d}", .{port});
    try out.appendSlice(a, "/mcp\",\"headers\":{\"Authorization\":\"Bearer ${SHARKO_MCP_TOKEN}\"}}}}\n");
    return out.toOwnedSlice(a);
}

fn writeIfChanged(a: std.mem.Allocator, file: []const u8, bytes: []const u8) !void {
    if (sameContent(a, file, bytes)) return;
    const tmp = try std.fmt.allocPrint(a, "{s}.tmp", .{file});
    defer a.free(tmp);
    {
        const handle = try std.fs.createFileAbsolute(tmp, .{ .truncate = true });
        defer handle.close();
        try handle.writeAll(bytes);
    }
    try std.fs.renameAbsolute(tmp, file);
}

fn sameContent(a: std.mem.Allocator, file: []const u8, bytes: []const u8) bool {
    const handle = std.fs.openFileAbsolute(file, .{}) catch return false;
    defer handle.close();
    const current = handle.readToEndAlloc(a, bytes.len + 1) catch return false;
    defer a.free(current);
    return std.mem.eql(u8, current, bytes);
}

test "the MCP config points at the local server and reads the token from the environment" {
    const a = std.testing.allocator;
    const json = try mcpJson(a, 4321);
    defer a.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "Bearer ${SHARKO_MCP_TOKEN}") != null);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, json, .{});
    defer parsed.deinit();
    const sharko = parsed.value.object.get("mcpServers").?.object.get("sharko").?.object;
    try std.testing.expectEqualStrings("http", sharko.get("transport").?.string);
    try std.testing.expectEqualStrings("http://127.0.0.1:4321/mcp", sharko.get("url").?.string);
}
