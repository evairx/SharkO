const std = @import("std");
const motor = @import("motor");
const gpu = motor.renderer;
const model = motor.deck.model;
const prim = @import("prim.zig");
const raster = @import("raster.zig");
const paint_mod = @import("../paint.zig");

const Frame = paint_mod.Frame;

pub const Geo = struct {
    cx: f32,
    cy: f32,
    hw: f32,
    hh: f32,
    rot: f32,
    zoom: f32,
};

pub fn geo(f: *const Frame, e: *const model.Element) Geo {
    return .{
        .cx = f.px(e.x + e.w / 2),
        .cy = f.py(e.y + e.h / 2),
        .hw = @max(e.w, 0) * f.zoom / 2,
        .hh = @max(e.h, 0) * f.zoom / 2,
        .rot = e.rot,
        .zoom = f.zoom,
    };
}

pub fn radiiPx(e: *const model.Element, zoom: f32) [4]f32 {
    const r = e.radii.clamped(e.w, e.h);
    return .{ r.tl * zoom, r.tr * zoom, r.br * zoom, r.bl * zoom };
}

fn solidOf(fill: model.Fill) ?u32 {
    return switch (fill) {
        .none => 0,
        .solid => |c| c,
        .gradient => null,
    };
}

pub fn shadow(f: *const Frame, e: *const model.Element, alpha: f32) void {
    const sh = e.shadow;
    if (!sh.visible()) return;
    if (e.fill == .none and !e.borders.any() and e.body != .image and e.body != .table) return;
    const g = geo(f, e);
    const col = prim.color(sh.color, alpha);
    const dx = sh.x * f.zoom;
    const dy = sh.y * f.zoom;
    const r = radiiPx(e, f.zoom);
    if (g.rot == 0) {
        const rr: [4]f32 = if (e.body == .shape and e.body.shape == .ellipse) .{ g.hw, g.hw, g.hw, g.hw } else r;
        prim.shadow(f, g.cx - g.hw + dx, g.cy - g.hh + dy, g.hw * 2, g.hh * 2, rr, sh.blur * f.zoom, col);
        return;
    }
    var soft = col;
    soft.r *= 0.6;
    soft.g *= 0.6;
    soft.b *= 0.6;
    soft.a *= 0.6;
    prim.box(f, g.cx + dx, g.cy + dy, g.hw, g.hh, g.rot, r, 0, soft, .{});
}

pub fn paintLine(f: *const Frame, e: *const model.Element, alpha: f32) void {
    var line: ?model.Line = null;
    for (e.borders.sides) |l| {
        if (l.visible()) {
            line = l;
            break;
        }
    }
    if (line == null) {
        const c: ?u32 = switch (e.fill) {
            .solid => |c| c,
            .gradient => |gr| if (gr.count > 0) gr.stops[0].color else null,
            .none => null,
        };
        if (c) |v| line = .{ .width = 2, .color = v };
    }
    const l = line orelse return;
    const g = geo(f, e);
    const ang = g.rot * std.math.rad_per_deg;
    const dx = @cos(ang) * g.hw;
    const dy = @sin(ang) * g.hw;
    const r = @max(l.width * f.zoom, 0.75) / 2;
    if (l.dash == .solid) {
        prim.segment(f, g.cx - dx, g.cy - dy, g.cx + dx, g.cy + dy, r, prim.color(l.color, alpha));
        return;
    }
    const unit = @max(l.width * f.zoom, 1);
    const on: f32 = if (l.dash == .dash) unit * 4 else unit;
    const period: f32 = if (l.dash == .dash) unit * 7 else unit * 2;
    const len = g.hw * 2;
    if (len <= 0) return;
    var s: f32 = 0;
    var guard: usize = 0;
    while (s < len and guard < 4096) : (guard += 1) {
        const e0 = s / len;
        const e1 = @min(s + on, len) / len;
        prim.segment(f, g.cx - dx + 2 * dx * e0, g.cy - dy + 2 * dy * e0, g.cx - dx + 2 * dx * e1, g.cy - dy + 2 * dy * e1, r, prim.color(l.color, alpha));
        s += period;
    }
}

