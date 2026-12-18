const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const theme = @import("theme.zig");
const gfx = @import("gfx.zig");
const anim = @import("anim.zig");
const st = @import("state.zig");
const icons = @import("icons.zig");

const G = gfx.G;
const Icon = icons.Icon;
const BarState = st.BarState;

pub fn hovered(b: *const BarState, h: u32) bool {
    return b.hover == h and h != 0;
}

pub fn iconBtn(g: *G, b: *const BarState, h: u32, ic: Icon, x: f32, y: f32, w: f32, bh: f32, active: bool, size: f32) void {
    const hov = hovered(b, h);
    if (hov) g.rect(x, y, w, bh, theme.btn_radius, theme.raised);
    const c = if (hov or active) theme.fg else theme.muted;
    g.icon(ic, x + (w - size) / 2, y + (bh - size) / 2, size, c);
    g.hit(h, x, y, w, bh);
}

pub fn tile(g: *G, b: *const BarState, h: u32, ic: Icon, x: f32, y: f32, w: f32, th: f32, active: bool, size: f32, tone: u32) void {
    const hov = hovered(b, h);
    const border = if (active) theme.fgA(45) else if (hov) theme.fgA(28) else theme.fgA(12);
    g.frame(x, y, w, th, 7, if (active) theme.active else theme.raised, border, 1);
    const c = if (hov or active) theme.fg else tone;
    g.icon(ic, x + (w - size) / 2, y + (th - size) / 2, size, c);
    g.hit(h, x, y, w, th);
}

pub fn fillDisc(g: *G, cx: f32, cy: f32, r: f32, fill: model.Fill) void {
    switch (fill) {
        .none => {},
        .solid => |c| g.circle(cx, cy, r, c),
        .gradient => |gr| {
            const stops = gr.used();
            if (stops.len == 0) return;
            if (stops.len == 1) return g.circle(cx, cy, r, stops[0].color);
            g.linear(cx - r, cy - r, 2 * r, 2 * r, .{ r, r, r, r }, stops[0].color, stops[stops.len - 1].color, if (gr.kind == .radial) 135 else gr.angle);
        },
    }
}

pub fn swatch(g: *G, b: *const BarState, h: u32, x: f32, cy: f32, size: f32, fill: model.Fill) void {
    const k = hoverScale(b, h);
    const r = size / 2;
    const cx = x + r;
    const prev = g.push(.{ .scale = k }, cx, cy);
    defer g.pop(prev);
    g.checker(cx - r, cy - r, size, size, r, 8);
    fillDisc(g, cx, cy, r, fill);
    g.disc(cx, cy, r, 0, if (hovered(b, h)) theme.fg else theme.fgA(78), 1.5);
    g.hit(h, cx - r, cy - r, size, size);
}

pub fn hoverScale(b: *const BarState, h: u32) f32 {
    return if (hovered(b, h)) 1.08 else 1;
}

pub fn caret(g: *G, b: *const BarState, x: f32, cy: f32, size: f32) void {
    const ms = anim.elapsed(b.now, b.field.t0);
    if (@mod(@floor(ms / 530), 2) == 1) return;
    const hh = size * 0.62;
    g.rect(x, cy - hh, 1, 2 * hh, 0, theme.fg);
}

pub const Align = enum { left, center, right };

pub fn fieldText(g: *G, b: *const BarState, owner: u32, value: []const u8, x: f32, w: f32, cy: f32, size: f32, weight: u16, c: u32, al: Align, placeholder: []const u8) void {
    const focused = b.field.is(owner);
    const shown = if (focused) b.field.text() else value;
    const tw = g.textW(shown, size, weight);
    const tx = switch (al) {
        .left => x,
        .center => x + (w - tw) / 2,
        .right => x + w - tw,
    };
    if (focused and b.field.all and shown.len > 0) {
        g.rect(tx - 1, cy - size * 0.7, tw + 2, size * 1.4, 2, theme.withAlpha(theme.accent, 0.55));
    }
    if (shown.len == 0 and placeholder.len > 0) {
        const pw = g.textW(placeholder, size, 400);
        const px = switch (al) {
            .left => x,
            .center => x + (w - pw) / 2,
            .right => x + w - pw,
        };
        g.text(placeholder, px, cy, size, 400, theme.subtle);
    } else g.text(shown, tx, cy, size, weight, c);
    if (focused and !b.field.all) {
        const before = g.textW(shown[0..@min(b.field.caret, shown.len)], size, weight);
        caret(g, b, tx + before, cy, size);
    }
}

pub fn numField(g: *G, b: *const BarState, minus: u32, input: u32, plus: u32, value: []const u8, x: f32, y: f32) f32 {
    iconBtn(g, b, minus, .minus, x, y, theme.step_w, theme.btn, false, theme.icon_size);
    const ix = x + theme.step_w;
    const hov = hovered(b, input) or b.field.is(input);
    if (hov) g.rect(ix, y, theme.num_w, theme.btn, theme.btn_radius, theme.raised);
    fieldText(g, b, input, value, ix, theme.num_w, y + theme.btn / 2, 12.5, 700, theme.fg, .center, "");
    g.hit(input, ix, y, theme.num_w, theme.btn);
    iconBtn(g, b, plus, .plus, ix + theme.num_w, y, theme.step_w, theme.btn, false, theme.icon_size);
    return 2 * theme.step_w + theme.num_w;
}

pub fn fieldIcon(g: *G, ic: Icon, x: f32, y: f32) void {
    g.icon(ic, x + 2, y + (theme.btn - theme.icon_size) / 2, theme.icon_size, theme.muted);
}

pub fn sep(g: *G, x: f32, y: f32) void {
    g.rect(x + 1, y + (theme.btn - 18) / 2, 1, 18, 0, theme.fgA(16));
}

pub fn menuShell(g: *G, x: f32, y: f32, w: f32, h: f32, r: f32, sh: theme.Shadow) void {
    g.shadow(x, y, w, h, r, sh);
    g.rect(x, y, w, h, r, theme.surface);
}

pub fn fmtInt(buf: []u8, v: f32) []const u8 {
    return std.fmt.bufPrint(buf, "{d}", .{@as(i64, @intFromFloat(@round(v)))}) catch "";
}

pub fn fmtNum(buf: []u8, v: f32) []const u8 {
    const r = @round(v * 10) / 10;
    if (@abs(r - @round(r)) < 0.001) return fmtInt(buf, r);
    return std.fmt.bufPrint(buf, "{d:.1}", .{r}) catch "";
}

test "number formatting drops trailing zeros" {
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("84", fmtNum(&buf, 84));
    try std.testing.expectEqualStrings("1.5", fmtNum(&buf, 1.5));
}
