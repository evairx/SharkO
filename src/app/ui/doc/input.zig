const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const layout = @import("layout.zig");
const state_mod = @import("state.zig");
const image = @import("image.zig");
const clip = @import("clip.zig");
const toc = @import("toc.zig");
const find = @import("find.zig");
const findbar = @import("findbar.zig");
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
const vk_d: u32 = 0x44;
const vk_e: u32 = 0x45;
const vk_f: u32 = 0x46;
const vk_h: u32 = 0x48;
const vk_j: u32 = 0x4A;
const vk_l: u32 = 0x4C;
const vk_m: u32 = 0x4D;
const vk_r: u32 = 0x52;
const vk_y: u32 = 0x59;
const vk_z: u32 = 0x5A;
const vk_f3: u32 = 0x72;
const vk_oem_4: u32 = 0xDB;
const vk_oem_6: u32 = 0xDD;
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

/// True when the local point (x, y) of the canvas is over a page. Only the
/// pages take text, so only they show the I-beam; the ocean around them
/// keeps the arrow.
pub fn overPage(s: *DocState, x: f32, y: f32) bool {
    if (!s.ready() or s.zoom <= 0) return false;
    const p = docPoint(s, x, y);
    if (p[0] < 0 or p[0] > layout.page_w) return false;
    var i: u32 = 0;
    while (i < s.lay.pages) : (i += 1) {
        const top = layout.pageTop(i) + s.anim.pageDy(i);
        if (p[1] >= top and p[1] <= top + layout.page_h) return s.anim.pageAlpha(i) > 0.5;
    }
    return false;
}

/// Click count of a press on a page, not counting presses on the ocean
/// just before it: a click outside then a click on the page is one click,
/// never a double click that selects a word.
pub fn pageClicks(s: *DocState, clicks: u8) u8 {
    if (s.click_base == 0) return clicks;
    if (clicks > s.click_base) return clicks - s.click_base;
    s.click_base = 0;
    return clicks;
}

/// Cursor of the page canvas: the I-beam over a page, the arrow elsewhere.
pub fn cursorAt(x: f32, y: f32, ctx: ?*anyopaque) motor.renderer.Cursor {
    return if (overPage(stateOf(ctx), x, y)) .ibeam else .arrow;
}

fn onPointer(kind: ui.TextPointerKind, x: f32, y: f32, shift: bool, clicks: u8, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    if (!s.ready()) return;
    s.ensureLayout();
    const p = docPoint(s, x, y);
    const pos = s.lay.hit(&s.doc, p[0], p[1]);
    switch (kind) {
        .down => {
            s.fonts.close();
            s.color_open.set(false);
            // Only the pages take clicks: a press on the ocean beside them
            // leaves the caret and the selection where they were.
            if (!overPage(s, x, y)) {
                s.selecting = false;
                s.click_base = clicks;
                return;
            }
            const n = pageClicks(s, clicks);
            s.goal_x = null;
            if (n == 1 and !shift and s.doc.block(pos.block).toc > 0 and toc.jump(s, pos.block)) {
                s.selecting = false;
                s.syncToolbar();
                return;
            }
            s.selecting = true;
            if (n == 2) {
                const r = s.doc.wordAt(pos);
                s.anchor = r[0];
                s.caret = r[1];
                s.typing = null;
                s.touch();
            } else if (n >= 3) {
                s.anchor = .{ .block = pos.block, .off = 0 };
                s.caret = .{ .block = pos.block, .off = s.doc.block(pos.block).len() };
                s.typing = null;
                s.touch();
            } else {
                s.moveTo(pos, shift);
            }
            s.down_x = x;
            s.down_y = y;
            s.drag_armed = n >= 2 or shift;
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
            vk_x => {
                if (k.shift) return s.toggle(.{ .strike = true });
                if (!s.hasSel()) return;
                clip.copy(s);
                s.record(.other);
                if (s.deleteSel()) s.touch();
                return;
            },
            vk_c => return clip.copy(s),
            vk_v => {
                clip.paste(s);
                return;
            },
            vk_z => return s.undo(k.shift),
            vk_y => return s.undo(true),
            vk_f => return findbar.openBar(s, false),
            vk_h => return findbar.openBar(s, true),
            vk_l => return if (k.shift) s.setList(.bullet) else s.setAlign(.left),
            vk_e => return s.setAlign(.center),
            vk_r => return s.setAlign(.right),
            vk_j => return s.setAlign(.justify),
            vk_d => return if (k.shift) s.setList(.number) else {},
            vk_m => return s.changeIndent(!k.shift),
            vk_oem_6 => return s.stepSize(true),
            vk_oem_4 => return s.stepSize(false),
            else => {},
        }
    }
    if (vk == vk_f3) {
        if (s.find.isOpen()) find.next(s, !k.shift) else findbar.openBar(s, false);
        return;
    }
    if (vk == w.VK_TAB) {
        const b = s.doc.block(s.caret.block);
        if (k.shift) return s.changeIndent(false);
        if (b.list != .none or s.caret.off == 0 or s.caret.block != s.anchor.block) return s.changeIndent(true);
        return s.insertText("    ");
    }
    const extend = k.shift;
    switch (vk) {
        w.VK_BACK => {
            const cb = s.doc.block(s.caret.block);
            if (!s.hasSel() and s.caret.off == 0 and (cb.list != .none or cb.indent > 0)) {
                s.record(.format);
                if (cb.list != .none) cb.list = .none else cb.indent -= 1;
                s.doc.version += 1;
                s.touch();
                return;
            }
            s.record(.delete);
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
            s.record(.delete);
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
            if (k.ctrl) {
                s.record(.other);
                return s.pageBreak();
            }
            const cur = s.doc.block(s.caret.block);
            if (!s.hasSel() and cur.len() == 0 and cur.list != .none) {
                s.record(.format);
                cur.list = .none;
                cur.indent = 0;
                s.doc.version += 1;
                s.touch();
                return;
            }
            s.record(.other);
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
        w.VK_ESCAPE => {
            if (s.fonts.escape()) return;
            if (s.color_open.get()) return s.color_open.set(false);
            if (s.find.isOpen()) return findbar.closeBar(s);
            s.moveTo(s.caret, false);
        },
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
