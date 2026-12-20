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
const picker = @import("picker.zig");
const state = @import("../state.zig");

const G = gfx.G;
const hid = ids.hid;
const BarState = st.BarState;
const Picker = st.Picker;
const SlidesState = state.SlidesState;

const gap = picker.gap;
const inner = picker.inner;
const row_h: f32 = 30;
const bar_h: f32 = 28;
const head_h: f32 = 24;
const done_h: f32 = 27;
const opt_h: f32 = 30.75;

pub fn listH(p: *const Picker) f32 {
    const n: f32 = @floatFromInt(@max(p.grad.count, 1));
    return n * row_h + (n - 1) * 6;
}

pub fn panelH(b: *const BarState) f32 {
    const p = &b.picker;
    var h = row_h + gap + bar_h + gap + head_h + gap + listH(p);
    if (p.editing_stop != null) h += gap + done_h;
    return h;
}

pub fn sorted(g: *const model.Gradient, out: *[model.max_stops]model.Stop) []model.Stop {
    const n = @min(g.count, model.max_stops);
    @memcpy(out[0..n], g.stops[0..n]);
    std.mem.sort(model.Stop, out[0..n], {}, struct {
        fn lt(_: void, a: model.Stop, b: model.Stop) bool {
            return a.pos < b.pos;
        }
    }.lt);
    return out[0..n];
}

pub fn colorAt(g: *const model.Gradient, pos: f32) u32 {
    var buf: [model.max_stops]model.Stop = undefined;
    const ss = sorted(g, &buf);
    if (ss.len == 0) return 0xFF000000;
    if (pos <= ss[0].pos) return ss[0].color;
    for (ss[1..], 1..) |stp, i| {
        if (pos <= stp.pos) {
            const a = ss[i - 1];
            const span = @max(stp.pos - a.pos, 0.0001);
            return color.mix(a.color, stp.color, (pos - a.pos) / span);
        }
    }
    return ss[ss.len - 1].color;
}

pub fn addStopAt(p: *Picker, pos: f32) void {
    if (p.grad.count >= model.max_stops) return;
    const c = colorAt(&p.grad, pos);
    p.grad.stops[p.grad.count] = .{ .pos = std.math.clamp(pos, 0, 1), .color = c };
    p.active_stop = p.grad.count;
    p.grad.count += 1;
}

pub fn addStopGap(p: *Picker) void {
    var buf: [model.max_stops]model.Stop = undefined;
    const ss = sorted(&p.grad, &buf);
    var best: f32 = 0.5;
    var span: f32 = -1;
    if (ss.len >= 2) {
        for (ss[1..], 1..) |stp, i| {
            const d = stp.pos - ss[i - 1].pos;
            if (d > span) {
                span = d;
                best = ss[i - 1].pos + d / 2;
            }
        }
    }
    addStopAt(p, best);
}

pub fn removeStop(p: *Picker, i: usize) void {
    if (p.grad.count <= 2 or i >= p.grad.count) return;
    var j = i;
    while (j + 1 < p.grad.count) : (j += 1) p.grad.stops[j] = p.grad.stops[j + 1];
    p.grad.count -= 1;
    if (p.active_stop >= p.grad.count) p.active_stop = p.grad.count - 1;
    if (p.editing_stop) |e| {
        if (e == i) p.editing_stop = null else if (e > i) p.editing_stop = e - 1;
    }
}

pub fn applyGradient(s: *SlidesState, b: *BarState) void {
    const p = &b.picker;
    if (p.grad.count < 2) return;
    var g = p.grad;
    var buf: [model.max_stops]model.Stop = undefined;
    const ss = sorted(&p.grad, &buf);
    @memcpy(g.stops[0..ss.len], ss);
    @import("picker.zig").setFillOf(s, p.target, .{ .gradient = g });
}

