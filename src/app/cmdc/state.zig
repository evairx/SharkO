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

/// Every raw line the CLI writes during a turn (stdout and stderr), kept for
/// the dev console, which drains it on the render thread. A line longer than
/// `capture_line_max` is cut (with how many bytes were left out); past
/// `capture_max` waiting bytes the oldest are dropped.
pub const capture_max = 4 * 1024 * 1024;
pub const capture_line_max = 6000;

pub const Capture = struct {
    mutex: std.Thread.Mutex = .{},
    buf: std.ArrayListUnmanaged(u8) = .{},
    dropped: usize = 0,
    /// When the turn started (ms); each line then carries the time since,
    /// so a turn can be timed afterwards. 0 = no time.
    start_ms: i64 = 0,

    /// A turn starts: the times count from now.
    pub fn begin(self: *Capture) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.start_ms = std.time.milliTimestamp();
    }

    pub fn deinit(self: *Capture, a: std.mem.Allocator) void {
        self.buf.deinit(a);
    }

    pub fn line(self: *Capture, a: std.mem.Allocator, label: []const u8, text: []const u8) void {
        const keep = utf8Head(text, capture_line_max);
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.buf.items.len + keep.len + label.len + 64 > capture_max) {
            self.dropped += 1;
            return;
        }
        const out = self.buf.writer(a);
        if (self.start_ms != 0) out.print("[+{d} ms] ", .{std.time.milliTimestamp() - self.start_ms}) catch return;
        out.writeAll(label) catch return;
        writeClean(out, keep) catch return;
        if (keep.len < text.len) out.print(" … (+{d} bytes)", .{text.len - keep.len}) catch return;
        out.writeByte('\n') catch return;
    }

    /// What waits, handed over (the caller frees it), or null.
    pub fn take(self: *Capture, a: std.mem.Allocator) ?[]u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.buf.items.len == 0 and self.dropped == 0) return null;
        if (self.dropped > 0) {
            self.buf.writer(a).print("[commandcode] ({d} líneas sin mostrar: la consola no alcanzó)\n", .{self.dropped}) catch {};
            self.dropped = 0;
        }
        return self.buf.toOwnedSlice(a) catch null;
    }
};

/// `text` with every byte that is not valid UTF-8 written as '?' (the console
/// drops a whole write that is not UTF-8, and stderr comes in raw chunks).
fn writeClean(out: anytype, text: []const u8) !void {
    var i: usize = 0;
    while (i < text.len) {
        const n = std.unicode.utf8ByteSequenceLength(text[i]) catch {
            try out.writeByte('?');
            i += 1;
            continue;
        };
        if (i + n > text.len or !std.unicode.utf8ValidateSlice(text[i .. i + n])) {
            try out.writeByte('?');
            i += 1;
            continue;
        }
        try out.writeAll(text[i .. i + n]);
        i += n;
    }
}

/// At most `max` bytes of `text`, never splitting a UTF-8 character.
pub fn utf8Head(text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    var end = max;
    while (end > 0 and (text[end] & 0xC0) == 0x80) end -= 1;
    return text[0..end];
}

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

test "the capture keeps every line in order and cuts a long one on a character" {
    const a = std.testing.allocator;
    var cap = Capture{};
    defer cap.deinit(a);
    cap.line(a, "[out] ", "{\"type\":\"event\"}");
    cap.line(a, "[err] ", "aviso");
    const got = cap.take(a).?;
    defer a.free(got);
    try std.testing.expectEqualStrings("[out] {\"type\":\"event\"}\n[err] aviso\n", got);
    try std.testing.expect(cap.take(a) == null);
    cap.line(a, "", &[_]u8{ 'a', 0xC3 });
    const cut = cap.take(a).?;
    defer a.free(cut);
    try std.testing.expectEqualStrings("a?\n", cut);
    const wide = [_]u8{ 0xC3, 0xB1 } ** 4000;
    try std.testing.expect(utf8Head(&wide, capture_line_max).len % 2 == 0);
}
