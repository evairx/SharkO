const std = @import("std");
const ocean_backdrop = @import("../ocean_backdrop.zig");
const pixel = @import("pixel.zig");
const raster = @import("../raster.zig");
const clamp01 = pixel.clamp01;
const u8v = pixel.u8v;
const blend = pixel.blend;
const irect = raster.irect;
const Raster = raster.Raster;

pub fn quad(self: *Raster, v: []const f32) void {
    const x0 = v[0];
    const y0 = v[1];
    const x1 = v[2];
    const y1 = v[3];
    if (!(x1 > x0 and y1 > y0)) return;
    const bx0 = @as(i32, @intFromFloat(@ceil(x0 - 0.5)));
    const by0 = @as(i32, @intFromFloat(@ceil(y0 - 0.5)));
    const bx1 = @as(i32, @intFromFloat(@ceil(x1 - 0.5)));
    const by1 = @as(i32, @intFromFloat(@ceil(y1 - 0.5)));
    const mode = @as(u8, @intFromFloat(v[11]));
    for (self.clips.items) |c| {
        const cx0 = @max(bx0, c.x0);
        const cy0 = @max(by0, c.y0);
        const cx1 = @min(bx1, c.x1);
        const cy1 = @min(by1, c.y1);
        if (cx0 >= cx1 or cy0 >= cy1) continue;
        if (mode == 1) {
            self.glyph(v, cx0, cy0, cx1, cy1);
        } else if (mode == 3 or mode == 4 or mode == 5) {
            self.nativeEffect(v, cx0, cy0, cx1, cy1, mode);
        } else if (mode == 6 or mode == 7) {
            self.gradient(v, cx0, cy0, cx1, cy1, mode);
        } else if (mode == 8) {
            self.circle(v, cx0, cy0, cx1, cy1);
        } else if (mode == 10) {
            self.ellipse(v, cx0, cy0, cx1, cy1);
        } else if (mode == 11) {
            self.oceanFallback(v, cx0, cy0, cx1, cy1);
        } else if (mode == 12 or mode == 15 or mode == 16) {} else if (mode == 14) {
            self.boxShadow(v, cx0, cy0, cx1, cy1);
        } else {
            self.rect(v, cx0, cy0, cx1, cy1);
        }
    }
}

pub fn quadClip(self: *Raster, v: []const f32, c: irect) void {
    const x0 = v[0];
    const y0 = v[1];
    const x1 = v[2];
    const y1 = v[3];
    if (!(x1 > x0 and y1 > y0)) return;
    const bx0 = @as(i32, @intFromFloat(@ceil(x0 - 0.5)));
    const by0 = @as(i32, @intFromFloat(@ceil(y0 - 0.5)));
    const bx1 = @as(i32, @intFromFloat(@ceil(x1 - 0.5)));
    const by1 = @as(i32, @intFromFloat(@ceil(y1 - 0.5)));
    const cx0 = @max(bx0, c.x0);
    const cy0 = @max(by0, c.y0);
    const cx1 = @min(bx1, c.x1);
    const cy1 = @min(by1, c.y1);
    if (cx0 >= cx1 or cy0 >= cy1) return;
    const mode = @as(u8, @intFromFloat(v[11]));
    if (mode == 1) {
        self.glyph(v, cx0, cy0, cx1, cy1);
    } else if (mode == 3 or mode == 4 or mode == 5) {
        self.nativeEffect(v, cx0, cy0, cx1, cy1, mode);
    } else if (mode == 6 or mode == 7) {
        self.gradient(v, cx0, cy0, cx1, cy1, mode);
    } else if (mode == 8) {
        self.circle(v, cx0, cy0, cx1, cy1);
    } else if (mode == 10) {
        self.ellipse(v, cx0, cy0, cx1, cy1);
    } else if (mode == 11) {
        self.oceanFallback(v, cx0, cy0, cx1, cy1);
    } else if (mode == 12 or mode == 15 or mode == 16) {} else if (mode == 14) {
        self.boxShadow(v, cx0, cy0, cx1, cy1);
    } else {
        self.rect(v, cx0, cy0, cx1, cy1);
    }
}

pub fn erfApprox1(x: f32) f32 {
    const s: f32 = if (x < 0) -1.0 else 1.0;
    const a = @abs(x);
    var t = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
    t *= t;
    return s - s / (t * t);
}

