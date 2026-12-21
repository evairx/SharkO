const std = @import("std");

const exe_name = "agy.exe";

/// The Antigravity CLI's own executable: where its installer puts it
/// (%LOCALAPPDATA%\agy\bin\agy.exe), or the first agy.exe on PATH.
pub fn find(a: std.mem.Allocator) ?[]u8 {
    if (installed(a)) |path| return path;
    return onPath(a);
}

pub fn installedPath(a: std.mem.Allocator, local: []const u8) ![]u8 {
    return std.fs.path.join(a, &.{ local, "agy", "bin", exe_name });
}

fn installed(a: std.mem.Allocator) ?[]u8 {
    const local = std.process.getEnvVarOwned(a, "LOCALAPPDATA") catch return null;
    defer a.free(local);
    const path = installedPath(a, local) catch return null;
    if (exists(path)) return path;
    a.free(path);
    return null;
}

fn onPath(a: std.mem.Allocator) ?[]u8 {
    const path = std.process.getEnvVarOwned(a, "PATH") catch return null;
    defer a.free(path);
    var parts = std.mem.splitScalar(u8, path, ';');
    while (parts.next()) |raw| {
        const dir = std.mem.trim(u8, raw, " \t\"");
        if (dir.len == 0 or !std.fs.path.isAbsolute(dir)) continue;
        const candidate = std.fs.path.join(a, &.{ dir, exe_name }) catch continue;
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

test "the installer puts agy.exe under LOCALAPPDATA" {
    const a = std.testing.allocator;
    const path = try installedPath(a, "C:\\Users\\x\\AppData\\Local");
    defer a.free(path);
    try std.testing.expectEqualStrings("C:\\Users\\x\\AppData\\Local\\agy\\bin\\agy.exe", path);
}
