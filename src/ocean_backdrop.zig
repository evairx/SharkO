//! The still ocean that stands in for the `mode_ocean` shader on the CPU: water colour by depth,
//! the underside of the surface, light shafts, the seafloor and a vignette. The CPU rasterizer
//! (`raster.zig`) draws the app's first frames with it, and the launcher exe draws its own first
//! frame with it, so both show the same water.
const std = @import("std");

/// Paints the still ocean of a view whose top-left is at (`x0`, `y0`) and size `view_w` x
/// `view_h` (device px) into the pixels [ix0, ix1) x [iy0, iy1) of `px` (0x00RRGGBB rows of
/// `stride` pixels). The rect must lie inside `px`.
pub fn paint(px: []u32, stride: i32, x0: f32, y0: f32, view_w: f32, view_h: f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
    const w = @max(view_w, 1.0);
    const h = @max(view_h, 1.0);
    // World units from the view centre to its side edge, per unit of distance.
    const half_span = w / h * ocean_tan_half_fov;
    const lanes = OceanV{ 0, 1, 2, 3, 4, 5, 6, 7 };
    const ndc_step: OceanV = @splat(2.0 / w);
    const one: OceanV = @splat(1.0);
    const zero: OceanV = @splat(0.0);

    var y = iy0;
    while (y < iy1) : (y += 1) {
        const vy = clamp01((@as(f32, @floatFromInt(y)) + 0.5 - y0) / h);
        const ray_y = (1.0 - vy * 2.0) * ocean_tan_half_fov;

        // 1. Water colour by view elevation, lit from above, plus the mean ambient shimmer.
        var base = oceanDepthColor(vy);
        const glow = @exp(-vy * 3.4);
        const shimmer = 0.035 * @exp(-vy * 2.15);
        base[0] += 0.040 * glow + 0.18 * shimmer;
        base[1] += 0.20 * glow + 0.62 * shimmer;
        base[2] += 0.30 * glow + 0.84 * shimmer;

        // 2. The underside of the surface: its even sheet of light goes in the row colour,
        // the swell and the caustic network vary along the row.
        var surf_dist: f32 = 0;
        var surf_vis: f32 = 0;
        if (ray_y > 0) {
            surf_dist = ocean_surface_height / ray_y;
            surf_vis = @exp(-surf_dist / 8.5) * smoothstep(0.0, 0.05, ray_y);
            const sheet = 0.30 + 0.30 * smoothstep(0.02, 0.30, ray_y);
            base[0] += 0.16 * sheet * surf_vis;
            base[1] += 0.50 * sheet * surf_vis;
            base[2] += 0.70 * sheet * surf_vis;
        }
        const surf_on = surf_vis > 0.003;

        // 3. Light shafts crossing this row: centre, half width and strength in pixels.
        var shaft_cx: [ocean_shafts.len]f32 = undefined;
        var shaft_inv_hw: [ocean_shafts.len]f32 = undefined;
        var shaft_lo: [ocean_shafts.len]f32 = undefined;
        var shaft_hi: [ocean_shafts.len]f32 = undefined;
        var shaft_amp: [ocean_shafts.len]f32 = undefined;
        for (ocean_shafts, 0..) |sh, i| {
            const hy = ray_y * sh.dist;
            const below = ocean_surface_height - hy;
            const in_water = below >= 0 and hy >= -ocean_floor_depth;
            const px_per_unit = 0.5 * w / (sh.dist * half_span);
            const hw_px = sh.half_width * px_per_unit;
            // Columns lean a little as they descend, as in the shader.
            const cx = (1.0 + (sh.x - below * 0.24) / (sh.dist * half_span)) * 0.5 * w;
            shaft_cx[i] = cx;
            shaft_inv_hw[i] = 1.0 / hw_px;
            shaft_lo[i] = cx - 2.0 * hw_px;
            shaft_hi[i] = cx + 2.0 * hw_px;
            shaft_amp[i] = if (in_water) sh.strength * 0.25 * @exp(-below * 0.30) * @exp(-sh.dist / 15.0) else 0;
        }

        // 5. The seafloor shows through a lot of water: the row fades toward the sand colour.
        var floor_mix: f32 = 0;
        if (ray_y < 0) floor_mix = @exp(-(ocean_floor_depth / -ray_y) / 8.0);
        const keep: OceanV = @splat(1.0 - floor_mix);
        const ground_r: OceanV = @splat(0.034 * floor_mix);
        const ground_g: OceanV = @splat(0.131 * floor_mix);
        const ground_b: OceanV = @splat(0.205 * floor_mix);

        // 6. Vignette, split into row and column terms.
        const dv = vy - 0.42;
        const vig_row: OceanV = @splat(dv * dv);

        const base_r: OceanV = @splat(base[0]);
        const base_g: OceanV = @splat(base[1]);
        const base_b: OceanV = @splat(base[2]);
        const surf_x: OceanV = @splat(half_span * surf_dist);
        const surf_vis_v: OceanV = @splat(surf_vis);
        const row_start: usize = @intCast(y * stride);

        var x = ix0;
        while (x < ix1) : (x += 8) {
            const px_x = @as(OceanV, @splat(@as(f32, @floatFromInt(x)) + 0.5 - x0)) + lanes;
            const ndc = px_x * ndc_step - one;
            var cr = base_r;
            var cg = base_g;
            var cb = base_b;

            if (surf_on) {
                const sx = ndc * surf_x;
                const sz = surf_dist;
                const warp = fastSin8(sx * @as(OceanV, @splat(0.8)) + @as(OceanV, @splat(0.6 * sz + 1.3))) * @as(OceanV, @splat(0.45));
                const q = sx + warp;
                const wave = fastSin8(q * @as(OceanV, @splat(3.1)) + @as(OceanV, @splat(0.9 * sz))) +
                    fastSin8(q * @as(OceanV, @splat(-1.7)) + @as(OceanV, @splat(2.6 * sz + 2.1))) +
                    fastSin8(q * @as(OceanV, @splat(-1.4)) + @as(OceanV, @splat(-2.9 * sz + 4.0)));
                var ridge = @max(one - @abs(wave) * @as(OceanV, @splat(0.42)), zero);
                ridge = ridge * ridge;
                ridge = ridge * ridge;
                const swell = fastSin8(sx * @as(OceanV, @splat(0.62)) + @as(OceanV, @splat(0.35 * sz))) * surf_vis_v;
                ridge *= surf_vis_v;
                cr += swell * @as(OceanV, @splat(0.016)) + ridge * @as(OceanV, @splat(0.186));
                cg += swell * @as(OceanV, @splat(0.050)) + ridge * @as(OceanV, @splat(0.484));
                cb += swell * @as(OceanV, @splat(0.070)) + ridge * @as(OceanV, @splat(0.595));
            }

            const chunk_lo = @as(f32, @floatFromInt(x)) - x0;
            const chunk_hi = chunk_lo + 8.0;
            var light: OceanV = zero;
            for (0..ocean_shafts.len) |i| {
                if (shaft_amp[i] <= 0.002 or shaft_hi[i] < chunk_lo or shaft_lo[i] > chunk_hi) continue;
                const dx = (px_x - @as(OceanV, @splat(shaft_cx[i]))) * @as(OceanV, @splat(shaft_inv_hw[i]));
                var bump = @max(one - dx * dx * @as(OceanV, @splat(0.25)), zero);
                bump = bump * bump;
                bump = bump * bump;
                light += bump * @as(OceanV, @splat(shaft_amp[i]));
            }
            cr += light * @as(OceanV, @splat(0.20));
            cg += light * @as(OceanV, @splat(0.66));
            cb += light * @as(OceanV, @splat(0.84));

            cr = cr * keep + ground_r;
            cg = cg * keep + ground_g;
            cb = cb * keep + ground_b;

            const hx = ndc * @as(OceanV, @splat(0.5 * 1.15));
            const vig = one - (hx * hx + vig_row) * @as(OceanV, @splat(0.22));
            const packed_px = packOcean8(cr * vig, cg * vig, cb * vig);

            const start = row_start + @as(usize, @intCast(x));
            const n: usize = @intCast(@min(ix1 - x, 8));
            if (n == 8) {
                px[start..][0..8].* = packed_px;
            } else {
                const arr: [8]u32 = packed_px;
                @memcpy(px[start..][0..n], arr[0..n]);
            }
        }
    }
}

