const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const w = motor.win32;
const paint_mod = @import("paint.zig");
const state = @import("state.zig");
const st = @import("toolbar/state.zig");
const gfx = @import("toolbar/gfx.zig");
const icons = @import("toolbar/icons.zig");
const ids = @import("toolbar/ids.zig");
const bar = @import("toolbar/bar.zig");
const menus = @import("toolbar/menus.zig");
const popovers = @import("toolbar/popovers.zig");
const picker = @import("toolbar/picker.zig");
const tip = @import("toolbar/tip.zig");
const fields = @import("toolbar/fields.zig");
const input = @import("toolbar/input.zig");
const actions = @import("toolbar/actions.zig");
const cell_btn = @import("toolbar/cell.zig");
const SlidesState = state.SlidesState;

pub const BarState = st.BarState;
pub const Hook = st.Hook;

fn dragging(s: *SlidesState) bool {
    const d = &s.pointer.drag;
    return d.mode != .none and d.mode != .text and d.mode != .marquee and d.started;
}

fn hide(b: *BarState) void {
    b.shown = false;
    b.kind = .none;
    b.el = 0;
    b.page = 0;
    b.slide = .{};
    b.link_mode = false;
    b.killAll();
    tip.hide(b);
}

fn refresh(s: *SlidesState, b: *BarState) void {
    const kind = bar.kindOf(s);
    if (kind == .none or dragging(s)) return hide(b);
    const el: u32 = if (kind == .slide) 0 else s.sel.items[0];
    const cell = s.editing != null and s.editing.?.cell != null;
    const was_hidden = !b.shown;
    const el_changed = el != b.el;
    const kind_changed = kind != b.kind;
    if (el_changed) {
        b.page = 0;
        b.slide = .{};
        b.link_mode = false;
        b.killAll();
        b.rad_split = false;
        b.side = actions.defaultSide(s);
        b.table_count = 1;
        b.el = el;
    }
    if (cell != b.cell) {
        b.slide = .{};
        b.cell = cell;
    }
    b.kind = kind;
    b.shown = true;
    if (was_hidden or el_changed or kind_changed) b.enter_t0 = b.now;
}

pub fn sync(s: *SlidesState) void {
    if (!s.bar.inited) return;
    s.bar.now = w.clockNow();
    refresh(s, &s.bar);
}

pub fn covers(s: *SlidesState, x: f32, y: f32) bool {
    if (!s.bar.inited or !s.bar.shown) return false;
    return s.bar.hits.top(x, y) != null;
}

pub fn cursorAt(s: *SlidesState, x: f32, y: f32) ?gpu.Cursor {
    const b = &s.bar;
    if (!b.inited or !b.shown) return null;
    const h = b.hits.top(x, y) orelse return null;
    return switch (ids.idOf(h.id)) {
        .bar, .menu, .pop, .picker => .arrow,
        .size, .svg_size, .table_count, .link_input, .font_search, .bw, .svg_sw, .rad_global, .rad_corner, .hex, .alpha_input, .stop_pos, .stop_hex => .ibeam,
        .grad_thumb => .grab,
        else => .pointer,
    };
}

pub fn paint(f: *const paint_mod.Frame) void {
    const s = f.s;
    const b = &s.bar;
    if (!b.inited) return;
    b.now = w.clockNow();
    refresh(s, b);
    const m = f.rr.getMouse();
    const inside = m.x >= f.clip.x0 and m.y >= f.clip.y0 and m.x <= f.clip.x1 and m.y <= f.clip.y1;
    b.mouse = .{ (m.x - f.clip.x0) / f.k, (m.y - f.clip.y0) / f.k };
    b.hover = if (inside and b.shown) if (b.hits.top(b.mouse[0], b.mouse[1])) |h| h.id else 0 else 0;
    b.hits.n = 0;
    if (!b.shown) return;
    var cache = icons.Cache{ .a = s.painter.a, .pool = &s.painter.pool };
    var g = gfx.G{
        .rr = f.rr,
        .ts = f.ts,
        .cache = &cache,
        .hits = &b.hits,
        .x0 = f.clip.x0,
        .y0 = f.clip.y0,
        .k = f.k,
        .clip = f.clip,
        .now = b.now,
        .mouse = b.mouse,
    };
    cell_btn.paint(&g, s, b);
    _ = bar.paint(&g, s, b);
    popovers.paint(&g, s, b);
    menus.paint(&g, s, b);
    picker.paint(&g, s, b);
    tip.update(&g, b);
    tip.paint(&g, b);
}

const press_window_ns: i64 = 250 * std.time.ns_per_ms;

pub fn pointer(s: *SlidesState, kind: ui.TextPointerKind, x: f32, y: f32, shift: bool) bool {
    if (!s.bar.inited) return false;
    s.bar.now = w.clockNow();
    // The background picker's eyedropper samples a color from the slide.
    if (kind == .down and s.bgbar.inited and s.bgbar.picker.eyedrop) {
        if (input.sample(s, x, y)) |c| picker.pick(s, &s.bgbar, c);
        s.bgbar.picker.eyedrop = false;
        s.frame.background.keep = true;
        s.touch();
        return true;
    }
    // So does the QR menu's.
    if (kind == .down and s.qrbar.inited and s.qrbar.picker.eyedrop) {
        if (input.sample(s, x, y)) |c| picker.pick(s, &s.qrbar, c);
        s.qrbar.picker.eyedrop = false;
        s.frame.qr.keep = true;
        s.touch();
        return true;
    }
    if (kind == .down) s.bar.own_press_ns = s.bar.now;
    if (!s.bar.shown) return false;
    const used = input.pointer(s, &s.bar, kind, x, y, shift);
    if (used) s.touch();
    return used;
}

