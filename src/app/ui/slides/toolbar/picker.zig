const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const theme = @import("theme.zig");
const gfx = @import("gfx.zig");
const ids = @import("ids.zig");
const st = @import("state.zig");
const actions = @import("actions.zig");
const wd = @import("widgets.zig");
const color = @import("color.zig");
const grad = @import("picker_grad.zig");
const fit = @import("fit.zig");
const state = @import("../state.zig");
const qr_menu = @import("../shell/qr.zig");

const G = gfx.G;
const Id = ids.Id;
const hid = ids.hid;
const BarState = st.BarState;
const Picker = st.Picker;
const SlidesState = state.SlidesState;

pub const width: f32 = 256;
pub const pad: f32 = 12;
pub const gap: f32 = 11;
pub const inner: f32 = width - 2 * pad;
const sv_h: f32 = 112;
const track_h: f32 = 13;
const hex_h: f32 = 36;
const sw: f32 = 22;
const sw_gap: f32 = 7;
const thumb: f32 = 18;

pub fn targetOf(id: Id) st.Target {
    return switch (id) {
        .svg_fill => .svg_fill,
        .svg_bg => .svg_bg,
        .shape_bg => .shape_bg,
        .table_bg => .table_cell,
        .slide_bg => .slide_bg,
        .border_color => .shape_border,
        .qr_body => .qr_body,
        .qr_bg => .qr_bg,
        .qr_frame => .qr_frame,
        .qr_ball => .qr_ball,
        else => .text,
    };
}

pub fn colorOf(s: *SlidesState, b: *const BarState, t: st.Target) u32 {
    return switch (t) {
        .text => actions.textColor(s),
        .svg_fill => actions.svgColor(s),
        .svg_bg, .shape_bg => switch (actions.fillNow(s)) {
            .none => 0x00FFFFFF,
            .solid => |c| c,
            .gradient => |g| if (g.count > 0) g.stops[0].color else 0xFFFFFFFF,
        },
        .svg_border, .shape_border => blk: {
            const l = actions.lineNow(s, actions.sideOf(b.side));
            break :blk if (l.visible()) l.color else 0xFF0F172A;
        },
        .table_cell => actions.cellFill(s),
        .slide_bg => switch (actions.slideFill(s)) {
            .none => 0xFFFFFFFF,
            .solid => |c| c,
            .gradient => |g| if (g.count > 0) g.stops[0].color else 0xFFFFFFFF,
        },
        .qr_body, .qr_bg, .qr_frame, .qr_ball => qr_menu.colorOf(s, t),
    };
}

/// The fill the picker edits: the slide's background or the element's.
pub fn fillOf(s: *SlidesState, t: st.Target) model.Fill {
    return switch (t) {
        .slide_bg => actions.slideFill(s),
        .qr_body, .qr_bg, .qr_frame, .qr_ball => qr_menu.fillOf(s, t),
        else => actions.fillNow(s),
    };
}

pub fn setFillOf(s: *SlidesState, t: st.Target, fill: model.Fill) void {
    switch (t) {
        .slide_bg => actions.setSlideFill(s, fill),
        .qr_body, .qr_bg, .qr_frame, .qr_ball => qr_menu.setFill(s, t, fill),
        else => actions.setFill(s, fill),
    }
}

pub fn open(s: *SlidesState, b: *BarState, trigger: u32) void {
    const p = &b.picker;
    if (p.pop.open and p.trigger == trigger) {
        p.pop.hide(b.now);
        p.style_pop.hide(b.now);
        p.eyedrop = false;
        return;
    }
    var t = targetOf(ids.idOf(trigger));
    if (t == .shape_border and b.kind == .svg) t = .svg_border;
    const keep: ?st.Menu = if (t == .shape_border or t == .svg_border) .border else null;
    b.closeAll(b.now, keep);
    p.target = t;
    p.trigger = trigger;
    p.allow_grad = t == .shape_bg or t == .svg_bg or t == .slide_bg or t == .qr_body;
    p.editing_stop = null;
    p.active_stop = 0;
    const c = colorOf(s, b, t);
    setFrom(p, c, false);
    p.mode = .solid;
    switch (fillOf(s, t)) {
        .gradient => |g| if (p.allow_grad and g.count >= 2) {
            p.mode = .gradient;
            p.grad = g;
        } else {
            p.grad = model.Gradient.two(color.solid(c), color.companion(c), 90);
        },
        else => p.grad = model.Gradient.two(color.solid(c), color.companion(c), 90),
    }
    p.pop.show(b.now, false);
    b.bounce = trigger;
    b.bounce_t0 = b.now;
}

