const std = @import("std");
const motor = @import("motor");
const easing = @import("easing.zig");
const intro_impl = @import("intro.zig");
const paint_sharks = @import("paint_sharks.zig");
const ocean_file = @import("../ocean.zig");
const gpu = motor.renderer;
const model3d = motor.model3d;
const Color = gpu.Color;
const mix = easing.mix;
const smoothstep01 = easing.smoothstep01;
const introPull = intro_impl.introPull;
const introStill = intro_impl.introStill;
const pullScale = intro_impl.pullScale;
const waterClarity = intro_impl.waterClarity;
const advanceIntro = intro_impl.advanceIntro;
const paintMarineSnow = intro_impl.paintMarineSnow;
const paintSharksRange = paint_sharks.paintSharksRange;
const shark_count = ocean_file.shark_count;
const cam_fov_y = ocean_file.cam_fov_y;
const cam_z = ocean_file.cam_z;
const composer_rest_dist = ocean_file.composer_rest_dist;
const ocean_floor_depth = ocean_file.ocean_floor_depth;
const rgbaA = ocean_file.rgbaA;
const premul = ocean_file.premul;
const School = ocean_file.School;
const Kelp = ocean_file.Kelp;
const panSpan = ocean_file.panSpan;
const Ocean = ocean_file.Ocean;

pub const PaintCamera = struct {
    aspect: f32,
    cam_eye: model3d.Vec3,
    view_proj: model3d.Mat4,
    tan_half_fov: f32,

    pub fn init(width: f32, height: f32, pull: f32) PaintCamera {
        const aspect = if (height > 0) width / height else 1.0;
        const cam_eye = model3d.Vec3{ .x = 0, .y = 0, .z = cam_z + pull };
        const view = model3d.Mat4.lookAt(cam_eye, .{ .x = 0, .y = 0, .z = pull }, .{ .x = 0, .y = 1, .z = 0 });
        const proj = model3d.Mat4.perspectiveDx11(cam_fov_y, aspect, 0.5, 60.0 + pull);
        return .{
            .aspect = aspect,
            .cam_eye = cam_eye,
            .view_proj = model3d.Mat4.mul(proj, view),
            .tan_half_fov = @tan(cam_fov_y * 0.5),
        };
    }
};

pub fn paint(self: *Ocean, rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, now_ns: i64) void {
    const dt = if (self.last_ns == 0) 0.016 else @min(@as(f32, @floatFromInt(now_ns - self.last_ns)) / @as(f32, std.time.ns_per_s), 0.05);
    self.last_ns = now_ns;
    self.resize(width, height);
    if (!self.took_launcher_sharks) {
        self.took_launcher_sharks = true;
        if (motor.window.launcher.sea_sharks) |where| self.takeLauncherSharks(where);
    }
    advanceIntro(self, dt, rr.backend_settled, rr.gpu_active);
    self.advancePan(dt, rr.gpu_active);
    self.update(dt);

    const pull = introPull(&self.intro);
    const view = View{ .x = x, .y = y, .w = width, .h = height, .pull = pull, .pan_px = self.pan.at * width };
    const paint_cam = PaintCamera.init(width, height, intro_impl.sharkPull(&self.intro));
    const arrival = @exp(-pull / 1.5);

    const wave_img: ?*gpu.Image = if (self.water.active and self.water.img.w > 0) &self.water.img else null;
    const still = introStill(&self.intro);
    rr.oceanBackdrop(x, y, width, height, .{
        .time = self.time,
        .pull = pull,
        .pan = self.pan.at * panSpan(width, height),
        .still = still,
        .wave_img = wave_img,
    });

    paintKelpRange(rr, view, self.kelp[0..], false, self.time);
    paintSchoolAt(rr, view, &self.schools[0], self.time);

    const drew_abyss = paintSharksRange(rr, x, y, width, height, self, &paint_cam, scale, 0, 3, true);

    const water_layers = self.intro.phase != .loading;
    const live = 1.0 - still;

    if (water_layers) paintDepthVeil(rr, x, y, width, height, 0.14 * live);

    paintPlanktonLayer(rr, x, y, self, false, arrival);
    const drew_mid = paintSharksRange(rr, x, y, width, height, self, &paint_cam, scale, 3, 5, !drew_abyss);
    paintSchoolAt(rr, view, &self.schools[1], self.time);

    if (water_layers) {
        paintDepthVeil(rr, x, y, width, height, 0.05 * live);
        paintWaterRays(rr, x, y, width, height, self.time, 0.036 * arrival);
    }

    _ = paintSharksRange(rr, x, y, width, height, self, &paint_cam, scale, 5, shark_count, !(drew_abyss or drew_mid));

    if (water_layers) paintWaterRays(rr, x, y, width, height, self.time + 1.4, 0.026 * arrival);
    paintPlanktonLayer(rr, x, y, self, true, arrival);
    paintKelpRange(rr, view, self.kelp[0..], true, self.time);

    const snow_near = if (self.intro.phase == .settled) 0 else composer_rest_dist + pull;
    if (water_layers) paintMarineSnow(rr, x, y, width, height, scale, self, snow_near, std.math.inf(f32));
}

