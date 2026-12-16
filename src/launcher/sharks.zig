//! The far sharks of the launcher's first frame. They are laid out the way the app lays out its
//! own (app-html/ocean.zig, `Ocean.init`): the same nine depth slots, kinds, sizes, speeds and
//! starting spread, seen from where the app's camera waits while it loads, and drawn with the
//! app's own outline (shark_outline.zig). When the app takes the window over it asks where they
//! are (`snapshot`) and its sharks carry on from there, so nothing jumps.
//!
//! Each shark swims straight along its heading at its cruising speed, so where it is is a pure
//! function of time: the frame thread draws it and the app's thread can ask for it without a
//! lock. A shark that leaves the view comes back in at the side it started from, out of sight.
const std = @import("std");
const outline = @import("shark_outline");

const Kind = outline.Kind;

/// The app's nine slots, back to front: depth, how see-through, and how each picks its kind,
/// size and speed (`ModelRule` and the ranges are the app's `pickSlot*`).
const Slot = struct {
    depth_z: f32,
    alpha: f32,
    follow: bool = false,
    rule: enum { background, whale, basking, cute },
    size_lo: f32,
    size_hi: f32,
    speed_lo: f32,
    speed_hi: f32,
};

const slots = [outline.slot_count]Slot{
    .{ .depth_z = -15.5, .alpha = 0.88, .rule = .background, .size_lo = 0.34, .size_hi = 0.42, .speed_lo = 0.30, .speed_hi = 0.36 },
    .{ .depth_z = -12.6, .alpha = 0.96, .rule = .whale, .size_lo = 1.50, .size_hi = 1.72, .speed_lo = 0.38, .speed_hi = 0.46 },
    .{ .depth_z = -10.4, .alpha = 0.92, .rule = .background, .size_lo = 0.38, .size_hi = 0.45, .speed_lo = 0.38, .speed_hi = 0.46 },
    .{ .depth_z = -7.2, .alpha = 0.95, .rule = .background, .size_lo = 0.42, .size_hi = 0.49, .speed_lo = 0.56, .speed_hi = 0.66 },
    .{ .depth_z = -4.2, .alpha = 0.97, .rule = .basking, .size_lo = 1.08, .size_hi = 1.18, .speed_lo = 0.38, .speed_hi = 0.46 },
    .{ .depth_z = -1.6, .alpha = 0.99, .rule = .background, .size_lo = 0.48, .size_hi = 0.54, .speed_lo = 1.00, .speed_hi = 1.12 },
    .{ .depth_z = 0.6, .alpha = 1.0, .rule = .background, .size_lo = 0.50, .size_hi = 0.56, .speed_lo = 1.28, .speed_hi = 1.44 },
    .{ .depth_z = 1.8, .alpha = 1.0, .rule = .background, .size_lo = 0.51, .size_hi = 0.57, .speed_lo = 1.34, .speed_hi = 1.48 },
    .{ .depth_z = 3.2, .alpha = 1.0, .follow = true, .rule = .cute, .size_lo = 0.53, .size_hi = 0.53, .speed_lo = 1.50, .speed_hi = 1.50 },
};

/// The app's sea between the camera's resting level and the surface and the floor, in scene
/// units, which bounds where a shark keeps its centre.
const ocean_surface_height: f32 = 2.4;
const ocean_floor_depth: f32 = 4.0;
/// Off-screen margins past which a shark is out of sight, and where it turns back in.
const shark_margin_x: f32 = 220.0;
const shark_margin_y: f32 = 185.0;
const whale_margin_x: f32 = 420.0;
const whale_margin_y: f32 = 310.0;
/// The app's `intro_seconds`: before its first frame it moves each shark back along its heading
/// by most of what it swims during the opening flight.
const intro_seconds: f32 = 3.6;

const Shark = struct {
    kind: Kind = .cute,
    depth_z: f32 = 0,
    alpha: f32 = 1,
    follow: bool = false,
    size: f32 = 1,
    speed: f32 = 0,
    yaw: f32 = 0,
    pitch: f32 = 0,
    /// Where it comes in, its velocity in px/s, and how long one crossing takes.
    entry_x: f32 = 0,
    entry_y: f32 = 0,
    vx: f32 = 0,
    vy: f32 = 0,
    period: f32 = 1,
    /// Seconds since it came in, at time 0; negative while it is still on its way in.
    start: f32 = 0,
};

