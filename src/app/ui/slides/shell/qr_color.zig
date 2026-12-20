//! The QR menu's color picker: the same picker the element bar and the
//! slide background use (color or gradient, square, hue, alpha, hex,
//! eyedropper, recent colors), with its own state (`s.qrbar`), drawn in a
//! canvas of its own beside the QR menu. It edits the QR's module color
//! (a gradient too), background and eye colors (see `qr.zig`).

const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const w32 = motor.win32;
const gfx = @import("../toolbar/gfx.zig");
const icons = @import("../toolbar/icons.zig");
const ids = @import("../toolbar/ids.zig");
const picker = @import("../toolbar/picker.zig");
const tb_input = @import("../toolbar/input.zig");
const tb_state = @import("../toolbar/state.zig");
const background = @import("background.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

const margin = background.margin;
const canvas_w = background.canvas_w;
const gap: f32 = 10;

pub const QrColor = struct {
    shown: ui.Store(bool) = undefined,
    canvas_h: ui.Store(f32) = undefined,
    motion: ui.Store(ui.Motion) = undefined,
    area: ?*ui.Element = null,
    wrap: ?*ui.Element = null,
    pressing: bool = false,
    last_h: f32 = 0,
    x: f32 = -1,
    y: f32 = -1,
    inited: bool = false,

    pub fn init(self: *QrColor, a: std.mem.Allocator) void {
        self.* = .{ .inited = true };
        self.shown = ui.Store(bool).init(a, false);
        self.canvas_h = ui.Store(f32).init(a, 200);
        self.motion = ui.Store(ui.Motion).init(a, .{ .move = true });
    }

    pub fn deinit(self: *QrColor) void {
        if (!self.inited) return;
        self.motion.deinit();
        self.canvas_h.deinit();
        self.shown.deinit();
        self.inited = false;
    }
};

fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

fn idFor(t: tb_state.Target) ids.Id {
    return switch (t) {
        .qr_bg => .qr_bg,
        .qr_frame => .qr_frame,
        .qr_ball => .qr_ball,
        else => .qr_body,
    };
}

pub fn build(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const qc = &s.frame.qr_color;
    const canvas = try ui.canvas(a);
    _ = canvas.w(ui.px(canvas_w)).flexShrink(0)
        .paintCanvasText(paintPicker, s, true)
        .cursorAt(cursorAt, s)
        .textSink(.{ .on_input = onInput, .on_pointer = onPointer, .on_wheel = onWheel, .on_focus = onFocus, .ctx = s });
    if (s.canvas) |c| _ = canvas.focusTo(c);
    try ui.heightStore(a, canvas, &qc.canvas_h);
    const wrap = try ui.div(a);
    _ = wrap.absolute().left(0).top(0).z(31).flex().passThrough().children(&.{canvas});
    _ = wrap.on_click_fn(onPress, s);
    try ui.displayStore(a, wrap, &qc.shown, .flex, .none);
    try ui.motionStore(a, wrap, &qc.motion);
    qc.wrap = wrap;
    return wrap;
}

fn onPress(ctx: ?*anyopaque) void {
    of(ctx).frame.qr.keep = true;
}

/// Opens the picker on one of the QR's colors, or closes it when that
/// color's picker is already open.
pub fn toggle(s: *SlidesState, t: tb_state.Target) void {
    const b = &s.qrbar;
    if (!b.inited) return;
    b.now = w32.clockNow();
    b.picker.origin = .{ margin, margin };
    picker.open(s, b, ids.hid(idFor(t), 0));
    tick(s);
    s.touch();
}

/// Closes the picker (the QR menu closed).
pub fn hide(s: *SlidesState) void {
    const b = &s.qrbar;
    if (!b.inited or !b.picker.pop.open) return;
    b.now = w32.clockNow();
    b.closeAll(b.now, null);
}

/// For the stage's click outside: closes the picker with the menu.
pub fn close(s: *SlidesState) bool {
    const qc = &s.frame.qr_color;
    if (!qc.inited or qc.pressing) return false;
    if (s.frame.qr.open.get()) return false;
    const was = s.qrbar.inited and s.qrbar.picker.pop.open;
    hide(s);
    return was;
}

/// Every frame: closes with the menu, and keeps its size and its place
/// beside the menu (right of it, or left when the right has no room),
/// bottom-aligned with it.
pub fn tick(s: *SlidesState) void {
    const qc = &s.frame.qr_color;
    const b = &s.qrbar;
    if (!qc.inited or !b.inited) return;
    if (!s.frame.qr.open.get()) hide(s);
    const now = w32.clockNow();
    const vis = b.picker.pop.visible(now);
    if (qc.shown.get() != vis) qc.shown.set(vis);
    if (!vis) return;
    const h = @round(margin + picker.height(s, b) + margin);
    if (h != qc.last_h) {
        qc.last_h = h;
        qc.canvas_h.set(h);
    }
    const area = s.frame.qr.anchor.area orelse return;
    const menu = s.frame.qr.anchor.menu orelse return;
    const ar = area.node.getRect();
    const mr = menu.node.getRect();
    if (ar.w <= 0 or mr.w <= 0) return;
    var x = mr.x - ar.x + mr.w + gap - margin;
    if (x + canvas_w - margin > ar.w) x = mr.x - ar.x - gap - canvas_w + margin;
    x = @max(x, -margin);
    var y = mr.y - ar.y + mr.h - h + margin;
    y = @max(y, -margin);
    x = @round(x * 2) / 2;
    y = @round(y * 2) / 2;
    if (x == qc.x and y == qc.y) return;
    qc.x = x;
    qc.y = y;
    qc.motion.set(.{ .move = true, .x = x, .y = y });
}

fn onFocus(_: bool, _: ?*anyopaque) void {}

fn onInput(_: motor.window.InputEvent, _: ?*anyopaque) void {}

fn onWheel(_: f32, _: ?*anyopaque) void {}

fn cursorAt(x: f32, y: f32, ctx: ?*anyopaque) gpu.Cursor {
    const s = of(ctx);
    const h = s.qrbar.hits.top(x, y) orelse return .arrow;
    return switch (ids.idOf(h.id)) {
        .picker, .pop, .menu, .bar => .arrow,
        .hex, .alpha_input, .stop_pos, .stop_hex, .angle => .ibeam,
        .grad_thumb => .grab,
        else => .pointer,
    };
}

fn onPointer(kind: ui.TextPointerKind, x: f32, y: f32, shift: bool, _: u8, ctx: ?*anyopaque) void {
    const s = of(ctx);
    const qc = &s.frame.qr_color;
    const b = &s.qrbar;
    b.now = w32.clockNow();
    if (kind == .down) {
        qc.pressing = true;
        s.frame.qr.keep = true;
    }
    _ = tb_input.pointer(s, b, kind, x, y, shift);
    if (kind == .up) qc.pressing = false;
    s.touch();
}

fn paintPicker(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, w: f32, h: f32, k: f32, ctx: ?*anyopaque) void {
    const s: *SlidesState = @ptrCast(@alignCast(ctx.?));
    if (!s.inited or !(w > 0 and h > 0 and k > 0)) return;
    const b = &s.qrbar;
    if (!b.inited) return;
    b.now = w32.clockNow();
    s.ts = ts;
    const m = rr.getMouse();
    const inside = m.x >= x and m.y >= y and m.x <= x + w and m.y <= y + h;
    b.mouse = .{ (m.x - x) / k, (m.y - y) / k };
    b.hover = if (inside) if (b.hits.top(b.mouse[0], b.mouse[1])) |hh| hh.id else 0 else 0;
    b.hits.n = 0;
    const p = &b.picker;
    if (!p.pop.visible(b.now)) return;
    var cache = icons.Cache{ .a = s.painter.a, .pool = &s.painter.pool };
    var g = gfx.G{
        .rr = rr,
        .ts = ts,
        .cache = &cache,
        .hits = &b.hits,
        .x0 = x,
        .y0 = y,
        .k = k,
        .clip = .{ .x0 = x, .y0 = y, .x1 = x + w, .y1 = y + h },
        .now = b.now,
        .mouse = b.mouse,
    };
    p.origin = .{ margin, margin };
    picker.paint(&g, s, b);
}
