const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const model = motor.deck.model;
const ops = motor.deck.ops;
const state = @import("../state.zig");
const text_layout = @import("../text_layout.zig");
const place = @import("../text_edit/place.zig");
const geom = @import("geom.zig");
const types = @import("types.zig");
const pick = @import("pick.zig");
const drag = @import("drag.zig");

const SlidesState = state.SlidesState;

pub fn handle(s: *SlidesState, kind: ui.TextPointerKind, x: f32, y: f32, shift: bool, clicks: u8) void {
    s.pointer.mouse = .{ x, y };
    switch (kind) {
        .down => down(s, x, y, shift, clicks),
        .drag => dragged(s, x, y, shift),
        .up => up(s),
    }
}

fn down(s: *SlidesState, x: f32, y: f32, shift: bool, clicks: u8) void {
    const sl = s.slide() orelse return;
    const d = &s.pointer.drag;
    d.reset();
    d.start = s.view.toSlide(x, y);
    d.start_local = .{ x, y };
    if (s.editing != null) {
        if (editDown(s, sl, shift, clicks)) return;
        s.stopEditing();
    }
    switch (pick.at(s, x, y)) {
        .resize => |h| return drag.beginResize(s, h, false),
        .group => |h| return drag.beginResize(s, h, true),
        .rotate => |h| {
            drag.beginRotate(s);
            d.handle = h;
            return;
        },
        .none => {},
    }
    if (ops.hitTest(sl, d.start[0], d.start[1])) |id| {
        elementDown(s, sl, id, shift, clicks);
        return;
    }
    if (shift) {
        d.base.appendSlice(s.a, s.sel.items) catch {};
    } else {
        s.clearSelection();
    }
    // A click on the empty slide picks its background (as in Canva): the
    // floating bar shows the background controls until something else is
    // selected or a marquee starts.
    s.bg_open = !shift and pick.onSlide(d.start, s.doc.canvas_w, s.doc.canvas_h);
    beginMarquee(s, shift);
}

fn beginMarquee(s: *SlidesState, add: bool) void {
    const d = &s.pointer.drag;
    d.marquee_add = add;
    d.marquee = geom.clampBox(geom.normBox(d.start, d.start), s.doc.canvas_w, s.doc.canvas_h);
    d.mode = .marquee;
    s.touch();
}

fn elementDown(s: *SlidesState, sl: *model.Slide, id: u32, shift: bool, clicks: u8) void {
    const e = sl.find(id) orelse return;
    const d = &s.pointer.drag;
    if (clicks >= 2 and !shift and !e.locked) {
        if (beginEdit(s, e, d.start)) return;
    }
    if (shift) {
        s.toggle(id);
        if (!s.isSelected(id)) return;
    } else if (!s.isSelected(id)) {
        s.selectOnly(id);
    } else if (s.sel.items.len > 1) {
        d.collapse_to = id;
    }
    // A locked element stays selected (its bar can unlock it) but does not
    // move: dragging from it draws a marquee over it, as in Figma.
    if (e.locked and !shift) {
        if (s.sel.items.len == 1) return beginMarquee(s, false);
        return;
    }
    drag.beginMove(s);
}

fn beginEdit(s: *SlidesState, e: *model.Element, p: geom.Vec) bool {
    const d = &s.pointer.drag;
    switch (e.body) {
        .text => {
            const byte = place.byteAt(s, e, null, p) orelse place.endOf(e, null);
            s.startEditing(e.id, null, byte);
        },
        .table => {
            const cell = ops.tableCellAt(e, place.unturn(e, p)[0], place.unturn(e, p)[1]) orelse return false;
            const byte = place.byteAt(s, e, cell, p) orelse place.endOf(e, cell);
            s.startEditing(e.id, cell, byte);
        },
        else => return false,
    }
    d.mode = .text;
    return true;
}

fn editDown(s: *SlidesState, sl: *model.Slide, shift: bool, clicks: u8) bool {
    const f = s.editing orelse return false;
    const e = sl.find(f.id) orelse return false;
    const d = &s.pointer.drag;
    const q = place.unturn(e, d.start);
    if (!(q[0] >= e.x and q[0] <= e.x + e.w and q[1] >= e.y and q[1] <= e.y + e.h)) return false;
    var cell = f.cell;
    if (e.body == .table) {
        cell = ops.tableCellAt(e, q[0], q[1]) orelse return false;
    }
    const t = textOf(e, cell) orelse return false;
    const byte = place.byteAt(s, e, cell, d.start) orelse return true;
    const ed = &s.editing.?;
    if (cell != null and (f.cell == null or f.cell.?.r != cell.?.r or f.cell.?.c != cell.?.c)) {
        s.startEditing(f.id, cell, byte);
    }
    const txt = t.str();
    if (clicks >= 3) {
        ed.anchor = ops.paragraphStart(txt, byte);
        ed.caret = ops.paragraphEnd(txt, byte);
    } else if (clicks == 2) {
        ed.anchor = ops.wordStart(txt, byte);
        ed.caret = ops.wordEnd(txt, byte);
    } else {
        ed.caret = byte;
        if (!shift) ed.anchor = byte;
    }
    ed.pending = null;
    d.mode = .text;
    s.touch();
    return true;
}

pub fn textOf(e: *model.Element, cell: ?ops.CellRef) ?*model.Text {
    return switch (e.body) {
        .text => |*t| t,
        .table => |*t| blk: {
            const c = cell orelse break :blk null;
            if (c.r >= t.rows or c.c >= t.cols) break :blk null;
            break :blk &t.cell(c.r, c.c).text;
        },
        else => null,
    };
}

fn dragged(s: *SlidesState, x: f32, y: f32, shift: bool) void {
    const d = &s.pointer.drag;
    switch (d.mode) {
        .none => {},
        .move => drag.move(s, x, y, shift),
        .resize => drag.resize(s, x, y, shift),
        .rotate => drag.rotate(s, x, y, shift),
        .marquee => drag.marquee(s, x, y),
        .text => textDrag(s, x, y),
    }
}

fn textDrag(s: *SlidesState, x: f32, y: f32) void {
    const sl = s.slide() orelse return;
    const f = s.editing orelse return;
    const e = sl.find(f.id) orelse return;
    const p = s.view.toSlide(x, y);
    const byte = place.byteAt(s, e, f.cell, p) orelse return;
    if (s.editing.?.caret != byte) {
        s.editing.?.caret = byte;
        s.touch();
    }
}

fn up(s: *SlidesState) void {
    const d = &s.pointer.drag;
    if (d.mode == .move and !d.started) {
        if (d.collapse_to) |id| s.selectOnly(id);
    }
    d.mode = .none;
    d.guide_count = 0;
    d.badge = .none;
    d.collapse_to = null;
    s.touch();
}
