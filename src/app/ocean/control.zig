const std = @import("std");
const ocean = @import("../ocean.zig");
const cam_fov_y = ocean.cam_fov_y;
const cam_z = ocean.cam_z;
const follow_tired_after_seconds = ocean.follow_tired_after_seconds;
const follow_leave_after_seconds = ocean.follow_leave_after_seconds;
const giant_clear_share = ocean.giant_clear_share;
const composer_rest_dist = ocean.composer_rest_dist;
const pan_seconds = ocean.pan_seconds;
const pan_ease = ocean.pan_ease;
const whale_pass_seconds = ocean.whale_pass_seconds;
const plankton_front_dist = ocean.plankton_front_dist;
const plankton_back_dist = ocean.plankton_back_dist;
const schoolBand = ocean.schoolBand;
const isGiant = ocean.isGiant;
const arcRateOf = ocean.arcRateOf;
const SwimStyle = ocean.SwimStyle;
const Shark = ocean.Shark;
const School = ocean.School;
const panSpan = ocean.panSpan;
const Ocean = ocean.Ocean;

pub fn exciteCurious(self: *Ocean, amount: f32) void {
    for (&self.sharks) |*s| {
        if (s.follows_mouse) {
            s.excitement = @min(1.4, s.excitement + amount);
        }
    }
}

pub fn startTransition(self: *Ocean, now_ns: i64) void {
    self.transition = .{
        .active = true,
        .elapsed = 0,
        .duration = whale_pass_seconds,
        .last_ns = now_ns,
        .just_finished = false,
        .stroke_phase = 0.10,
        .mote_count = 0,
        .mote_acc = 0,
        .wave_acc = 0,
    };
}

pub fn isTransitionActive(self: *const Ocean) bool {
    return self.transition.active;
}

pub fn panTo(self: *Ocean, target: f32, delay: f32) void {
    const at = self.pan.at;
    self.pan = .{ .at = at, .from = at, .to = target, .elapsed = -delay, .moving = at != target };
}

pub fn jumpPan(self: *Ocean, target: f32) void {
    self.shiftForPan((target - self.pan.at) * self.width);
    self.pan = .{ .at = target, .from = target, .to = target };
}

pub fn panShare(self: *const Ocean) f32 {
    return self.pan.at;
}

pub fn panTarget(self: *const Ocean) f32 {
    return if (self.pan.moving) self.pan.to else self.pan.at;
}

pub fn advancePan(self: *Ocean, dt: f32, gpu_active: bool) void {
    const p = &self.pan;
    if (!p.moving or self.intro.phase != .settled) return;
    if (!gpu_active) p.elapsed = @max(p.elapsed, 0);
    p.elapsed += dt;
    if (p.elapsed <= 0) return;
    const u = p.elapsed / pan_seconds;
    const at = if (u >= 1.0) p.to else p.from + (p.to - p.from) * pan_ease.progress(u);
    if (u >= 1.0) p.moving = false;
    self.shiftForPan((at - p.at) * self.width);
    p.at = at;
}

pub fn shiftForPan(self: *Ocean, dpx: f32) void {
    if (dpx == 0) return;
    for (&self.sharks) |*s| {
        const d = dpx * composer_rest_dist / @max(cam_z - s.depth_z, 1.0);
        s.x -= d;
        s.target_x -= d;
        s.follow_x -= d;
        s.chase_cx -= d;
    }
    for (&self.schools) |*school| {
        const d = dpx * composer_rest_dist / @max(school.rest_dist, 1.0);
        school.cx -= d;
        for (&school.fish) |*f| f.x -= d;
    }
    for (&self.plankton, 0..) |*p, pi| {
        const dist = if (pi % 3 == 0) plankton_front_dist else plankton_back_dist;
        p.x -= dpx * composer_rest_dist / dist;
        if (p.x < -8) p.x += self.width + 16 else if (p.x > self.width + 8) p.x -= self.width + 16;
    }
    const du = dpx / @max(self.width, 1.0) * panSpan(self.width, self.height);
    const aspect = self.width / @max(self.height, 1.0);
    for (&self.intro_particles) |*p| {
        p.x -= du;
        const half = 1.15 * p.d * @tan(cam_fov_y * 0.5) * aspect;
        if (p.x < -half) p.x += 2.0 * half else if (p.x > half) p.x -= 2.0 * half;
    }
}

pub fn takeReveal(self: *Ocean) bool {
    const pending = self.intro.reveal_pending;
    self.intro.reveal_pending = false;
    return pending;
}

