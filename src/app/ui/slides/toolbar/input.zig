const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const model = motor.deck.model;
const ops = motor.deck.ops;
const ids = @import("ids.zig");
const st = @import("state.zig");
const actions = @import("actions.zig");
const color = @import("color.zig");
const picker = @import("picker.zig");
const grad = @import("picker_grad.zig");
const popovers = @import("popovers.zig");
const menus = @import("menus.zig");
const fields = @import("fields.zig");
const bar = @import("bar.zig");
const tip = @import("tip.zig");
const qr_menu = @import("../shell/qr.zig");
const state = @import("../state.zig");

const Id = ids.Id;
const hid = ids.hid;
const BarState = st.BarState;
const SlidesState = state.SlidesState;

fn toggleMenu(s: *SlidesState, b: *BarState, m: st.Menu, trigger: u32) void {
    if (b.isOpen(m)) {
        b.pop(m).hide(b.now);
        return;
    }
    b.openMenu(m, trigger, false);
    if (m == .font) fields.focus(s, b, hid(.font_search, 0));
    if (m == .border) b.side = actions.defaultSide(s);
}

pub fn sample(s: *SlidesState, x: f32, y: f32) ?u32 {
    const sl = s.slide() orelse return null;
    const p = s.view.toSlide(x, y);
    const id = ops.hitTest(sl, p[0], p[1]) orelse return null;
    const e = sl.find(id) orelse return null;
    switch (e.fill) {
        .solid => |c| if ((c >> 24) != 0) return c,
        .gradient => |g| if (g.count > 0) return g.stops[0].color,
        .none => {},
    }
    return switch (e.body) {
        .text => |*t| if (t.runs.items.len > 0) t.runs.items[0].style.color else t.base.color,
        .svg => |*v| v.color,
        else => null,
    };
}

fn svHsv(b: *BarState, x: f32, y: f32) void {
    const p = &b.picker;
    const box = svBox(b);
    p.hsv.s = std.math.clamp((x - box[0]) / box[2], 0, 1);
    p.hsv.v = 1 - std.math.clamp((y - box[1]) / box[3], 0, 1);
}

fn svBox(b: *const BarState) [4]f32 {
    const h = b.hits.find(hid(.sv, 0)) orelse return .{ 0, 0, 1, 1 };
    return .{ h.x0, h.y0, @max(h.x1 - h.x0, 1), @max(h.y1 - h.y0, 1) };
}

fn trackBox(b: *const BarState, id: Id) [2]f32 {
    const h = b.hits.find(hid(id, 0)) orelse return .{ 0, 1 };
    return .{ h.x0, @max(h.x1 - h.x0, 1) };
}

fn dragTo(s: *SlidesState, b: *BarState, x: f32, y: f32, shift: bool) void {
    const p = &b.picker;
    switch (p.drag) {
        .none => {},
        .sv => {
            svHsv(b, x, y);
            picker.apply(s, b);
        },
        .hue => {
            const t = trackBox(b, .hue);
            p.hsv.h = picker.trackT(t[0], t[1], x) * 360;
            if (p.hsv.h >= 360) p.hsv.h = 359.9;
            picker.apply(s, b);
        },
        .alpha => {
            const t = trackBox(b, .alpha);
            p.alpha = picker.trackT(t[0], t[1], x);
            picker.apply(s, b);
        },
        .thumb => {
            const box = grad.barBox(b);
            if (p.drag_stop < p.grad.count) {
                p.grad.stops[p.drag_stop].pos = std.math.clamp((x - box[0]) / box[2], 0, 1);
                grad.applyGradient(s, b);
            }
        },
        .angle => {
            var v = p.angle_v + (x - p.angle_x);
            if (shift) v = @round(v / 15) * 15;
            p.grad.angle = @mod(@round(v), 360);
            grad.applyGradient(s, b);
        },
        .slider => {
            const box = popovers.sliderBox(b);
            popovers.setAll(s, std.math.clamp((x - box[0]) / box[2], 0, 1) * 120);
        },
    }
}

fn openStop(b: *BarState, i: usize) void {
    const p = &b.picker;
    if (p.editing_stop != null and p.editing_stop.? == i) {
        p.editing_stop = null;
        return;
    }
    p.editing_stop = i;
    p.active_stop = i;
    picker.setFrom(p, p.grad.stops[i].color, false);
}

