const std = @import("std");
const motor = @import("motor");
const w = motor.win32;
const model = motor.deck.model;
const ops = motor.deck.ops;
const state = @import("../state.zig");
const text_layout = @import("../text_layout.zig");
const place = @import("../text_edit/place.zig");
const geom = @import("geom.zig");
const bar = @import("../toolbar/actions.zig");
const clip = @import("clip.zig");
const present = @import("../shell/present.zig");

const SlidesState = state.SlidesState;
const KeyEvent = motor.window.KeyEvent;

pub const vk_tab: u32 = 0x09;
pub const vk_prior: u32 = 0x21;
pub const vk_next: u32 = 0x22;
pub const vk_f2: u32 = 0x71;
pub const vk_f5: u32 = 0x74;
pub const vk_open: u32 = 0xDB;
pub const vk_close: u32 = 0xDD;

pub const Action = union(enum) {
    none,
    delete,
    nudge: [2]f32,
    undo,
    redo,
    copy,
    cut,
    paste,
    duplicate,
    select_all,
    clear,
    edit,
    order: ops.Order,
    slide: i8,
    cycle: i8,
    style: u8,
    lock,
    play,
};

pub fn map(k: KeyEvent) Action {
    const step: f32 = if (k.shift) 10 else 1;
    if (k.ctrl) {
        return switch (k.vk) {
            'Z' => if (k.shift) .redo else .undo,
            'Y' => .redo,
            'C' => .copy,
            'X' => .cut,
            'V' => .paste,
            'D' => .duplicate,
            'A' => .select_all,
            'B' => .{ .style = 0 },
            'I' => .{ .style = 1 },
            'U' => .{ .style = 2 },
            'L' => if (k.shift) .lock else .none,
            vk_close => .{ .order = if (k.shift) .front else .forward },
            vk_open => .{ .order = if (k.shift) .back else .backward },
            else => .none,
        };
    }
    return switch (k.vk) {
        w.VK_BACK, w.VK_DELETE => .delete,
        w.VK_ESCAPE => .clear,
        w.VK_RETURN, vk_f2 => .edit,
        vk_f5 => .play,
        w.VK_LEFT => .{ .nudge = .{ -step, 0 } },
        w.VK_RIGHT => .{ .nudge = .{ step, 0 } },
        w.VK_UP => .{ .nudge = .{ 0, -step } },
        w.VK_DOWN => .{ .nudge = .{ 0, step } },
        vk_next => .{ .slide = 1 },
        vk_prior => .{ .slide = -1 },
        vk_tab => .{ .cycle = if (k.shift) -1 else 1 },
        else => .none,
    };
}

pub fn onKey(s: *SlidesState, k: KeyEvent) bool {
    return run(s, map(k));
}

pub fn run(s: *SlidesState, act: Action) bool {
    switch (act) {
        .none => return false,
        .undo => s.undo(),
        .redo => s.redo(),
        .delete => deleteSelection(s),
        .nudge => |d| nudge(s, d[0], d[1]),
        .copy => copy(s),
        .cut => {
            copy(s);
            deleteSelection(s);
        },
        .paste => paste(s),
        .duplicate => duplicate(s),
        .select_all => selectAll(s),
        .clear => {
            s.bg_open = false;
            s.clearSelection();
        },
        .edit => beginEdit(s),
        .order => |o| reorder(s, o),
        .slide => |d| {
            const cur: i64 = @intCast(s.current);
            const next = @max(cur + d, 0);
            s.goTo(@intCast(next));
        },
        .cycle => |d| cycle(s, d),
        .lock => bar.toggleLock(s),
        .play => present.start(s),
        .style => |i| switch (i) {
            0 => bar.onBold(s),
            1 => bar.onItalic(s),
            else => bar.onUnderline(s),
        },
    }
    return true;
}

/// Deletes the selected elements that are not locked (locked ones stay, as
/// in Figma, until they are unlocked).
fn deleteSelection(s: *SlidesState) void {
    const sl = s.slide() orelse return;
    if (s.sel.items.len == 0) return;
    s.scratch.clearRetainingCapacity();
    for (s.sel.items) |id| {
        const e = sl.find(id) orelse continue;
        if (!e.locked) s.scratch.append(s.a, id) catch return;
    }
    if (s.scratch.items.len == 0) return;
    s.record(state.editKey("delete", 0));
    ops.removeIds(s.a, sl, s.scratch.items);
    var i: usize = 0;
    while (i < s.sel.items.len) {
        if (sl.find(s.sel.items[i]) == null) {
            _ = s.sel.orderedRemove(i);
        } else i += 1;
    }
    s.changed();
}

fn nudge(s: *SlidesState, dx: f32, dy: f32) void {
    const sl = s.slide() orelse return;
    if (s.sel.items.len == 0) return;
    s.record(state.editKey("nudge", s.sel.items[0]));
    for (s.sel.items) |id| {
        const e = sl.find(id) orelse continue;
        if (e.locked) continue;
        e.x += dx;
        e.y += dy;
    }
    s.changed();
}

fn copy(s: *SlidesState) void {
    const sl = s.slide() orelse return;
    if (s.sel.items.len == 0) return;
    const items = ops.cloneIds(s.a, sl, s.sel.items) catch return;
    defer s.a.free(items);
    s.clearClipboard();
    s.clipboard.appendSlice(s.a, items) catch {
        for (items) |*e| e.deinit(s.a);
        return;
    };
    s.pointer.pastes = 0;
    s.pointer.copy_seq = w.clipboardSequence();
}

