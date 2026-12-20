const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const theme = @import("theme.zig");
const gfx = @import("gfx.zig");
const ids = @import("ids.zig");
const st = @import("state.zig");
const fit = @import("fit.zig");
const actions = @import("actions.zig");
const wd = @import("widgets.zig");
const icons = @import("icons.zig");
const state = @import("../state.zig");

const G = gfx.G;
const Id = ids.Id;
const hid = ids.hid;
const Icon = icons.Icon;
const BarState = st.BarState;
const SlidesState = state.SlidesState;

pub const width: f32 = 214;
const pad: f32 = 10;
const gap: f32 = 9;
const head_h: f32 = 17.25;

const side_icons = [_]Icon{ .side_all, .side_top, .side_right, .side_bottom, .side_left };
const shape_styles = [_]Icon{ .cancel, .minus, .line_dashed, .line_dotted };
const svg_styles = [_]Icon{ .cancel, .line_solid, .line_dashed, .line_dotted };

pub fn isSvg(b: *const BarState) bool {
    return b.kind == .svg;
}

pub fn borderHeight(svg: bool) f32 {
    // An SVG adds the row for its drawing's own line thickness on top.
    return 2 * pad + head_h + gap + 30 + gap + 30 + if (svg) 30 + gap else 28 + gap;
}

/// One step of the SVG line thickness stepper (its viewBox units).
pub const svg_stroke_step: f32 = 0.5;
const stroke_label_w: f32 = 56;

pub fn svgStrokeValue(s: *SlidesState, b: *BarState, buf: []u8) []const u8 {
    return wd.fmtNum(buf, actions.svgStrokeNow(s, b));
}

pub fn setSvgStroke(s: *SlidesState, v: f32) void {
    actions.setSvgStroke(s, @round(@max(v, 0) * 10) / 10);
}

pub fn stepSvgStroke(s: *SlidesState, b: *BarState, dir: f32) void {
    const cur = actions.svgStrokeNow(s, b);
    // Steps land on the half grid, so 1.3 goes to 1.5 or 1.0.
    const snapped = if (dir > 0) @floor(cur / svg_stroke_step + 0.001) + 1 else @ceil(cur / svg_stroke_step - 0.001) - 1;
    setSvgStroke(s, std.math.clamp(snapped * svg_stroke_step, 0, model_max_stroke));
}

const model_max_stroke: f32 = motor.deck.ops.max_svg_stroke;

/// "Trazo" and a stepper for the SVG's own line thickness: the same value
/// the assistant changes with svg_stroke_width.
fn strokeRow(g: *G, s: *SlidesState, b: *BarState, x: f32, y: f32, w: f32) void {
    g.text("Trazo", x, y + 15, 12, 700, theme.subtle);
    const sx = x + stroke_label_w;
    const sw = w - stroke_label_w;
    const focused = b.field.is(hid(.svg_sw, 0));
    g.frame(sx, y, sw, 30, 7, theme.raised, if (focused) theme.fgA(36) else theme.fgA(12), 1);
    wd.iconBtn(g, b, hid(.svg_sw_minus, 0), .minus, sx + 3, y + 3, 24, 24, false, 14);
    wd.iconBtn(g, b, hid(.svg_sw_plus, 0), .plus, sx + sw - 27, y + 3, 24, 24, false, 14);
    var buf: [16]u8 = undefined;
    const val = if (focused) b.field.text() else svgStrokeValue(s, b, &buf);
    const vw = @max(g.textW(val, 13.5, 700), 10);
    const vx = sx + sw / 2 - vw / 2;
    wd.fieldText(g, b, hid(.svg_sw, 0), svgStrokeValue(s, b, &buf), vx, vw, y + 15, 13.5, 700, theme.fg, .right, "");
    g.hit(hid(.svg_sw, 0), sx + 27, y, sw - 54, 30);
}

