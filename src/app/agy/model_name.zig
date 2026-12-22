const std = @import("std");
const effortRank = @import("session.zig").effortRank;

pub const max_len = 32;

/// The name of the model the chat's session runs on, as the CLI reports it
/// and without its effort: written by the turn's thread, read by the UI.
pub const ModelName = struct {
    mutex: std.Thread.Mutex = .{},
    buf: [max_len]u8 = undefined,
    len: usize = 0,

    pub fn set(self: *ModelName, name: []const u8) void {
        const text = fit(withoutEffort(name));
        if (text.len == 0) return;
        self.mutex.lock();
        defer self.mutex.unlock();
        @memcpy(self.buf[0..text.len], text);
        self.len = text.len;
    }

    /// The name copied into `out`, or null while no session has told it.
    pub fn copy(self: *ModelName, out: *[max_len]u8) ?[]const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.len == 0) return null;
        @memcpy(out[0..self.len], self.buf[0..self.len]);
        return out[0..self.len];
    }
};

/// "Gemini Helium (Max)" -> "Gemini Helium".
pub fn withoutEffort(name: []const u8) []const u8 {
    const text = std.mem.trim(u8, name, " ");
    if (!std.mem.endsWith(u8, text, ")")) return text;
    const open = std.mem.lastIndexOfScalar(u8, text, '(') orelse return text;
    if (effortRank(text[open..]) == 0) return text;
    return std.mem.trimRight(u8, text[0..open], " ");
}

fn fit(text: []const u8) []const u8 {
    if (text.len <= max_len) return text;
    var end: usize = max_len;
    while (end > 0 and text[end] & 0xC0 == 0x80) end -= 1;
    return text[0..end];
}

test "the model's name leaves its effort out" {
    try std.testing.expectEqualStrings("Gemini Helium", withoutEffort("Gemini Helium (Max)"));
    try std.testing.expectEqualStrings("Gemini Helium", withoutEffort("Gemini Helium (Extra high)"));
    try std.testing.expectEqualStrings("Gemini Helium", withoutEffort("Gemini Helium"));
    try std.testing.expectEqualStrings("Gemini Helium (Preview)", withoutEffort("Gemini Helium (Preview)"));
}

test "the name is null until a session tells it, and a long one is cut whole" {
    var name = ModelName{};
    var out: [max_len]u8 = undefined;
    try std.testing.expect(name.copy(&out) == null);
    name.set("Gemini Helium (High)");
    try std.testing.expectEqualStrings("Gemini Helium", name.copy(&out).?);
    name.set("");
    try std.testing.expectEqualStrings("Gemini Helium", name.copy(&out).?);
    name.set("a" ** 31 ++ "\u{F1}" ++ "b");
    try std.testing.expectEqualStrings("a" ** 31, name.copy(&out).?);
}