// The ocean scene of `mode_ocean` (shaders/dx11/d3d11.hlsl): camera, surface and seafloor.
const ocean_tan_half_fov: f32 = 0.30934;
const ocean_surface_height: f32 = 2.4;
const ocean_floor_depth: f32 = 4.0;

const OceanV = @Vector(8, f32);

/// Light shafts of the still CPU ocean: distance ahead, place across, half width, strength.
const ocean_shafts = [_]struct { dist: f32, x: f32, half_width: f32, strength: f32 }{
    .{ .dist = 6.5, .x = -2.6, .half_width = 0.30, .strength = 0.9 },
    .{ .dist = 8.0, .x = -0.6, .half_width = 0.22, .strength = 0.7 },
    .{ .dist = 7.0, .x = 1.9, .half_width = 0.34, .strength = 1.0 },
    .{ .dist = 11.0, .x = -4.4, .half_width = 0.20, .strength = 0.6 },
    .{ .dist = 12.5, .x = 0.9, .half_width = 0.25, .strength = 0.75 },
    .{ .dist = 10.0, .x = 4.2, .half_width = 0.28, .strength = 0.8 },
    .{ .dist = 15.0, .x = -1.8, .half_width = 0.22, .strength = 0.55 },
};

/// Water colour by view elevation `y` (0 top, 1 bottom), as `oceanDepthColor` in the shader.
fn oceanDepthColor(y: f32) [3]f32 {
    const top = [3]f32{ 0.056, 0.335, 0.525 };
    const mid = [3]f32{ 0.022, 0.155, 0.285 };
    const bot = [3]f32{ 0.008, 0.054, 0.120 };
    var out: [3]f32 = undefined;
    if (y < 0.44) {
        const k = smoothstep(0.0, 0.44, y);
        for (0..3) |i| out[i] = top[i] + (mid[i] - top[i]) * k;
    } else {
        const k = smoothstep(0.44, 1.0, y);
        for (0..3) |i| out[i] = mid[i] + (bot[i] - mid[i]) * k;
    }
    return out;
}

