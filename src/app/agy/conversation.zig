const std = @import("std");

/// The one Antigravity session of a chat (developer, 2026-12-21): every
/// message goes on in it, after a stop too; only a new chat starts another.
/// `generation` names the `agy acp` process that has it open, so a restarted
/// process loads it again before the next message.
pub const Conversation = struct {
    a: std.mem.Allocator,
    mutex: std.Thread.Mutex = .{},
    id: ?[]u8 = null,
    generation: u64 = 0,
    /// User messages taken back in the chat (undo, edit, regenerate) since
    /// the last message the agent got: the next message tells it.
    withdrawn: usize = 0,

    pub const Open = struct {
        id: []u8,
        generation: u64,
    };

    pub fn init(a: std.mem.Allocator) Conversation {
        return .{ .a = a };
    }

    pub fn deinit(self: *Conversation) void {
        self.clear();
    }

    /// A copy of the session id and the process that has it open (the caller
    /// frees the id with this allocator).
    pub fn copy(self: *Conversation) !?Open {
        self.mutex.lock();
        defer self.mutex.unlock();
        const id = self.id orelse return null;
        return .{ .id = try self.a.dupe(u8, id), .generation = self.generation };
    }

    pub fn set(self: *Conversation, id: []const u8, generation: u64) !void {
        const owned = try self.a.dupe(u8, id);
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.id) |old| self.a.free(old);
        self.id = owned;
        self.generation = generation;
    }

    pub fn clear(self: *Conversation) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.id) |old| self.a.free(old);
        self.id = null;
        self.generation = 0;
        self.withdrawn = 0;
    }

    pub fn withdraw(self: *Conversation, turns: usize) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.id == null) return;
        self.withdrawn += turns;
    }

    pub fn takeWithdrawn(self: *Conversation) usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        const n = self.withdrawn;
        self.withdrawn = 0;
        return n;
    }

    /// Writes the session id into `buf` (for a cancel from another thread).
    pub fn idInto(self: *Conversation, buf: []u8) ?[]const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        const id = self.id orelse return null;
        if (id.len > buf.len) return null;
        @memcpy(buf[0..id.len], id);
        return buf[0..id.len];
    }
};

test "the chat keeps one session and a new chat forgets it" {
    const a = std.testing.allocator;
    var conv = Conversation.init(a);
    defer conv.deinit();
    try std.testing.expect((try conv.copy()) == null);
    conv.withdraw(2);
    try std.testing.expectEqual(@as(usize, 0), conv.takeWithdrawn());
    try conv.set("s-1", 3);
    try conv.set("s-1", 4);
    const open = (try conv.copy()).?;
    defer a.free(open.id);
    try std.testing.expectEqualStrings("s-1", open.id);
    try std.testing.expectEqual(@as(u64, 4), open.generation);
    conv.withdraw(1);
    conv.withdraw(2);
    try std.testing.expectEqual(@as(usize, 3), conv.takeWithdrawn());
    try std.testing.expectEqual(@as(usize, 0), conv.takeWithdrawn());
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("s-1", conv.idInto(&buf).?);
    conv.clear();
    try std.testing.expect((try conv.copy()) == null);
}