pub fn paintFront(self: *const Ocean, rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32) void {
    if (self.intro.phase == .settled) return;
    const pull = introPull(&self.intro);
    paintKelpRange(rr, .{ .x = x, .y = y, .w = width, .h = height, .pull = pull }, self.passby_kelp[0..], null, self.time);
    if (self.intro.phase == .launch) paintMarineSnow(rr, x, y, width, height, scale, self, 0, composer_rest_dist + pull);
}

pub fn composerScale(self: *const Ocean) f32 {
    return pullScale(composer_rest_dist, introPull(&self.intro));
}

pub fn paintComposerHaze(rr: *gpu.Renderer, box_x: f32, box_y: f32, box_w: f32, box_h: f32, drawn_scale: f32, view_y: f32, view_h: f32) void {
    if (!(drawn_scale > 0 and drawn_scale < 1)) return;
    const extra_dist = composer_rest_dist * (1.0 / drawn_scale - 1.0);
    const haze = 1.0 - waterClarity(extra_dist);
    if (haze < 0.004) return;
    const blur = box_h * 0.5 + 2.0;
    const water = waterColorAt((box_y + box_h * 0.5 - view_y) / @max(view_h, 1.0));
    rr.boxShadow(box_x - blur, box_y - blur, box_w + blur * 2, box_h + blur * 2, .{}, blur, premul(.{ .r = water.r, .g = water.g, .b = water.b, .a = haze }));
}

pub fn waterColorAt(v_raw: f32) Color {
    const v = std.math.clamp(v_raw, 0.0, 1.0);
    const top = [3]f32{ 0.056, 0.335, 0.525 };
    const mid = [3]f32{ 0.022, 0.155, 0.285 };
    const bot = [3]f32{ 0.008, 0.054, 0.120 };
    const glow = @exp(-v * 3.4);
    var c: [3]f32 = undefined;
    for (0..3) |i| {
        c[i] = if (v < 0.44) mix(top[i], mid[i], smoothstep01(v / 0.44)) else mix(mid[i], bot[i], smoothstep01((v - 0.44) / 0.56));
    }
    return .{ .r = c[0] + 0.040 * glow, .g = c[1] + 0.20 * glow, .b = c[2] + 0.30 * glow, .a = 1 };
}

pub const View = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    pull: f32,
    pan_px: f32 = 0,

    pub fn centerX(v: View) f32 {
        return v.x + v.w * 0.5;
    }

    pub fn centerY(v: View) f32 {
        return v.y + v.h * 0.5;
    }

    pub fn focal(v: View) f32 {
        return v.h * 0.5 / @tan(cam_fov_y * 0.5);
    }
};

pub fn kelpRefUnitsPerPx() f32 {
    return @tan(cam_fov_y * 0.5) / 320.0;
}

pub fn kelpFartherFirst(_: void, a: Kelp, b: Kelp) bool {
    return a.dist > b.dist;
}

pub fn paintDepthVeil(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, alpha: f32) void {
    const top = premul(rgbaA(0x0B4B75, alpha * 0.90));
    const bot = premul(rgbaA(0x03182E, alpha * 1.15));
    rr.linearGradient(x, y, width, height, .{}, top, bot, std.math.pi * 0.5);
}

pub fn paintWaterRays(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, time: f32, strength: f32) void {
    const rays = [_]struct { ratio: f32, rx: f32, ry: f32, tilt: f32, phase: f32 }{
        .{ .ratio = 0.22, .rx = 115, .ry = height * 0.56, .tilt = -0.14, .phase = 0.4 },
        .{ .ratio = 0.54, .rx = 130, .ry = height * 0.60, .tilt = 0.06, .phase = 2.3 },
        .{ .ratio = 0.82, .rx = 105, .ry = height * 0.52, .tilt = 0.18, .phase = 4.1 },
    };
    for (rays) |ray| {
        const sway = @sin(time * 0.45 + ray.phase) * 18;
        const pulse = 0.82 + 0.18 * @sin(time * 0.8 + ray.phase * 1.7);
        const cx = x + width * ray.ratio + sway;
        const cy = y + height * 0.26;
        const c = @cos(ray.tilt);
        const s = @sin(ray.tilt);
        const ex = @sqrt(ray.rx * ray.rx * c * c + ray.ry * ray.ry * s * s);
        const ey = @sqrt(ray.rx * ray.rx * s * s + ray.ry * ray.ry * c * c);
        rr.radialGradientEx(
            cx - ex,
            cy - ey,
            ex * 2,
            ey * 2,
            .{},
            premul(rgbaA(0x7DD3FC, strength * pulse)),
            .{ .r = 0, .g = 0, .b = 0, .a = 0 },
            0,
            0,
            ray.rx,
            ray.ry,
            ray.tilt,
        );
    }
}