pub fn paintBox(f: *const Frame, e: *const model.Element, kind: model.ShapeKind, alpha: f32) void {
    if (kind == .line) return paintLine(f, e, alpha);
    const has_border = e.borders.any();
    if (e.fill == .none and !has_border) return;
    const g = geo(f, e);
    if (g.hw <= 0 or g.hh <= 0) return;
    const uni = e.borders.uniform();
    const simple_border = !has_border or (uni != null and uni.?.dash == .solid);
    if (simple_border) {
        if (solidOf(e.fill)) |c| {
            if (fast(f, e, kind, g, c, uni, alpha)) return;
        } else if (gradientFast(f, e, kind, g, uni, alpha)) return;
    }
    rasterized(f, e, kind, g, alpha);
}

fn fast(f: *const Frame, e: *const model.Element, kind: model.ShapeKind, g: Geo, fill: u32, uni: ?model.Line, alpha: f32) bool {
    const bl: model.Line = if (uni) |l| (if (l.visible()) l else .{}) else .{};
    const bw = if (bl.visible()) bl.width * f.zoom else 0;
    const fc = prim.color(fill, alpha);
    const bc = prim.color(bl.color, alpha);
    switch (kind) {
        .rect => {
            const r = radiiPx(e, f.zoom);
            const half = bw / 2;
            const rr: [4]f32 = .{ r[0] + half, r[1] + half, r[2] + half, r[3] + half };
            if (bw > 0 and fc.a > 0) {
                prim.box(f, g.cx, g.cy, g.hw + half, g.hh + half, g.rot, rr, bw, fc, bc);
            } else if (bw > 0) {
                prim.box(f, g.cx, g.cy, g.hw + half, g.hh + half, g.rot, rr, bw, .{}, bc);
            } else prim.box(f, g.cx, g.cy, g.hw, g.hh, g.rot, r, 0, fc, .{});
            return true;
        },
        .ellipse => {
            prim.ellipse(f, g.cx, g.cy, g.hw, g.hh, g.rot, fc);
            if (bw > 0) prim.ring(f, g.cx, g.cy, g.hw, g.hh, g.rot, bw, bc);
            return true;
        },
        .diamond => {
            prim.rhombus(f, g.cx, g.cy, g.hw, g.hh, g.rot, 0, fc);
            if (bw > 0) prim.rhombus(f, g.cx, g.cy, g.hw, g.hh, g.rot, bw, bc);
            return true;
        },
        else => return false,
    }
}

fn gradientFast(f: *const Frame, e: *const model.Element, kind: model.ShapeKind, g: Geo, uni: ?model.Line, alpha: f32) bool {
    if (kind != .rect or g.rot != 0) return false;
    const gr = switch (e.fill) {
        .gradient => |v| v,
        else => return false,
    };
    if (gr.count != 2 or gr.stops[0].pos > 0.01 or gr.stops[1].pos < 0.99) return false;
    const r = radiiPx(e, f.zoom);
    const a = prim.color(gr.stops[0].color, alpha);
    const b = prim.color(gr.stops[1].color, alpha);
    const x = g.cx - g.hw;
    const y = g.cy - g.hh;
    if (gr.kind == .linear) prim.linear(f, x, y, g.hw * 2, g.hh * 2, r, a, b, gr.angle) else prim.radial(f, x, y, g.hw * 2, g.hh * 2, r, a, b);
    if (uni) |l| {
        if (l.visible()) {
            const half = l.width * f.zoom / 2;
            prim.box(f, g.cx, g.cy, g.hw + half, g.hh + half, 0, .{ r[0] + half, r[1] + half, r[2] + half, r[3] + half }, l.width * f.zoom, .{}, prim.color(l.color, alpha));
        }
    }
    return true;
}