var sharks: [outline.slot_count]Shark = undefined;
/// The view the layout was made for; a resized view moves it as the app's `Ocean.resize` does.
var layout_w: f32 = 0;
var layout_h: f32 = 0;
var ready = std.atomic.Value(bool).init(false);

/// xorshift32, as the app's `Ocean.rand`.
var rng: u32 = 0xA5A5_1337;

fn rand() f32 {
    rng ^= rng << 13;
    rng ^= rng >> 17;
    rng ^= rng << 5;
    return @as(f32, @floatFromInt(rng & 0xFFFFFF)) / @as(f32, @floatFromInt(0xFFFFFF));
}

fn range(lo: f32, hi: f32) f32 {
    return lo + (hi - lo) * rand();
}

/// Rows between which a shark `dist` units ahead keeps its centre.
fn sharkBand(height: f32, lane_z: f32, size: f32) struct { top: f32, bottom: f32 } {
    const dist = outline.cam_z - lane_z;
    const unit_px = height * 0.5 / @tan(outline.cam_fov_y * 0.5) / @max(dist, 1.0);
    const top = height * 0.5 - (ocean_surface_height - (0.75 + 0.5 * size)) * unit_px;
    const bottom = height * 0.5 + (ocean_floor_depth - (0.45 + 0.35 * size)) * unit_px;
    return .{ .top = top, .bottom = @max(bottom, top) };
}

/// Lays the sharks out for a view `width` by `height` px, from `seed`. Called once, from the
/// frame thread, before the first frame that shows them.
pub fn init(seed: u64, width: f32, height: f32) void {
    var z = seed *% 0x9E37_79B9_7F4A_7C15;
    z = (z ^ (z >> 30)) *% 0xBF58_476D_1CE4_E5B9;
    z = (z ^ (z >> 27)) *% 0x94D0_49BB_1331_11EB;
    z ^= z >> 31;
    const mixed: u32 = @truncate(z ^ (z >> 32));
    rng = if (mixed == 0) 0xA5A5_1337 else mixed;
    layout_w = width;
    layout_h = height;

    // A shuffled 3x3 grid of sectors spreads the sharks over the view; neighbours face opposite ways.
    var sectors = [_]usize{ 0, 1, 2, 3, 4, 5, 6, 7, 8 };
    var i: usize = sectors.len;
    while (i > 1) {
        i -= 1;
        const j: usize = @intFromFloat(@floor(rand() * @as(f32, @floatFromInt(i + 1))));
        const pick = @min(j, i);
        std.mem.swap(usize, &sectors[i], &sectors[pick]);
    }
    const parity: usize = if (rand() < 0.5) 0 else 1;

    for (slots, 0..) |slot, n| {
        const kind: Kind = switch (slot.rule) {
            .whale => .whale,
            .basking => .basking,
            .cute => .cute,
            .background => blk: {
                const roll = rand();
                break :blk if (roll < 0.40) .hammerhead else if (roll < 0.80) .tiger else .cute;
            },
        };
        const giant = outline.isGiant(kind);
        const facing_right = ((n + parity) & 1) == 0;
        const speed = range(slot.speed_lo, slot.speed_hi) * 160.0;
        const size = range(slot.size_lo, slot.size_hi);
        const lane_z = slot.depth_z + range(-0.35, 0.35);
        const band = sharkBand(height, lane_z, size);
        const sec = sectors[n];
        const col: f32 = @floatFromInt(sec % 3);
        const row: f32 = @floatFromInt(sec / 3);
        var x = ((col + range(0.18, 0.82)) / 3.0) * width;
        var y = band.top + ((row + range(0.20, 0.80)) / 3.0) * (band.bottom - band.top);

        const pad: f32 = if (giant) 440.0 else 280.0;
        const ex: f32 = if (facing_right) width + pad else -pad;
        const diag: f32 = if (giant) 95.0 else height * 0.48;
        const ey = std.math.clamp(y + range(-diag, diag), band.top, band.bottom);
        const dx = ex - x;
        const dy = ey - y;
        const front_bias = @abs(dx) * (if (giant) @as(f32, 0.08) else 0.12);
        const hdist = @sqrt(dx * dx + front_bias * front_bias);
        const yaw = std.math.atan2(-dx, -front_bias);
        const pitch_lim: f32 = if (giant) 0.14 else 0.36;
        const pitch = std.math.clamp(std.math.atan2(-dy, @max(hdist, 80.0)), -pitch_lim, pitch_lim);

        // Back along the heading by most of the opening flight's swim, as the app does.
        const back = speed * intro_seconds * 0.8;
        x += @sin(yaw) * @cos(pitch) * back;
        y += @sin(pitch) * back;

        const vx = -@sin(yaw) * @cos(pitch) * speed;
        const vy = -@sin(pitch) * speed;
        const entry_x: f32 = if (vx >= 0) -pad else width + pad;
        const safe_vx = if (@abs(vx) < 1.0) (if (vx < 0) @as(f32, -1.0) else 1.0) else vx;
        const since_entry = (x - entry_x) / safe_vx;
        sharks[n] = .{
            .kind = kind,
            .depth_z = slot.depth_z,
            .alpha = slot.alpha,
            .follow = slot.follow,
            .size = size,
            .speed = speed,
            .yaw = yaw,
            .pitch = pitch,
            .entry_x = entry_x,
            .entry_y = y - vy * since_entry,
            .vx = safe_vx,
            .vy = vy,
            .period = (width + 2.0 * pad) / @abs(safe_vx),
            .start = since_entry,
        };
    }
    ready.store(true, .release);
}

