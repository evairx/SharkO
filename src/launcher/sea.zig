//! The light motion of the launcher's first frame, drawn on the CPU over the still ocean
//! (ocean_backdrop.zig) every frame: the surface's light rippling, motes drifting up and kelp
//! swaying at the sides (the far sharks are sharks.zig). All of it is flat 2D and cheap: a table
//! look-up per pixel in the lit band under the surface, and spans of a few pixels for the rest,
//! so a frame costs a few milliseconds even on a low-end CPU (Ryzen 3 3200G class).
//!
//! Pixels are 0x00RRGGBB rows of `width` pixels; `t` is seconds since the window opened.
const std = @import("std");

const tau: f32 = 6.28318530718;

/// One period of the surface light along a row: thin bright lines, the look of caustics.
var wave: [1024]u8 = undefined;
var wave_ready = false;

fn buildWave() void {
    for (&wave, 0..) |*v, i| {
        const a = @as(f32, @floatFromInt(i)) / 1024.0 * tau;
        const s = 0.55 * @sin(a * 5.0) + 0.45 * @sin(a * 8.0 + 1.3);
        const k = std.math.clamp(s, 0.0, 1.0);
        v.* = @intFromFloat(@round(255.0 * k * k * k));
    }
    wave_ready = true;
}

pub const View = struct {
    px: []u32,
    width: i32,
    height: i32,
    /// Device pixels per logical pixel.
    scale: f32,
};

pub fn draw(v: View, t: f32) void {
    if (v.width <= 0 or v.height <= 0) return;
    if (!wave_ready) buildWave();
    surfaceLight(v, t);
    motes(v, t);
    for (kelp) |k| kelpStalk(v, k, t);
}

// ---- the surface's light -------------------------------------------------------------------

/// Two sets of wavy light lines running opposite ways across the top of the view; where they
/// cross they light up most, like the caustic net of the app's live water.
fn surfaceLight(v: View, t: f32) void {
    const hf: f32 = @floatFromInt(v.height);
    const band: i32 = @intFromFloat(hf * 0.46);
    // The pattern keeps its size on screen whatever the DPI.
    const step: u32 = @intFromFloat(std.math.clamp(256.0 / v.scale, 64.0, 512.0));
    var y: i32 = 0;
    while (y < band) : (y += 1) {
        const fy: f32 = @floatFromInt(y);
        const depth = fy / hf;
        const k = 0.75 * @exp(-depth * 7.5);
        const kq: u32 = @intFromFloat(k * 256.0);
        if (kq == 0) break;
        const a_ofs = 70.0 * v.scale * @sin(fy / (hf * 0.055) + t * 0.85) + t * 26.0 * v.scale;
        const b_ofs = 55.0 * v.scale * @sin(fy / (hf * 0.041) - t * 0.65 + 2.0) - t * 19.0 * v.scale;
        const ao: u32 = @bitCast(@as(i32, @intFromFloat(@mod(a_ofs, 4096.0 * v.scale))));
        const bo: u32 = @bitCast(@as(i32, @intFromFloat(@mod(b_ofs, 4096.0 * v.scale))));
        const row = v.px[@intCast(y * v.width)..][0..@intCast(v.width)];
        for (row, 0..) |*p, xi| {
            const x: u32 = @intCast(xi);
            const ia = (((x +% ao) *% step) >> 8) & 1023;
            const ib = (((x +% bo) *% step) >> 8) & 1023;
            const wa: u32 = wave[ia];
            const wb: u32 = wave[ib];
            // Each set alone glows faintly; where they cross, brightly.
            const lit = ((wa * wb) >> 8) + ((wa + wb) >> 3);
            if (lit == 0) continue;
            const l = (lit * kq) >> 8;
            p.* = addLight(p.*, l);
        }
    }
}

fn addLight(dst: u32, l: u32) u32 {
    const r: u32 = @min(255, ((dst >> 16) & 0xFF) + ((l * 40) >> 8));
    const g: u32 = @min(255, ((dst >> 8) & 0xFF) + ((l * 120) >> 8));
    const b: u32 = @min(255, (dst & 0xFF) + ((l * 150) >> 8));
    return (r << 16) | (g << 8) | b;
}

// ---- motes ---------------------------------------------------------------------------------

const mote_count = 36;

fn hash(i: u32) f32 {
    var x = i *% 0x9E3779B1 +% 0x7F4A7C15;
    x ^= x >> 15;
    x *%= 0x2C1B3C6D;
    x ^= x >> 12;
    return @as(f32, @floatFromInt(x & 0xFFFF)) / 65535.0;
}

/// Specks in the water, rising slowly and drifting from side to side.
fn motes(v: View, t: f32) void {
    const wf: f32 = @floatFromInt(v.width);
    const hf: f32 = @floatFromInt(v.height);
    var i: u32 = 0;
    while (i < mote_count) : (i += 1) {
        const fx = hash(i * 4);
        const fy = hash(i * 4 + 1);
        const speed = (6.0 + 10.0 * hash(i * 4 + 2)) * v.scale;
        const ph = hash(i * 4 + 3) * tau;
        const x = fx * wf + 14.0 * v.scale * @sin(t * 0.35 + ph);
        const y = @mod(fy * hf - t * speed, hf);
        const a = 0.10 + 0.22 * hash(i * 7 + 5);
        dot(v, x, y, 1.1 * v.scale, a, .{ 200, 235, 255 });
    }
}