pub fn radiusOpen(s: *SlidesState, b: *const BarState) bool {
    return b.rad_split or actions.radiiNow(s).uniform() == null;
}

pub fn radiusHeight(s: *SlidesState, b: *const BarState) f32 {
    return 2 * pad + head_h + gap + 30 + gap + 8 + if (radiusOpen(s, b)) gap + 66 else 0;
}

fn begin(g: *G, b: *BarState, m: st.Menu, trigger: Id, h: f32, title: []const u8) ?[2]f32 {
    const p = b.pop(m);
    if (!p.visible(b.now)) return null;
    const a = b.hits.find(hid(trigger, 0)) orelse return null;
    const at = fit.popup(b.area, b.window, (a.x0 + a.x1) / 2 - width / 2, width, h, 8, b.y, a.y1);
    const x = at.x;
    const y = at.y;
    p.up = at.flipped;
    b.menu_box[@intFromEnum(m)] = .{ x, y, width, h };
    _ = g.push(p.fx(b.now), x + width / 2, if (at.flipped) y + h else y);
    wd.menuShell(g, x, y, width, h, 12, theme.shadow_pop);
    g.hit(hid(.pop, @intFromEnum(m)), x, y, width, h);
    const hp = g.push(p.item(b.now, 0), x + width / 2, y + pad + head_h / 2);
    g.text(title, x + pad, y + pad + head_h / 2, 11.5, 700, theme.subtle);
    g.pop(hp);
    return .{ x + pad, y + pad + head_h + gap };
}

fn styleIndex(l: model.Line) usize {
    if (!l.visible()) return 0;
    return switch (l.dash) {
        .solid => 1,
        .dash => 2,
        .dot => 3,
    };
}

pub fn stepperValue(b: *const BarState, s: *SlidesState, buf: []u8) []const u8 {
    const l = actions.lineNow(s, actions.sideOf(b.side));
    const v = if (l.visible()) l.width else 0;
    return wd.fmtNum(buf, v);
}

fn stepper(g: *G, s: *SlidesState, b: *BarState, x: f32, y: f32, w: f32) void {
    const focused = b.field.is(hid(.bw, 0));
    g.frame(x, y, w, 30, 7, theme.raised, if (focused) theme.fgA(36) else theme.fgA(12), 1);
    wd.iconBtn(g, b, hid(.bw_minus, 0), .minus, x + 3, y + 3, 24, 24, false, 14);
    wd.iconBtn(g, b, hid(.bw_plus, 0), .plus, x + w - 27, y + 3, 24, 24, false, 14);
    var buf: [16]u8 = undefined;
    const val = if (focused) b.field.text() else stepperValue(b, s, &buf);
    const vw = @max(g.textW(val, 13.5, 700), 10);
    const pw = g.textW("px", 10.5, 400);
    const total = vw + 1 + pw;
    const vx = x + w / 2 - total / 2;
    wd.fieldText(g, b, hid(.bw, 0), stepperValue(b, s, &buf), vx, vw, y + 15, 13.5, 700, theme.fg, .right, "");
    g.text("px", vx + vw + 1, y + 16, 10.5, 400, theme.muted);
    g.hit(hid(.bw, 0), x + 27, y, w - 54, 30);
}

