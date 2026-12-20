const std = @import("std");

pub const tail_size = 2048;

pub const Sessions = struct {
    a: std.mem.Allocator,
    mutex: std.Thread.Mutex = .{},
    items: std.ArrayListUnmanaged(?[]u8) = .{},

    pub fn init(a: std.mem.Allocator) Sessions {
        return .{ .a = a };
    }

    pub fn deinit(self: *Sessions) void {
        self.clear();
        self.items.deinit(self.a);
    }

    pub fn count(self: *Sessions) usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.items.items.len;
    }

    pub fn push(self: *Sessions, id: []const u8) !void {
        const copy = try self.a.dupe(u8, id);
        errdefer self.a.free(copy);
        self.mutex.lock();
        defer self.mutex.unlock();
        try self.items.append(self.a, copy);
    }

    pub fn pushPrevious(self: *Sessions) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const top: ?[]u8 = if (self.items.items.len > 0) self.items.items[self.items.items.len - 1] else null;
        const copy: ?[]u8 = if (top) |id| try self.a.dupe(u8, id) else null;
        errdefer if (copy) |bytes| self.a.free(bytes);
        try self.items.append(self.a, copy);
    }

    pub fn pop(self: *Sessions, n: usize) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var left = n;
        while (left > 0) : (left -= 1) {
            const item = self.items.pop() orelse return;
            if (item) |bytes| self.a.free(bytes);
        }
    }

    pub fn copyTop(self: *Sessions) !?[]u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        const size = self.items.items.len;
        if (size == 0) return null;
        const top = self.items.items[size - 1] orelse return null;
        return try self.a.dupe(u8, top);
    }

    pub fn clear(self: *Sessions) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.items.items) |item| {
            if (item) |bytes| self.a.free(bytes);
        }
        self.items.clearRetainingCapacity();
    }
};

pub const Tail = struct {
    mutex: std.Thread.Mutex = .{},
    buf: [tail_size]u8 = undefined,
    len: usize = 0,

    pub fn clear(self: *Tail) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.len = 0;
    }

    pub fn append(self: *Tail, bytes: []const u8) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var input = bytes;
        if (input.len > tail_size) {
            const from = input.len - tail_size;
            input = input[from..];
        }
        if (self.len + input.len > tail_size) {
            const drop = self.len + input.len - tail_size;
            const keep = self.len - drop;
            std.mem.copyForwards(u8, self.buf[0..keep], self.buf[drop..self.len]);
            self.len = keep;
        }
        const end = self.len + input.len;
        @memcpy(self.buf[self.len..end], input);
        self.len = end;
    }

    pub fn snapshot(self: *Tail, out: *[tail_size]u8) []const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        @memcpy(out[0..self.len], self.buf[0..self.len]);
        return out[0..self.len];
    }

    pub fn copy(self: *Tail, a: std.mem.Allocator) !?[]u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.len == 0) return null;
        return try a.dupe(u8, self.buf[0..self.len]);
    }
};

test "the session stack pops the records a dropped turn left" {
    const a = std.testing.allocator;
    var sessions = Sessions.init(a);
    defer sessions.deinit();
    try sessions.push("s-1");
    try sessions.pushPrevious();
    try std.testing.expectEqual(@as(usize, 2), sessions.count());
    const top = (try sessions.copyTop()).?;
    defer a.free(top);
    try std.testing.expectEqualStrings("s-1", top);
    sessions.pop(1);
    try std.testing.expectEqual(@as(usize, 1), sessions.count());
    sessions.pop(5);
    try std.testing.expectEqual(@as(usize, 0), sessions.count());
}

test "the stderr tail keeps only the newest bytes" {
    const a = std.testing.allocator;
    var tail = Tail{};
    tail.append("uno ");
    tail.append("dos");
    const text = (try tail.copy(a)).?;
    defer a.free(text);
    try std.testing.expectEqualStrings("uno dos", text);
    const block = [_]u8{'x'} ** (tail_size + 10);
    tail.append(&block);
    var out: [tail_size]u8 = undefined;
    try std.testing.expectEqual(@as(usize, tail_size), tail.snapshot(&out).len);
}
