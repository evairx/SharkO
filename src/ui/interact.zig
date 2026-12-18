const std = @import("std");
const layout = @import("../layout.zig");
const gpu = @import("../renderer.zig");
const w = @import("../win32.zig");
const element = @import("element.zig");
const hit_test = @import("interact/hit_test.zig");

pub const Xform = struct {
    k: f32 = 1,
    tx: f32 = 0,
    ty: f32 = 0,

    pub fn scaled(self: Xform, f: f32, b: layout.Rect) Xform {
        const g = self.k * (1 - f);
        return .{ .k = self.k * f, .tx = self.tx + g * (b.x + b.w / 2), .ty = self.ty + g * (b.y + b.h / 2) };
    }
};

pub const identity = Xform{ .k = 1 };

pub const DirtyItem = struct {
    el: *element.Element,
    ch: element.Change,
};

const contains = hit_test.contains;
pub const hit = hit_test.hit;
const containingBlockRect = hit_test.containingBlockRect;
const pointInOverlays = hit_test.pointInOverlays;

pub const Interaction = struct {
    a: std.mem.Allocator,
    hot: std.ArrayListUnmanaged(*element.Element) = .{},
    scratch: std.ArrayListUnmanaged(*element.Element) = .{},
    held: std.ArrayListUnmanaged(*element.Element) = .{},
    dirty: std.ArrayListUnmanaged(DirtyItem) = .{},
    down: bool = false,
    last: gpu.Mouse = .{},
    last_scale: f32 = 0,
    fresh: bool = false,
    cursor: gpu.Cursor = .default,

    dragging: ?*element.Element = null,
    drag_offset_x: f32 = 0,
    drag_offset_y: f32 = 0,

    focused: ?*element.Element = null,
    selecting_input: ?*element.Element = null,
    last_click_ns: i64 = 0,
    last_click_x: f32 = 0,
    last_click_y: f32 = 0,
    click_count: u8 = 0,
    input_pointer_ev: ?InputPointerEvent = null,
    plain: bool = true,
    wheel_ev: ?WheelEvent = null,

    pub const InputPointerKind = enum { down, drag, up };
    pub const InputPointerEvent = struct {
        kind: InputPointerKind,
        el: *element.Element,
        x: f32,
        y: f32,
        shift: bool = false,
        click_count: u8 = 1,
    };
    pub const WheelEvent = struct {
        el: *element.Element,
        delta: f32,
    };

    pub fn init(a: std.mem.Allocator) Interaction {
        return .{ .a = a };
    }
    pub fn deinit(self: *Interaction) void {
        self.hot.deinit(self.a);
        self.scratch.deinit(self.a);
        self.held.deinit(self.a);
        self.dirty.deinit(self.a);
    }
    pub fn invalidate(self: *Interaction) void {
        self.fresh = false;
    }

    pub fn setFocus(self: *Interaction, new_focus: ?*element.Element) element.Change {
        var combined = element.Change{};
        if (self.focused == new_focus) return combined;

        const old_focus = self.focused;
        if (old_focus) |old| {
            if (old.input_state) |is| is.focused = false;
            if (old.text_sink) |sink| sink.on_focus(false, sink.ctx);
            old.focused = false;
            var cur: ?*element.Element = old;
            while (cur) |el| : (cur = el.parent) el.has_focus_within = false;
        }
        self.focused = new_focus;
        if (new_focus) |neu| {
            if (neu.input_state) |is| is.focused = true;
            if (neu.text_sink) |sink| sink.on_focus(true, sink.ctx);
            neu.focused = true;
            var cur: ?*element.Element = neu;
            while (cur) |el| : (cur = el.parent) el.has_focus_within = true;
        }

        if (old_focus) |old| {
            var cur: ?*element.Element = old;
            while (cur) |el| : (cur = el.parent) {
                const rc = el.restyle(el.hovered, el.pressed);
                if (rc.any()) {
                    combined.merge(rc);
                    self.dirty.append(self.a, .{ .el = el, .ch = rc }) catch {};
                }
            }
            old.invalidatePaint();
            combined.paint = true;
            self.dirty.append(self.a, .{ .el = old, .ch = .{ .paint = true } }) catch {};
        }
        if (new_focus) |neu| {
            var cur: ?*element.Element = neu;
            while (cur) |el| : (cur = el.parent) {
                const rc = el.restyle(el.hovered, el.pressed);
                if (rc.any()) {
                    combined.merge(rc);
                    self.dirty.append(self.a, .{ .el = el, .ch = rc }) catch {};
                }
            }
            neu.invalidatePaint();
            combined.paint = true;
            self.dirty.append(self.a, .{ .el = neu, .ch = .{ .paint = true } }) catch {};
        }
        return combined;
    }

    fn resolveDragMove(self: *Interaction, e: *element.Element, ptr_x: f32, ptr_y: f32) element.Change {
        const b = e.node.getRect();
        const ew = b.w;
        const eh = b.h;
        const p_rect = containingBlockRect(e);

        var pos_x = if (e.drag_pos_set) e.drag_x else (b.x - p_rect.x);
        var pos_y = if (e.drag_pos_set) e.drag_y else (b.y - p_rect.y);

        const raw_x = if (e.drag_axis == .y) pos_x else ptr_x - self.drag_offset_x;
        const raw_y = if (e.drag_axis == .x) pos_y else ptr_y - self.drag_offset_y;

        var target_x = raw_x;
        var target_y = raw_y;
        var collided = false;

        if (e.drag_bounds == .parent) {
            const max_x = @max(0, p_rect.w - ew);
            const max_y = @max(0, p_rect.h - eh);
            target_x = @max(0, @min(max_x, raw_x));
            target_y = @max(0, @min(max_y, raw_y));
            if (target_x != raw_x or target_y != raw_y) collided = true;
        }

        if (e.drag_collide) {
            if (e.parent) |parent| {
                for (parent.kids.items) |sib| {
                    if (sib == e or !sib.solid_obstacle or sib.hidden) continue;
                    const sr = sib.node.getRect();
                    const sl = sr.x - p_rect.x;
                    const st = sr.y - p_rect.y;
                    const sright = sl + sr.w;
                    const sbot = st + sr.h;
                    if (pos_y < sbot and pos_y + eh > st) {
                        if (target_x > pos_x and pos_x + ew <= sl and target_x + ew > sl) {
                            target_x = sl - ew;
                            collided = true;
                        } else if (target_x < pos_x and pos_x >= sright and target_x < sright) {
                            target_x = sright;
                            collided = true;
                        }
                    }
                }
                pos_x = target_x;

                for (parent.kids.items) |sib| {
                    if (sib == e or !sib.solid_obstacle or sib.hidden) continue;
                    const sr = sib.node.getRect();
                    const sl = sr.x - p_rect.x;
                    const st = sr.y - p_rect.y;
                    const sright = sl + sr.w;
                    const sbot = st + sr.h;
                    if (pos_x < sright and pos_x + ew > sl) {
                        if (target_y > pos_y and pos_y + eh <= st and target_y + eh > st) {
                            target_y = st - eh;
                            collided = true;
                        } else if (target_y < pos_y and pos_y >= sbot and target_y < sbot) {
                            target_y = sbot;
                            collided = true;
                        }
                    }
                }
                pos_y = target_y;
            } else {
                pos_x = target_x;
                pos_y = target_y;
            }
        } else {
            pos_x = target_x;
            pos_y = target_y;
        }

        var ch = element.Change{};
        if (e.moveTo(pos_x, pos_y)) {
            ch.moved = true;
            ch.paint = true;
        }
        const col_changed = e.colliding != collided;
        if (col_changed) {
            e.colliding = collided;
            const rc = e.restyle(e.hovered, true);
            ch.merge(rc);
        }
        if ((ch.moved or col_changed) and e.on_drag != null) {
            e.on_drag.?(pos_x, pos_y, collided, e.drag_ctx);
        }
        return ch;
    }

    pub fn update(self: *Interaction, root: *element.Element, m: gpu.Mouse, s: f32, overlays: []const layout.Rect) element.Change {
        self.dirty.clearRetainingCapacity();
        self.input_pointer_ev = null;
        self.wheel_ev = null;
        if (self.fresh and m.x == self.last.x and m.y == self.last.y and m.inside == self.last.inside and m.down == self.last.down and m.wheel == 0 and s == self.last_scale) {
            return .{};
        }
        self.last = m;
        self.last_scale = s;
        self.fresh = true;

        const x = m.x / s;
        const y = m.y / s;

        self.scratch.clearRetainingCapacity();
        if (m.inside and !pointInOverlays(x, y, overlays)) {
            _ = hit(root, x, y, identity, &self.scratch, self.a);
        }
        self.plain = true;
        for (self.scratch.items) |e| {
            if (coversWindow(e)) continue;
            if (e.on_click != null or e.kind == .input_text or e.text_sink != null or e.is_draggable or e.on_pointer_move != null or e.on_hover != null or e.input_state != null or e.on_wheel != null) {
                self.plain = false;
                break;
            }
        }

        if (m.wheel != 0) {
            var wheel_target: ?*element.Element = null;
            for (self.scratch.items) |e| {
                if (e.kind == .input_text or e.text_sink != null) {
                    wheel_target = e;
                    break;
                }
            }
            if (wheel_target == null) {
                for (self.scratch.items) |e| {
                    if (e.on_wheel != null) {
                        wheel_target = e;
                        break;
                    }
                }
            }
            if (wheel_target == null) wheel_target = self.focused;
            if (wheel_target) |wt| {
                self.wheel_ev = .{ .el = wt, .delta = m.wheel };
            }
        }

        var clicked = std.ArrayListUnmanaged(*element.Element){};
        defer clicked.deinit(self.a);
        var combined = element.Change{};

        for (self.scratch.items) |e| {
            if (e.on_pointer_move) |f| {
                const bounds = e.node.getRect();
                if (f(x - bounds.x, y - bounds.y, e.pointer_move_ctx)) {
                    const ch = element.Change{ .paint = true };
                    combined.merge(ch);
                    self.dirty.append(self.a, .{ .el = e, .ch = ch }) catch {};
                }
            }
        }

        if (!m.down) {
            if (self.selecting_input) |se| {
                self.selecting_input = null;
                self.input_pointer_ev = .{ .kind = .up, .el = se, .x = x, .y = y, .shift = m.shift, .click_count = 1 };
            }
            if (self.dragging) |de| {
                self.dragging = null;
                de.dragging = false;
                de.colliding = false;
                const rc = de.restyle(contains(self.scratch.items, de), false);
                if (rc.any()) {
                    combined.merge(rc);
                    self.dirty.append(self.a, .{ .el = de, .ch = rc }) catch {};
                }
            }
            if (self.down and self.held.items.len > 0) {
                for (self.scratch.items) |e| {
                    if (e.on_click != null and contains(self.held.items, e)) clicked.append(self.a, e) catch {};
                }
            }
            self.held.clearRetainingCapacity();
        } else if (!self.down) {
            self.held.clearRetainingCapacity();
            self.held.appendSlice(self.a, self.scratch.items) catch {};

            var hit_input: ?*element.Element = null;
            var keeps_focus = false;
            var focus_to: ?*element.Element = null;
            for (self.scratch.items) |e| {
                if (e.keep_focus) keeps_focus = true;
                if (focus_to == null) focus_to = e.focus_to;
                if (e.kind == .input_text or e.text_sink != null) {
                    hit_input = e;
                    break;
                }
            }
            if (hit_input == null) {
                // The chain may stop at the hit element; look up its parents too.
                if (self.scratch.items.len > 0) {
                    var cur: ?*element.Element = self.scratch.items[self.scratch.items.len - 1];
                    while (cur) |el| : (cur = el.parent) {
                        if (focus_to == null) focus_to = el.focus_to;
                    }
                }
            }
            const target = hit_input orelse focus_to;
            if (self.focused != target and !(target == null and keeps_focus)) {
                combined.merge(self.setFocus(target));
            }
            if (hit_input) |inp| {
                const now_ns = w.clockNow();
                const near = @abs(x - self.last_click_x) <= 5.0 and @abs(y - self.last_click_y) <= 5.0;
                if (self.last_click_ns != 0 and (now_ns - self.last_click_ns) <= 450 * std.time.ns_per_ms and near) {
                    self.click_count = if (self.click_count >= 3) 1 else self.click_count + 1;
                } else {
                    self.click_count = 1;
                }
                self.last_click_ns = now_ns;
                self.last_click_x = x;
                self.last_click_y = y;
                self.selecting_input = inp;
                self.input_pointer_ev = .{ .kind = .down, .el = inp, .x = x, .y = y, .shift = m.shift, .click_count = self.click_count };
            } else {
                self.selecting_input = null;
                self.click_count = 0;
            }

            for (self.scratch.items) |e| {
                if (e.is_draggable) {
                    const p_rect = containingBlockRect(e);
                    const b = e.node.getRect();
                    const pos_x = b.x - p_rect.x;
                    const pos_y = b.y - p_rect.y;
                    self.dragging = e;
                    self.drag_offset_x = x - pos_x;
                    self.drag_offset_y = y - pos_y;
                    e.dragging = true;
                    e.colliding = false;
                    const rc = e.restyle(e.hovered, true);
                    if (rc.any()) {
                        combined.merge(rc);
                        self.dirty.append(self.a, .{ .el = e, .ch = rc }) catch {};
                    }
                    break;
                }
            }
        } else if (self.selecting_input) |se| {
            self.input_pointer_ev = .{ .kind = .drag, .el = se, .x = x, .y = y, .shift = m.shift, .click_count = 1 };
        } else if (self.dragging) |de| {
            const dc = self.resolveDragMove(de, x, y);
            if (dc.any()) {
                combined.merge(dc);
                self.dirty.append(self.a, .{ .el = de, .ch = dc }) catch {};
            }
        }
        self.down = m.down;

        if (self.dragging == null and self.selecting_input == null) {
            for (self.hot.items) |e| {
                const h = contains(self.scratch.items, e);
                const p = contains(self.held.items, e);
                if (h != e.hovered or p != e.pressed) {
                    const hover_changed = h != e.hovered;
                    const c = e.restyle(h, p);
                    if (hover_changed) {
                        if (e.on_hover) |f| f(h, e.hover_ctx);
                    }
                    if (c.any()) {
                        combined.merge(c);
                        self.dirty.append(self.a, .{ .el = e, .ch = c }) catch {};
                    }
                }
            }
            for (self.scratch.items) |e| {
                const h = true;
                const p = contains(self.held.items, e);
                if (h != e.hovered or p != e.pressed) {
                    const hover_changed = h != e.hovered;
                    const c = e.restyle(h, p);
                    if (hover_changed) {
                        if (e.on_hover) |f| f(true, e.hover_ctx);
                    }
                    if (c.any()) {
                        combined.merge(c);
                        self.dirty.append(self.a, .{ .el = e, .ch = c }) catch {};
                    }
                }
            }

            const tmp = self.hot;
            self.hot = self.scratch;
            self.scratch = tmp;

            self.cursor = hoverCursor(self.hot.items, x, y);
        } else if (self.selecting_input) |se| {
            // A text field keeps the I-beam while selecting; a canvas that
            // takes text (board) keeps the cursor it had when pressed.
            if (se.cursor != .default) {
                self.cursor = se.cursor;
            } else if (se.kind == .input_text) {
                self.cursor = .ibeam;
            }
        } else {
            self.cursor = .grabbing;
        }

        for (clicked.items) |e| {
            if (e.on_click) |f| f(e.click_ctx);
        }
        if (combined.any() or clicked.items.len > 0) self.fresh = false;
        return combined;
    }
};

/// Cursor for what is under the mouse, innermost element first: an explicit
/// cursor wins, and anything clickable without one gets the hand, like a web
/// page. Window-sized layers (root, stage) never turn the window into a button.
fn hoverCursor(chain: []const *element.Element, x: f32, y: f32) gpu.Cursor {
    for (chain) |e| {
        if (e.cursor != .default) return e.cursor;
        if (e.cursor_at) |f| {
            const b = e.node.getRect();
            const c = f(x - b.x, y - b.y, e.cursor_at_ctx);
            if (c != .default) return c;
        }
        if (e.kind == .input_text) return .ibeam;
        if (e.on_click != null and !coversWindow(e)) return .pointer;
    }
    return .default;
}

/// A layer as big as the window (root, stage, full-screen screens) is not a
/// control, so it never stops the empty top strip from dragging the window.
fn coversWindow(e: *element.Element) bool {
    const b = e.node.getRect();
    return b.w >= element.viewW * 0.9 and b.h >= element.viewH * 0.6;
}
