const std = @import("std");

pub const Install = struct {
    node: []u8,
    entry: []u8,

    pub fn deinit(self: *Install, a: std.mem.Allocator) void {
        a.free(self.node);
        a.free(self.entry);
    }
};

pub fn find(a: std.mem.Allocator) ?Install {
    const appdata = std.process.getEnvVarOwned(a, "APPDATA") catch return null;
    defer a.free(appdata);
    const npm_dir = std.fs.path.join(a, &.{ appdata, "npm" }) catch return null;
    defer a.free(npm_dir);
    return installIn(a, npm_dir);
}

pub fn entryPath(a: std.mem.Allocator, npm_dir: []const u8) ![]u8 {
    return std.fs.path.join(a, &.{ npm_dir, "node_modules", "command-code", "dist", "index.mjs" });
}

pub fn installIn(a: std.mem.Allocator, npm_dir: []const u8) ?Install {
    const entry = entryPath(a, npm_dir) catch return null;
    if (!exists(entry)) {
        a.free(entry);
        return null;
    }
    const node = nodePath(a, npm_dir) orelse {
        a.free(entry);
        return null;
    };
    return .{ .node = node, .entry = entry };
}

fn nodePath(a: std.mem.Allocator, npm_dir: []const u8) ?[]u8 {
    const beside = std.fs.path.join(a, &.{ npm_dir, "node.exe" }) catch return null;
    if (exists(beside)) return beside;
    a.free(beside);
    const path = std.process.getEnvVarOwned(a, "PATH") catch return null;
    defer a.free(path);
    var parts = std.mem.splitScalar(u8, path, ';');
    while (parts.next()) |raw| {
        const dir = std.mem.trim(u8, raw, " \t\"");
        if (dir.len == 0 or !std.fs.path.isAbsolute(dir)) continue;
        const candidate = std.fs.path.join(a, &.{ dir, "node.exe" }) catch continue;
        if (exists(candidate)) return candidate;
        a.free(candidate);
    }
    return null;
}

fn exists(path: []const u8) bool {
    const file = std.fs.openFileAbsolute(path, .{}) catch return false;
    file.close();
    return true;
}

test "the entry point lives in the node_modules of the npm global folder" {
    const a = std.testing.allocator;
    const entry = try entryPath(a, "C:\\Users\\x\\AppData\\Roaming\\npm");
    defer a.free(entry);
    try std.testing.expectEqualStrings("C:\\Users\\x\\AppData\\Roaming\\npm\\node_modules\\command-code\\dist\\index.mjs", entry);
}
