//! The light motion of the launcher's first frame, drawn on the CPU over the still ocean
//! (ocean_backdrop.zig) every frame: the surface's light rippling, motes drifting up, kelp swaying
//! at the sides and far sharks swimming across as dark silhouettes, each with its shadow on the
//! seafloor. All of it is flat 2D and cheap: a table look-up per pixel in the lit band under the
//! surface, and spans of a few pixels for the rest, so a frame costs a few milliseconds even on a
//! low-end CPU (Ryzen 3 3200G class).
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
    for (sharks) |s| sharkShadow(v, s, t);
    for (sharks) |s| shark(v, s, t);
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

// ---- sharks --------------------------------------------------------------------------------

const Shark = struct {
    /// Length as a share of the view's width.
    len: f32,
    /// Height of its middle as a share of the view's height.
    y: f32,
    /// Speed in lengths per second; negative swims left.
    speed: f32,
    /// Where along its lap it starts (0..1).
    start: f32,
    /// Opacity: the farther, the fainter.
    alpha: f32,
    /// Tail beat, in beats per second.
    beat: f32,
};

const sharks = [_]Shark{
    .{ .len = 0.10, .y = 0.40, .speed = -0.16, .start = 0.15, .alpha = 0.20, .beat = 0.55 },
    .{ .len = 0.14, .y = 0.53, .speed = 0.13, .start = 0.55, .alpha = 0.27, .beat = 0.48 },
    .{ .len = 0.19, .y = 0.62, .speed = -0.11, .start = 0.80, .alpha = 0.34, .beat = 0.42 },
};

const silhouette_rgb = [3]u32{ 6, 22, 40 };

const Place = struct { x0: f32, cy: f32, len: f32, left: bool };

/// Where a shark is at `t`: it crosses the view and comes round again from the other side.
fn place(v: View, s: Shark, t: f32) Place {
    const wf: f32 = @floatFromInt(v.width);
    const hf: f32 = @floatFromInt(v.height);
    const len = s.len * wf;
    const lap = wf + 2.0 * len;
    const travel = @mod(s.start * lap + @abs(s.speed) * len * t, lap);
    const x0 = if (s.speed < 0) wf + len - travel - len else travel - 2.0 * len + len;
    // A slow rise and fall as it swims.
    const cy = s.y * hf + 0.035 * len * @sin(t * 0.4 + s.start * tau);
    return .{ .x0 = x0, .cy = cy, .len = len, .left = s.speed < 0 };
}

fn smooth(e0: f32, e1: f32, x: f32) f32 {
    const k = std.math.clamp((x - e0) / (e1 - e0), 0.0, 1.0);
    return k * k * (3.0 - 2.0 * k);
}

/// A shark's side view, one column at a time: `u` runs from the nose (0) to the tail tip (1).
/// Gives the column's spans as offsets from the body's middle line, in lengths: the body with
/// the dorsal and pectoral fins, and the lower lobe of the tail where it stands apart.
fn column(u: f32, sway: f32) struct { top: f32, bottom: f32, top2: f32 = 0, bottom2: f32 = 0, two: bool = false } {
    // The middle line, bent a little toward the tail as it beats.
    const mid = sway * u * u;
    var half: f32 = 0;
    if (u < 0.08) {
        half = 0.095 * @sqrt(u / 0.08);
    } else if (u < 0.30) {
        half = 0.095 + 0.015 * ((u - 0.08) / 0.22);
    } else if (u < 0.82) {
        half = 0.110 - 0.090 * smooth(0.30, 0.80, u);
    }
    var top = mid - half * 0.92;
    var bottom = mid + half * 1.08;
    // The dorsal fin: up steeply, back down along a swept edge.
    if (u > 0.33 and u < 0.53) {
        const fin = if (u < 0.45) 0.12 * smooth(0.33, 0.45, u) else 0.12 * (1.0 - smooth(0.45, 0.53, u));
        top -= fin;
    }
    // A pectoral fin, swept back under the belly.
    if (u > 0.25 and u < 0.45) {
        const fin = if (u < 0.40) 0.09 * smooth(0.25, 0.40, u) else 0.09 * (1.0 - smooth(0.40, 0.45, u));
        bottom += fin;
    }
    if (u < 0.78) return .{ .top = top, .bottom = bottom };
    // The tail: an upper lobe rising back to the tip and a shorter lower lobe.
    const k = (u - 0.78) / 0.22;
    const up_mid = mid - 0.02 - 0.17 * k;
    const up_half = 0.032 * (1.0 - k) + 0.005;
    const up_top = up_mid - up_half;
    const up_bottom = up_mid + up_half;
    if (u < 0.82) {
        return .{ .top = @min(top, up_top), .bottom = @max(bottom, up_bottom) };
    }
    if (u < 0.95) {
        const kl = (u - 0.80) / 0.15;
        const lo_mid = mid + 0.02 + 0.09 * kl;
        const lo_half = 0.026 * (1.0 - kl) + 0.004;
        return .{ .top = up_top, .bottom = up_bottom, .top2 = lo_mid - lo_half, .bottom2 = lo_mid + lo_half, .two = true };
    }
    return .{ .top = up_top, .bottom = up_bottom };
}

