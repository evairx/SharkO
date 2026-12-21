const std = @import("std");
const motor = @import("motor");
const prompt = @import("prompt.zig");
const codex = @import("../codex.zig");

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
/// shell (bash, PowerShell, cmd), file writes, listing and searching, the
/// web tools, sub-agent helpers, schedulers, worktrees, artifacts and
/// session messaging are denied. read_file stays only so the model can see
/// the pictures the user attached (a vision model gets the image itself):
/// "dont-ask" denies any read outside this folder, and the guard mod lets
/// read_file open only this message's pictures, copied into attachments\.
/// The app will offer its own browser over MCP later.
pub const settings_json =
    \\{"permissions":{"defaultMode":"dont-ask","disableBypass":"disable","allow":["mcp__sharko","VISION"],"deny":[
    \\"Shell","Bash","PowerShell","Edit","Write","NotebookEdit","WebFetch","WebSearch",
    \\"read_directory","glob","grep","read_multiple_files","get_diagnostics","codemode","activate_skill","agent_output","taste",
    \\"todo_write","task_create","task_update","task_list","task_get","task_output","task_stop",
    \\"cron_create","cron_list","cron_delete","schedule_wakeup","sleep","enter_worktree","exit_worktree",
    \\"list_sessions","send_message","artifact_publish","artifact_manage","enter_plan_mode","exit_plan_mode",
    \\"plan_review","get_command_code_knowledge","get_self_knowledge","canvas_*"]}}
    \\
;

/// The guard mod, loaded with --mod on every run: after the permission
/// engine, it blocks every tool call that is not SharkO's MCP, the loader of
/// deferred tools, the vision tool, or a read_file of one of this message's
/// pictures (listed in the file, rewritten every run), so a tool the rules
/// do not name (a new built-in, a tool of another MCP server the user set
/// up) is refused too.
const guard_head =
    \\// SharkO guard: written by the app on every run, do not edit.
    \\// The agent may only use SharkO's own MCP tools: no shell, no files, no web.
    \\// It may open with read_file only the pictures the user attached to this message.
    \\const loaders = new Set(['search_tools', 'tool_search', 'vision']);
    \\const norm = (p: unknown): string => String(p ?? '').replace(/\//g, '\\').toLowerCase();
    \\
;

const guard_tail =
    \\
    \\export default function (cmd: any): void {
    \\    cmd.hooks({
    \\        beforeToolCall: async ({toolName, input}: {toolName: string; input: any}) => {
    \\            const name = String(toolName ?? '');
    \\            if (name.startsWith('mcp__sharko__') || loaders.has(name.toLowerCase())) return undefined;
    \\            if (name === 'read_file' && input && !input.paths && pictures.has(norm(input.file_path))) return undefined;
    \\            return {
    \\                block: true,
    \\                additionalContext: `SharkO blocked "${name}". In SharkO you have no shell, no files and no internet: only the mcp__sharko__ tools for the presentation, plus read_file on the pictures attached to this message. Tell the user you cannot do that here.`,
    \\            };
    \\        },
    \\    });
    \\}
    \\
;

/// The guard mod's source with this message's pictures (workspace copies)
/// as the only files read_file may open.
pub fn guardTs(a: std.mem.Allocator, pictures: []const []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, guard_head);
    try out.appendSlice(a, "const pictures = new Set<string>([");
    for (pictures, 0..) |picture, i| {
        if (i > 0) try out.appendSlice(a, ", ");
        try out.append(a, '\'');
        for (picture) |c| {
            const lower = if (c == '/') '\\' else std.ascii.toLower(c);
            if (lower == '\\' or lower == '\'') try out.append(a, '\\');
            if (lower < 0x20) continue;
            try out.append(a, lower);
        }
        try out.append(a, '\'');
    }
    try out.appendSlice(a, "]);\n");
    try out.appendSlice(a, guard_tail);
    return out.toOwnedSlice(a);
}

/// Where this message's attached pictures are copied, inside our folder, so
/// the CLI reads them without reaching any other folder.
pub const pictures_dir = "attachments";

/// Copies this message's attached pictures into attachments\ (emptied first)
/// and returns their copies' paths, in the order of `files`' pictures.
pub fn stagePictures(a: std.mem.Allocator, dir: []const u8, files: []const codex.wire.FileRef) ![][]u8 {
    const folder = try std.fs.path.join(a, &.{ dir, pictures_dir });
    defer a.free(folder);
    std.fs.cwd().deleteTree(folder) catch {};
    try ensureDir(folder);
    var out: std.ArrayListUnmanaged([]u8) = .{};
    errdefer {
        for (out.items) |item| a.free(item);
        out.deinit(a);
    }
    for (files) |file| {
        if (!codex.attach.isImageName(file.name)) continue;
        var safe_buf: [100]u8 = undefined;
        var name_buf: [128]u8 = undefined;
        const name = std.fmt.bufPrint(&name_buf, "{d}-{s}", .{ out.items.len + 1, safeName(&safe_buf, file.name) }) catch continue;
        const copy = try std.fs.path.join(a, &.{ folder, name });
        std.fs.copyFileAbsolute(file.path, copy, .{}) catch {
            a.free(copy);
            continue;
        };
        try out.append(a, copy);
    }
    return out.toOwnedSlice(a);
}

