const std = @import("std");
const motor = @import("motor");
const codex = @import("../codex.zig");
const prompt = @import("prompt.zig");

pub const folder_name = "antigravity";
const agents_name = "AGENTS.md";
const config_dir = ".agents";
const mcp_name = "mcp_config.json";

/// SharkO's folder for Antigravity (data\antigravity): `agy acp` runs here,
/// so it reads this folder's rules (AGENTS.md) and MCP config
/// (.agents\mcp_config.json), the customization the Antigravity CLI
/// documents, and never the user's projects.
pub fn path(a: std.mem.Allocator) ![]u8 {
    const data = try motor.deck.store.dataDir(a);
    defer a.free(data);
    return std.fs.path.join(a, &.{ data, folder_name });
}

pub fn ensureDir(dir: []const u8) !void {
    try std.fs.cwd().makePath(dir);
}

/// Writes the rules for this turn's screen and the MCP config that points
/// the agent at SharkO's server of this run. True when either file changed:
/// a process already running read the old ones.
pub fn prepare(a: std.mem.Allocator, dir: []const u8, port: u16, token: []const u8, with_slides: bool) !bool {
    try ensureDir(dir);
    const agents = try std.fs.path.join(a, &.{ dir, agents_name });
    defer a.free(agents);
    const new_rules = try writeIfChanged(a, agents, if (with_slides) prompt.instructions_slides else prompt.instructions);
    const config_folder = try std.fs.path.join(a, &.{ dir, config_dir });
    defer a.free(config_folder);
    try ensureDir(config_folder);
    const mcp = try std.fs.path.join(a, &.{ config_folder, mcp_name });
    defer a.free(mcp);
    const json = try mcpJson(a, port, token);
    defer a.free(json);
    const new_config = try writeIfChanged(a, mcp, json);
    return new_rules or new_config;
}

/// SharkO's MCP server for Antigravity: Streamable HTTP on 127.0.0.1 with
/// this run's token, every tool registered up front (so the model sees them
/// as mcp_sharko_<tool> with their schemas) and a long call timeout (the
/// app plays a batch of edits one by one).
pub fn mcpJson(a: std.mem.Allocator, port: u16, token: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.writer(a).print("{{\"mcpServers\":{{\"sharko\":{{\"serverUrl\":\"http://127.0.0.1:{d}/mcp\",\"headers\":{{\"Authorization\":", .{port});
    const bearer = try std.fmt.allocPrint(a, "Bearer {s}", .{token});
    defer a.free(bearer);
    try codex.wire.writeJsonString(&out, a, bearer);
    try out.appendSlice(a, "},\"timeoutSeconds\":3600,\"tools\":{");
    var first = true;
    for (tool_names) |name| {
        if (!first) try out.append(a, ',');
        first = false;
        try codex.wire.writeJsonString(&out, a, name);
        try out.appendSlice(a, ":{\"eager\":true}");
    }
    try out.appendSlice(a, "}}}}\n");
    return out.toOwnedSlice(a);
}

pub const tool_names = blk: {
    var names: [codex.tools.defs.len + 3][]const u8 = undefined;
    for (codex.tools.defs, 0..) |def, i| names[i] = def.name;
    names[codex.tools.defs.len] = codex.tools.plan_tool;
    names[codex.tools.defs.len + 1] = codex.tools.ask_tool;
    names[codex.tools.defs.len + 2] = codex.tools.guide_tool;
    break :blk names;
};

fn writeIfChanged(a: std.mem.Allocator, file: []const u8, bytes: []const u8) !bool {
    if (sameContent(a, file, bytes)) return false;
    const tmp = try std.fmt.allocPrint(a, "{s}.tmp", .{file});
    defer a.free(tmp);
    {
        const handle = try std.fs.createFileAbsolute(tmp, .{ .truncate = true });
        defer handle.close();
        try handle.writeAll(bytes);
    }
    try std.fs.renameAbsolute(tmp, file);
    return true;
}

fn sameContent(a: std.mem.Allocator, file: []const u8, bytes: []const u8) bool {
    const handle = std.fs.openFileAbsolute(file, .{}) catch return false;
    defer handle.close();
    const current = handle.readToEndAlloc(a, bytes.len + 1) catch return false;
    defer a.free(current);
    return std.mem.eql(u8, current, bytes);
}

test "the MCP config points at SharkO's local server with every tool up front" {
    const a = std.testing.allocator;
    const json = try mcpJson(a, 4321, "abc");
    defer a.free(json);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, json, .{});
    defer parsed.deinit();
    const sharko = parsed.value.object.get("mcpServers").?.object.get("sharko").?.object;
    try std.testing.expectEqualStrings("http://127.0.0.1:4321/mcp", sharko.get("serverUrl").?.string);
    try std.testing.expectEqualStrings("Bearer abc", sharko.get("headers").?.object.get("Authorization").?.string);
    const tools = sharko.get("tools").?.object;
    try std.testing.expectEqual(@as(usize, tool_names.len), tools.count());
    try std.testing.expect(tools.get("add_text").?.object.get("eager").?.bool);
    try std.testing.expect(tools.get("update_plan") != null);
    try std.testing.expect(tools.get("get_design_guide") != null);
}

test "the files count as changed only when their text does" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realpathAlloc(a, ".");
    defer a.free(dir);
    try std.testing.expect(try prepare(a, dir, 4321, "abc", false));
    try std.testing.expect(!try prepare(a, dir, 4321, "abc", false));
    try std.testing.expect(try prepare(a, dir, 4321, "abc", true));
    try std.testing.expect(try prepare(a, dir, 4322, "abc", true));
    try std.testing.expect(!try prepare(a, dir, 4322, "abc", true));
}

test "the rules stay inside the CLI's limit for one rules file" {
    try std.testing.expect(prompt.instructions_slides.len < 24 * 1024);
}