pub fn boxShadow(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
    const x0 = v[0];
    const y0 = v[1];
    const x1 = v[2];
    const y1 = v[3];
    const px0 = v[4];
    const py0 = v[5];
    const px1 = v[6];
    const py1 = v[7];
    const hw = v[8];
    const hh = v[9];
    const tl = v[12];
    const tr = v[13];
    const br = v[14];
    const bl = v[15];
    const fr = v[16];
    const fg = v[17];
    const fb = v[18];
    const fa = v[19];
    const sigma = @max(v[28], 0.5);
    const inv_sqrt2_sigma = 0.70710678 / sigma;
    const inv_2sigma2 = 1.0 / (2.0 * sigma * sigma);
    const inv_norm = 1.0 / (2.50662827 * sigma);
    const sx = (px1 - px0) / (x1 - x0);
    const sy = (py1 - py0) / (y1 - y0);

    var y = iy0;
    while (y < iy1) : (y += 1) {
        const py = py0 + (@as(f32, @floatFromInt(y)) + 0.5 - y0) * sy;
        const low = py - hh;
        const high = py + hh;
        const start = std.math.clamp(-3.0 * sigma, low, high);
        const end = std.math.clamp(3.0 * sigma, low, high);
        const span = end - start;
        if (span <= 0) continue;
        const step = span / 8.0;
        const drow = self.px[@intCast(y * self.stride)..];
        var x = ix0;
        while (x < ix1) : (x += 1) {
            const px = px0 + (@as(f32, @floatFromInt(x)) + 0.5 - x0) * sx;
            const corner_raw = if (py < 0) (if (px < 0) tl else tr) else (if (px < 0) bl else br);
            const c = @min(corner_raw, @min(hw, hh));
            var sy_off = start + step * 0.5;
            var val: f32 = 0;
            for (0..8) |_| {
                const yy = py - sy_off;
                const delta = @min(hh - c - @abs(yy), 0.0);
                const curved = hw - c + @sqrt(@max(0.0, c * c - delta * delta));
                const int_a = 0.5 + 0.5 * erfApprox1((px - curved) * inv_sqrt2_sigma);
                const int_b = 0.5 + 0.5 * erfApprox1((px + curved) * inv_sqrt2_sigma);
                const g = @exp(-(sy_off * sy_off) * inv_2sigma2) * inv_norm;
                val += (int_b - int_a) * g * step;
                sy_off += step;
            }
            const cov = clamp01(val);
            if (cov <= 0.001) continue;
            const sr = u8v(fr * cov);
            const sg = u8v(fg * cov);
            const sb = u8v(fb * cov);
            const sa = u8v(fa * cov);
            if (sa == 0) continue;
            blend(&drow[@intCast(x)], sr, sg, sb, sa);
        }
    }
}

pub fn oceanFallback(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
    ocean_backdrop.paint(self.px, self.stride, v[0], v[1], v[2] - v[0], v[3] - v[1], ix0, iy0, ix1, iy1);
}

pub fn ellipse(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
    const x0 = v[0];
    const y0 = v[1];
    const x1 = v[2];
    const y1 = v[3];
    const bx = (v[6] - v[4]) / (x1 - x0);
    const by = (v[7] - v[5]) / (y1 - y0);
    const fill = [4]f32{ v[16], v[17], v[18], v[19] };
    if (u8v(fill[3]) == 0 and (u8v(fill[0]) | u8v(fill[1]) | u8v(fill[2])) == 0) return;
    const c = v[24];
    const s = v[25];
    const rx = @max(v[30], 0.0001);
    const ry = @max(v[31], 0.0001);
    const aa = 1.0 / rx;
    const ab = 1.0 / ry;
    const inv_rx2 = aa * aa;
    const inv_ry2 = ab * ab;

    var y = iy0;
    while (y < iy1) : (y += 1) {
        const py = v[5] + (@as(f32, @floatFromInt(y)) + 0.5 - y0) * by;
        const row = self.px[@intCast(y * self.stride + ix0)..@intCast(y * self.stride + ix1)];
        for (row, 0..) |*dst, i| {
            const px = v[4] + (@as(f32, @floatFromInt(ix0 + @as(i32, @intCast(i)))) + 0.5 - x0) * bx;
            const lx = c * px + s * py;
            const ly = -s * px + c * py;
            const nx = lx * aa;
            const ny = ly * ab;
            const d = @sqrt(nx * nx + ny * ny);
            const opacity = if (d < 0.001) @as(f32, 1.0) else blk: {
                const gx = lx * inv_rx2;
                const gy = ly * inv_ry2;
                const grad = @max(@sqrt(gx * gx + gy * gy), 1e-6);
                const dist_px = (d - 1.0) * d / grad;
                break :blk clamp01(0.5 - dist_px);
            };
            if (opacity <= 0) continue;
            blend(dst, u8v(fill[0] * opacity), u8v(fill[1] * opacity), u8v(fill[2] * opacity), u8v(fill[3] * opacity));
        }
    }
}