pub fn fillBar(g: *G, gr: *const model.Gradient, x: f32, y: f32, w: f32, h: f32, r: f32) void {
    var buf: [model.max_stops]model.Stop = undefined;
    const ss = sorted(gr, &buf);
    if (ss.len == 0) return;
    const first = ss[0];
    const last = ss[ss.len - 1];
    const x0 = x + first.pos * w;
    const x1 = x + last.pos * w;
    if (x0 > x) g.box(x, y, x0 - x, h, .{ r, 0, 0, r }, first.color, 0, 0);
    if (x1 < x + w) g.box(x1, y, x + w - x1, h, .{ 0, r, r, 0 }, last.color, 0, 0);
    for (ss[1..], 1..) |stp, i| {
        const a = ss[i - 1];
        const ax = x + a.pos * w;
        const bx = x + stp.pos * w;
        if (bx - ax < 0.01) continue;
        const rl: f32 = if (ax <= x + 0.01) r else 0;
        const rr: f32 = if (bx >= x + w - 0.01) r else 0;
        g.linear(ax, y, bx - ax, h, .{ rl, rr, rr, rl }, a.color, stp.color, 90);
    }
}

fn label(g: *G, text: []const u8, x: f32, cy: f32) f32 {
    g.text(text, x, cy, 12, 700, theme.subtle);
    return g.textW(text, 12, 700);
}

fn topRow(g: *G, b: *BarState, x: f32, y: f32) void {
    const p = &b.picker;
    const lw = label(g, "Style", x, y + row_h / 2);
    const angle_w: f32 = 8 + 16 + 5 + 32 + 8;
    const bx = x + lw + 7;
    const bw = inner - lw - 7 - 7 - angle_w;
    const hb = hid(.grad_style, 0);
    const on = wd.hovered(b, hb) or p.style_pop.open;
    g.frame(bx, y, bw, row_h, 8, theme.raised, if (on) theme.fgA(38) else theme.fgA(16), 1);
    g.text(if (p.grad.kind == .radial) "Radial" else "Linear", bx + 9, y + row_h / 2, 12.5, 700, theme.fg);
    g.iconTurned(.chevron_down, bx + bw - 9 - 13, y + (row_h - 13) / 2, 13, theme.fg, p.style_pop.caret(b.now));
    g.hit(hb, bx, y, bw, row_h);
    const ax = x + inner - angle_w;
    const ha = hid(.angle, 0);
    const disabled = p.grad.kind == .radial;
    const prev = g.push(.{ .opacity = if (disabled) 0.4 else 1 }, 0, 0);
    defer g.pop(prev);
    const focused = b.field.is(ha);
    const hov = wd.hovered(b, ha) and !disabled;
    g.frame(ax, y, angle_w, row_h, 8, theme.raised, if (focused) theme.fgA(36) else if (hov) theme.fgA(24) else theme.fgA(14), 1);
    g.icon(.angle, ax + 8, y + 7, 16, if (hov) theme.icon else theme.subtle);
    var buf: [8]u8 = undefined;
    wd.fieldText(g, b, ha, wd.fmtInt(&buf, p.grad.angle), ax + 8 + 16 + 5, 32, y + row_h / 2, 12.5, 700, theme.fg, .center, "");
    if (!disabled) g.hit(ha, ax, y, angle_w, row_h);
}

