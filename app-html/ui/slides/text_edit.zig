const std = @import("std");
const motor = @import("motor");
const state = @import("state.zig");
const edit = @import("text_edit/edit.zig");
const nav = @import("text_edit/nav.zig");
const SlidesState = state.SlidesState;

pub fn onChar(s: *SlidesState, cp: u21) void {
    if (cp < 0x20 or cp == 0x7F) return;
    if (s.editing == null and !edit.beginTyping(s)) return;
    var buf: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(cp, &buf) catch return;
    edit.insert(s, buf[0..n]);
}

pub fn onKey(s: *SlidesState, k: motor.window.KeyEvent) bool {
    if (s.editing == null) return false;
    return nav.onKey(s, k);
}

test {
    _ = @import("text_edit/nav.zig");
    _ = @import("text_edit/edit.zig");
}