pub const kelp_near_clip: f32 = 0.35;

pub const kelp_clear_dist: f32 = 12.0;

pub fn kelpRootX(view: View, side: f32, dist: f32) f32 {
    const from_center = side * view.w * 0.5 / dist - view.pan_px * composer_rest_dist / dist;
    const period = view.w * composer_rest_dist / dist * @ceil(1.5 * dist / composer_rest_dist);
    return view.centerX() + from_center - period * @round(from_center / period);
}

pub fn paintKelpRange(rr: *gpu.Renderer, view: View, kelp: []const Kelp, front: ?bool, time: f32) void {
    const focal = view.focal();
    for (kelp) |*k| {
        if (front) |want| {
            if (k.front != want) continue;
        }
        const dist = k.dist + view.pull;
        if (dist < kelp_near_clip) continue;
        const layer_alpha_base: f32 = if (front) |f| (if (f) @as(f32, 1.25) else 0.85) else 1.0;
        const layer_alpha = k.alpha * layer_alpha_base * waterClarity(dist - kelp_clear_dist);
        if (layer_alpha < 0.01) continue;
        const tint: u32 = if (front == true) 0x05223B else k.tint_hex;

        const unit_px = focal / dist;
        const bx = kelpRootX(view, k.side, dist);
        const by = view.centerY() + ocean_floor_depth * unit_px;
        const stalk_h = k.height * unit_px;
        const width_px = k.width * unit_px;
        const sway_px = k.sway * unit_px;
        const reach = sway_px + width_px * 4.0 + stalk_h * 0.12;
        if (bx + reach < view.x or bx - reach > view.x + view.w) continue;
        if (by - stalk_h - reach > view.y + view.h) continue;

        const segments: usize = @intFromFloat(std.math.clamp(@round(stalk_h / 22.0), 5.0, 14.0));
        const inv_seg: f32 = 1.0 / @as(f32, @floatFromInt(segments));
        const seg_h = stalk_h * inv_seg;
        const bottom = view.y + view.h;

        var i: usize = 0;
        while (i < segments) : (i += 1) {
            const t0 = @as(f32, @floatFromInt(i)) * inv_seg;
            const t1 = @as(f32, @floatFromInt(i + 1)) * inv_seg;
            const y0 = by - stalk_h * t0;
            const y1 = by - stalk_h * t1;
            if (y1 - seg_h > bottom) continue;
            const off0 = @sin(time * k.speed + k.phase - t0 * 2.1) * (0.78 * t0 * t0 + 0.22 * t0) * sway_px;
            const off1 = @sin(time * k.speed + k.phase - t1 * 2.1) * (0.78 * t1 * t1 + 0.22 * t1) * sway_px;
            const x0 = bx + off0;
            const x1 = bx + off1;
            const cx = (x0 + x1) * 0.5;
            const cy = (y0 + y1) * 0.5;
            const dx = x1 - x0;
            const dy = y1 - y0;
            const seg_len = @sqrt(dx * dx + dy * dy);
            const stem_ang = std.math.atan2(dy, dx);
            const stem_w = @max(@min(2.0, 0.8 + width_px * 0.12), width_px * 0.24 * (1.0 - t0 * 0.55));
            const stem_col = premul(rgbaA(tint, layer_alpha * (0.65 + 0.35 * t0)));

            rr.ellipse(cx - seg_len * 0.56, cy - stem_w, seg_len * 1.12, stem_w * 2, seg_len * 0.56, stem_w, stem_ang, stem_col);
            if (stem_w >= 1.5) {
                const hl_x = cx - @sin(stem_ang) * stem_w * 0.35;
                const hl_y = cy + @cos(stem_ang) * stem_w * 0.35;
                const hl_col = premul(rgbaA(0x2E8FB8, layer_alpha * (0.22 + 0.18 * t0)));
                rr.ellipse(hl_x - seg_len * 0.46, hl_y - stem_w * 0.22, seg_len * 0.92, stem_w * 0.44, seg_len * 0.46, stem_w * 0.22, stem_ang, hl_col);
            }

            if (i >= 1) {
                const side: f32 = if ((i & 1) == 0) 1.0 else -1.0;
                const taper = 1.0 - t0 * 0.48;
                const leaf_len = (seg_h * 0.55 + width_px * 1.35) * taper;
                const leaf_w = width_px * 0.38 * taper;
                const leaf_ang = stem_ang + side * (0.58 + 0.14 * @sin(time * k.speed * 1.3 + k.phase + t0 * 3.0));
                const lx = cx + @cos(leaf_ang) * (leaf_len * 0.65);
                const ly = cy + @sin(leaf_ang) * (leaf_len * 0.65);
                const leaf_col = premul(rgbaA(tint, layer_alpha * (0.55 + 0.40 * t0)));
                rr.ellipse(lx - leaf_len, ly - leaf_w, leaf_len * 2, leaf_w * 2, leaf_len, leaf_w, leaf_ang, leaf_col);
            }
        }
    }
}

