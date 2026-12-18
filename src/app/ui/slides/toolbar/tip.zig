const std = @import("std");
const theme = @import("theme.zig");
const gfx = @import("gfx.zig");
const anim = @import("anim.zig");
const ids = @import("ids.zig");
const st = @import("state.zig");

const G = gfx.G;
const BarState = st.BarState;

const delay_ms: f32 = 1000;
const fade_ms: f32 = 140;
const move_ms: f32 = 180;
const size: f32 = 12.5;
const h: f32 = 12 + size * 1.25;

pub fn hide(b: *BarState) void {
    b.tip.shown = false;
    b.tip.target = 0;
    b.tip.since = 0;
}

fn dropdownFor(b: *const BarState, id: ids.Id) bool {
    return switch (id) {
        .font => b.isOpen(.font),
        .list => b.isOpen(.list),
        .align_ => b.isOpen(.align_),
        .layer => b.isOpen(.layer),
        .shape_radius => b.isOpen(.radius),
        .shape_border, .svg_border => b.isOpen(.border),
        .color, .svg_fill, .svg_bg, .shape_bg, .table_bg, .border_color => b.picker.pop.open and ids.idOf(b.picker.trigger) == id,
        else => false,
    };
}

pub fn update(g: *G, b: *BarState, view_w: f32) void {
    const t = &b.tip;
    const hov = b.hover;
    const id = ids.idOf(hov);
    const label = if (hov != 0 and b.press == 0) ids.tip(id, ids.indexOf(hov)) else null;
    if (label == null or dropdownFor(b, id)) {
        if (t.target != 0 or t.shown) hide(b);
        return;
    }
    if (hov != t.target) {
        if (t.shown) {
            t.from_x = t.x;
            t.from_y = t.y;
            t.move_t0 = b.now;
        } else {
            t.since = b.now;
            t.move_t0 = 0;
        }
        t.target = hov;
        t.text = label.?;
    }
    const hit = b.hits.find(hov) orelse return;
    const tw = g.textW(t.text, size, 400) + 22;
    const in_bar = ids.inBar(id);
    const top = if (in_bar) b.y else hit.y0;
    const bottom = if (in_bar) b.y + theme.bar_h else hit.y1;
    const gap: f32 = if (in_bar) 2 else 4;
    var x = (hit.x0 + hit.x1) / 2 - tw / 2;
    x = std.math.clamp(x, 8, @max(8, view_w - tw - 8));
    var y = top - gap - h;
    t.below = false;
    if (y < 8) {
        y = bottom + gap;
        t.below = true;
    }
    if (!t.shown) {
        if (anim.elapsed(b.now, t.since) < delay_ms) return;
        t.shown = true;
        t.show_t0 = b.now;
        t.x = x;
        t.y = y;
        return;
    }
    if (t.move_t0 != 0) {
        const k = anim.eased(.power4_out, b.now, t.move_t0, 0, move_ms);
        t.x = anim.lerp(t.from_x, x, k);
        t.y = anim.lerp(t.from_y, y, k);
        if (k >= 1) t.move_t0 = 0;
    } else {
        t.x = x;
        t.y = y;
    }
}

pub fn paint(g: *G, b: *BarState) void {
    const t = &b.tip;
    if (!t.shown) return;
    const k = anim.eased(.power2_out, b.now, t.show_t0, 0, fade_ms);
    const dir: f32 = if (t.below) -3 else 3;
    const saved = g.xf;
    defer g.xf = saved;
    _ = g.push(.{ .opacity = k, .dy = dir * (1 - k) }, 0, 0);
    const tw = g.textW(t.text, size, 400) + 22;
    g.shadow(t.x, t.y, tw, h, 8, theme.shadow_tip);
    g.rect(t.x, t.y, tw, h, 8, theme.surface);
    g.text(t.text, t.x + 11, t.y + h / 2, size, 400, theme.text);
}

pub fn active(b: *const BarState) bool {
    const t = &b.tip;
    return (t.target != 0 and !t.shown) or (t.shown and (t.move_t0 != 0 or !anim.done(b.now, t.show_t0, fade_ms)));
}