fn keyOf(e: *const model.Element, kind: model.ShapeKind, iw: usize, ih: usize, zoom: f32) u64 {
    var h = std.hash.Wyhash.init(0x5a9e);
    const dims = [4]u32{ @intCast(iw), @intCast(ih), @intFromEnum(kind), @bitCast(zoom) };
    h.update(std.mem.asBytes(&dims));
    const geo_bits = [6]u32{ @bitCast(e.w), @bitCast(e.h), @bitCast(e.radii.tl), @bitCast(e.radii.tr), @bitCast(e.radii.br), @bitCast(e.radii.bl) };
    h.update(std.mem.asBytes(&geo_bits));
    switch (e.fill) {
        .none => h.update("n"),
        .solid => |c| h.update(std.mem.asBytes(&c)),
        .gradient => |gr| {
            const head = [3]u32{ @intFromEnum(gr.kind), @bitCast(gr.angle), gr.count };
            h.update(std.mem.asBytes(&head));
            for (gr.stops[0..@min(gr.count, model.max_stops)]) |st| {
                const v = [2]u32{ @bitCast(st.pos), st.color };
                h.update(std.mem.asBytes(&v));
            }
        },
    }
    for (e.borders.sides) |l| {
        const v = [3]u32{ @bitCast(l.width), l.color, @intFromEnum(l.dash) };
        h.update(std.mem.asBytes(&v));
    }
    return h.final() | 1;
}

fn rasterized(f: *const Frame, e: *const model.Element, kind: model.ShapeKind, g: Geo, alpha: f32) void {
    var bmax: f32 = 0;
    for (e.borders.sides) |l| {
        if (l.visible()) bmax = @max(bmax, l.width);
    }
    const pad = @ceil(bmax * f.zoom / 2 + 2);
    const iw: usize = @intFromFloat(@min(@ceil(g.hw * 2 + pad * 2), 4096));
    const ih: usize = @intFromFloat(@min(@ceil(g.hh * 2 + pad * 2), 4096));
    if (iw < 2 or ih < 2) return;
    const ps = &f.s.painter;
    const key = keyOf(e, kind, iw, ih, f.zoom);
    const img = ps.pool.find(key) orelse blk: {
        const slot = ps.pool.alloc(key, iw, ih) orelse return;
        draw(ps, slot.px, iw, ih, pad, e, kind, f.zoom);
        break :blk slot.img;
    };
    const fw: f32 = @floatFromInt(iw);
    const fh: f32 = @floatFromInt(ih);
    f.rr.drawImageRotatedClipped(g.cx - fw / 2, g.cy - fh / 2, fw, fh, img, g.rot * std.math.rad_per_deg, alpha, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
}

fn draw(ps: *paint_mod.PaintState, px: []u8, iw: usize, ih: usize, pad: f32, e: *const model.Element, kind: model.ShapeKind, zoom: f32) void {
    const a = ps.a;
    ps.cov.resize(a, iw) catch return;
    var cv = raster.Canvas{ .a = a, .px = px, .w = iw, .h = ih, .cov = ps.cov.items };
    const w = e.w * zoom;
    const h = e.h * zoom;
    const fw: f32 = @floatFromInt(iw);
    const fh: f32 = @floatFromInt(ih);
    const ox = (fw - w) / 2;
    const oy = (fh - h) / 2;
    var r = e.radii;
    r.tl *= zoom;
    r.tr *= zoom;
    r.br *= zoom;
    r.bl *= zoom;
    raster.outline(a, &ps.pts, kind, ox, oy, w, h, r);
    _ = pad;
    const p = raster.Paint{ .fill = e.fill, .w = w, .h = h, .ox = ox, .oy = oy };
    cv.fillPoly(ps.pts.items, &p);
    if (!e.borders.any()) return;
    const per_side = kind == .rect and e.radii.uniform() != null and e.radii.tl <= 0.01 and e.borders.uniform() == null;
    if (per_side) {
        cv.strokeRing(ps.pts.items, &e.borders.sides, zoom, 1);
        return;
    }
    var line: model.Line = .{};
    for (e.borders.sides) |l| {
        if (l.visible()) {
            line = l;
            break;
        }
    }
    cv.strokeRing(ps.pts.items, &.{line}, zoom, 1);
}