pub fn paintBorder(g: *G, s: *SlidesState, b: *BarState) void {
    const svg = isSvg(b);
    const trigger: Id = if (svg) .svg_border else .shape_border;
    const h = borderHeight(svg);
    const saved = g.xf;
    defer g.xf = saved;
    const at = begin(g, b, .border, trigger, h, if (svg) "Borde SVG" else "Borde") orelse return;
    const p = b.pop(.border);
    const iw = width - 2 * pad;
    var y = at[1];
    var idx: usize = 1;
    if (svg) {
        const tp = g.push(p.item(b.now, idx), at[0] + iw / 2, y + 15);
        strokeRow(g, s, b, at[0], y, iw);
        g.pop(tp);
        idx += 1;
        y += 30 + gap;
    }
    if (!svg) {
        const tw = (iw - 4 * 4) / 5;
        const gp = g.push(p.item(b.now, idx), at[0] + iw / 2, y + 14);
        for (side_icons, 0..) |ic, i| {
            const fi: f32 = @floatFromInt(i);
            wd.tile(g, b, hid(.side, i), ic, at[0] + fi * (tw + 4), y, tw, 28, b.side == i, 15, theme.muted);
        }
        g.pop(gp);
        idx += 1;
        y += 28 + gap;
    }
    const l = actions.lineNow(s, actions.sideOf(b.side));
    const cur = styleIndex(l);
    const sw = (iw - 3 * 5) / 4;
    const sp = g.push(p.item(b.now, idx), at[0] + iw / 2, y + 15);
    const styles = if (svg) svg_styles else shape_styles;
    for (styles, 0..) |ic, i| {
        const fi: f32 = @floatFromInt(i);
        wd.tile(g, b, hid(.style, i), ic, at[0] + fi * (sw + 5), y, sw, 30, cur == i, if (i == 0) 16 else 18, theme.subtle);
    }
    g.pop(sp);
    idx += 1;
    y += 30 + gap;
    const rp = g.push(p.item(b.now, idx), at[0] + iw / 2, y + 15);
    stepper(g, s, b, at[0], y, iw - 24 - 8);
    const fill: model.Fill = if (l.visible()) .{ .solid = l.color } else .none;
    wd.swatch(g, b, hid(.border_color, 0), at[0] + iw - 24, y + 15, 24, fill);
    g.pop(rp);
}

fn radBox(g: *G, b: *BarState, h: u32, ic: Icon, icon_size: f32, value: []const u8, x: f32, y: f32, w: f32, unit: bool) void {
    const focused = b.field.is(h);
    g.frame(x, y, w, 30, 7, theme.raised, if (focused) theme.fgA(36) else theme.fgA(12), 1);
    g.icon(ic, x + 8, y + (30 - icon_size) / 2, icon_size, theme.muted);
    const tx = x + 8 + icon_size + 5;
    const unit_w: f32 = if (unit) g.textW("px", 11, 700) + 5 else 0;
    wd.fieldText(g, b, h, value, tx, w - (tx - x) - 8 - unit_w, y + 15, 12.5, 700, theme.fg, .left, "Mix");
    if (unit) g.text("px", x + w - 8 - unit_w + 5, y + 15, 11, 700, theme.muted);
    g.hit(h, x, y, w, 30);
}

pub fn sliderBox(b: *const BarState) [4]f32 {
    const box = b.menu_box[@intFromEnum(st.Menu.radius)];
    return .{ box[0] + pad, box[1] + pad + head_h + gap + 30 + gap, width - 2 * pad, 8 };
}

