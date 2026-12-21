const std = @import("std");

/// The folders where Antigravity's generate_image saved this chat's
/// pictures: brain\<conversation> of the Antigravity CLI, one per session
/// SharkO used. SharkO's image tools may place a picture straight from one
/// of them (nothing deeper, only picture files).
pub const Granted = struct {
    a: std.mem.Allocator,
    mutex: std.Thread.Mutex = .{},
    dirs: std.ArrayListUnmanaged([]u8) = .{},

    pub fn init(a: std.mem.Allocator) Granted {
        return .{ .a = a };
    }

    pub fn deinit(self: *Granted) void {
        self.clear();
        self.dirs.deinit(self.a);
    }

    pub fn add(self: *Granted, dir: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.dirs.items) |item| {
            if (std.ascii.eqlIgnoreCase(item, dir)) return;
        }
        const owned = try self.a.dupe(u8, dir);
        errdefer self.a.free(owned);
        try self.dirs.append(self.a, owned);
    }

    pub fn clear(self: *Granted) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.dirs.items) |item| self.a.free(item);
        self.dirs.clearRetainingCapacity();
    }

    /// The folders, copied with `a` (all of it freed with `a` by the caller,
    /// an arena in practice).
    pub fn copy(self: *Granted, a: std.mem.Allocator) ![]const []const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        const out = try a.alloc([]const u8, self.dirs.items.len);
        for (self.dirs.items, 0..) |item, i| out[i] = try a.dupe(u8, item);
        return out;
    }
};

/// The Antigravity CLI's folder for one conversation, where generate_image
/// writes its pictures: %USERPROFILE%\.gemini\antigravity-cli\brain\<id>.
/// Null for an id that is not a plain conversation id.
pub fn brainDir(a: std.mem.Allocator, home: []const u8, session_id: []const u8) !?[]u8 {
    if (session_id.len == 0 or session_id.len > 64) return null;
    for (session_id) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return null;
    }
    return try std.fs.path.join(a, &.{ home, ".gemini", "antigravity-cli", "brain", session_id });
}

pub fn userHome(a: std.mem.Allocator) ?[]u8 {
    return std.process.getEnvVarOwned(a, "USERPROFILE") catch null;
}

test "a conversation's folder lives in the CLI's brain and odd ids are refused" {
    const a = std.testing.allocator;
    const dir = (try brainDir(a, "C:\\Users\\x", "eed2e80f-ab72-49e5-8bf9-93f5527eefd2")).?;
    defer a.free(dir);
    try std.testing.expectEqualStrings("C:\\Users\\x\\.gemini\\antigravity-cli\\brain\\eed2e80f-ab72-49e5-8bf9-93f5527eefd2", dir);
    try std.testing.expect((try brainDir(a, "C:\\Users\\x", "..\\..\\secret")) == null);
    try std.testing.expect((try brainDir(a, "C:\\Users\\x", "")) == null);
}

test "folders are kept once and copied out" {
    const a = std.testing.allocator;
    var granted = Granted.init(a);
    defer granted.deinit();
    try granted.add("C:\\b\\one");
    try granted.add("c:\\B\\ONE");
    try granted.add("C:\\b\\two");
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const dirs = try granted.copy(arena.allocator());
    try std.testing.expectEqual(@as(usize, 2), dirs.len);
}