fn click(s: *SlidesState, b: *BarState, h: u32, x: f32, y: f32) void {
    const i = ids.indexOf(h);
    const p = &b.picker;
    switch (ids.idOf(h)) {
        .font => toggleMenu(s, b, .font, h),
        .list => toggleMenu(s, b, .list, h),
        .align_ => toggleMenu(s, b, .align_, h),
        .layer => toggleMenu(s, b, .layer, h),
        .shape_radius => toggleMenu(s, b, .radius, h),
        .shape_border, .svg_border => toggleMenu(s, b, .border, h),
        .size_minus => actions.setSize(s, actions.sizeNow(s) - 1),
        .size_plus => actions.setSize(s, actions.sizeNow(s) + 1),
        .svg_size_minus => actions.setSvgSize(s, actions.elemW(s) - 1),
        .svg_size_plus => actions.setSvgSize(s, actions.elemW(s) + 1),
        .table_minus => b.table_count = @max(b.table_count, 2) - 1,
        .table_plus => b.table_count = @min(b.table_count + 1, 50),
        .table_add => actions.addRows(s, b.table_count),
        .cell_del => actions.deleteRow(s),
        .size, .svg_size, .table_count, .link_input, .font_search, .bw, .svg_sw, .rad_global, .rad_corner, .hex, .alpha_input, .stop_pos, .stop_hex => fields.focus(s, b, h),
        .color, .svg_fill, .svg_bg, .shape_bg, .table_bg, .border_color, .slide_bg => picker.open(s, b, h),
        .qr_body, .qr_bg, .qr_frame, .qr_ball => {
            if (b == &s.bar) qr_menu.adoptSelected(s);
            picker.open(s, b, h);
        },
        .qr_edit => {
            b.closeAll(b.now, null);
            qr_menu.toggle(s);
        },
        .slide_image => {
            b.closeAll(b.now, null);
            actions.pickBackgroundImage(s);
        },
        .slide_all => {
            b.closeAll(b.now, null);
            actions.backgroundToAll(s);
        },
        .lock => {
            b.closeAll(b.now, null);
            actions.toggleLock(s);
            b.enter_t0 = b.now;
        },
        .bold => actions.toggle(s, "bold"),
        .italic => actions.toggle(s, "italic"),
        .underline => actions.toggle(s, "underline"),
        .link => {
            b.closeAll(b.now, null);
            b.link_mode = true;
            b.enter_t0 = b.now;
            fields.focus(s, b, hid(.link_input, 0));
        },
        .link_close => {
            b.field.blur();
            b.link_mode = false;
            b.enter_t0 = b.now;
        },
        .ipc => if (b.assistant) |a| a.f(a.ctx),
        .remove => actions.remove(s),
        .next => bar.startSlide(b, 1),
        .prev => bar.startSlide(b, 0),
        .font_item => {
            if (menus.fontAt(s, b, i)) |name| actions.setFont(s, name);
            b.field.blur();
            b.pop(.font).hide(b.now);
        },
        .list_item => {
            actions.setList(s, menus.list_kinds[@min(i, menus.list_kinds.len - 1)]);
            b.pop(.list).hide(b.now);
        },
        .align_item => {
            actions.setAlign(s, @enumFromInt(@as(u8, @intCast(@min(i, 3)))));
            b.pop(.align_).hide(b.now);
        },
        .layer_item => {
            const orders = [_]ops.Order{ .front, .forward, .backward, .back };
            actions.order(s, orders[@min(i, 3)]);
        },
        .side => b.side = @intCast(@min(i, 4)),
        .style => popovers.setStyle(s, b, i),
        .bw_minus => popovers.stepWidth(s, b, -1),
        .bw_plus => popovers.stepWidth(s, b, 1),
        .svg_sw_minus => popovers.stepSvgStroke(s, b, -1),
        .svg_sw_plus => popovers.stepSvgStroke(s, b, 1),
        .rad_split => b.rad_split = !b.rad_split,
        .rad_slider => {
            p.drag = .slider;
            dragTo(s, b, x, y, false);
        },
        .tab_solid => if (p.mode != .solid) {
            p.mode = .solid;
            p.editing_stop = null;
            p.style_pop.hide(b.now);
            picker.apply(s, b);
        },
        .tab_grad => if (p.mode != .gradient) {
            p.mode = .gradient;
            if (p.grad.count < 2) p.grad = model.Gradient.two(color.solid(p.current()), color.companion(p.current()), 90);
            grad.applyGradient(s, b);
        },
        .sv => {
            p.drag = .sv;
            dragTo(s, b, x, y, false);
        },
        .hue => {
            p.drag = .hue;
            dragTo(s, b, x, y, false);
        },
        .alpha => {
            p.drag = .alpha;
            dragTo(s, b, x, y, false);
        },
        .eyedrop => p.eyedrop = !p.eyedrop,
        .recent => {
            var list: [st.max_recent]u32 = undefined;
            const n = picker.recentList(s, b, &list);
            if (i < n) picker.pick(s, b, list[i]);
        },
        .grad_style => if (p.style_pop.open) p.style_pop.hide(b.now) else p.style_pop.show(b.now, false),
        .grad_style_item => {
            p.grad.kind = if (i == 1) .radial else .linear;
            p.style_pop.hide(b.now);
            grad.applyGradient(s, b);
        },
        .angle => {
            p.drag = .angle;
            p.angle_x = x;
            p.angle_v = p.grad.angle;
        },
        .grad_bar => {
            const box = grad.barBox(b);
            grad.addStopAt(p, (x - box[0]) / box[2]);
            p.drag = .thumb;
            p.drag_stop = p.active_stop;
            grad.applyGradient(s, b);
        },
        .grad_thumb => {
            p.active_stop = i;
            p.drag = .thumb;
            p.drag_stop = i;
        },
        .add_stop => {
            grad.addStopGap(p);
            grad.applyGradient(s, b);
        },
        .stop_swatch => openStop(b, i),
        .stop_del => {
            grad.removeStop(p, i);
            grad.applyGradient(s, b);
        },
        .stop_done => p.editing_stop = null,
        else => {},
    }
}