pub fn setFrom(p: *Picker, c: u32, keep_alpha: bool) void {
    const hsv = color.toHsv(c);
    if (hsv.s > 0.001) p.hsv.h = hsv.h;
    p.hsv.s = hsv.s;
    p.hsv.v = hsv.v;
    if (!keep_alpha) p.alpha = color.alphaOf(c);
}

pub fn apply(s: *SlidesState, b: *BarState) void {
    const p = &b.picker;
    if (p.mode == .gradient) {
        if (p.editing_stop) |i| {
            if (i < p.grad.count) p.grad.stops[i].color = p.current();
        }
        return grad.applyGradient(s, b);
    }
    const c = p.current();
    switch (p.target) {
        .text => actions.style(s, .{ .color = c }),
        .svg_fill => actions.setSvgColor(s, c),
        .svg_bg, .shape_bg => actions.setFill(s, if ((c >> 24) == 0) .none else .{ .solid = c }),
        .svg_border, .shape_border => {
            const side = actions.sideOf(b.side);
            var l = actions.lineNow(s, side);
            l.color = c;
            if (l.width <= 0.05) l.width = 2;
            actions.setLine(s, side, l);
        },
        .table_cell => actions.setCellFill(s, c),
        .slide_bg => actions.setSlideFill(s, .{ .solid = c }),
        .qr_body, .qr_bg, .qr_frame, .qr_ball => setFillOf(s, p.target, if ((c >> 24) == 0) .none else .{ .solid = c }),
    }
}

pub fn pick(s: *SlidesState, b: *BarState, c: u32) void {
    setFrom(&b.picker, c, false);
    apply(s, b);
    s.rememberColor(c);
}

pub fn recentList(s: *SlidesState, b: *const BarState, out: *[st.max_recent]u32) usize {
    _ = b;
    var n: usize = 0;
    for (s.doc.recent_colors.slice()) |c| {
        out[n] = c;
        n += 1;
    }
    const sl = s.slide() orelse return n;
    for (sl.elements.items) |*e| {
        if (n >= st.max_recent) break;
        const c: u32 = switch (e.fill) {
            .solid => |v| v,
            else => switch (e.body) {
                .text => |*t| t.base.color,
                .svg => |*v| v.color,
                else => continue,
            },
        };
        if ((c >> 24) == 0) continue;
        const v = color.solid(c);
        var dup = false;
        for (out[0..n]) |o| if (o == v) {
            dup = true;
        };
        if (!dup) {
            out[n] = v;
            n += 1;
        }
    }
    return n;
}

fn perRow() usize {
    return @intFromFloat(@floor((inner + sw_gap) / (sw + sw_gap)));
}

fn recentH(n: usize) f32 {
    if (n == 0) return 5;
    const rows: f32 = @floatFromInt((n + perRow() - 1) / perRow());
    return 5 + rows * sw + (rows - 1) * sw_gap;
}

pub fn solidH(s: *SlidesState, b: *const BarState) f32 {
    var list: [st.max_recent]u32 = undefined;
    const n = recentList(s, b, &list);
    return sv_h + gap + track_h + gap + track_h + gap + hex_h + gap + recentH(n);
}

pub fn height(s: *SlidesState, b: *const BarState) f32 {
    const p = &b.picker;
    var h: f32 = 2 * pad;
    if (p.allow_grad) h += 30 + gap;
    if (p.mode == .gradient) {
        h += grad.panelH(b);
        if (p.editing_stop != null) h += gap + solidH(s, b);
    } else h += solidH(s, b);
    return h;
}

fn place(b: *BarState, h: f32) [2]f32 {
    const p = &b.picker;
    if (p.origin) |o| {
        p.up = false;
        return o;
    }
    if (p.target == .shape_border or p.target == .svg_border) {
        if (b.pop(.border).open) {
            const bm = b.menu_box[@intFromEnum(st.Menu.border)];
            const a = if (b.area.width() >= width) b.area else b.window;
            var x = bm[0] + bm[2] + 8;
            if (x + width > a.x1) x = bm[0] - width - 8;
            if (x < a.x0) x = fit.span(x, width, a.x0, a.x1);
            const ya = if (b.area.height() >= h) b.area else b.window;
            p.up = false;
            return .{ x, fit.span(bm[1], h, ya.y0, ya.y1) };
        }
    }
    const a = b.hits.find(p.trigger) orelse gfx.Hit{ .x0 = b.x, .x1 = b.x + 28, .y0 = b.y, .y1 = b.y + 28 };
    const at = fit.popup(b.area, b.window, (a.x0 + a.x1) / 2 - width / 2, width, h, 8, b.y, b.y + theme.bar_h);
    p.up = at.flipped;
    return .{ at.x, at.y };
}