pub fn pointerMoved(self: *Ocean, x: f32, y: f32, now_ns: i64) void {
    if (self.mouse_active and !self.mouse_in_composer and self.width > 1 and self.height > 1) {
        const dx = x - self.mouse_x;
        const dy = y - self.mouse_y;
        const speed = @sqrt(dx * dx + dy * dy);
        if (speed > 0.5) {
            const inv_w = 1.0 / self.width;
            const inv_h = 1.0 / self.height;
            const amp = -std.math.clamp(0.032 + speed * 0.0040, 0.032, 0.13);
            const radius = std.math.clamp(3.1 + speed * 0.018, 3.1, 4.4);
            self.water.injectStroke(self.mouse_x * inv_w, self.mouse_y * inv_h, x * inv_w, y * inv_h, radius, amp);
        }
    }
    self.mouse_active = true;
    self.last_mouse_ns = now_ns;
    self.mouse_x = x;
    self.mouse_y = y;
}

pub fn arcFits(self: *const Ocean, s: *const Shark) bool {
    const radius = s.speed / arcRateOf(s.model_kind);
    const reach = s.x - @sin(s.yaw) * radius * 1.2;
    const w = self.width;
    return s.x > w * 0.35 and s.x < w * 0.65 and reach > w * 0.25 and reach < w * 0.75;
}

pub fn pointerLeft(self: *Ocean) void {
    self.mouse_active = false;
}

pub fn pointerDown(self: *Ocean, x: f32, y: f32) void {
    for (&self.sharks) |*s| {
        if (s.life != .active or isGiant(s.model_kind)) continue;
        const dx = x - s.x;
        const dy = y - s.y;
        if (dx * dx + dy * dy < 155 * 155) {
            s.turn_dir *= -1;
            s.excitement = @min(1.4, s.excitement + 0.95);
            if (s.follows_mouse) {
                s.orbit_dir = -s.orbit_dir;
            } else {
                s.style = if (self.rand() < 0.55 and self.arcFits(s)) .arc_turn else .burst_glide;
                s.arc_active = true;
                s.style_timer = self.range(1.6, 2.8);
            }
        }
    }
}

pub fn update(self: *Ocean, dt: f32) void {
    const d = std.math.clamp(dt, 0.0, 0.05);
    self.time += d;
    self.water.update(d);

    const px_per_unit = @max(self.height / (2.0 * cam_z * @tan(cam_fov_y * 0.5)), 24.0);
    const idle_s: f32 = if (self.last_ns == 0) 0 else @as(f32, @floatFromInt(self.last_ns - self.last_mouse_ns)) / std.time.ns_per_s;
    const mouse_recent = self.mouse_active and idle_s < follow_leave_after_seconds;
    const fatigue = std.math.clamp((idle_s - follow_tired_after_seconds) / (follow_leave_after_seconds - follow_tired_after_seconds), 0.0, 1.0);
    for (&self.sharks) |*s| self.updateShark(s, d, px_per_unit, mouse_recent, fatigue);

    for (&self.schools) |*school| self.updateSchool(school, d);
    for (&self.plankton) |*p| {
        p.y -= p.vy * d;
        p.x += @sin(self.time * 0.7 + p.drift) * 8 * d;
        if (p.y < -8) {
            p.y = self.height + 8;
            p.x = self.range(0, self.width);
        }
        if (p.x < -8) p.x = self.width + 8;
        if (p.x > self.width + 8) p.x = -8;
    }
}

pub fn countOffscreenSharks(self: *const Ocean) usize {
    var count: usize = 0;
    for (&self.sharks) |*s| {
        if (s.life == .dormant) count += 1;
    }
    return count;
}

pub fn minClearanceToOthers(self: *const Ocean, s: *const Shark, cx: f32, cy: f32) f32 {
    var best: f32 = 1e9;
    for (&self.sharks) |*other| {
        if (other == s or other.life != .active) continue;
        const dx = cx - other.x;
        const dy = cy - other.y;
        const d = @sqrt(dx * dx + dy * dy * 1.6);
        if (d < best) best = d;
    }
    return best;
}

