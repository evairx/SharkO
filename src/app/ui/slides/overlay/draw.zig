const std = @import("std");
const motor = @import("motor");
const gpu = motor.renderer;
const paint_mod = @import("../paint.zig");

pub const Frame = paint_mod.Frame;

const theme = @import("../toolbar/theme.zig");

pub const select: u32 = theme.select;
pub const accent: u32 = theme.accent;
pub const white: u32 = 0xFFFFFFFF;

pub fn color(argb: u32, mul: f32) gpu.Color {
    const a = @as(f32, @floatFromInt((argb >> 24) & 0xFF)) / 255 * mul;
    return .{
        .r = @as(f32, @floatFromInt((argb >> 16) & 0xFF)) / 255 * a,
        .g = @as(f32, @floatFromInt((argb >> 8) & 0xFF)) / 255 * a,
        .b = @as(f32, @floatFromInt(argb & 0xFF)) / 255 * a,
        .a = a,
    };
}

fn cq(f: *const Frame, x0: f32, y0: f32, x1: f32, y1: f32, lx0: f32, ly0: f32, lx1: f32, ly1: f32, size: [4]f32, radii: [4]f32, fill: gpu.Color, border: gpu.Color, xform: [4]f32, extra: [4]f32) void {
    if (!(x1 > x0 and y1 > y0)) return;
    const cx0 = @max(x0, f.clip.x0);
    const cy0 = @max(y0, f.clip.y0);
    const cx1 = @min(x1, f.clip.x1);
    const cy1 = @min(y1, f.clip.y1);
    if (cx1 <= cx0 or cy1 <= cy0) return;
    const kx = (lx1 - lx0) / (x1 - x0);
    const ky = (ly1 - ly0) / (y1 - y0);
    f.rr.quadEx(cx0, cy0, cx1, cy1, lx0 + (cx0 - x0) * kx, ly0 + (cy0 - y0) * ky, lx0 + (cx1 - x0) * kx, ly0 + (cy1 - y0) * ky, size, radii, fill, border, xform, extra);
}

pub fn fillRect(f: *const Frame, x: f32, y: f32, w: f32, h: f32, col: gpu.Color) void {
    const x0 = @max(x, f.clip.x0);
    const y0 = @max(y, f.clip.y0);
    const x1 = @min(x + w, f.clip.x1);
    const y1 = @min(y + h, f.clip.y1);
    if (x1 <= x0 or y1 <= y0) return;
    f.rr.rect(x0, y0, x1 - x0, y1 - y0, 0, 0, col, .{});
}

pub fn box(f: *const Frame, x: f32, y: f32, w: f32, h: f32, radius: f32, bw: f32, fill: gpu.Color, border: gpu.Color) void {
    if (!(w > 0 and h > 0)) return;
    const hw = w / 2;
    const hh = h / 2;
    const r = @min(radius, @min(hw, hh));
    const b = @min(bw, @min(hw, hh));
    const pad: f32 = 1;
    cq(f, x - pad, y - pad, x + w + pad, y + h + pad, -hw - pad, -hh - pad, hw + pad, hh + pad, .{ hw, hh, b, gpu.mode_rect }, .{ r, r, r, r }, fill, border, .{ 1, 0, 0, 0 }, .{ 0, 0, 0, 0 });
}

pub fn turned(f: *const Frame, cx: f32, cy: f32, hw: f32, hh: f32, deg: f32, radius: f32, bw: f32, fill: gpu.Color, border: gpu.Color) void {
    if (!(hw > 0 and hh > 0)) return;
    if (deg == 0) return box(f, cx - hw, cy - hh, hw * 2, hh * 2, radius, bw, fill, border);
    const ang = deg * std.math.rad_per_deg;
    const c = @cos(ang);
    const sn = @sin(ang);
    const pad: f32 = 1.5;
    const ex = @abs(c) * hw + @abs(sn) * hh + pad;
    const ey = @abs(sn) * hw + @abs(c) * hh + pad;
    const r = @min(radius, @min(hw, hh));
    const b = @min(bw, @min(hw, hh));
    cq(f, cx - ex, cy - ey, cx + ex, cy + ey, -ex, -ey, ex, ey, .{ hw, hh, b, gpu.mode_rect_rotated }, .{ r, r, r, r }, fill, border, .{ c, sn, 0, 0 }, .{ 0, 0, 0, 0 });
}

pub fn line(f: *const Frame, ax: f32, ay: f32, bx: f32, by: f32, r: f32, col: gpu.Color) void {
    const pad = r + 1.5;
    const x0 = @min(ax, bx) - pad;
    const y0 = @min(ay, by) - pad;
    const x1 = @max(ax, bx) + pad;
    const y1 = @max(ay, by) + pad;
    cq(f, x0, y0, x1, y1, x0, y0, x1, y1, .{ 0, 0, r, gpu.mode_segment }, .{ 0, 0, 0, 0 }, col, .{}, .{ 1, 0, 0, 0 }, .{ ax, ay, bx, by });
}

pub fn textWidth(f: *const Frame, msg: []const u8, size_l: f32, weight: u16) f32 {
    const prev = f.ts.useWeight(weight);
    defer f.ts.restoreFace(prev);
    return f.ts.width(msg, size_l * f.k);
}

pub fn text(f: *const Frame, msg: []const u8, x: f32, y: f32, size_l: f32, weight: u16, col: gpu.Color) void {
    const ts = f.ts;
    const prev = ts.useWeight(weight);
    defer ts.restoreFace(prev);
    const size = size_l * f.k;
    const m = ts.font.metrics(size);
    var pen = x;
    const baseline = @round(y + m.ascent);
    var view = std.unicode.Utf8View.init(msg) catch return;
    var iter = view.iterator();
    while (iter.nextCodepoint()) |cp| {
        const g = ts.glyphIndex(cp);
        const cg = ts.cachedStyled(f.rr, g, size, false);
        if (cg.w > 0) f.rr.glyphClipped(@round(pen - cg.shift) + cg.left, baseline + cg.top, cg.region, col, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
        pen += ts.font.advance(g, size);
    }
}

pub fn pill(f: *const Frame, msg: []const u8, cx: f32, top: f32) void {
    const k = f.k;
    const tw = textWidth(f, msg, 12, 700);
    const w = tw + 18 * k;
    const h = 23 * k;
    const x = cx - w / 2;
    shadowBox(f, x, top + 6 * k, w, h, 6 * k, 18 * k, color(0x6B000000, 1));
    box(f, x - k, top - k, w + 2 * k, h + 2 * k, 7 * k, k, .{}, color(theme.fgA(14), 1));
    box(f, x, top, w, h, 6 * k, 0, color(theme.surface, 1), .{});
    const m = f.ts.font.metrics(12 * k);
    text(f, msg, cx - tw / 2, top + (h - (m.ascent + m.descent)) / 2, 12, 700, color(theme.fg, 1));
}

fn shadowBox(f: *const Frame, x: f32, y: f32, w: f32, h: f32, r: f32, blur: f32, col: gpu.Color) void {
    const hw = w / 2;
    const hh = h / 2;
    const sigma = @max(blur / 2, 0.5);
    const pad = blur * 1.5 + 1;
    const rr = @min(r, @min(hw, hh));
    cq(f, x - pad, y - pad, x + w + pad, y + h + pad, -hw - pad, -hh - pad, hw + pad, hh + pad, .{ hw, hh, 0, gpu.mode_shadow }, .{ rr, rr, rr, rr }, col, .{}, .{ 1, 0, 0, 0 }, .{ sigma, 0, 0, 0 });
}
