const std = @import("std");

pub const cap = 160;

pub const Key = enum { enter, escape, backspace, delete, left, right, home, end, up, down, select_all, other };

pub const Outcome = enum { none, edited, commit, cancel, step_up, step_down };

pub const Field = struct {
    owner: u32 = 0,
    buf: [cap]u8 = undefined,
    len: usize = 0,
    caret: usize = 0,
    all: bool = false,
    max: usize = cap,
    t0: i64 = 0,

    pub fn active(self: *const Field) bool {
        return self.owner != 0;
    }

    pub fn is(self: *const Field, owner: u32) bool {
        return self.owner != 0 and self.owner == owner;
    }

    pub fn text(self: *const Field) []const u8 {
        return self.buf[0..self.len];
    }

    pub fn focus(self: *Field, owner: u32, initial: []const u8, max: usize, now: i64) void {
        self.owner = owner;
        self.max = @min(max, cap);
        self.set(initial);
        self.all = true;
        self.t0 = now;
    }

    pub fn set(self: *Field, s: []const u8) void {
        const n = @min(s.len, self.max);
        @memcpy(self.buf[0..n], s[0..n]);
        self.len = n;
        self.caret = n;
        self.all = false;
    }

    pub fn blur(self: *Field) void {
        self.owner = 0;
        self.len = 0;
        self.caret = 0;
        self.all = false;
    }

    fn clearAll(self: *Field) void {
        if (!self.all) return;
        self.len = 0;
        self.caret = 0;
        self.all = false;
    }

    pub fn insert(self: *Field, cp: u21) bool {
        if (cp < 0x20 or cp == 0x7F) return false;
        var tmp: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &tmp) catch return false;
        self.clearAll();
        if (self.len + n > self.max) return false;
        std.mem.copyBackwards(u8, self.buf[self.caret + n .. self.len + n], self.buf[self.caret..self.len]);
        @memcpy(self.buf[self.caret .. self.caret + n], tmp[0..n]);
        self.len += n;
        self.caret += n;
        return true;
    }

    pub fn paste(self: *Field, s: []const u8) bool {
        var any = false;
        var view = std.unicode.Utf8View.init(s) catch return false;
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            if (cp == '\n' or cp == '\r') break;
            if (self.insert(cp)) any = true;
        }
        return any;
    }

    fn prevStart(self: *const Field, at: usize) usize {
        var i = at;
        while (i > 0) {
            i -= 1;
            if ((self.buf[i] & 0xC0) != 0x80) return i;
        }
        return 0;
    }

    fn nextStart(self: *const Field, at: usize) usize {
        var i = at;
        if (i >= self.len) return self.len;
        i += 1;
        while (i < self.len and (self.buf[i] & 0xC0) == 0x80) i += 1;
        return i;
    }

    fn cut(self: *Field, a: usize, b: usize) void {
        std.mem.copyForwards(u8, self.buf[a .. self.len - (b - a)], self.buf[b..self.len]);
        self.len -= b - a;
        self.caret = a;
    }

    pub fn key(self: *Field, k: Key) Outcome {
        switch (k) {
            .enter => return .commit,
            .escape => return .cancel,
            .up => return .step_up,
            .down => return .step_down,
            .select_all => {
                self.all = true;
                self.caret = self.len;
                return .none;
            },
            .backspace, .delete => {
                if (self.all) {
                    self.clearAll();
                    return .edited;
                }
                if (k == .backspace) {
                    if (self.caret == 0) return .none;
                    self.cut(self.prevStart(self.caret), self.caret);
                } else {
                    if (self.caret >= self.len) return .none;
                    self.cut(self.caret, self.nextStart(self.caret));
                }
                return .edited;
            },
            .left => {
                self.caret = if (self.all) 0 else self.prevStart(self.caret);
                self.all = false;
            },
            .right => {
                self.caret = if (self.all) self.len else self.nextStart(self.caret);
                self.all = false;
            },
            .home => {
                self.caret = 0;
                self.all = false;
            },
            .end => {
                self.caret = self.len;
                self.all = false;
            },
            .other => {},
        }
        return .none;
    }
};

test "typing replaces the selection then edits in place" {
    var f: Field = .{};
    f.focus(5, "84", 8, 0);
    try std.testing.expect(f.insert('9'));
    try std.testing.expectEqualStrings("9", f.text());
    _ = f.insert('6');
    _ = f.key(.left);
    _ = f.key(.backspace);
    try std.testing.expectEqualStrings("6", f.text());
    try std.testing.expectEqual(Outcome.commit, f.key(.enter));
    f.blur();
    try std.testing.expect(!f.active());
}

test "max length holds" {
    var f: Field = .{};
    f.focus(1, "", 2, 0);
    _ = f.insert('1');
    _ = f.insert('2');
    try std.testing.expect(!f.insert('3'));
    try std.testing.expectEqualStrings("12", f.text());
}
