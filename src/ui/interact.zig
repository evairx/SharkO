//! Interaction: pointer hit-testing (respecting overlay blocking), hover and
//! active state, and completed clicks.
const std = @import("std");
const layout = @import("../layout.zig");
const gpu = @import("../renderer.zig");
const w = @import("../win32.zig");
const element = @import("element.zig");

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

fn contains(list: []const *element.Element, target: *element.Element) bool {
    for (list) |e| if (e == target) return true;
    return false;
}

/// Finds the topmost element under (x, y) in logical px, appending it and its
/// ancestors to chain, leaf first. Honors CSS stacking contexts and z-index in
/// exact reverse paint order (zPos high-to-low, normal flow, zNeg high-to-low,
/// then the element itself).
pub fn hit(e: *element.Element, x: f32, y: f32, xf: Xform, chain: *std.ArrayListUnmanaged(*element.Element), a: std.mem.Allocator) bool {
    if (e.hidden) return false;
    const b = e.node.getRect();
    var xform = xf;
    if (e.scale != 1) xform = xform.scaled(e.scale, b);
    if (xform.k == 0) return false;
    if (e.has_z_subtree) {
        return hitZ(e, x, y, xform, chain, a);
    }
    var i = e.kids.items.len;
    while (i > 0) {
        i -= 1;
        if (hit(e.kids.items[i], x, y, xform, chain, a)) {
            chain.append(a, e) catch {};
            return true;
        }
    }
    const lx = (x - xform.tx) / xform.k;
    const ly = (y - xform.ty) / xform.k;
    if (lx >= b.x and lx < b.x + b.w and ly >= b.y and ly < b.y + b.h) {
        chain.append(a, e) catch {};
        return true;
    }
    return false;
}

fn hitZ(e: *element.Element, x: f32, y: f32, xf: Xform, chain: *std.ArrayListUnmanaged(*element.Element), a: std.mem.Allocator) bool {
    e.syncZLayers();
    var i = e.z_pos.items.len;
    while (i > 0) {
        i -= 1;
        const d = e.z_pos.items[i];
        if (hit(d, x, y, xf, chain, a)) {
            appendAncestors(chain, d.parent, e, a);
            return true;
        }
    }
    i = e.kids.items.len;
    while (i > 0) {
        i -= 1;
        if (hitFlow(e.kids.items[i], x, y, xf, chain, a)) {
            chain.append(a, e) catch {};
            return true;
        }
    }
    i = e.z_neg.items.len;
    while (i > 0) {
        i -= 1;
        const d = e.z_neg.items[i];
        if (hit(d, x, y, xf, chain, a)) {
            appendAncestors(chain, d.parent, e, a);
            return true;
        }
    }
    const b = e.node.getRect();
    const lx = (x - xf.tx) / xf.k;
    const ly = (y - xf.ty) / xf.k;
    if (lx >= b.x and lx < b.x + b.w and ly >= b.y and ly < b.y + b.h) {
        chain.append(a, e) catch {};
        return true;
    }
    return false;
}

fn hitFlow(e: *element.Element, x: f32, y: f32, xf: Xform, chain: *std.ArrayListUnmanaged(*element.Element), a: std.mem.Allocator) bool {
    if (e.hidden or e.has_z) return false;
    if (e.scale != 1 or e.opacity != 1) return hit(e, x, y, xf, chain, a);
    var i = e.kids.items.len;
    while (i > 0) {
        i -= 1;
        if (hitFlow(e.kids.items[i], x, y, xf, chain, a)) {
            chain.append(a, e) catch {};
            return true;
        }
    }
    const b = e.node.getRect();
    const lx = (x - xf.tx) / xf.k;
    const ly = (y - xf.ty) / xf.k;
    if (lx >= b.x and lx < b.x + b.w and ly >= b.y and ly < b.y + b.h) {
        chain.append(a, e) catch {};
        return true;
    }
    return false;
}

fn appendAncestors(chain: *std.ArrayListUnmanaged(*element.Element), from: ?*element.Element, stop: *element.Element, a: std.mem.Allocator) void {
    var cur = from;
    while (cur) |p| : (cur = p.parent) {
        if (p == stop) break;
        chain.append(a, p) catch {};
    }
    chain.append(a, stop) catch {};
}

fn containingBlockRect(e: *const element.Element) layout.Rect {
    if (e.node.style.position == .fixed) {
        return .{ .x = 0, .y = 0, .w = element.viewW, .h = element.viewH };
    }
    var cur = e.parent;
    while (cur) |p| : (cur = p.parent) {
        if (p.node.style.position != .static or p.parent == null) {
            return p.node.getRect();
        }
    }
    return .{ .x = 0, .y = 0, .w = element.viewW, .h = element.viewH };
}

fn pointInOverlays(x: f32, y: f32, overlays: []const layout.Rect) bool {
    for (overlays) |o| {
        if (o.w > 0 and o.h > 0 and x >= o.x and x < o.x + o.w and y >= o.y and y < o.y + o.h) return true;
    }
    return false;
}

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
            old.focused = false;
            var cur: ?*element.Element = old;
            while (cur) |el| : (cur = el.parent) el.has_focus_within = false;
        }
        self.focused = new_focus;
        if (new_focus) |neu| {
            if (neu.input_state) |is| is.focused = true;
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
                // 1. Resolve swept AABB collision on X axis.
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

                // 2. Resolve swept AABB collision on Y axis using updated pos_x.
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

    /// Applies the pointer state to the tree and returns combined change flags.
    /// Calls on_click for completed clicks and drives draggable elements.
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

        if (m.wheel != 0) {
            var wheel_target: ?*element.Element = null;
            for (self.scratch.items) |e| {
                if (e.kind == .input_text) {
                    wheel_target = e;
                    break;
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

            // Focus/unfocus `.input_text` on pointer press (updates `:focus` & `:focus-within`).
            var hit_input: ?*element.Element = null;
            for (self.scratch.items) |e| {
                if (e.kind == .input_text) {
                    hit_input = e;
                    break;
                }
            }
            if (self.focused != hit_input) {
                combined.merge(self.setFocus(hit_input));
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

            // Start drag on the topmost draggable element under the pointer.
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

            self.cursor = .default;
            for (self.hot.items) |e| {
                if (e.cursor != .default) {
                    self.cursor = e.cursor;
                    break;
                }
            }
        } else if (self.selecting_input != null) {
            self.cursor = .ibeam;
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