fn dot(v: View, cx: f32, cy: f32, r: f32, alpha: f32, rgb: [3]u32) void {
    const x0: i32 = @max(0, @as(i32, @intFromFloat(@floor(cx - r - 1))));
    const x1: i32 = @min(v.width, @as(i32, @intFromFloat(@ceil(cx + r + 1))));
    const y0: i32 = @max(0, @as(i32, @intFromFloat(@floor(cy - r - 1))));
    const y1: i32 = @min(v.height, @as(i32, @intFromFloat(@ceil(cy + r + 1))));
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            const dx = @as(f32, @floatFromInt(x)) + 0.5 - cx;
            const dy = @as(f32, @floatFromInt(y)) + 0.5 - cy;
            const cov = std.math.clamp(r + 0.5 - @sqrt(dx * dx + dy * dy), 0.0, 1.0);
            if (cov > 0) {
                const p = &v.px[@intCast(y * v.width + x)];
                p.* = mix(p.*, rgb, @intFromFloat(alpha * cov * 256.0));
            }
        }
    }
}

/// `dst` moved toward `rgb` by `a`/256.
fn mix(dst: u32, rgb: [3]u32, a: u32) u32 {
    const ia: u32 = 256 - @min(a, 256);
    const r = (((dst >> 16) & 0xFF) * ia + rgb[0] * a) >> 8;
    const g = (((dst >> 8) & 0xFF) * ia + rgb[1] * a) >> 8;
    const b = ((dst & 0xFF) * ia + rgb[2] * a) >> 8;
    return (r << 16) | (g << 8) | b;
}

fn smooth(e0: f32, e1: f32, x: f32) f32 {
    const k = std.math.clamp((x - e0) / (e1 - e0), 0.0, 1.0);
    return k * k * (3.0 - 2.0 * k);
}

// ---- kelp ----------------------------------------------------------------------------------

const Kelp = struct {
    /// Root across the view (0..1).
    x: f32,
    /// Height as a share of the view's height.
    h: f32,
    /// Stem width in logical px.
    w: f32,
    phase: f32,
    alpha: f32,
};

const kelp = [_]Kelp{
    .{ .x = 0.030, .h = 0.50, .w = 11, .phase = 0.0, .alpha = 0.78 },
    .{ .x = 0.075, .h = 0.36, .w = 9, .phase = 1.7, .alpha = 0.66 },
    .{ .x = 0.125, .h = 0.25, .w = 8, .phase = 3.1, .alpha = 0.55 },
    .{ .x = 0.900, .h = 0.40, .w = 9, .phase = 2.4, .alpha = 0.68 },
    .{ .x = 0.955, .h = 0.56, .w = 11, .phase = 4.6, .alpha = 0.80 },
};

const kelp_rgb = [3]u32{ 5, 38, 40 };

/// A stalk from the bottom edge, swaying more toward its tip, with leaves along it.
fn kelpStalk(v: View, k: Kelp, t: f32) void {
    const wf: f32 = @floatFromInt(v.width);
    const hf: f32 = @floatFromInt(v.height);
    const stalk_h = k.h * hf;
    const root_x = k.x * wf;
    const base_w = k.w * v.scale;
    const sway = 0.06 * stalk_h;
    const top: i32 = @max(0, @as(i32, @intFromFloat(@floor(hf - stalk_h))));
    var y = top;
    while (y < v.height) : (y += 1) {
        const s = (hf - (@as(f32, @floatFromInt(y)) + 0.5)) / stalk_h;
        if (s < 0 or s > 1) continue;
        const bend = std.math.pow(f32, s, 1.6);
        const cx = root_x + sway * bend * @sin(t * 0.75 + k.phase - s * 2.4);
        const leaf = @max(0.0, @sin(s * 15.0 + k.phase));
        // Thin toward the tip, with leaves; the last tenth rounds off.
        const hw = base_w * (1.0 - 0.45 * s) * (0.45 + 0.9 * @sqrt(leaf)) * (1.0 - smooth(0.88, 1.0, s));
        if (hw <= 0.05) continue;
        const x0: i32 = @max(0, @as(i32, @intFromFloat(@floor(cx - hw))));
        const x1: i32 = @min(v.width, @as(i32, @intFromFloat(@ceil(cx + hw))));
        const row = v.px[@intCast(y * v.width)..];
        var x = x0;
        while (x < x1) : (x += 1) {
            const fx: f32 = @floatFromInt(x);
            const cov = std.math.clamp(@min(fx + 1.0 - (cx - hw), (cx + hw) - fx), 0.0, 1.0);
            const i: usize = @intCast(x);
            row[i] = mix(row[i], kelp_rgb, @intFromFloat(k.alpha * cov * 256.0));
        }
    }
}