fn stopRow(g: *G, b: *BarState, i: usize, x: f32, y: f32) void {
    const p = &b.picker;
    const stp = p.grad.stops[i];
    const hp = hid(.stop_pos, i);
    const pf = b.field.is(hp);
    g.frame(x, y, 62, row_h, 8, theme.raised, if (pf) theme.fgA(36) else theme.fgA(12), 1);
    var nb: [8]u8 = undefined;
    wd.fieldText(g, b, hp, wd.fmtInt(&nb, stp.pos * 100), x + 7, 30, y + row_h / 2, 12, 700, theme.fg, .left, "");
    g.text("%", x + 62 - 7 - g.textW("%", 11.5, 700), y + row_h / 2, 11.5, 700, theme.muted);
    g.hit(hp, x, y, 62, row_h);
    const del = p.grad.count > 2;
    const cx = x + 62 + 6;
    const cw = inner - 62 - 6 - @as(f32, if (del) 20 + 6 else 0);
    const editing = p.editing_stop != null and p.editing_stop.? == i;
    g.frame(cx, y, cw, row_h, 8, theme.raised, if (editing) theme.fgA(42) else theme.fgA(12), 1);
    const sx = cx + 7;
    const sy = y + (row_h - 17) / 2;
    g.checker(sx, sy, 17, 17, 4, 8);
    g.frame(sx, sy, 17, 17, 4, stp.color, theme.fgA(24), 1);
    g.hit(hid(.stop_swatch, i), sx - 3, y, 23, row_h);
    var hb: [7]u8 = undefined;
    const hx = sx + 17 + 7;
    const hh = hid(.stop_hex, i);
    wd.fieldText(g, b, hh, color.hex(stp.color, &hb), hx, cw - (hx - cx) - 7, y + row_h / 2, 12, 700, theme.fg, .left, "");
    g.hit(hh, hx, y, cw - (hx - cx), row_h);
    if (del) {
        const dx = x + inner - 20;
        const hd = hid(.stop_del, i);
        const hov = wd.hovered(b, hd);
        if (hov) g.rect(dx, y + 5, 20, 20, 5, theme.active);
        g.icon(.x, dx + 3, y + 8, 14, if (hov) theme.fg else theme.muted);
        g.hit(hd, dx, y + 5, 20, 20);
    }
}

pub fn barBox(b: *const BarState) [4]f32 {
    const p = &b.picker;
    const x = p.x + picker.pad;
    var y = p.y + picker.pad;
    if (p.allow_grad) y += 30 + gap;
    return .{ x, y + row_h + gap, inner, bar_h };
}

pub fn panel(g: *G, s: *SlidesState, b: *BarState, x: f32, y0: f32, first: usize) f32 {
    _ = s;
    const p = &b.picker;
    const pp = &p.pop;
    var y = y0;
    {
        const ip = g.push(pp.item(b.now, first), x + inner / 2, y + row_h / 2);
        defer g.pop(ip);
        topRow(g, b, x, y);
    }
    y += row_h + gap;
    {
        const ip = g.push(pp.item(b.now, first + 1), x + inner / 2, y + bar_h / 2);
        defer g.pop(ip);
        g.checker(x, y, inner, bar_h, 10, 10);
        fillBar(g, &p.grad, x, y, inner, bar_h, 10);
        g.frame(x, y, inner, bar_h, 10, 0, theme.fgA(16), 1);
        g.hit(hid(.grad_bar, 0), x, y, inner, bar_h);
        var i: usize = 0;
        while (i < p.grad.count) : (i += 1) {
            if (i == p.active_stop) continue;
            gradThumb(g, b, i, x, y);
        }
        if (p.active_stop < p.grad.count) gradThumb(g, b, p.active_stop, x, y);
    }
    y += bar_h + gap;
    {
        const ip = g.push(pp.item(b.now, first + 2), x + inner / 2, y + head_h / 2);
        defer g.pop(ip);
        _ = label(g, "Stops", x, y + head_h / 2);
        const ha = hid(.add_stop, 0);
        const hov = wd.hovered(b, ha);
        if (hov) g.rect(x + inner - 24, y, 24, 24, 6, theme.raised);
        g.icon(.plus, x + inner - 20, y + 4, 16, if (hov) theme.fg else theme.label);
        g.hit(ha, x + inner - 24, y, 24, 24);
    }
    y += head_h + gap;
    {
        const ip = g.push(pp.item(b.now, first + 3), x + inner / 2, y + listH(p) / 2);
        defer g.pop(ip);
        var i: usize = 0;
        while (i < p.grad.count) : (i += 1) {
            const fi: f32 = @floatFromInt(i);
            stopRow(g, b, i, x, y + fi * (row_h + 6));
        }
    }
    y += listH(p);
    if (p.editing_stop != null) {
        y += gap;
        const ip = g.push(pp.item(b.now, first + 4), x + inner / 2, y + done_h / 2);
        defer g.pop(ip);
        g.rect(x, y, inner, 1, 0, theme.fgA(8));
        g.text("Color del stop", x, y + 7 + 10, 11.5, 700, theme.label);
        const tw = g.textW("Listo", 11, 700);
        const bw = tw + 16;
        const bx = x + inner - bw;
        const hd = hid(.stop_done, 0);
        g.frame(bx, y + 7, bw, 20, 6, theme.raised, if (wd.hovered(b, hd)) theme.fgA(36) else theme.fgA(16), 1);
        g.text("Listo", bx + 8, y + 17, 11, 700, theme.fg);
        g.hit(hd, bx, y + 7, bw, 20);
        y += done_h;
    }
    return y;
}