pub fn freePictures(a: std.mem.Allocator, pictures: [][]u8) void {
    for (pictures) |item| a.free(item);
    a.free(pictures);
}

/// The file name kept to letters, digits, dot, dash and underscore (no
/// spaces, quotes or path parts), at most the buffer's length.
fn safeName(buf: []u8, name: []const u8) []const u8 {
    const base = std.fs.path.basename(name);
    var n: usize = 0;
    for (base) |c| {
        if (n == buf.len) break;
        buf[n] = if (std.ascii.isAlphanumeric(c) or c == '.' or c == '-' or c == '_') c else '_';
        n += 1;
    }
    return if (n == 0) "picture" else buf[0..n];
}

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

pub fn prepare(a: std.mem.Allocator, dir: []const u8, port: u16, pictures: []const []const u8, with_slides: bool) !void {
    try ensureDir(dir);
    const agents = try std.fs.path.join(a, &.{ dir, agents_name });
    defer a.free(agents);
    try writeIfChanged(a, agents, if (with_slides) prompt.instructions_slides else prompt.instructions);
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
    const guard_source = try guardTs(a, pictures);
    defer a.free(guard_source);
    try writeIfChanged(a, guard, guard_source);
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

test "our folder's settings allow only SharkO's MCP and deny shell, file changes, searches and web" {
    const a = std.testing.allocator;
    const parsed = try std.json.parseFromSlice(std.json.Value, a, settings_json, .{});
    defer parsed.deinit();
    const permissions = parsed.value.object.get("permissions").?.object;
    try std.testing.expectEqualStrings("dont-ask", permissions.get("defaultMode").?.string);
    try std.testing.expectEqualStrings("disable", permissions.get("disableBypass").?.string);
    const allow = permissions.get("allow").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), allow.len);
    try std.testing.expectEqualStrings("mcp__sharko", allow[0].string);
    const deny = permissions.get("deny").?.array.items;
    for ([_][]const u8{ "Shell", "PowerShell", "Edit", "Write", "read_directory", "glob", "grep", "WebFetch", "WebSearch", "codemode" }) |rule| {
        var found = false;
        for (deny) |item| {
            if (std.mem.eql(u8, item.string, rule)) found = true;
        }
        try std.testing.expect(found);
    }
}

test "the guard lets read_file open only this message's pictures" {
    const a = std.testing.allocator;
    const pictures = [_][]const u8{"C:/Data/commandcode/attachments/1-Logo's.png"};
    const source = try guardTs(a, &pictures);
    defer a.free(source);
    try std.testing.expect(std.mem.indexOf(u8, source, "name.startsWith('mcp__sharko__')") != null);
    try std.testing.expect(std.mem.indexOf(u8, source, "block: true") != null);
    try std.testing.expect(std.mem.indexOf(u8, source, "'search_tools'") != null);
    try std.testing.expect(std.mem.indexOf(u8, source, "new Set<string>(['c:\\\\data\\\\commandcode\\\\attachments\\\\1-logo\\'s.png'])") != null);
    const empty = try guardTs(a, &.{});
    defer a.free(empty);
    try std.testing.expect(std.mem.indexOf(u8, empty, "new Set<string>([]);") != null);
}

test "attached pictures are copied into our folder with safe names" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "mi foto.png", .data = "png" });
    try tmp.dir.writeFile(.{ .sub_path = "notas.txt", .data = "txt" });
    try tmp.dir.makePath("ws");
    const root = try tmp.dir.realpathAlloc(a, ".");
    defer a.free(root);
    const ws = try std.fs.path.join(a, &.{ root, "ws" });
    defer a.free(ws);
    const foto = try std.fs.path.join(a, &.{ root, "mi foto.png" });
    defer a.free(foto);
    const notas = try std.fs.path.join(a, &.{ root, "notas.txt" });
    defer a.free(notas);
    const files = [_]codex.wire.FileRef{ .{ .name = "notas.txt", .path = notas }, .{ .name = "mi foto.png", .path = foto } };
    const staged = try stagePictures(a, ws, &files);
    defer freePictures(a, staged);
    try std.testing.expectEqual(@as(usize, 1), staged.len);
    try std.testing.expect(std.mem.endsWith(u8, staged[0], "1-mi_foto.png"));
    const copy = try std.fs.cwd().readFileAlloc(a, staged[0], 16);
    defer a.free(copy);
    try std.testing.expectEqualStrings("png", copy);
}
