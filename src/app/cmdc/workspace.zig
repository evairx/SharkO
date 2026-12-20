const std = @import("std");
const motor = @import("motor");
const prompt = @import("prompt.zig");

pub const folder_name = "commandcode";
const agents_name = "AGENTS.md";
const mcp_name = ".mcp.json";
const settings_dir = ".commandcode";
const settings_name = "settings.json";

/// The project settings of our own folder (only runs started here read
/// them, never the user's other projects). Command Code enforces them in
/// its own permission engine, not the model: deny rules win in every mode,
/// "dont-ask" denies whatever is not allowed instead of asking, and bypass
/// (--yolo) cannot be switched on. Only SharkO's MCP server is allowed;
/// shell (bash, PowerShell, cmd), every file tool, the web tools, sub-agent
/// helpers, schedulers, worktrees, artifacts and session messaging are
/// denied. The app will offer its own browser over MCP later.
pub const settings_json =
    \\{"permissions":{"defaultMode":"dont-ask","disableBypass":"disable","allow":["mcp__sharko"],"deny":[
    \\"Shell","Bash","PowerShell","Read","Edit","Write","NotebookEdit","WebFetch","WebSearch",
    \\"read_multiple_files","get_diagnostics","codemode","activate_skill","agent_output","taste",
    \\"todo_write","task_create","task_update","task_list","task_get","task_output","task_stop",
    \\"cron_create","cron_list","cron_delete","schedule_wakeup","sleep","enter_worktree","exit_worktree",
    \\"list_sessions","send_message","artifact_publish","artifact_manage","enter_plan_mode","exit_plan_mode",
    \\"plan_review","get_command_code_knowledge","get_self_knowledge","canvas_*"]}}
    \\
;

/// The guard mod, loaded with --mod on every run: after the permission
/// engine, it blocks every tool call that is not SharkO's MCP or the loader
/// of deferred tools, so a tool the rules do not name (a new built-in, a
/// tool of another MCP server the user set up) is refused too.
pub const guard_ts =
    \\// SharkO guard: written by the app on every run, do not edit.
    \\// The agent may only use SharkO's own MCP tools: no shell, no files, no web.
    \\const loaders = new Set(['search_tools', 'tool_search']);
    \\
    \\export default function (cmd: any): void {
    \\    cmd.hooks({
    \\        beforeToolCall: async ({toolName}: {toolName: string}) => {
    \\            const name = String(toolName ?? '');
    \\            if (name.startsWith('mcp__sharko__') || loaders.has(name)) return undefined;
    \\            return {
    \\                block: true,
    \\                additionalContext: `SharkO blocked "${name}". In SharkO you have no shell, no files and no internet: only the mcp__sharko__ tools for the presentation. Tell the user you cannot do that here.`,
    \\            };
    \\        },
    \\    });
    \\}
    \\
;

const guard_dir = ".sharko";
const guard_name = "guard.ts";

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
    const settings_folder = try std.fs.path.join(a, &.{ dir, settings_dir });
    defer a.free(settings_folder);
    try ensureDir(settings_folder);
    const settings = try std.fs.path.join(a, &.{ settings_folder, settings_name });
    defer a.free(settings);
    try writeIfChanged(a, settings, settings_json);
    const guard_folder = try std.fs.path.join(a, &.{ dir, guard_dir });
    defer a.free(guard_folder);
    try ensureDir(guard_folder);
    const guard = try guardPath(a, dir);
    defer a.free(guard);
    try writeIfChanged(a, guard, guard_ts);
}

pub fn guardPath(a: std.mem.Allocator, dir: []const u8) ![]u8 {
    return std.fs.path.join(a, &.{ dir, guard_dir, guard_name });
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

test "our folder's settings allow only SharkO's MCP and deny shell, files and web" {
    const a = std.testing.allocator;
    const parsed = try std.json.parseFromSlice(std.json.Value, a, settings_json, .{});
    defer parsed.deinit();
    const permissions = parsed.value.object.get("permissions").?.object;
    try std.testing.expectEqualStrings("dont-ask", permissions.get("defaultMode").?.string);
    try std.testing.expectEqualStrings("disable", permissions.get("disableBypass").?.string);
    const allow = permissions.get("allow").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), allow.len);
    try std.testing.expectEqualStrings("mcp__sharko", allow[0].string);
    const deny = permissions.get("deny").?.array.items;
    for ([_][]const u8{ "Shell", "PowerShell", "Read", "Edit", "Write", "WebFetch", "WebSearch", "codemode" }) |rule| {
        var found = false;
        for (deny) |item| {
            if (std.mem.eql(u8, item.string, rule)) found = true;
        }
        try std.testing.expect(found);
    }
}

test "the guard lets through only SharkO's MCP and the tool loader" {
    try std.testing.expect(std.mem.indexOf(u8, guard_ts, "name.startsWith('mcp__sharko__')") != null);
    try std.testing.expect(std.mem.indexOf(u8, guard_ts, "block: true") != null);
    try std.testing.expect(std.mem.indexOf(u8, guard_ts, "'search_tools'") != null);
}