fn thumbAt(g: *G, cx: f32, cy: f32, c: u32) void {
    g.shadow(cx - thumb / 2, cy - thumb / 2, thumb, thumb, thumb / 2, .{ .y = 1, .blur = 4, .color = 0x8C000000, .ring = 0 });
    g.disc(cx, cy, thumb / 2, color.solid(c), theme.fg, 3);
}

fn tab(g: *G, b: *BarState, h: u32, label: []const u8, x: f32, y: f32, w: f32, active: bool) void {
    const hov = wd.hovered(b, h);
    const bg = if (active) theme.raised else if (hov) theme.hover else 0;
    g.frame(x, y, w, 30, 8, bg, if (active) theme.fgA(36) else theme.fgA(14), 1);
    const tw = g.textW(label, 12.5, 700);
    g.text(label, x + (w - tw) / 2, y + 15, 12.5, 700, if (active) theme.fg else if (hov) theme.text_dim else theme.subtle);
    g.hit(h, x, y, w, 30);
}

pub fn trackT(x: f32, w: f32, mx: f32) f32 {
    return std.math.clamp((mx - x - 8) / (w - 16), 0, 1);
}

pub fn trackX(x: f32, w: f32, t: f32) f32 {
    return x + 8 + t * (w - 16);
}

pub fn solidPanel(g: *G, s: *SlidesState, b: *BarState, x: f32, y0: f32, first: usize) void {
    const p = &b.picker;
    const pp = &p.pop;
    var y = y0;
    const cur = p.current();
    {
        const ip = g.push(pp.item(b.now, first), x + inner / 2, y + sv_h / 2);
        defer g.pop(ip);
        const base = color.hsvColor(.{ .h = p.hsv.h, .s = 1, .v = 1 }, 1);
        const r: [4]f32 = .{ 10, 10, 10, 10 };
        g.rect(x, y, inner, sv_h, 10, base);
        g.linear(x, y, inner, sv_h, r, 0xFFFFFFFF, 0x00FFFFFF, 90);
        g.linear(x, y, inner, sv_h, r, 0x00000000, 0xFF000000, 180);
        g.frame(x, y, inner, sv_h, 10, 0, theme.fgA(12), 1);
        g.hit(hid(.sv, 0), x, y, inner, sv_h);
        thumbAt(g, x + p.hsv.s * inner, y + (1 - p.hsv.v) * sv_h, color.solid(cur));
    }
    y += sv_h + gap;
    {
        const ip = g.push(pp.item(b.now, first + 1), x + inner / 2, y + track_h / 2);
        defer g.pop(ip);
        g.hue(x, y, inner, track_h);
        g.frame(x, y, inner, track_h, track_h / 2, 0, theme.fgA(12), 1);
        g.hit(hid(.hue, 0), x, y - 3, inner, track_h + 6);
        thumbAt(g, trackX(x, inner, p.hsv.h / 360), y + track_h / 2, color.hsvColor(.{ .h = p.hsv.h, .s = 1, .v = 1 }, 1));
    }
    y += track_h + gap;
    {
        const ip = g.push(pp.item(b.now, first + 2), x + inner / 2, y + track_h / 2);
        defer g.pop(ip);
        const r: [4]f32 = .{ track_h / 2, track_h / 2, track_h / 2, track_h / 2 };
        g.checker(x, y, inner, track_h, track_h / 2, 10);
        g.linear(x, y, inner, track_h, r, color.solid(cur) & 0x00FFFFFF, color.solid(cur), 90);
        g.frame(x, y, inner, track_h, track_h / 2, 0, theme.fgA(14), 1);
        g.hit(hid(.alpha, 0), x, y - 3, inner, track_h + 6);
        thumbAt(g, trackX(x, inner, p.alpha), y + track_h / 2, color.solid(cur));
    }
    y += track_h + gap;
    {
        const ip = g.push(pp.item(b.now, first + 3), x + inner / 2, y + hex_h / 2);
        defer g.pop(ip);
        hexRow(g, b, x, y, cur);
    }
    y += hex_h + gap;
    const ip = g.push(pp.item(b.now, first + 4), x + inner / 2, y + 10);
    defer g.pop(ip);
    g.rect(x, y, inner, 1, 0, theme.fgA(8));
    var list: [st.max_recent]u32 = undefined;
    const n = recentList(s, b, &list);
    const per = perRow();
    for (list[0..n], 0..) |c, i| {
        const col: f32 = @floatFromInt(i % per);
        const row: f32 = @floatFromInt(i / per);
        const sx = x + col * (sw + sw_gap);
        const sy = y + 5 + row * (sw + sw_gap);
        const h = hid(.recent, i);
        const hov = wd.hovered(b, h);
        const active = color.solid(cur) == c;
        const k: f32 = if (hov) 1.14 else 1;
        const rp = g.push(.{ .scale = k }, sx + sw / 2, sy + sw / 2);
        if (active) g.disc(sx + sw / 2, sy + sw / 2, sw / 2 + 3.5, 0, theme.fg, 1.5);
        g.disc(sx + sw / 2, sy + sw / 2, sw / 2, c, if (hov or active) theme.fg else theme.fgA(24), 1.5);
        g.pop(rp);
        g.hit(h, sx, sy, sw, sw);
    }
}

