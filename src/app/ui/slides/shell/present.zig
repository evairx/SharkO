//! Presenting ("Play"): the deck fills the window, one slide at a time, from
//! the current slide. Each slide comes in with a short fade and a slight
//! settle. Right, Down, Space, Enter, Page Down or a click go forward; Left,
//! Up, Backspace or Page Up go back; Home and End jump. It never closes on a
//! click: only the X in the small bar (or Esc) leaves. The bar, with back,
//! the count, forward and X, shows while the mouse moves.

const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const w32 = motor.win32;
const motion = @import("../../../motion.zig");
const paint = @import("../paint.zig");
const gfx = @import("../toolbar/gfx.zig");
const icons = @import("../toolbar/icons.zig");
const theme = @import("../toolbar/theme.zig");
const topbar = @import("../../topbar.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

const enter_ms: f32 = 420;
const change_ms: f32 = 300;
/// The bar hides this long after the mouse last moved.
const idle_ms: f32 = 2200;
const bar_fade_ms: f32 = 180;
const bar_h: f32 = 40;
const bar_btn: f32 = 32;

const vk_space: u32 = 0x20;
const vk_prior: u32 = 0x21;
const vk_next: u32 = 0x22;

const id_prev: u32 = 1;
const id_next: u32 = 2;
const id_exit: u32 = 3;

pub const Present = struct {
    playing: ui.Store(bool) = undefined,
    canvas: ?*ui.Element = null,
    index: usize = 0,
    /// When the presentation started and when the slide last changed.
    start_ns: i64 = 0,
    change_ns: i64 = 0,
    moved_ns: i64 = 0,
    mouse: [2]f32 = .{ -1, -1 },
    bar_alpha: f32 = 0,
    last_ns: i64 = 0,
    hits: gfx.Hits = .{},
    count: [16]u8 = undefined,
    inited: bool = false,

    pub fn init(self: *Present, a: std.mem.Allocator) void {
        self.* = .{ .inited = true };
        self.playing = ui.Store(bool).init(a, false);
    }

    pub fn deinit(self: *Present) void {
        if (!self.inited) return;
        self.playing.deinit();
        self.inited = false;
    }
};

fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

/// Covers the whole window, above the top bar; hidden until Play.
pub fn build(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const p = &s.frame.present;
    const canvas = try ui.canvas(a);
    _ = canvas.absolute().inset(0).z(120).cursorArrow()
        .paintCanvasText(paintShow, s, true)
        .on_pointer_move_fn(onMove, s)
        .textSink(.{ .on_input = onInput, .on_pointer = onPointer, .on_wheel = onWheel, .on_focus = onFocus, .ctx = s });
    try ui.displayStore(a, canvas, &p.playing, .block, .none);
    p.canvas = canvas;
    return canvas;
}

pub fn start(s: *SlidesState) void {
    const p = &s.frame.present;
    if (!p.inited or s.doc.slides.items.len == 0) return;
    const now = w32.clockNow();
    s.frame.export_menu.open.set(false);
    s.frame.layers.open.set(false);
    s.frame.insert.shapes_open.set(false);
    s.frame.qr.open.set(false);
    if (s.editing != null) s.stopEditing();
    s.bg_open = false;
    p.index = @min(s.current, s.doc.slides.items.len - 1);
    p.start_ns = now;
    p.change_ns = now;
    p.moved_ns = now;
    p.bar_alpha = 0;
    p.playing.set(true);
    if (p.canvas) |c| ui.requestFocus(c);
    s.touch();
}

pub fn stop(s: *SlidesState) void {
    const p = &s.frame.present;
    if (!p.playing.get()) return;
    p.playing.set(false);
    s.goTo(p.index);
    if (s.canvas) |c| ui.requestFocus(c);
    s.touch();
}

fn go(s: *SlidesState, index: usize) void {
    const p = &s.frame.present;
    const n = s.doc.slides.items.len;
    if (n == 0) return stop(s);
    const i = @min(index, n - 1);
    if (i == p.index) return;
    p.index = i;
    p.change_ns = w32.clockNow();
    s.touch();
}

/// Past the last slide it stays on the last one.
fn next(s: *SlidesState) void {
    const p = &s.frame.present;
    if (p.index + 1 >= s.doc.slides.items.len) return;
    go(s, p.index + 1);
}

fn prev(s: *SlidesState) void {
    const p = &s.frame.present;
    if (p.index > 0) go(s, p.index - 1);
}

fn onFocus(_: bool, _: ?*anyopaque) void {}

fn onWheel(notches: f32, ctx: ?*anyopaque) void {
    const s = of(ctx);
    if (notches < 0) next(s) else if (notches > 0) prev(s);
}

fn onMove(x: f32, y: f32, ctx: ?*anyopaque) bool {
    const s = of(ctx);
    const p = &s.frame.present;
    if (x != p.mouse[0] or y != p.mouse[1]) p.moved_ns = w32.clockNow();
    p.mouse = .{ x, y };
    return true;
}

fn onInput(ev: motor.window.InputEvent, ctx: ?*anyopaque) void {
    const s = of(ctx);
    switch (ev) {
        .key => |k| switch (k.vk) {
            w32.VK_ESCAPE => stop(s),
            w32.VK_RIGHT, w32.VK_DOWN, w32.VK_RETURN, vk_space, vk_next, 'N' => next(s),
            w32.VK_LEFT, w32.VK_UP, w32.VK_BACK, vk_prior, 'P' => prev(s),
            w32.VK_HOME => go(s, 0),
            w32.VK_END => go(s, s.doc.slides.items.len -| 1),
            else => {},
        },
        .char, .blur => {},
    }
}

fn onPointer(kind: ui.TextPointerKind, x: f32, y: f32, _: bool, _: u8, ctx: ?*anyopaque) void {
    const s = of(ctx);
    const p = &s.frame.present;
    p.mouse = .{ x, y };
    p.moved_ns = w32.clockNow();
    if (kind != .down) return;
    if (p.bar_alpha > 0.2) {
        if (p.hits.top(x, y)) |h| {
            switch (h.id) {
                id_prev => prev(s),
                id_next => next(s),
                id_exit => stop(s),
                else => {},
            }
            return;
        }
    }
    next(s);
}

fn since(now: i64, t0: i64) f32 {
    return @floatCast(@as(f64, @floatFromInt(now - t0)) / std.time.ns_per_ms);
}

/// How the slide stands `ms` after it came in: scale and the black veil
/// still over it.
pub fn arrival(ms: f32, dur: f32) struct { scale: f32, veil: f32 } {
    const t = std.math.clamp(ms / dur, 0, 1);
    return .{
        .scale = 0.97 + 0.03 * motion.ease(.power3_out, t),
        .veil = 1 - motion.ease(.power2_out, t),
    };
}

fn paintShow(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, w: f32, h: f32, k: f32, ctx: ?*anyopaque) void {
    const s: *SlidesState = @ptrCast(@alignCast(ctx.?));
    const p = &s.frame.present;
    if (!s.inited or !p.playing.get() or !(w > 0 and h > 0 and k > 0)) return;
    const now = w32.clockNow();
    var dt: f32 = 0;
    if (p.last_ns != 0 and now > p.last_ns) dt = since(now, p.last_ns) / 1000;
    p.last_ns = now;
    const black = gfx.color(0xFF000000, 1);
    rr.rect(x, y, w, h, 0, 0, black, black);
    const n = s.doc.slides.items.len;
    if (n == 0) return;
    if (p.index >= n) p.index = n - 1;
    const first = p.change_ns == p.start_ns;
    const arr = arrival(since(now, p.change_ns), if (first) enter_ms else change_ms);
    const bw = w * arr.scale;
    const bh = h * arr.scale;
    const bx = x + (w - bw) / 2;
    const by = y + (h - bh) / 2;
    paint.thumbnail(rr, ts, s, p.index, bx, by, bw, bh, k, .{ .x0 = x, .y0 = y, .x1 = x + w, .y1 = y + h });
    if (arr.veil > 0.002) {
        const veil = gfx.color(0xFF000000, arr.veil);
        rr.rect(x, y, w, h, 0, 0, veil, veil);
    }
    paintBar(rr, ts, s, x, y, w, h, k, now, dt);
}

fn paintBar(rr: *gpu.Renderer, ts: *ui.Typesetter, s: *SlidesState, x: f32, y: f32, w: f32, h: f32, k: f32, now: i64, dt: f32) void {
    const p = &s.frame.present;
    const lw = w / k;
    const lh = h / k;
    const bar_w: f32 = 3 * bar_btn + 72 + 9 + 6 + 2 * 4;
    const bx = (lw - bar_w) / 2;
    const byy = lh - bar_h - 24;
    const over = p.mouse[0] >= bx and p.mouse[0] <= bx + bar_w and p.mouse[1] >= byy and p.mouse[1] <= byy + bar_h;
    const want: f32 = if (over or since(now, p.moved_ns) < idle_ms) 1 else 0;
    p.bar_alpha = motion.damp(p.bar_alpha, want, bar_fade_ms / 1000 / 3, dt);
    p.hits.n = 0;
    if (p.bar_alpha < 0.01) return;
    var cache = icons.Cache{ .a = s.painter.a, .pool = &s.painter.pool };
    var g = gfx.G{
        .rr = rr,
        .ts = ts,
        .cache = &cache,
        .hits = &p.hits,
        .x0 = x,
        .y0 = y,
        .k = k,
        .clip = .{ .x0 = x, .y0 = y, .x1 = x + w, .y1 = y + h },
        .now = now,
        .mouse = p.mouse,
        .xf = .{ .a = p.bar_alpha },
    };
    g.rect(bx, byy, bar_w, bar_h, bar_h / 2, topbar.pill_bg);
    var cx = bx + 4;
    const cy = byy + (bar_h - bar_btn) / 2;
    button(&g, id_prev, .chevron_left, cx, cy);
    cx += bar_btn;
    const label = std.fmt.bufPrint(&p.count, "{d} / {d}", .{ p.index + 1, s.doc.slides.items.len }) catch "";
    const tw = g.textW(label, 12, 900);
    g.text(label, cx + (72 - tw) / 2, byy + bar_h / 2, 12, 900, 0xFF000000 | topbar.icon_color);
    cx += 72;
    button(&g, id_next, .chevron_right, cx, cy);
    cx += bar_btn;
    g.rect(cx + 4, byy + (bar_h - 18) / 2, 1, 18, 0, 0xFF000000 | (topbar.divider_color & 0xFFFFFF));
    cx += 9;
    button(&g, id_exit, .x, cx, cy);
}

fn button(g: *gfx.G, id: u32, ic: icons.Icon, x: f32, y: f32) void {
    const on = g.inside(x, y, bar_btn, bar_btn);
    if (on) g.rect(x, y, bar_btn, bar_btn, bar_btn / 2, if (id == id_exit) topbar.close_hover_bg else topbar.button_hover_bg);
    const c: u32 = if (on) 0xFF000000 | topbar.icon_hover_color else 0xFF000000 | topbar.icon_color;
    g.icon(ic, x + (bar_btn - 17) / 2, y + (bar_btn - 17) / 2, 17, c);
    g.hit(id, x, y, bar_btn, bar_btn);
}

test "a slide settles in and its veil clears" {
    const a0 = arrival(0, 300);
    try std.testing.expectEqual(@as(f32, 1), a0.veil);
    try std.testing.expect(a0.scale < 1);
    const a1 = arrival(300, 300);
    try std.testing.expectEqual(@as(f32, 0), a1.veil);
    try std.testing.expectEqual(@as(f32, 1), a1.scale);
}
