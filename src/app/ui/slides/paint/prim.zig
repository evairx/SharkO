const std = @import("std");
const motor = @import("motor");
const gpu = motor.renderer;
const paint_mod = @import("../paint.zig");

pub const Frame = paint_mod.Frame;

pub fn color(argb: u32, mul: f32) gpu.Color {
    const a = @as(f32, @floatFromInt((argb >> 24) & 0xFF)) / 255 * mul;
    return .{
        .r = @as(f32, @floatFromInt((argb >> 16) & 0xFF)) / 255 * a,
        .g = @as(f32, @floatFromInt((argb >> 8) & 0xFF)) / 255 * a,
        .b = @as(f32, @floatFromInt(argb & 0xFF)) / 255 * a,
        .a = a,
    };
}

pub fn cq(f: *const Frame, x0: f32, y0: f32, x1: f32, y1: f32, lx0: f32, ly0: f32, lx1: f32, ly1: f32, size: [4]f32, radii: [4]f32, fill: gpu.Color, border: gpu.Color, xform: [4]f32, extra: [4]f32) void {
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

fn extent(hw: f32, hh: f32, deg: f32) [4]f32 {
    const ang = deg * std.math.rad_per_deg;
    const c = @cos(ang);
    const s = @sin(ang);
    return .{ @abs(c) * hw + @abs(s) * hh, @abs(s) * hw + @abs(c) * hh, c, s };
}

pub fn clampRadii(r: [4]f32, hw: f32, hh: f32) [4]f32 {
    const lim = @min(hw, hh);
    return .{ std.math.clamp(r[0], 0, lim), std.math.clamp(r[1], 0, lim), std.math.clamp(r[2], 0, lim), std.math.clamp(r[3], 0, lim) };
}

pub fn box(f: *const Frame, cx: f32, cy: f32, hw: f32, hh: f32, deg: f32, radii: [4]f32, bw: f32, fill: gpu.Color, border: gpu.Color) void {
    if (!(hw > 0 and hh > 0)) return;
    const r = clampRadii(radii, hw, hh);
    const b = @min(@max(bw, 0), @min(hw, hh));
    const pad: f32 = 1.5;
    if (deg == 0) {
        cq(f, cx - hw - pad, cy - hh - pad, cx + hw + pad, cy + hh + pad, -hw - pad, -hh - pad, hw + pad, hh + pad, .{ hw, hh, b, gpu.mode_rect }, r, fill, border, .{ 1, 0, 0, 0 }, .{ 0, 0, 0, 0 });
        return;
    }
    const e = extent(hw, hh, deg);
    const ex = e[0] + pad;
    const ey = e[1] + pad;
    cq(f, cx - ex, cy - ey, cx + ex, cy + ey, -ex, -ey, ex, ey, .{ hw, hh, b, gpu.mode_rect_rotated }, r, fill, border, .{ e[2], e[3], 0, 0 }, .{ 0, 0, 0, 0 });
}

pub fn ellipse(f: *const Frame, cx: f32, cy: f32, rx: f32, ry: f32, deg: f32, fill: gpu.Color) void {
    if (!(rx > 0 and ry > 0) or fill.a <= 0) return;
    const e = extent(rx, ry, deg);
    const ex = e[0] + 1.5;
    const ey = e[1] + 1.5;
    cq(f, cx - ex, cy - ey, cx + ex, cy + ey, -ex, -ey, ex, ey, .{ ex, ey, 0, gpu.mode_ellipse }, .{ 0, 0, 0, 0 }, fill, .{}, .{ e[2], e[3], 0, 0 }, .{ 0, 0, rx, ry });
}

pub fn ring(f: *const Frame, cx: f32, cy: f32, rx: f32, ry: f32, deg: f32, bw: f32, col: gpu.Color) void {
    if (!(rx > 0 and ry > 0) or col.a <= 0) return;
    const e = extent(rx, ry, deg);
    const ex = e[0] + bw + 1.5;
    const ey = e[1] + bw + 1.5;
    cq(f, cx - ex, cy - ey, cx + ex, cy + ey, -ex, -ey, ex, ey, .{ rx, ry, bw, gpu.mode_ellipse_ring }, .{ 0, 0, 0, 0 }, col, .{}, .{ e[2], e[3], 0, 0 }, .{ 0, 0, 0, 0 });
}

pub fn rhombus(f: *const Frame, cx: f32, cy: f32, hw: f32, hh: f32, deg: f32, bw: f32, col: gpu.Color) void {
    if (!(hw > 0 and hh > 0) or col.a <= 0) return;
    const e = extent(hw, hh, deg);
    const ex = e[0] + bw + 1.5;
    const ey = e[1] + bw + 1.5;
    cq(f, cx - ex, cy - ey, cx + ex, cy + ey, -ex, -ey, ex, ey, .{ hw, hh, bw, gpu.mode_rhombus }, .{ 0, 0, 0, 0 }, col, .{}, .{ e[2], e[3], 0, 0 }, .{ 0, 0, 0, 0 });
}

pub fn segment(f: *const Frame, ax: f32, ay: f32, bx: f32, by: f32, r: f32, col: gpu.Color) void {
    if (col.a <= 0) return;
    const pad = r + 1.5;
    const x0 = @min(ax, bx) - pad;
    const y0 = @min(ay, by) - pad;
    const x1 = @max(ax, bx) + pad;
    const y1 = @max(ay, by) + pad;
    cq(f, x0, y0, x1, y1, x0, y0, x1, y1, .{ 0, 0, r, gpu.mode_segment }, .{ 0, 0, 0, 0 }, col, .{}, .{ 1, 0, 0, 0 }, .{ ax, ay, bx, by });
}

pub fn linear(f: *const Frame, x: f32, y: f32, w: f32, h: f32, radii: [4]f32, from: gpu.Color, to: gpu.Color, css_deg: f32) void {
    if (!(w > 0 and h > 0)) return;
    const hw = w / 2;
    const hh = h / 2;
    const ang = (css_deg - 90) * std.math.rad_per_deg;
    const dx = @cos(ang);
    const dy = @sin(ang);
    const ext = @abs(dx) * hw + @abs(dy) * hh;
    cq(f, x - 1, y - 1, x + w + 1, y + h + 1, -hw - 1, -hh - 1, hw + 1, hh + 1, .{ hw, hh, 0, gpu.mode_linear_gradient }, clampRadii(radii, hw, hh), from, to, .{ 1, 0, 0, 0 }, .{ dx, dy, @max(ext, 0.0001), 0 });
}

pub fn radial(f: *const Frame, x: f32, y: f32, w: f32, h: f32, radii: [4]f32, from: gpu.Color, to: gpu.Color) void {
    if (!(w > 0 and h > 0)) return;
    const hw = w / 2;
    const hh = h / 2;
    cq(f, x - 1, y - 1, x + w + 1, y + h + 1, -hw - 1, -hh - 1, hw + 1, hh + 1, .{ hw, hh, 0, gpu.mode_radial_gradient }, clampRadii(radii, hw, hh), from, to, .{ 1, 0, 0, 0 }, .{ 0, 0, hw * std.math.sqrt2, hh * std.math.sqrt2 });
}

pub fn shadow(f: *const Frame, x: f32, y: f32, w: f32, h: f32, radii: [4]f32, blur: f32, col: gpu.Color) void {
    if (!(w > 0 and h > 0) or col.a <= 0) return;
    const hw = w / 2;
    const hh = h / 2;
    const sigma = @max(blur / 3.0, 0.5);
    const pad = @max(blur, 1.0) + 1.0;
    cq(f, x - pad, y - pad, x + w + pad, y + h + pad, -hw - pad, -hh - pad, hw + pad, hh + pad, .{ hw, hh, 0, gpu.mode_shadow }, clampRadii(radii, hw, hh), col, .{}, .{ 1, 0, 0, 0 }, .{ sigma, 0, 0, 0 });
}

pub fn fillRect(f: *const Frame, x: f32, y: f32, w: f32, h: f32, col: gpu.Color) void {
    const x0 = @max(x, f.clip.x0);
    const y0 = @max(y, f.clip.y0);
    const x1 = @min(x + w, f.clip.x1);
    const y1 = @min(y + h, f.clip.y1);
    if (x1 <= x0 or y1 <= y0 or col.a <= 0) return;
    f.rr.rect(x0, y0, x1 - x0, y1 - y0, 0, 0, col, .{});
}