fn hexRow(g: *G, b: *BarState, x: f32, y: f32, cur: u32) void {
    const p = &b.picker;
    const box_w = inner - 8 - hex_h;
    const hx = hid(.hex, 0);
    const ha = hid(.alpha_input, 0);
    const focused = b.field.is(hx) or b.field.is(ha);
    g.frame(x, y, box_w, hex_h, 9, theme.raised, if (focused) theme.fgA(36) else theme.fgA(14), 1);
    const dx = x + 9;
    const cy = y + hex_h / 2;
    g.checker(dx, cy - 10, 20, 20, 10, 8);
    g.disc(dx + 10, cy, 10, cur, theme.fgA(22), 1);
    var hb: [7]u8 = undefined;
    const tx = dx + 20 + 7;
    const sep_x = x + box_w - 9 - 12 - 1 - 28 - 7;
    wd.fieldText(g, b, hx, color.hex(cur, &hb), tx, sep_x - 7 - tx, cy, 13, 700, theme.fg, .left, "");
    g.hit(hx, tx, y, sep_x - tx, hex_h);
    g.rect(sep_x, cy - 8, 1, 16, 0, theme.fgA(14));
    var ab: [8]u8 = undefined;
    const ax = sep_x + 7;
    wd.fieldText(g, b, ha, wd.fmtInt(&ab, p.alpha * 100), ax, 28, cy, 12.5, 700, theme.text_dim, .right, "");
    g.text("%", ax + 29, cy, 12, 700, theme.subtle);
    g.hit(ha, ax, y, 28 + 13, hex_h);
    const ex = x + inner - hex_h;
    const he = hid(.eyedrop, 0);
    const on = wd.hovered(b, he) or p.eyedrop;
    g.frame(ex, y, hex_h, hex_h, 9, if (on) theme.active else theme.raised, if (on) theme.fgA(28) else theme.fgA(14), 1);
    g.icon(.color_picker, ex + 9, y + 9, 18, if (on) theme.fg else theme.text);
    g.hit(he, ex, y, hex_h, hex_h);
}

pub fn paint(g: *G, s: *SlidesState, b: *BarState) void {
    const p = &b.picker;
    if (!p.pop.visible(b.now)) return;
    const h = height(s, b);
    const at = place(b, h);
    p.x = at[0];
    p.y = at[1];
    p.h = h;
    const saved = g.xf;
    defer g.xf = saved;
    const border = p.target == .shape_border or p.target == .svg_border;
    const ox = if (border) at[0] else at[0] + width / 2;
    const oy = if (p.up) at[1] + h else at[1];
    _ = g.push(p.pop.fx(b.now), ox, oy);
    wd.menuShell(g, at[0], at[1], width, h, 14, theme.shadow_pop);
    g.hit(hid(.picker, 0), at[0], at[1], width, h);
    const x = at[0] + pad;
    var y = at[1] + pad;
    var idx: usize = 0;
    if (p.allow_grad) {
        const tp = g.push(p.pop.item(b.now, 0), x + inner / 2, y + 15);
        const tw = (inner - 6) / 2;
        tab(g, b, hid(.tab_solid, 0), "Color", x, y, tw, p.mode == .solid);
        tab(g, b, hid(.tab_grad, 0), "Gradiente", x + tw + 6, y, tw, p.mode == .gradient);
        g.pop(tp);
        y += 30 + gap;
        idx = 1;
    }
    if (p.mode == .gradient) {
        y = grad.panel(g, s, b, x, y, idx);
        if (p.editing_stop != null) solidPanel(g, s, b, x, y + gap, idx + 5);
    } else solidPanel(g, s, b, x, y, idx);
    grad.styleMenu(g, b);
}

test "track mapping is inverse" {
    const t = trackT(10, 200, trackX(10, 200, 0.25));
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), t, 0.0001);
}
