const std = @import("std");
const motor = @import("motor");
const w = motor.win32;
const ops = motor.deck.ops;
const state = @import("../state.zig");
const text_layout = @import("../text_layout.zig");
const edit = @import("edit.zig");

const SlidesState = state.SlidesState;
const KeyEvent = motor.window.KeyEvent;

pub const Move = enum { left, right, up, down, home, end, doc_start, doc_end };

pub const Command = union(enum) {
    none,
    move: Move,
    backspace,
    delete,
    newline,
    leave,
    select_all,
    toggle_bold,
    toggle_italic,
    toggle_underline,
    copy,
    cut,
    paste,
    undo,
    redo,
};

pub fn command(k: KeyEvent) Command {
    if (k.ctrl) {
        return switch (k.vk) {
            'A' => .select_all,
            'B' => .toggle_bold,
            'I' => .toggle_italic,
            'U' => .toggle_underline,
            'C' => .copy,
            'X' => .cut,
            'V' => .paste,
            'Z' => if (k.shift) .redo else .undo,
            'Y' => .redo,
            w.VK_LEFT => .{ .move = .left },
            w.VK_RIGHT => .{ .move = .right },
            w.VK_UP => .{ .move = .up },
            w.VK_DOWN => .{ .move = .down },
            w.VK_HOME => .{ .move = .doc_start },
            w.VK_END => .{ .move = .doc_end },
            w.VK_BACK => .backspace,
            w.VK_DELETE => .delete,
            else => .none,
        };
    }
    return switch (k.vk) {
        w.VK_LEFT => .{ .move = .left },
        w.VK_RIGHT => .{ .move = .right },
        w.VK_UP => .{ .move = .up },
        w.VK_DOWN => .{ .move = .down },
        w.VK_HOME => .{ .move = .home },
        w.VK_END => .{ .move = .end },
        w.VK_BACK => .backspace,
        w.VK_DELETE => .delete,
        w.VK_RETURN => .newline,
        w.VK_ESCAPE => .leave,
        else => .none,
    };
}

fn lineJump(s: *SlidesState, at: u32, delta: i32) u32 {
    const f = s.editing orelse return at;
    const l = text_layout.of(s, f.id, f.cell) orelse return at;
    const t = s.editingText() orelse return at;
    if (l.lines.items.len == 0) return at;
    const cur: i32 = @intCast(text_layout.lineOf(l, at));
    const next = cur + delta;
    if (next < 0) return 0;
    if (next >= l.lines.items.len) return @intCast(t.text.items.len);
    const c = text_layout.caret(l, at);
    const ln = l.lines.items[@intCast(next)];
    return text_layout.hit(l, c.x, ln.y + ln.h / 2);
}

fn lineEdge(s: *SlidesState, at: u32, end: bool) u32 {
    const f = s.editing orelse return at;
    const l = text_layout.of(s, f.id, f.cell) orelse return at;
    const t = s.editingText() orelse return at;
    if (l.lines.items.len == 0) return if (end) @intCast(t.text.items.len) else 0;
    const ln = l.lines.items[text_layout.lineOf(l, at)];
    if (!end) return ln.start;
    var e = ln.end;
    if (e > ln.start and e <= t.text.items.len and t.text.items[e - 1] == '\n') e -= 1;
    return e;
}

fn target(s: *SlidesState, m: Move, from: u32, ctrl: bool) u32 {
    const t = s.editingText() orelse return from;
    const txt = t.str();
    return switch (m) {
        .left => if (ctrl) ops.wordStart(txt, ops.prevChar(txt, from)) else ops.prevChar(txt, from),
        .right => if (ctrl) ops.wordEnd(txt, ops.nextChar(txt, from)) else ops.nextChar(txt, from),
        .up => lineJump(s, from, -1),
        .down => lineJump(s, from, 1),
        .home => lineEdge(s, from, false),
        .end => lineEdge(s, from, true),
        .doc_start => 0,
        .doc_end => @intCast(txt.len),
    };
}

fn moveCaret(s: *SlidesState, m: Move, k: KeyEvent) void {
    const f = &s.editing.?;
    const r = f.range();
    if (!k.shift and r[0] != r[1] and (m == .left or m == .right)) {
        f.caret = if (m == .left) r[0] else r[1];
        f.anchor = f.caret;
    } else {
        f.caret = target(s, m, f.caret, k.ctrl);
        if (!k.shift) f.anchor = f.caret;
    }
    f.pending = null;
    s.touch();
}

pub fn onKey(s: *SlidesState, k: KeyEvent) bool {
    const t = s.editingText() orelse {
        s.stopEditing();
        return false;
    };
    const f = &s.editing.?;
    const txt = t.str();
    switch (command(k)) {
        .none => return k.ctrl,
        .move => |m| moveCaret(s, m, k),
        .leave => s.stopEditing(),
        .newline => edit.insert(s, "\n"),
        .select_all => {
            f.anchor = 0;
            f.caret = @intCast(txt.len);
            s.touch();
        },
        .backspace => {
            const r = f.range();
            if (r[0] != r[1]) {
                edit.remove(s, r[0], r[1]);
                return true;
            }
            const from = if (k.ctrl) ops.wordStart(txt, ops.prevChar(txt, f.caret)) else ops.prevChar(txt, f.caret);
            edit.remove(s, from, f.caret);
        },
        .delete => {
            const r = f.range();
            if (r[0] != r[1]) {
                edit.remove(s, r[0], r[1]);
                return true;
            }
            const to = if (k.ctrl) ops.wordEnd(txt, ops.nextChar(txt, f.caret)) else ops.nextChar(txt, f.caret);
            edit.remove(s, f.caret, to);
        },
        .toggle_bold => edit.toggleStyle(s, "bold"),
        .toggle_italic => edit.toggleStyle(s, "italic"),
        .toggle_underline => edit.toggleStyle(s, "underline"),
        .copy => edit.copyRange(s, false),
        .cut => edit.copyRange(s, true),
        .paste => edit.pasteText(s),
        .undo => s.undo(),
        .redo => s.redo(),
    }
    return true;
}

test "editing key commands" {
    const t = std.testing;
    try t.expect(command(.{ .vk = 'B', .ctrl = true }) == .toggle_bold);
    try t.expect(command(.{ .vk = 'A', .ctrl = true }) == .select_all);
    try t.expect(command(.{ .vk = w.VK_ESCAPE }) == .leave);
    try t.expect(command(.{ .vk = w.VK_RETURN }) == .newline);
    try t.expect(command(.{ .vk = w.VK_HOME, .ctrl = true }).move == .doc_start);
    try t.expect(command(.{ .vk = w.VK_LEFT, .ctrl = true, .shift = true }).move == .left);
    try t.expect(command(.{ .vk = 'Q' }) == .none);
}