pub fn circle(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
    const x0 = v[0];
    const y0 = v[1];
    const x1 = v[2];
    const y1 = v[3];
    const bx = (v[6] - v[4]) / (x1 - x0);
    const by = (v[7] - v[5]) / (y1 - y0);
    const half_thick = v[10] * 0.5;
    const fill = [4]f32{ v[16], v[17], v[18], v[19] };
    if (u8v(fill[3]) == 0 and (u8v(fill[0]) | u8v(fill[1]) | u8v(fill[2])) == 0) return;
    const cx = v[28];
    const cy = v[29];
    const radius = v[30];

    var y = iy0;
    while (y < iy1) : (y += 1) {
        const py = v[5] + (@as(f32, @floatFromInt(y)) + 0.5 - y0) * by;
        const dy = py - cy;
        const dyy = dy * dy;
        const row = self.px[@intCast(y * self.stride + ix0)..@intCast(y * self.stride + ix1)];
        for (row, 0..) |*dst, i| {
            const px = v[4] + (@as(f32, @floatFromInt(ix0 + @as(i32, @intCast(i)))) + 0.5 - x0) * bx;
            const dx = px - cx;
            const dist = @sqrt(dx * dx + dyy);
            const signed = @abs(dist - radius) - half_thick;
            const opacity = clamp01(0.5 - signed);
            if (opacity <= 0) continue;
            blend(dst, u8v(fill[0] * opacity), u8v(fill[1] * opacity), u8v(fill[2] * opacity), u8v(fill[3] * opacity));
        }
    }
}

pub fn gradient(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32, mode: u8) void {
    const x0 = v[0];
    const y0 = v[1];
    const x1 = v[2];
    const y1 = v[3];
    const bx = (v[6] - v[4]) / (x1 - x0);
    const by = (v[7] - v[5]) / (y1 - y0);
    const hw = v[8];
    const hh = v[9];
    const radii = [4]f32{ v[12], v[13], v[14], v[15] };
    const from = [4]f32{ v[16], v[17], v[18], v[19] };
    const to = [4]f32{ v[20], v[21], v[22], v[23] };
    const ax = v[28];
    const ay = v[29];
    const extent = @max(v[30], 0.0001);

    var y = iy0;
    while (y < iy1) : (y += 1) {
        const py = v[5] + (@as(f32, @floatFromInt(y)) + 0.5 - y0) * by;
        const row = self.px[@intCast(y * self.stride + ix0)..@intCast(y * self.stride + ix1)];
        for (row, 0..) |*dst, i| {
            const px = v[4] + (@as(f32, @floatFromInt(ix0 + @as(i32, @intCast(i)))) + 0.5 - x0) * bx;
            const radius = if (py < 0)
                (if (px < 0) radii[0] else radii[1])
            else
                (if (px < 0) radii[3] else radii[2]);
            const qx = @abs(px) - hw + radius;
            const qy = @abs(py) - hh + radius;
            const outside_x = @max(qx, 0);
            const outside_y = @max(qy, 0);
            const distance = @sqrt(outside_x * outside_x + outside_y * outside_y) +
                @min(@max(qx, qy), 0) - radius;
            const alpha = clamp01(0.5 - distance);
            if (alpha <= 0) continue;
            var t: f32 = undefined;
            if (mode == 6) {
                t = (px * ax + py * ay) / extent * 0.5 + 0.5;
            } else {
                const dx = px - ax;
                const dy = py - ay;
                const ry = if (v[31] > 0) v[31] else extent;
                const c = v[24];
                const s = v[25];
                const lx = c * dx + s * dy;
                const ly = -s * dx + c * dy;
                const nx = lx / extent;
                const ny = ly / ry;
                t = @sqrt(nx * nx + ny * ny);
            }
            t = clamp01(t);
            const cr = from[0] + (to[0] - from[0]) * t;
            const cg = from[1] + (to[1] - from[1]) * t;
            const cb = from[2] + (to[2] - from[2]) * t;
            const ca = from[3] + (to[3] - from[3]) * t;
            blend(dst, u8v(cr * alpha), u8v(cg * alpha), u8v(cb * alpha), u8v(ca * alpha));
        }
    }
}