pub fn isReady() bool {
    return ready.load(.acquire);
}

/// Where shark `s` is at time `t`, in px of the layout's view.
fn placeAt(s: *const Shark, t: f32) struct { x: f32, y: f32 } {
    const u = s.start + t;
    const k = if (u < 0) u else @mod(u, s.period);
    return .{ .x = s.entry_x + s.vx * k, .y = s.entry_y + s.vy * k };
}

/// Where shark `s` is at time `t` in a view `w` by `h` px. A resized view keeps the sharks around
/// its centre at the scale of its height, as the app's `Ocean.resize` moves its own.
fn placeIn(s: *const Shark, t: f32, w: f32, h: f32) struct { x: f32, y: f32 } {
    const p = placeAt(s, t);
    const k = h / layout_h;
    return .{ .x = w * 0.5 + (p.x - layout_w * 0.5) * k, .y = h * 0.5 + (p.y - layout_h * 0.5) * k };
}

/// What the app needs to carry on with the sharks at time `t` in a view `w` by `h` px: one entry
/// per slot, back to front.
pub fn snapshot(t: f32, w: f32, h: f32, out: []outline.Snapshot) u32 {
    if (!isReady() or layout_w <= 0 or layout_h <= 0 or w <= 0 or h <= 0) return 0;
    const n = @min(out.len, sharks.len);
    for (sharks[0..n], out[0..n]) |*s, *o| {
        const p = placeIn(s, t, w, h);
        o.* = .{
            .kind = @intFromEnum(s.kind),
            .active = 1,
            .x = p.x / w,
            .y = p.y / h,
            .yaw = s.yaw,
            .pitch = s.pitch,
            .size = s.size,
            .speed = s.speed,
        };
    }
    return @intCast(n);
}

pub const View = struct {
    px: []u32,
    width: i32,
    height: i32,
};

/// Paints the sharks at time `t` as the app paints its far sharks while it loads: the outline
/// in the colour of the water at its height, `alpha` see-through.
pub fn draw(v: View, t: f32) void {
    if (!isReady() or v.width <= 0 or v.height <= 0) return;
    const w: f32 = @floatFromInt(v.width);
    const h: f32 = @floatFromInt(v.height);
    const pull = outline.loading_pull;
    for (&sharks) |*s| {
        const at = placeIn(s, t, w, h);
        const x = at.x;
        const y = at.y;
        if (!visible(s, x, y, w, h, pull)) continue;
        const o = outline.outline(.{
            .kind = s.kind,
            .x = x,
            .y = y,
            .depth_z = s.depth_z,
            .yaw = s.yaw,
            .pitch = s.pitch,
            .size = s.size,
            .follows_mouse = s.follow,
        }, w, h, pull) orelse continue;
        const water = outline.waterColorAt(o.mid_v);
        const premul = [4]f32{ water[0] * s.alpha, water[1] * s.alpha, water[2] * s.alpha, s.alpha };
        for (o.parts[0..o.n]) |e| fillEllipse(v, e, premul);
    }
}