pub fn pointer(s: *SlidesState, b: *BarState, kind: ui.TextPointerKind, x: f32, y: f32, shift: bool) bool {
    b.mouse = .{ x, y };
    switch (kind) {
        .down => return down(s, b, x, y),
        .drag => {
            if (b.press == 0) return false;
            if (@abs(x - b.press_x) > 2) b.press_moved = true;
            dragTo(s, b, x, y, shift);
            return true;
        },
        .up => {
            if (b.press == 0) return false;
            const p = &b.picker;
            if (p.drag == .angle and !b.press_moved) fields.focus(s, b, hid(.angle, 0));
            release(s, b);
            return true;
        },
    }
}

/// Ends the press that started on the toolbar. A color picked by clicking or
/// dragging in the picker goes into the presentation's recent colors here.
pub fn release(s: *SlidesState, b: *BarState) void {
    const p = &b.picker;
    if (b.press != 0 and (p.drag == .sv or p.drag == .hue or p.drag == .alpha)) s.rememberColor(p.current());
    p.drag = .none;
    b.press = 0;
}

fn down(s: *SlidesState, b: *BarState, x: f32, y: f32) bool {
    tip.hide(b);
    b.press = 0;
    const hit = b.hits.top(x, y);
    if (hit == null) {
        if (b.picker.eyedrop) {
            if (sample(s, x, y)) |c| picker.pick(s, b, c);
            b.picker.eyedrop = false;
            return true;
        }
        fields.commit(s, b);
        if (b.anyOpen()) b.closeAll(b.now, null);
        return false;
    }
    const h = hit.?.id;
    if (b.field.active() and b.field.owner != h) fields.commit(s, b);
    b.press = h;
    b.press_x = x;
    b.press_moved = false;
    const id = ids.idOf(h);
    if (ids.inBar(id) and id != .font and id != .list and id != .align_ and id != .layer and id != .shape_border and id != .svg_border and id != .shape_radius and !isSwatch(id)) {
        const keep_pop = id == .size or id == .svg_size or id == .table_count or id == .link_input;
        if (!keep_pop and b.anyOpen()) b.closeAll(b.now, null);
    }
    click(s, b, h, x, y);
    s.touch();
    return true;
}

fn isSwatch(id: Id) bool {
    return switch (id) {
        .color, .svg_fill, .svg_bg, .shape_bg, .table_bg => true,
        else => false,
    };
}

pub fn wheel(b: *BarState, notches: f32) bool {
    return menus.scroll(b, notches);
}

pub fn escape(b: *BarState) bool {
    if (b.picker.style_pop.open) {
        b.picker.style_pop.hide(b.now);
        return true;
    }
    if (b.anyOpen()) {
        b.closeAll(b.now, null);
        return true;
    }
    if (b.link_mode) {
        b.link_mode = false;
        return true;
    }
    return false;
}