/// Sine to within 0.001: a parabola through the half period, refined once.
fn fastSin8(x: OceanV) OceanV {
    const tau: OceanV = @splat(std.math.tau);
    const a = x - @round(x * @as(OceanV, @splat(1.0 / std.math.tau))) * tau;
    const y = a * @as(OceanV, @splat(4.0 / std.math.pi)) - a * @abs(a) * @as(OceanV, @splat(4.0 / (std.math.pi * std.math.pi)));
    return (y * @abs(y) - y) * @as(OceanV, @splat(0.225)) + y;
}

/// Eight 0..1 colours to 0x00RRGGBB pixels.
fn packOcean8(cr: OceanV, cg: OceanV, cb: OceanV) @Vector(8, u32) {
    const zero: OceanV = @splat(0.0);
    const one: OceanV = @splat(1.0);
    const k: OceanV = @splat(255.0);
    const half: OceanV = @splat(0.5);
    const r8: @Vector(8, u32) = @intFromFloat(@min(@max(cr, zero), one) * k + half);
    const g8: @Vector(8, u32) = @intFromFloat(@min(@max(cg, zero), one) * k + half);
    const b8: @Vector(8, u32) = @intFromFloat(@min(@max(cb, zero), one) * k + half);
    return r8 * @as(@Vector(8, u32), @splat(65536)) + g8 * @as(@Vector(8, u32), @splat(256)) + b8;
}

fn clamp01(f: f32) f32 {
    if (f < 0) return 0;
    if (f > 1) return 1;
    return f;
}

fn smoothstep(edge0: f32, edge1: f32, value: f32) f32 {
    const t = clamp01((value - edge0) / (edge1 - edge0));
    return t * t * (3 - 2 * t);
}
