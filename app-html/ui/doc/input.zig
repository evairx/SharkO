const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const layout = @import("layout.zig");
const state_mod = @import("state.zig");
const image = @import("image.zig");
const w = motor.win32;
const ui = motor.ui;
const DocState = state_mod.DocState;
const Pos = model.Pos;

const vk_a: u32 = 0x41;
const vk_b: u32 = 0x42;
const vk_c: u32 = 0x43;
const vk_i: u32 = 0x49;
const vk_u: u32 = 0x55;
const vk_v: u32 = 0x56;
const vk_x: u32 = 0x58;
const wheel_step: f32 = 80;

fn stateOf(ctx: ?*anyopaque) *DocState {
    return @ptrCast(@alignCast(ctx.?));
}

pub fn sink(s: *DocState) ui.TextSink {
    return .{ .on_input = onInput, .on_pointer = onPointer, .on_wheel = onWheel, .on_focus = onFocus, .ctx = s };
}

fn onFocus(focused: bool, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    s.focused = focused;
    s.selecting = false;
    s.blink_ns = w.clockNow();
}

fn onWheel(notches: f32, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    s.scroll -= notches * wheel_step;
    s.reveal = false;
}

pub fn docPoint(s: *DocState, x: f32, y: f32) [2]f32 {
    const z = s.zoom;
    const left = (s.view_w - layout.page_w * z) / 2;
    return .{ (x - left) / z, y / z + s.scroll };
}

fn onPointer(kind: ui.TextPointerKind, x: f32, y: f32, shift: bool, clicks: u8, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    if (!s.ready()) return;
    s.ensureLayout();
    const p = docPoint(s, x, y);
    const pos = s.lay.hit(&s.doc, p[0], p[1]);
    switch (kind) {
        .down => {
            s.goal_x = null;
            s.selecting = true;
            if (clicks == 2) {
                const r = s.doc.wordAt(pos);
                s.anchor = r[0];
                s.caret = r[1];
                s.typing = null;
                s.touch();
            } else if (clicks >= 3) {
                s.anchor = .{ .block = pos.block, .off = 0 };
                s.caret = .{ .block = pos.block, .off = s.doc.block(pos.block).len() };
                s.typing = null;
                s.touch();
            } else {
                s.moveTo(pos, shift);
            }
            s.down_x = x;
            s.down_y = y;
            s.drag_armed = clicks >= 2 or shift;
            s.syncToolbar();
        },
        .drag => {
            if (!s.selecting) return;
            if (!s.drag_armed) {
                if (@abs(x - s.down_x) < 4 and @abs(y - s.down_y) < 4) return;
                s.drag_armed = true;
            }
            s.caret = pos;
            s.touch();
        },
        .up => {
            if (s.selecting) s.syncToolbar();
            s.selecting = false;
        },
    }
}

fn onInput(ev: motor.window.InputEvent, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    if (!s.ready()) return;
    s.ensureLayout();
    switch (ev) {
        .char => |cp| {
            if (cp < 0x20 or cp == 0x7F) return;
            var buf: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cp, &buf) catch return;
            s.insertText(buf[0..n]);
        },
        .key => |k| onKey(s, k),
        .blur => return,
    }
    s.ensureLayout();
    s.syncToolbar();
}

fn lineMove(s: *DocState, down: bool) Pos {
    const c = s.lay.caret(s.caret);
    const gx = s.goal_x orelse c.x;
    s.goal_x = gx;
    if (!down and c.line == 0) return .{};
    if (down and c.line + 1 >= s.lay.lines.items.len) return s.doc.endPos();
    const li = if (down) c.line + 1 else c.line - 1;
    return s.lay.posInLine(&s.doc, li, gx);
}