fn shark(v: View, s: Shark, t: f32) void {
    const p = place(v, s, t);
    const sway = 0.035 * @sin(t * s.beat * tau);
    const c0: i32 = @max(0, @as(i32, @intFromFloat(@floor(p.x0))));
    const c1: i32 = @min(v.width, @as(i32, @intFromFloat(@ceil(p.x0 + p.len))));
    var c = c0;
    while (c < c1) : (c += 1) {
        const along = (@as(f32, @floatFromInt(c)) + 0.5 - p.x0) / p.len;
        if (along < 0 or along > 1) continue;
        const u = if (p.left) along else 1.0 - along;
        const col = column(u, sway);
        span(v, c, p.cy + col.top * p.len, p.cy + col.bottom * p.len, s.alpha);
        if (col.two) span(v, c, p.cy + col.top2 * p.len, p.cy + col.bottom2 * p.len, s.alpha);
    }
}

/// Darkens the pixels of column `x` between `top` and `bottom` (fractional, so the edges are soft).
fn span(v: View, x: i32, top: f32, bottom: f32, alpha: f32) void {
    if (!(bottom > top)) return;
    const y0: i32 = @max(0, @as(i32, @intFromFloat(@floor(top))));
    const y1: i32 = @min(v.height, @as(i32, @intFromFloat(@ceil(bottom))));
    var y = y0;
    while (y < y1) : (y += 1) {
        const fy: f32 = @floatFromInt(y);
        const cov = std.math.clamp(@min(fy + 1.0 - top, bottom - fy), 0.0, 1.0);
        const p = &v.px[@intCast(y * v.width + x)];
        p.* = mix(p.*, silhouette_rgb, @intFromFloat(alpha * cov * 256.0));
    }
}

/// The shark's soft shadow on the seafloor below it, wider and fainter the higher it swims.
fn sharkShadow(v: View, s: Shark, t: f32) void {
    const p = place(v, s, t);
    const hf: f32 = @floatFromInt(v.height);
    const floor_y = hf * (0.86 + 0.08 * (s.y - 0.40));
    const rise = std.math.clamp((floor_y - p.cy) / hf, 0.0, 1.0);
    const rx = p.len * (0.40 + 0.30 * rise);
    const ry = p.len * 0.06 + 5.0 * v.scale;
    const alpha = std.math.clamp(s.alpha * 2.2 * (1.0 - 0.6 * rise), 0.0, 0.8);
    const cx = p.x0 + p.len * 0.5;
    const x0: i32 = @max(0, @as(i32, @intFromFloat(@floor(cx - rx))));
    const x1: i32 = @min(v.width, @as(i32, @intFromFloat(@ceil(cx + rx))));
    const y0: i32 = @max(0, @as(i32, @intFromFloat(@floor(floor_y - ry))));
    const y1: i32 = @min(v.height, @as(i32, @intFromFloat(@ceil(floor_y + ry))));
    var y = y0;
    while (y < y1) : (y += 1) {
        const dy = (@as(f32, @floatFromInt(y)) + 0.5 - floor_y) / ry;
        const row = v.px[@intCast(y * v.width)..];
        var x = x0;
        while (x < x1) : (x += 1) {
            const dx = (@as(f32, @floatFromInt(x)) + 0.5 - cx) / rx;
            const d = dx * dx + dy * dy;
            if (d >= 1.0) continue;
            const k = (1.0 - d) * (1.0 - d);
            const i: usize = @intCast(x);
            row[i] = mix(row[i], .{ 0, 3, 8 }, @intFromFloat(alpha * k * 256.0));
        }
    }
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