pub fn spawnOffscreenEntry(self: *Ocean, s: *Shark) void {
    const w = @max(self.width, 320.0);

    const kind = self.pickSlotModel(s.species);
    s.model_kind = kind;
    s.size = self.pickSlotSize(s.species, kind);
    s.base_speed = self.pickSlotSpeed(s.species, kind);

    const is_giant = isGiant(kind);
    const pad_x: f32 = if (is_giant) 360.0 else 185.0;
    const exit_x: f32 = if (is_giant) 460.0 else 280.0;

    var right_count: usize = 0;
    var left_count: usize = 0;
    for (&self.sharks) |*other| {
        if (other == s or other.life != .active) continue;
        if (-@sin(other.yaw) >= 0.0) right_count += 1 else left_count += 1;
    }
    const go_right = if (right_count < left_count)
        (self.rand() < 0.82)
    else if (left_count < right_count)
        (self.rand() < 0.18)
    else
        (self.rand() < 0.50);

    s.clear_of_input = is_giant and self.rand() < giant_clear_share;
    const band = self.swimRows(s);
    const band_h = band.bottom - band.top;
    const sx: f32 = if (go_right) -pad_x else w + pad_x;
    const ex: f32 = if (go_right) w + exit_x else -exit_x;
    var sy: f32 = band.top + band_h * 0.5;
    var ey: f32 = sy;
    var best_clear: f32 = -1.0;
    var attempt: usize = 0;
    while (attempt < 8) : (attempt += 1) {
        var cy: f32 = 0;
        var ty: f32 = 0;
        if (is_giant) {
            cy = band.top + self.range(0.2, 0.8) * band_h;
            ty = std.math.clamp(cy + self.range(-120.0, 120.0), band.top, band.bottom);
        } else if (self.rand() < 0.5) {
            cy = band.top + self.rand() * band_h;
            ty = std.math.clamp(cy + self.range(-160.0, 160.0), band.top, band.bottom);
        } else {
            const from_top = self.rand() < 0.5;
            cy = band.top + (if (from_top) self.range(0.0, 0.3) else self.range(0.7, 1.0)) * band_h;
            ty = band.top + (if (from_top) self.range(0.65, 1.0) else self.range(0.0, 0.35)) * band_h;
        }

        const clear = self.minClearanceToOthers(s, sx, cy);
        if (clear > best_clear) {
            best_clear = clear;
            sy = cy;
            ey = ty;
        }
    }

    const style_roll = self.rand();
    const style: SwimStyle = if (is_giant)
        (if (style_roll < 0.72) .cruise else .arc_turn)
    else if (style_roll < 0.28)
        .cruise
    else if (style_roll < 0.54)
        .arc_turn
    else if (style_roll < 0.76)
        .weave
    else if (style_roll < 0.88)
        .burst_glide
    else
        .cruise;

    s.x = sx;
    s.y = sy;
    s.dz = self.range(-0.35, 0.35);
    s.depth_z = s.lane_z + s.dz;
    s.target_x = ex;
    s.target_y = ey;
    s.target_dz = self.range(-0.55, 0.55);

    const dx = ex - sx;
    const dy = ey - sy;
    const front_bias = @abs(dx) * (if (is_giant) @as(f32, 0.08) else 0.12);
    const hdist = @sqrt(dx * dx + front_bias * front_bias);
    s.yaw = std.math.atan2(-dx, -front_bias);
    const max_p: f32 = if (is_giant) 0.14 else 0.40;
    s.pitch = std.math.clamp(std.math.atan2(-dy, @max(hdist, 70.0)), -max_p, max_p);
    s.yaw_rate = 0;
    s.pitch_rate = 0;
    s.bank = 0;
    s.turn_blend = 0;
    s.spine_bend = 0;
    s.spine_pitch = 0;

    s.style = style;
    s.arc_active = false;
    s.follow_mix = 0;
    s.turn_avg = 0;
    s.turn_dir = if (self.rand() < 0.5) 1.0 else -1.0;
    s.cruise_speed_mul = self.range(0.86, 1.18);
    s.style_phase = self.range(0, std.math.tau);
    s.style_timer = self.range(3.0, 6.2);
    s.speed = s.base_speed * 165.0 * s.cruise_speed_mul;
    s.life = .active;
    s.offscreen_timer = 0;
    s.mouth = 0;
}

pub fn updateSchool(self: *Ocean, school: *School, dt: f32) void {
    school.angle += @sin(self.time * 0.45 + @as(f32, @floatFromInt(school.fish.len))) * 0.32 * dt;
    school.cx += @cos(school.angle) * school.speed * dt;
    school.cy += @sin(school.angle) * school.speed * dt;
    if (school.cx < -120) school.cx = self.width + 120;
    if (school.cx > self.width + 120) school.cx = -120;
    const band = schoolBand(school, self.height);
    if (school.cy < band.top) school.angle += 0.6 * dt;
    if (school.cy > band.bottom) school.angle -= 0.6 * dt;

    for (&school.fish) |*f| {
        const tx = school.cx + f.ox + @sin(self.time * 1.9 + f.phase) * 14;
        const ty = school.cy + f.oy + @cos(self.time * 2.1 + f.phase) * 9;
        var ax = (tx - f.x) * 2.4;
        var ay = (ty - f.y) * 2.4;
        if (!self.mouse_in_composer) {
            const mdx = f.x - self.mouse_x;
            const mdy = f.y - self.mouse_y;
            const md = @sqrt(mdx * mdx + mdy * mdy);
            if (md < 96 and md > 0.1) {
                ax += mdx / md * 84;
                ay += mdy / md * 84;
            }
        }
        f.vx = f.vx * 0.88 + ax * dt;
        f.vy = f.vy * 0.88 + ay * dt;
        const spd = @sqrt(f.vx * f.vx + f.vy * f.vy);
        if (spd > 190) {
            f.vx = f.vx / spd * 190;
            f.vy = f.vy / spd * 190;
        }
        f.x += f.vx * dt;
        f.y += f.vy * dt;
    }
}