fn gradThumb(g: *G, b: *BarState, i: usize, x: f32, y: f32) void {
    const p = &b.picker;
    const stp = p.grad.stops[i];
    const cx = x + stp.pos * inner;
    const cy = y + bar_h / 2;
    const active = i == p.active_stop;
    const k: f32 = if (active) 1.06 else 1;
    const tp = g.push(.{ .scale = k }, cx, cy);
    defer g.pop(tp);
    g.shadow(cx - 9, cy - 9, 18, 18, 9, .{ .y = if (active) 2 else 1, .blur = if (active) 6 else 4, .color = if (active) 0xA6000000 else 0x8C000000, .ring = 0 });
    if (active) {
        g.disc(cx, cy, 12, 0, theme.fg, 1.5);
        g.disc(cx, cy, 10.5, 0, theme.surface, 1.5);
    }
    g.disc(cx, cy, 9, color.solid(stp.color), theme.fg, 3);
    g.hit(hid(.grad_thumb, i), cx - 9, cy - 9, 18, 18);
}

pub fn styleMenu(g: *G, b: *BarState) void {
    const p = &b.picker;
    if (!p.style_pop.visible(b.now)) return;
    const a = b.hits.find(hid(.grad_style, 0)) orelse return;
    const w: f32 = 136;
    const h = 10 + 2 * opt_h + 2;
    const x = a.x0;
    const y = a.y1 + 5;
    const saved = g.xf;
    defer g.xf = saved;
    _ = g.push(p.style_pop.fx(b.now), x, y);
    wd.menuShell(g, x, y, w, h, 10, theme.shadow_menu);
    g.hit(hid(.menu, 15), x, y, w, h);
    const names = [_][]const u8{ "Linear", "Radial" };
    for (names, 0..) |n, i| {
        const fi: f32 = @floatFromInt(i);
        const oy = y + 5 + fi * (opt_h + 2);
        const ip = g.push(p.style_pop.item(b.now, i), x + w / 2, oy + opt_h / 2);
        const hh = hid(.grad_style_item, i);
        const hov = wd.hovered(b, hh);
        const active = @intFromEnum(p.grad.kind) == i;
        if (hov) g.rect(x + 5, oy, w - 10, opt_h, 6, theme.raised);
        g.text(n, x + 13, oy + opt_h / 2, 12.5, if (active) 700 else 400, if (hov or active) theme.fg else theme.text);
        if (active) g.icon(.check, x + w - 13 - 14, oy + (opt_h - 14) / 2, 14, theme.fg);
        g.hit(hh, x + 5, oy, w - 10, opt_h);
        g.pop(ip);
    }
}

test "gradient helpers keep stops ordered" {
    var p: Picker = .{};
    p.grad = model.Gradient.two(0xFF000000, 0xFFFFFFFF, 90);
    addStopGap(&p);
    try std.testing.expectEqual(@as(u8, 3), p.grad.count);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), p.grad.stops[2].pos, 0.001);
    const mid = colorAt(&p.grad, 0.25);
    try std.testing.expect((mid & 0xFF) > 0x20 and (mid & 0xFF) < 0xA0);
    removeStop(&p, 0);
    try std.testing.expectEqual(@as(u8, 2), p.grad.count);
}
