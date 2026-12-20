//! The slide background, from the Fondo button in the top bar: the button
//! shows the background icon and a small circle of the slide's color, and
//! drops down the same color picker the element bar uses (color or
//! gradient, square, hue, alpha, hex, eyedropper, recent colors), plus a
//! picture from the PC and "use on all slides". The picker is drawn in a
//! canvas of its own over the window, right under the button.

const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const model = motor.deck.model;
const w32 = motor.win32;
const kit = @import("../kit.zig");
const anchor = @import("anchor.zig");
const gfx = @import("../toolbar/gfx.zig");
const icons = @import("../toolbar/icons.zig");
const theme = @import("../toolbar/theme.zig");
const ids = @import("../toolbar/ids.zig");
const picker = @import("../toolbar/picker.zig");
const tb_input = @import("../toolbar/input.zig");
const actions = @import("../toolbar/actions.zig");
const wd = @import("../toolbar/widgets.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

/// Room around the picker inside its canvas, for the menu's shadow.
pub const margin: f32 = 18;
const extra_gap: f32 = 8;
const extra_pad: f32 = 8;
const extra_btn_h: f32 = 34;
pub const extra_h: f32 = extra_btn_h + 2 * extra_pad;
pub const canvas_w: f32 = picker.width + 2 * margin;

pub const Background = struct {
    /// The picker is open (the Fondo button shows as on).
    open: ui.Store(bool) = undefined,
    /// The canvas is in the layout (open, or still closing).
    shown: ui.Store(bool) = undefined,
    canvas_h: ui.Store(f32) = undefined,
    swatch: ui.Store(ui.Motion) = undefined,
    anchor: anchor.Anchor = .{},
    keep: bool = false,
    /// A press in the picker is under way: the stage's click for it comes
    /// before the canvas sees the release and must not close the picker.
    pressing: bool = false,
    last_color: u32 = 0,
    last_h: f32 = 0,
    inited: bool = false,

    pub fn init(self: *Background, a: std.mem.Allocator) void {
        self.* = .{ .inited = true };
        self.open = ui.Store(bool).init(a, false);
        self.shown = ui.Store(bool).init(a, false);
        self.canvas_h = ui.Store(f32).init(a, 200);
        self.swatch = ui.Store(ui.Motion).init(a, .{ .bg = ui.rgba(0xFFFFFFFF) });
        self.anchor.init(a);
        self.anchor.inset = margin;
    }

    pub fn deinit(self: *Background) void {
        if (!self.inited) return;
        self.anchor.deinit();
        self.swatch.deinit();
        self.canvas_h.deinit();
        self.shown.deinit();
        self.open.deinit();
        self.inited = false;
    }
};

fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

/// The color the circle beside the icon shows: the slide's color, the first
/// color of a gradient, white for a picture or no slide.
pub fn swatchColor(fill: model.Fill) u32 {
    const c: u32 = switch (fill) {
        .none => 0xFFFFFFFF,
        .solid => |v| v,
        .gradient => |g| if (g.count > 0) g.stops[0].color else 0xFFFFFFFF,
    };
    return 0xFF000000 | (c & 0xFFFFFF);
}

pub fn button(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const bg = &s.frame.background;
    const ic = try ui.svg(a, kit.svg_background);
    _ = ic.w(ui.px(17)).h(ui.px(17)).relative();
    const dot = try ui.div(a);
    _ = dot.relative().w(ui.px(14)).h(ui.px(14)).flexShrink(0).rounded(999).border(1.5, 0xCCE8F4FA).with(.{ .pointer = false });
    try ui.motionStore(a, dot, &bg.swatch);
    const inner = try ui.div(a);
    _ = inner.flex().itemsCenter().gap(7).relative().children(&.{ ic, dot });
    const b = try kit.pillButton(a, inner, &bg.open, true);
    _ = kit.act(b, onToggle, s);
    if (s.canvas) |c| _ = b.focusTo(c);
    bg.anchor.button = b;
    return kit.tipBelow(a, s, b, "Fondo de la diapositiva", &bg.open);
}

pub fn build(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const bg = &s.frame.background;
    const canvas = try ui.canvas(a);
    _ = canvas.w(ui.px(canvas_w)).flexShrink(0)
        .paintCanvasText(paintPicker, s, true)
        .cursorAt(cursorAt, s)
        .textSink(.{ .on_input = onInput, .on_pointer = onPointer, .on_wheel = onWheel, .on_focus = onFocus, .ctx = s });
    if (s.canvas) |c| _ = canvas.focusTo(c);
    try ui.heightStore(a, canvas, &bg.canvas_h);
    const wrap = try ui.div(a);
    _ = wrap.absolute().left(0).top(0).z(30).flex().passThrough().children(&.{canvas});
    try ui.displayStore(a, wrap, &bg.shown, .flex, .none);
    try bg.anchor.bindMenu(a, wrap);
    return wrap;
}

/// Opens the picker under the Fondo button, or closes it.
pub fn toggle(s: *SlidesState) void {
    const bg = &s.frame.background;
    const b = &s.bgbar;
    if (!bg.inited or !b.inited or s.slide() == null) return;
    b.now = w32.clockNow();
    bg.keep = true;
    s.frame.insert.shapes_open.set(false);
    s.frame.export_menu.open.set(false);
    s.frame.layers.open.set(false);
    s.bg_open = false;
    b.picker.origin = .{ margin, margin };
    picker.open(s, b, ids.hid(.slide_bg, 0));
    tick(s);
    s.touch();
}

fn onToggle(ctx: ?*anyopaque) void {
    toggle(of(ctx));
}

/// For the stage's click outside: closes the picker.
pub fn close(s: *SlidesState) bool {
    const bg = &s.frame.background;
    const b = &s.bgbar;
    if (!bg.inited or !b.inited) return false;
    if (bg.keep) {
        bg.keep = false;
        return false;
    }
    if (bg.pressing) return false;
    if (!b.picker.pop.open) return false;
    b.now = w32.clockNow();
    b.closeAll(b.now, null);
    return true;
}

fn totalH(s: *SlidesState) f32 {
    return margin + picker.height(s, &s.bgbar) + extra_gap + extra_h + margin;
}

/// Every frame: the picker's place, size and the circle's color.
pub fn tick(s: *SlidesState) void {
    const bg = &s.frame.background;
    const b = &s.bgbar;
    if (!bg.inited or !b.inited) return;
    const now = w32.clockNow();
    const vis = b.picker.pop.visible(now);
    if (bg.shown.get() != vis) bg.shown.set(vis);
    if (bg.open.get() != b.picker.pop.open) bg.open.set(b.picker.pop.open);
    if (vis) {
        const h = @round(totalH(s));
        if (h != bg.last_h) {
            bg.last_h = h;
            bg.canvas_h.set(h);
        }
    }
    const c = swatchColor(actions.slideFill(s));
    if (c != bg.last_color) {
        bg.last_color = c;
        bg.swatch.set(.{ .bg = ui.rgba(c) });
    }
    bg.anchor.tick();
}

fn onFocus(_: bool, _: ?*anyopaque) void {}

fn onInput(_: motor.window.InputEvent, _: ?*anyopaque) void {}

fn onWheel(_: f32, _: ?*anyopaque) void {}

fn cursorAt(x: f32, y: f32, ctx: ?*anyopaque) gpu.Cursor {
    const s = of(ctx);
    const h = s.bgbar.hits.top(x, y) orelse return .arrow;
    return switch (ids.idOf(h.id)) {
        .picker, .pop, .menu, .bar => .arrow,
        .hex, .alpha_input, .stop_pos, .stop_hex, .angle => .ibeam,
        .grad_thumb => .grab,
        else => .pointer,
    };
}

fn onPointer(kind: ui.TextPointerKind, x: f32, y: f32, shift: bool, _: u8, ctx: ?*anyopaque) void {
    const s = of(ctx);
    const bg = &s.frame.background;
    const b = &s.bgbar;
    b.now = w32.clockNow();
    if (kind == .down) {
        bg.pressing = true;
        bg.keep = false;
    }
    _ = tb_input.pointer(s, b, kind, x, y, shift);
    if (kind == .up) bg.pressing = false;
    s.touch();
}

fn paintPicker(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, w: f32, h: f32, k: f32, ctx: ?*anyopaque) void {
    const s: *SlidesState = @ptrCast(@alignCast(ctx.?));
    if (!s.inited or !(w > 0 and h > 0 and k > 0)) return;
    const b = &s.bgbar;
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
    // Picture and "all slides" in a small card under the picker, on the
    // picker's own opening motion.
    const ph = picker.height(s, b);
    const cx = margin;
    const cy = margin + ph + extra_gap;
    const saved = g.xf;
    defer g.xf = saved;
    _ = g.push(p.pop.fx(b.now), cx + picker.width / 2, margin);
    wd.menuShell(&g, cx, cy, picker.width, extra_h, 12, theme.shadow_pop);
    g.hit(ids.hid(.picker, 1), cx, cy, picker.width, extra_h);
    const bw = (picker.width - 2 * extra_pad - 6) / 2;
    extra(&g, b, ids.hid(.slide_image, 0), .photo, "Imagen", cx + extra_pad, cy + extra_pad, bw, actions.slideImage(s));
    extra(&g, b, ids.hid(.slide_all, 0), .stack, "A todas", cx + extra_pad + bw + 6, cy + extra_pad, bw, false);
}

fn extra(g: *gfx.G, b: *const @import("../toolbar/state.zig").BarState, h: u32, ic: icons.Icon, label: []const u8, x: f32, y: f32, w: f32, active: bool) void {
    const hov = wd.hovered(b, h);
    const fill: u32 = if (active) theme.active else if (hov) theme.hover else theme.raised;
    g.frame(x, y, w, extra_btn_h, 9, fill, if (hov or active) theme.fgA(36) else theme.fgA(14), 1);
    const tw = g.textW(label, 12.5, 700);
    const total = 18 + 7 + tw;
    const lx = x + (w - total) / 2;
    const c = if (hov or active) theme.fg else theme.text_dim;
    g.icon(ic, lx, y + (extra_btn_h - 18) / 2, 18, c);
    g.text(label, lx + 25, y + extra_btn_h / 2, 12.5, 700, c);
    g.hit(h, x, y, w, extra_btn_h);
}

test "the Fondo circle shows the slide's color, opaque" {
    try std.testing.expectEqual(@as(u32, 0xFFFFFFFF), swatchColor(.none));
    try std.testing.expectEqual(@as(u32, 0xFF0F172A), swatchColor(.{ .solid = 0x800F172A }));
    try std.testing.expectEqual(@as(u32, 0xFF0066FF), swatchColor(.{ .gradient = model.Gradient.two(0xFF0066FF, 0xFF8A2BE2, 90) }));
}