pub fn key(s: *SlidesState, k: motor.window.KeyEvent) bool {
    if (!s.bar.inited) return false;
    const b = &s.bar;
    b.now = w.clockNow();
    tip.hide(b);
    const bg = &s.bgbar;
    if (bg.inited and bg.field.active()) {
        bg.now = b.now;
        if (fields.key(s, bg, k)) {
            s.touch();
            return true;
        }
    }
    if (k.vk == w.VK_ESCAPE and bg.inited and input.escape(bg)) {
        s.touch();
        return true;
    }
    const qb = &s.qrbar;
    if (qb.inited and qb.field.active()) {
        qb.now = b.now;
        if (fields.key(s, qb, k)) {
            s.touch();
            return true;
        }
    }
    if (k.vk == w.VK_ESCAPE and qb.inited and input.escape(qb)) {
        s.touch();
        return true;
    }
    if (fields.key(s, b, k)) {
        s.touch();
        return true;
    }
    if (k.vk == w.VK_ESCAPE and input.escape(b)) {
        s.touch();
        return true;
    }
    return false;
}

pub fn char(s: *SlidesState, cp: u21) bool {
    if (!s.bar.inited) return false;
    s.bar.now = w.clockNow();
    if (s.bgbar.inited and s.bgbar.field.active()) {
        s.bgbar.now = s.bar.now;
        if (fields.char(s, &s.bgbar, cp)) {
            s.touch();
            return true;
        }
    }
    if (s.qrbar.inited and s.qrbar.field.active()) {
        s.qrbar.now = s.bar.now;
        if (fields.char(s, &s.qrbar, cp)) {
            s.touch();
            return true;
        }
    }
    if (!fields.char(s, &s.bar, cp)) return false;
    s.touch();
    return true;
}

pub fn wheel(s: *SlidesState, notches: f32) bool {
    if (!s.bar.inited or !s.bar.shown) return false;
    if (!input.wheel(&s.bar, notches)) return false;
    s.touch();
    return true;
}

pub fn blur(s: *SlidesState) void {
    if (!s.bar.inited) return;
    input.release(s, &s.bar);
    fields.commit(s, &s.bar);
    if (s.bgbar.inited) fields.commit(s, &s.bgbar);
    if (s.qrbar.inited) fields.commit(s, &s.qrbar);
    tip.hide(&s.bar);
}

pub fn closeMenus(s: *SlidesState) bool {
    if (!s.bar.inited) return false;
    const b = &s.bar;
    b.now = w.clockNow();
    if (!b.anyOpen()) return false;
    // The stage's click comes from the same press when it started on the
    // toolbar (it fires on release, before the toolbar sees the release), so a
    // long press or a drag in the color picker must not close the picker.
    if (b.press != 0) return false;
    if (b.own_press_ns != 0 and b.now - b.own_press_ns < press_window_ns) {
        b.own_press_ns = 0;
        return false;
    }
    b.closeAll(b.now, null);
    s.touch();
    return true;
}

test {
    _ = @import("toolbar/color.zig");
    _ = @import("toolbar/anim.zig");
    _ = @import("toolbar/gfx.zig");
    _ = @import("toolbar/ids.zig");
    _ = @import("toolbar/field.zig");
    _ = @import("toolbar/state.zig");
    _ = @import("toolbar/widgets.zig");
    _ = @import("toolbar/bar.zig");
    _ = @import("toolbar/menus.zig");
    _ = @import("toolbar/popovers.zig");
    _ = @import("toolbar/picker_grad.zig");
    _ = @import("toolbar/picker.zig");
    _ = @import("toolbar/fields.zig");
    _ = @import("toolbar/icons.zig");
    _ = @import("toolbar/cell.zig");
    _ = @import("toolbar/fit.zig");
    _ = @import("toolbar/tip.zig");
}

test "a drag in the color picker keeps it open and adds the color to the recent colors" {
    const a = std.testing.allocator;
    var s: SlidesState = .{ .a = a };
    s.doc = motor.deck.model.Deck.init(a);
    defer s.doc.deinit();
    try s.bar.init(a);
    const b = &s.bar;
    b.shown = true;
    b.picker.pop.show(0, false);
    // A press in the color square, held longer than a click.
    b.press = ids.hid(.sv, 0);
    b.own_press_ns = 0;
    b.picker.drag = .sv;
    b.picker.hsv = .{ .h = 0, .s = 1, .v = 1 };
    b.picker.alpha = 1;
    // On release the stage's click comes first, then the toolbar's release.
    try std.testing.expect(!closeMenus(&s));
    try std.testing.expect(b.picker.pop.open);
    try std.testing.expect(pointer(&s, .up, 10, 10, false));
    try std.testing.expectEqualSlices(u32, &.{0xFFFF0000}, s.doc.recent_colors.slice());
    // With nothing pressed, a click on the stage still closes the picker.
    try std.testing.expect(closeMenus(&s));
    try std.testing.expect(!b.picker.pop.open);
}
