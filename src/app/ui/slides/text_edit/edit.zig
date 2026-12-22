const std = @import("std");
const motor = @import("motor");
const w = motor.win32;
const model = motor.deck.model;
const ops = motor.deck.ops;
const state = @import("../state.zig");
const text_layout = @import("../text_layout.zig");
const place = @import("place.zig");
const keys = @import("../input/keys.zig");

const SlidesState = state.SlidesState;

pub fn beginTyping(s: *SlidesState) bool {
    const sl = s.slide() orelse return false;
    if (s.sel.items.len != 1) return false;
    const e = sl.find(s.sel.items[0]) orelse return false;
    if (e.locked or e.hidden or e.body != .text) return false;
    s.startEditing(e.id, null, place.endOf(e, null));
    return true;
}

pub fn finish(s: *SlidesState) void {
    const f = s.editing orelse return;
    const sl = s.slide() orelse return;
    const e = sl.find(f.id) orelse return;
    switch (e.body) {
        .text => |*t| if (t.auto_height or t.auto_width) text_layout.fit(s, e),
        .table => text_layout.fit(s, e),
        else => {},
    }
    s.changed();
}

pub fn insert(s: *SlidesState, bytes: []const u8) void {
    const t = s.editingText() orelse return;
    const f = &s.editing.?;
    s.record(state.editKey("type", f.id));
    const r = f.range();
    if (r[0] != r[1]) {
        ops.deleteText(s.a, t, r[0], r[1]) catch return;
        f.caret = r[0];
    }
    const style = f.pending;
    ops.insertText(s.a, t, f.caret, bytes, style) catch return;
    f.pending = null;
    f.caret += @intCast(bytes.len);
    f.anchor = f.caret;
    finish(s);
}

pub fn remove(s: *SlidesState, start: u32, end: u32) void {
    const t = s.editingText() orelse return;
    const f = &s.editing.?;
    if (start >= end) return;
    s.record(state.editKey("erase", f.id));
    ops.deleteText(s.a, t, start, end) catch return;
    f.caret = start;
    f.anchor = start;
    f.pending = null;
    finish(s);
}

pub fn toggleStyle(s: *SlidesState, comptime field: []const u8) void {
    const t = s.editingText() orelse return;
    const f = &s.editing.?;
    const r = f.range();
    if (r[0] == r[1]) {
        var st = f.pending orelse ops.styleAt(t, f.caret);
        @field(st, field) = !@field(st, field);
        f.pending = st;
        s.touch();
        return;
    }
    const sum = ops.summary(t, r[0], r[1]);
    const now = !(@field(sum, field) orelse false);
    s.record(state.editKey("style", 0));
    const change: ops.StyleChange = @unionInit(ops.StyleChange, field, now);
    ops.applyStyle(s.a, t, r[0], r[1], change) catch return;
    finish(s);
}

pub fn copyRange(s: *SlidesState, cut: bool) void {
    const t = s.editingText() orelse return;
    const f = &s.editing.?;
    const r = f.range();
    if (r[0] == r[1]) return;
    _ = w.setClipboardUtf8(s.a, t.str()[r[0]..r[1]]);
    if (cut) remove(s, r[0], r[1]);
}

pub fn pasteText(s: *SlidesState) void {
    const text = w.getClipboardUtf8(s.a) orelse return;
    defer s.a.free(text);
    const clean = keys.stripCarriage(text);
    if (clean.len == 0) return;
    insert(s, clean);
}