/// The app's `sharkVisible`: inside the view or its margins, as the camera `pull` back sees it.
fn visible(s: *const Shark, x: f32, y: f32, w: f32, h: f32, pull: f32) bool {
    const giant = outline.isGiant(s.kind);
    const mx: f32 = if (giant) whale_margin_x else shark_margin_x;
    const my: f32 = if (giant) whale_margin_y else shark_margin_y;
    const dist = outline.cam_z - s.depth_z;
    const k = dist / @max(dist + pull, 0.001);
    const px = w * 0.5 + (x - w * 0.5) * k;
    const py = h * 0.5 + (y - h * 0.5) * k;
    return px >= -mx * k and px <= w + mx * k and py >= -my * k and py <= h + my * k;
}

/// A filled, anti-aliased ellipse with premultiplied colour `c`, the way the app's CPU raster
/// fills one (raster.zig, `ellipse`), so the two frames match pixel for pixel.
fn fillEllipse(v: View, e: outline.Ellipse, c: [4]f32) void {
    const ca = @cos(e.angle);
    const sa = @sin(e.angle);
    const ex = @sqrt(e.rx * e.rx * ca * ca + e.ry * e.ry * sa * sa) + 1.0;
    const ey = @sqrt(e.rx * e.rx * sa * sa + e.ry * e.ry * ca * ca) + 1.0;
    const x0: i32 = @max(0, @as(i32, @intFromFloat(@floor(e.cx - ex))));
    const x1: i32 = @min(v.width, @as(i32, @intFromFloat(@ceil(e.cx + ex))));
    const y0: i32 = @max(0, @as(i32, @intFromFloat(@floor(e.cy - ey))));
    const y1: i32 = @min(v.height, @as(i32, @intFromFloat(@ceil(e.cy + ey))));
    if (x0 >= x1 or y0 >= y1) return;
    const aa = 1.0 / @max(e.rx, 0.0001);
    const ab = 1.0 / @max(e.ry, 0.0001);
    var y = y0;
    while (y < y1) : (y += 1) {
        const py = @as(f32, @floatFromInt(y)) + 0.5 - e.cy;
        const row = v.px[@intCast(y * v.width)..][0..@intCast(v.width)];
        var x = x0;
        while (x < x1) : (x += 1) {
            const px = @as(f32, @floatFromInt(x)) + 0.5 - e.cx;
            const lx = ca * px + sa * py;
            const ly = -sa * px + ca * py;
            const nx = lx * aa;
            const ny = ly * ab;
            const d = @sqrt(nx * nx + ny * ny);
            const opacity = if (d < 0.001) @as(f32, 1.0) else blk: {
                const gx = lx * aa * aa;
                const gy = ly * ab * ab;
                const grad = @max(@sqrt(gx * gx + gy * gy), 1e-6);
                break :blk std.math.clamp(0.5 - (d - 1.0) * d / grad, 0.0, 1.0);
            };
            if (opacity <= 0) continue;
            const i: usize = @intCast(x);
            row[i] = blend(row[i], u8v(c[0] * opacity), u8v(c[1] * opacity), u8v(c[2] * opacity), u8v(c[3] * opacity));
        }
    }
}

fn u8v(f: f32) u32 {
    if (!(f > 0)) return 0;
    if (f >= 1) return 255;
    return @intFromFloat(f * 255 + 0.5);
}

fn mul255(a: u32, b: u32) u32 {
    const t = a * b + 128;
    return (t + (t >> 8)) >> 8;
}

/// Premultiplied source over `dst`, as raster.zig blends.
fn blend(dst: u32, sr: u32, sg: u32, sb: u32, sa: u32) u32 {
    if (sa >= 255) return sr << 16 | sg << 8 | sb;
    if (sa == 0 and (sr | sg | sb) == 0) return dst;
    const ia = 255 - sa;
    const r: u32 = @min(sr + mul255((dst >> 16) & 255, ia), 255);
    const g: u32 = @min(sg + mul255((dst >> 8) & 255, ia), 255);
    const b: u32 = @min(sb + mul255(dst & 255, ia), 255);
    return r << 16 | g << 8 | b;
}