pub fn paintPlanktonLayer(rr: *gpu.Renderer, x: f32, y: f32, ocean: *Ocean, foreground: bool, fade: f32) void {
    if (fade < 0.01) return;
    for (&ocean.plankton, 0..) |*p, pi| {
        const is_front = (pi % 3) == 0;
        if (is_front != foreground) continue;
        const alpha = fade * if (foreground) p.alpha * 1.15 else p.alpha * 0.72;
        const col = premul(rgbaA(0xBAE6FD, alpha));
        const d = p.r * 2;
        const halo = p.r * 2.4;
        const halo_col = premul(rgbaA(0xBAE6FD, alpha * 0.20));
        rr.linearGradient(x + p.x - halo, y + p.y - halo, halo * 2, halo * 2, .{ .tl = halo, .tr = halo, .br = halo, .bl = halo }, halo_col, halo_col, 0);
        rr.linearGradient(x + p.x - p.r, y + p.y - p.r, d, d, .{ .tl = p.r, .tr = p.r, .br = p.r, .bl = p.r }, col, col, 0);
    }
}

pub fn paintSchoolAt(rr: *gpu.Renderer, view: View, school: *const School, time: f32) void {
    const alpha = school.color.a * waterClarity(view.pull);
    if (alpha < 0.01) return;
    const k = pullScale(school.rest_dist, view.pull);
    const col = premul(.{ .r = school.color.r, .g = school.color.g, .b = school.color.b, .a = alpha });
    const belly = premul(.{ .r = 0.80, .g = 0.95, .b = 1.0, .a = alpha * 0.6 });
    const fin = premul(.{ .r = school.color.r * 0.55, .g = school.color.g * 0.60, .b = school.color.b * 0.65, .a = alpha });
    for (&school.fish) |*fish| {
        var f = fish.*;
        f.size *= k;
        const ang = std.math.atan2(f.vy, f.vx);
        const cx = view.centerX() + (f.x - view.w * 0.5) * k;
        const cy = view.centerY() + (f.y - view.h * 0.5) * k;
        const half_len = f.size * 1.75;
        const half_h = f.size * 0.56;
        const perp_x = -@sin(ang);
        const perp_y = @cos(ang);
        const hinge_x = cx - @cos(ang) * half_len;
        const hinge_y = cy - @sin(ang) * half_len;
        const tail_ang = ang + 0.45 * @sin(time * (5.5 + f.size * 0.5) + f.phase);
        const tail_len = f.size * 0.95;
        const tail_cx = hinge_x - @cos(tail_ang) * tail_len;
        const tail_cy = hinge_y - @sin(tail_ang) * tail_len;
        rr.ellipse(tail_cx - tail_len, tail_cy - f.size * 0.42, tail_len * 2, f.size * 0.84, tail_len, f.size * 0.42, tail_ang, col);
        rr.ellipse(cx - half_len, cy - half_h, half_len * 2, half_h * 2, half_len, half_h, ang, col);
        const belly_x = cx + perp_x * half_h * 0.38;
        const belly_y = cy + perp_y * half_h * 0.38;
        rr.ellipse(belly_x - half_len * 0.8, belly_y - half_h * 0.4, half_len * 1.6, half_h * 0.8, half_len * 0.8, half_h * 0.4, ang, belly);
        const fin_x = cx - perp_x * half_h * 0.92;
        const fin_y = cy - perp_y * half_h * 0.92;
        rr.ellipse(fin_x - f.size * 0.45, fin_y - f.size * 0.16, f.size * 0.9, f.size * 0.32, f.size * 0.45, f.size * 0.16, ang, fin);
    }
}