pub fn paintRadius(g: *G, s: *SlidesState, b: *BarState) void {
    const h = radiusHeight(s, b);
    const saved = g.xf;
    defer g.xf = saved;
    const at = begin(g, b, .radius, .shape_radius, h, "Redondeado") orelse return;
    const p = b.pop(.radius);
    const iw = width - 2 * pad;
    const r = actions.radiiNow(s);
    var y = at[1];
    var buf: [16]u8 = undefined;
    {
        const rp = g.push(p.item(b.now, 1), at[0] + iw / 2, y + 15);
        defer g.pop(rp);
        const uni = r.uniform();
        const txt = if (uni) |u| wd.fmtInt(&buf, u) else "";
        radBox(g, b, hid(.rad_global, 0), .radius_sm, 14, txt, at[0], y, iw - 30 - 6, true);
        wd.tile(g, b, hid(.rad_split, 0), .corners_split, at[0] + iw - 30, y, 30, 30, b.rad_split, 16, theme.subtle);
    }
    y += 30 + gap;
    {
        const sp = g.push(p.item(b.now, 2), at[0] + iw / 2, y + 4);
        defer g.pop(sp);
        const v = std.math.clamp(r.uniform() orelse r.tl, 0, 120);
        const t = v / 120;
        g.rect(at[0], y + 2, iw, 4, 2, theme.fgA(22));
        g.rect(at[0], y + 2, iw * t, 4, 2, theme.fg);
        const hov = wd.hovered(b, hid(.rad_slider, 0)) or b.picker.drag == .slider;
        g.disc(at[0] + iw * t, y + 4, if (hov) 8 else 7.5, theme.fg, 0, 0);
        g.hit(hid(.rad_slider, 0), at[0] - 6, y - 4, iw + 12, 16);
    }
    y += 8;
    if (!radiusOpen(s, b)) return;
    y += gap;
    const cp = g.push(p.item(b.now, 3), at[0] + iw / 2, y + 33);
    defer g.pop(cp);
    const cw = (iw - 6) / 2;
    const vals = [_]f32{ r.tl, r.tr, r.bl, r.br };
    const cic = [_]Icon{ .corner_tl, .corner_tr, .corner_bl, .corner_br };
    for (0..4) |i| {
        const col: f32 = @floatFromInt(i % 2);
        const row: f32 = @floatFromInt(i / 2);
        var vb: [16]u8 = undefined;
        radBox(g, b, hid(.rad_corner, i), cic[i], 13, wd.fmtInt(&vb, vals[i]), at[0] + col * (cw + 6), y + row * 36, cw, false);
    }
}

pub fn paint(g: *G, s: *SlidesState, b: *BarState) void {
    paintBorder(g, s, b);
    paintRadius(g, s, b);
}

pub fn setStyle(s: *SlidesState, b: *BarState, i: usize) void {
    const side = actions.sideOf(b.side);
    var l = actions.lineNow(s, side);
    switch (i) {
        0 => l.width = 0,
        else => {
            l.dash = switch (i) {
                1 => .solid,
                2 => .dash,
                else => .dot,
            };
            if (l.width <= 0.05) l.width = 2;
            if ((l.color >> 24) == 0) l.color = 0xFF0F172A;
        },
    }
    actions.setLine(s, side, l);
}

pub fn setWidth(s: *SlidesState, b: *BarState, v: f32) void {
    const side = actions.sideOf(b.side);
    var l = actions.lineNow(s, side);
    const max: f32 = if (isSvg(b)) 20 else 99;
    l.width = std.math.clamp(if (isSvg(b)) @round(v * 2) / 2 else @round(v), 0, max);
    if ((l.color >> 24) == 0) l.color = 0xFF0F172A;
    actions.setLine(s, side, l);
}

pub fn stepWidth(s: *SlidesState, b: *BarState, dir: f32) void {
    const l = actions.lineNow(s, actions.sideOf(b.side));
    const cur = if (l.visible()) l.width else 0;
    const step: f32 = if (isSvg(b)) 0.5 else 1;
    const max: f32 = if (isSvg(b)) 20 else 50;
    setWidth(s, b, std.math.clamp(cur + dir * step, 0, max));
}

pub fn setCorner(s: *SlidesState, i: usize, v: f32) void {
    var r = actions.radiiNow(s);
    const c = std.math.clamp(@round(v), 0, 500);
    switch (i) {
        0 => r.tl = c,
        1 => r.tr = c,
        2 => r.bl = c,
        else => r.br = c,
    }
    actions.setRadii(s, r);
}

pub fn setAll(s: *SlidesState, v: f32) void {
    actions.setRadii(s, model.Radii.all(std.math.clamp(@round(v), 0, 500)));
}

test "popover heights follow the web layout" {
    // The SVG's line thickness row (30) takes the place of the shape's side
    // tiles (28), so the SVG border menu is 2 px taller.
    try std.testing.expectEqual(borderHeight(false) + 2, borderHeight(true));
}