fn lineEdge(s: *DocState, end: bool) Pos {
    const li = s.lay.lineOf(s.caret);
    const ln = s.lay.lines.items[li];
    if (!end) return .{ .block = ln.block, .off = ln.start };
    if (ln.last) return .{ .block = ln.block, .off = ln.end };
    var e: usize = ln.end;
    const t = s.doc.block(ln.block).text.items;
    if (e > ln.start and t[e - 1] == ' ') e -= 1;
    return .{ .block = ln.block, .off = e };
}

fn onKey(s: *DocState, k: motor.window.KeyEvent) void {
    const vk = k.vk;
    if (k.ctrl) {
        switch (vk) {
            vk_a => {
                s.anchor = .{};
                s.caret = s.doc.endPos();
                s.typing = null;
                s.touch();
                return;
            },
            vk_b => return s.toggle(.{ .bold = true }),
            vk_i => return s.toggle(.{ .italic = true }),
            vk_u => return s.toggle(.{ .underline = true }),
            vk_c, vk_x => {
                if (!s.hasSel()) return;
                const r = s.sel();
                const text = s.doc.plainText(s.a, r[0], r[1]) catch return;
                defer s.a.free(text);
                _ = w.setClipboardUtf8(s.a, text);
                if (vk == vk_x and s.deleteSel()) s.touch();
                return;
            },
            vk_v => {
                const text = w.getClipboardUtf8(s.a) orelse return;
                defer s.a.free(text);
                s.insertText(text);
                s.typing = null;
                return;
            },
            else => {},
        }
    }
    const extend = k.shift;
    switch (vk) {
        w.VK_BACK => {
            if (!s.deleteSel()) {
                const from = if (k.ctrl) s.doc.wordLeft(s.caret) else s.doc.prev(s.caret);
                const p = s.doc.remove(from, s.caret) catch s.caret;
                s.caret = p;
                s.anchor = p;
            }
            s.goal_x = null;
            s.touch();
        },
        w.VK_DELETE => {
            if (!s.deleteSel()) {
                const to = if (k.ctrl) s.doc.wordRight(s.caret) else s.doc.next(s.caret);
                const p = s.doc.remove(s.caret, to) catch s.caret;
                s.caret = p;
                s.anchor = p;
            }
            s.goal_x = null;
            s.touch();
        },
        w.VK_RETURN => {
            if (k.ctrl) return s.pageBreak();
            const attr = s.currentAttr();
            _ = s.deleteSel();
            const was = s.doc.block(s.caret.block).kind;
            const p = s.doc.split(s.caret) catch s.caret;
            s.caret = p;
            s.anchor = p;
            const kind = s.doc.block(p.block).kind;
            s.typing = if (was != .normal and kind == .normal) null else attr;
            s.takePending(false);
            s.goal_x = null;
            s.touch();
        },
        w.VK_ESCAPE => s.moveTo(s.caret, false),
        w.VK_LEFT => {
            s.goal_x = null;
            if (s.hasSel() and !extend) return s.moveTo(s.sel()[0], false);
            s.moveTo(if (k.ctrl) s.doc.wordLeft(s.caret) else s.doc.prev(s.caret), extend);
        },
        w.VK_RIGHT => {
            s.goal_x = null;
            if (s.hasSel() and !extend) return s.moveTo(s.sel()[1], false);
            s.moveTo(if (k.ctrl) s.doc.wordRight(s.caret) else s.doc.next(s.caret), extend);
        },
        w.VK_UP, w.VK_DOWN => {
            const keep = s.goal_x;
            const p = lineMove(s, vk == w.VK_DOWN);
            const gx = s.goal_x;
            s.moveTo(p, extend);
            s.goal_x = gx orelse keep;
        },
        w.VK_HOME => {
            s.goal_x = null;
            s.moveTo(if (k.ctrl) Pos{} else lineEdge(s, false), extend);
        },
        w.VK_END => {
            s.goal_x = null;
            s.moveTo(if (k.ctrl) s.doc.endPos() else lineEdge(s, true), extend);
        },
        else => {},
    }
}

pub fn onPickImage(ctx: ?*anyopaque) void {
    image.start(stateOf(ctx));
}