fn paste(s: *SlidesState) void {
    const sl = s.slide() orelse return;
    s.scratch.clearRetainingCapacity();
    // The app's own copied elements, unless another app copied something
    // since (a picture from the browser, SVG code, text...).
    const fresh = s.clipboard.items.len > 0 and w.clipboardSequence() == s.pointer.copy_seq;
    if (fresh) {
        s.pointer.pastes += 1;
        const off = 16 * @as(f32, @floatFromInt(s.pointer.pastes));
        s.record(state.editKey("paste", 0));
        ops.pasteElements(s.a, sl, s.clipboard.items, off, off, &s.scratch) catch return;
        s.selectMany(s.scratch.items);
        s.changed();
        return;
    }
    if (clip.pasteSystem(s)) return;
    if (s.clipboard.items.len > 0) {
        s.pointer.pastes += 1;
        const off = 16 * @as(f32, @floatFromInt(s.pointer.pastes));
        s.record(state.editKey("paste", 0));
        ops.pasteElements(s.a, sl, s.clipboard.items, off, off, &s.scratch) catch return;
        s.selectMany(s.scratch.items);
        s.changed();
    }
}

pub fn stripCarriage(text: []u8) []u8 {
    var n: usize = 0;
    for (text) |c| {
        if (c == '\r') continue;
        text[n] = c;
        n += 1;
    }
    return text[0..n];
}

fn duplicate(s: *SlidesState) void {
    const sl = s.slide() orelse return;
    if (s.sel.items.len == 0) return;
    s.scratch.clearRetainingCapacity();
    s.record(state.editKey("duplicate", 0));
    ops.duplicateIds(s.a, sl, s.sel.items, 16, 16, &s.scratch) catch return;
    s.selectMany(s.scratch.items);
    s.changed();
}

fn selectAll(s: *SlidesState) void {
    const sl = s.slide() orelse return;
    s.scratch.clearRetainingCapacity();
    for (sl.elements.items) |*e| {
        if (!e.hidden) s.scratch.append(s.a, e.id) catch return;
    }
    s.selectMany(s.scratch.items);
}

pub fn beginEdit(s: *SlidesState) void {
    const sl = s.slide() orelse return;
    if (s.sel.items.len != 1) return;
    const e = sl.find(s.sel.items[0]) orelse return;
    if (e.locked or e.hidden) return;
    switch (e.body) {
        .text => s.startEditing(e.id, null, place.endOf(e, null)),
        .table => s.startEditing(e.id, .{ .r = 0, .c = 0 }, place.endOf(e, .{ .r = 0, .c = 0 })),
        else => {},
    }
}

fn reorder(s: *SlidesState, o: ops.Order) void {
    const sl = s.slide() orelse return;
    if (s.sel.items.len == 0) return;
    s.record(state.editKey("order", 0));
    ops.reorder(sl, s.sel.items, o);
    s.changed();
}

fn cycle(s: *SlidesState, d: i8) void {
    const sl = s.slide() orelse return;
    const n = sl.elements.items.len;
    if (n == 0) return;
    var idx: usize = 0;
    if (s.sel.items.len > 0) {
        const at = sl.indexOf(s.sel.items[0]) orelse 0;
        idx = if (d > 0) (at + 1) % n else (at + n - 1) % n;
    }
    for (0..n) |_| {
        if (!sl.elements.items[idx].hidden) return s.selectOnly(sl.elements.items[idx].id);
        idx = if (d > 0) (idx + 1) % n else (idx + n - 1) % n;
    }
}

test "key mapping covers the shortcuts" {
    const t = std.testing;
    try t.expect(map(.{ .vk = 'Z', .ctrl = true }) == .undo);
    try t.expect(map(.{ .vk = 'Z', .ctrl = true, .shift = true }) == .redo);
    try t.expect(map(.{ .vk = 'Y', .ctrl = true }) == .redo);
    try t.expect(map(.{ .vk = w.VK_DELETE }) == .delete);
    try t.expect(map(.{ .vk = w.VK_BACK }) == .delete);
    try t.expect(map(.{ .vk = 'A', .ctrl = true }) == .select_all);
    try t.expect(map(.{ .vk = 'D', .ctrl = true }) == .duplicate);
    try t.expect(map(.{ .vk = w.VK_RETURN }) == .edit);
    try t.expect(map(.{ .vk = vk_next }).slide == 1);
    try t.expect(map(.{ .vk = vk_prior }).slide == -1);
    try t.expect(map(.{ .vk = vk_close, .ctrl = true }).order == .forward);
    try t.expect(map(.{ .vk = vk_open, .ctrl = true, .shift = true }).order == .back);
    try t.expect(map(.{ .vk = 'Q' }) == .none);
    try t.expect(map(.{ .vk = 'L', .ctrl = true, .shift = true }) == .lock);
    try t.expect(map(.{ .vk = 'L', .ctrl = true }) == .none);
}

test "arrows nudge by one or ten" {
    const t = std.testing;
    try t.expectEqual(@as(f32, -1), map(.{ .vk = w.VK_LEFT }).nudge[0]);
    try t.expectEqual(@as(f32, 10), map(.{ .vk = w.VK_DOWN, .shift = true }).nudge[1]);
}

test "carriage returns are stripped from pasted text" {
    var buf = "a\r\nb\r\n".*;
    try std.testing.expectEqualStrings("a\nb\n", stripCarriage(&buf));
}
