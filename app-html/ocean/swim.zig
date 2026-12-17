const std = @import("std");
const easing = @import("easing.zig");
const ocean = @import("../ocean.zig");
const mix = easing.mix;
const moveToward = easing.moveToward;
const normalizeAngle = easing.normalizeAngle;
const cam_z = ocean.cam_z;
const offscreen_grace_seconds = ocean.offscreen_grace_seconds;
const follow_blend_seconds = ocean.follow_blend_seconds;
const follow_body_half_x = ocean.follow_body_half_x;
const chase_orbit_share = ocean.chase_orbit_share;
const chase_depth_share = ocean.chase_depth_share;
const chase_orbit_min_share = ocean.chase_orbit_min_share;
const chase_center_seconds = ocean.chase_center_seconds;
const chase_orbit_speed = ocean.chase_orbit_speed;
const chase_max_speed = ocean.chase_max_speed;
const chase_depth_max = ocean.chase_depth_max;
const roam_depth_max = ocean.roam_depth_max;
const depth_speed_share = ocean.depth_speed_share;
const chase_max_yaw_rate = ocean.chase_max_yaw_rate;
const chase_max_pitch = ocean.chase_max_pitch;
const chase_climb_pitch = ocean.chase_climb_pitch;
const giant_half_body = ocean.giant_half_body;
const giant_return_pitch = ocean.giant_return_pitch;
const Rows = ocean.Rows;
const sharkBand = ocean.sharkBand;
const isGiant = ocean.isGiant;
const arcRateOf = ocean.arcRateOf;
const stepMouth = ocean.stepMouth;
const sharkMargins = ocean.sharkMargins;
const Point = ocean.Point;
const chaseInset = ocean.chaseInset;
const chaseAim = ocean.chaseAim;
const chaseClimbSpeed = ocean.chaseClimbSpeed;
const laneUnitPx = ocean.laneUnitPx;
const insideBand = ocean.insideBand;
const Shark = ocean.Shark;
const Ocean = ocean.Ocean;

pub fn updateShark(self: *Ocean, s: *Shark, dt: f32, px_per_unit: f32, mouse_recent: bool, fatigue: f32) void {
    const at_rest = self.intro.phase == .settled;
    const wants_mouse = s.follows_mouse and mouse_recent and !self.mouse_in_composer and at_rest;
    const anchor = chaseAim(self.mouse_x, self.mouse_y, self.width, self.height);
    const is_giant = isGiant(s.model_kind);
    stepMouth(s, self.width, self.height, dt);

    if (s.life == .dormant) {
        if (wants_mouse) {
            self.reenterToward(s, anchor.x, anchor.y);
        } else {
            s.offscreen_timer -= dt;
            if (s.offscreen_timer <= 0 and !(s.follows_mouse and self.mouse_in_composer)) {
                self.spawnOffscreenEntry(s);
            }
            return;
        }
    }

    if (s.life == .grace) {
        if (wants_mouse) {
            self.reenterToward(s, anchor.x, anchor.y);
        } else {
            s.offscreen_timer -= dt;
            const cos_p = @cos(s.pitch);
            const dir_x = -@sin(s.yaw) * cos_p;
            const dir_y = -@sin(s.pitch);
            s.x += dir_x * s.speed * dt;
            s.y += dir_y * s.speed * dt;

            const m = sharkMargins(is_giant);
            if (s.x >= -m.x and s.x <= self.width + m.x and s.y >= -m.y and s.y <= self.height + m.y) {
                s.life = .active;
                s.offscreen_timer = 0;
                return;
            }

            if (s.offscreen_timer <= 0) {
                if (is_giant) {
                    s.life = .dormant;
                    s.offscreen_timer = self.range(0.35, 1.35);
                } else {
                    const already_out = self.countOffscreenSharks();
                    s.life = .dormant;
                    s.offscreen_timer = if (already_out >= 3) self.range(0.05, 0.22) else self.range(0.12, 0.65);
                }
            }
            return;
        }
    }

    const fm = moveToward(s.follow_mix, if (wants_mouse) 1.0 else 0.0, dt / follow_blend_seconds);
    s.follow_mix = fm;

    s.excitement *= 1.0 - 0.85 * dt;
    s.style_phase += dt;

    var speed_mul: f32 = s.cruise_speed_mul;
    var override_yaw_rate: ?f32 = null;
    var chase_speed: ?f32 = null;

    if (wants_mouse) {
        s.arc_active = false;
        if (s.leaving) s.target_dz = 0;
        s.leaving = false;
        chase_speed = self.stepChase(s, anchor, dt, fatigue, px_per_unit);
    } else if (fm > 0.0 or s.leaving) {
        if (!s.leaving) {
            const hx = -@sin(s.yaw);
            const side: f32 = if (@abs(hx) > 0.3) std.math.sign(hx) else if (s.x < self.width * 0.5) -1.0 else 1.0;
            s.target_x = if (side > 0) self.width + 700.0 else -700.0;
            s.target_y = s.y;
            s.target_dz = 0;
        }
        s.chase_engaged = false;
        s.follow_x = s.target_x;
        s.follow_y = s.target_y;
        s.follow_dz = s.target_dz;
        s.leaving = true;
    } else {
        s.target_timer -= dt;
        s.style_timer -= dt;
        const in_view = s.x > self.width * 0.16 and s.x < self.width * 0.84 and s.y > self.height * 0.14 and s.y < self.height * 0.86;
        switch (s.style) {
            .cruise => {
                if (in_view and s.style_timer <= 0) {
                    const roll = self.rand();
                    if (is_giant) {
                        if (roll < 0.28 and self.arcFits(s)) {
                            s.style = .arc_turn;
                            s.arc_active = true;
                            s.turn_dir = if (self.rand() < 0.5) 1.0 else -1.0;
                            s.style_timer = self.range(3.8, 6.0);
                        } else {
                            s.style_timer = self.range(6.5, 11.0);
                        }
                    } else if (roll < 0.30 and self.arcFits(s)) {
                        s.style = .arc_turn;
                        s.arc_active = true;
                        s.turn_dir = if (self.rand() < 0.5) 1.0 else -1.0;
                        s.style_timer = self.range(1.8, 3.1);
                    } else if (roll < 0.50) {
                        s.style = .weave;
                        s.style_timer = self.range(3.5, 6.0);
                    } else {
                        s.style_timer = self.range(4.0, 7.0);
                    }
                }
            },
            .arc_turn => {
                if (!s.arc_active and in_view and self.arcFits(s)) {
                    s.arc_active = true;
                    s.style_timer = if (is_giant) self.range(3.6, 5.6) else self.range(1.7, 3.0);
                }
                if (s.arc_active) {
                    const arc_rate = arcRateOf(s.model_kind);
                    override_yaw_rate = s.turn_dir * arc_rate;
                    s.target_y = s.y + @sin(s.style_phase * 1.1) * 55.0;
                    s.target_dz = @cos(s.style_phase * 0.9) * 0.65;
                    speed_mul *= 0.94;
                    if (s.style_timer <= 0) {
                        s.arc_active = false;
                        s.style = .cruise;
                        s.style_timer = self.range(4.5, 8.0);
                        self.setForwardExitTarget(s);
                    }
                }
            },
            .weave => {
                const wave_y = @sin(s.style_phase * 1.25) * 145.0;
                s.target_y = std.math.clamp(s.y + wave_y * 0.45, 95.0, @max(140.0, self.height - 95.0));
                s.target_dz = @cos(s.style_phase * 1.05) * 0.70;
                speed_mul *= 0.92 + 0.14 * @sin(s.style_phase * 1.6);
                if (s.style_timer <= 0) {
                    s.style = .cruise;
                    s.style_timer = self.range(4.0, 7.0);
                    self.setForwardExitTarget(s);
                }
            },
            .burst_glide => {
                const cycle = @mod(s.style_phase, 4.2);
                if (cycle < 1.45) {
                    speed_mul *= 1.52;
                    s.excitement = @max(s.excitement, 0.78);
                } else {
                    speed_mul *= 0.72;
                }
                if (s.style_timer <= 0) {
                    s.style = .cruise;
                    s.style_timer = self.range(4.0, 7.0);
                    self.setForwardExitTarget(s);
                }
            },
        }
    }

    var sep_x: f32 = 0;
    var sep_y: f32 = 0;
    if (!is_giant and fm < 1.0 and !s.leaving) {
        for (&self.sharks) |*other| {
            if (other == s or other.life != .active) continue;
            const z_gap = @abs(other.lane_z - s.lane_z);
            const min_sep: f32 = if (isGiant(other.model_kind))
                250.0
            else if (z_gap <= 5.5)
                300.0
            else
                205.0;
            const ox = s.x - other.x;
            const oy = s.y - other.y;
            const d2 = ox * ox + oy * oy;
            if (d2 > 1.0 and d2 < min_sep * min_sep) {
                const dist = @sqrt(d2);
                const weight: f32 = if (isGiant(other.model_kind)) 160.0 else if (z_gap <= 5.5) 260.0 else 145.0;
                const push = (1.0 - dist / min_sep) * weight;
                sep_x += (ox / dist) * push;
                sep_y += (oy / dist) * push;
            }
        }
    }

    const organic_drift_y: f32 =
        @sin(self.time * (if (is_giant) @as(f32, 0.42) else 0.78) + s.wag_phase * 0.25) *
        (if (is_giant) @as(f32, 34.0) else 28.0);

    var roam_y = s.target_y + sep_y + organic_drift_y;
    var out_of_band = false;
    if (!s.leaving) {
        const rows = self.swimRows(s);
        roam_y = std.math.clamp(roam_y, rows.top, rows.bottom);
        out_of_band = fm == 0 and (s.y < rows.top or s.y > rows.bottom);
    }

    const steer_x = mix(s.target_x, s.follow_x, fm);
    const steer_dz = mix(s.target_dz, s.follow_dz, fm);
    const dx = (steer_x + sep_x * (1.0 - fm)) - s.x;
    const dy = mix(roam_y, s.follow_y, fm) - s.y;
    const raw_dz_px = (steer_dz - s.dz) * px_per_unit;
    const front_bias_px = if (s.leaving) 0.0 else if (is_giant) @abs(dx) * 0.08 else @abs(dx) * mix(0.13, 0.0, fm);
    const steer_dz_px = raw_dz_px + front_bias_px;
    const horiz_dist = @sqrt(dx * dx + steer_dz_px * steer_dz_px);

    const max_yaw_rate: f32 = if (is_giant) 0.68 else mix(2.75, chase_max_yaw_rate, fm);
    const target_yaw_rate = if (override_yaw_rate) |rate|
        std.math.clamp(rate, -max_yaw_rate, max_yaw_rate)
    else blk: {
        const desired_yaw = if (horiz_dist > 18.0) std.math.atan2(-dx, -steer_dz_px) else s.yaw;
        const yaw_err = normalizeAngle(desired_yaw - s.yaw);
        break :blk std.math.clamp(yaw_err * (if (is_giant) @as(f32, 1.45) else 3.1), -max_yaw_rate, max_yaw_rate);
    };
    s.yaw_rate += (target_yaw_rate - s.yaw_rate) * @min(1.0, (if (is_giant) @as(f32, 3.2) else 7.8) * dt);
    s.yaw = normalizeAngle(s.yaw + s.yaw_rate * dt);

    const max_pitch: f32 = if (is_giant)
        (if (out_of_band) giant_return_pitch else 0.16)
    else
        mix(0.48, chase_max_pitch, fm);
    const pitch_run = if (out_of_band) @min(horiz_dist, 260.0) else horiz_dist;
    const roam_pitch = std.math.atan2(-dy, @max(pitch_run, 56.0));
    const near_k = (cam_z - s.lane_z) / @max(cam_z - s.depth_z, 1.0);
    const climb_speed = chaseClimbSpeed(dy);
    const climb_pitch = std.math.asin(std.math.clamp(-climb_speed / @max(s.speed * near_k, 1.0), -1.0, 1.0));
    const desired_pitch = std.math.clamp(mix(roam_pitch, climb_pitch, fm), -max_pitch, max_pitch);
    const pitch_err = desired_pitch - s.pitch;
    const max_pitch_rate: f32 = if (is_giant) 0.65 else mix(2.35, 2.6, fm);
    const target_pitch_rate = std.math.clamp(pitch_err * (if (is_giant) @as(f32, 1.6) else 3.8), -max_pitch_rate, max_pitch_rate);
    s.pitch_rate += (target_pitch_rate - s.pitch_rate) * @min(1.0, (if (is_giant) @as(f32, 3.2) else 7.5) * dt);
    const pitch_bound = @max(max_pitch, @abs(s.pitch));
    s.pitch = std.math.clamp(s.pitch + s.pitch_rate * dt, -pitch_bound, pitch_bound);

    const turn_norm = std.math.clamp(s.yaw_rate / max_yaw_rate, -1.0, 1.0);
    const pitch_norm = std.math.clamp(s.pitch_rate / max_pitch_rate, -1.0, 1.0);
    const turn_abs = @abs(turn_norm);
    const glide_pulse = if (is_giant)
        0.94 + 0.08 * @sin(self.time * 0.55 + s.wag_phase * 0.25)
    else
        0.92 + 0.12 * @sin(self.time * 0.90 + s.wag_phase * 0.25);
    const dist_2d = @sqrt(dx * dx + dy * dy);
    const roam_speed = s.base_speed * 165 * speed_mul * glide_pulse + s.excitement * 72 * @min(s.base_speed, 1.0);
    const pursuit_speed = chase_speed orelse @min(450, @max(210, dist_2d * 2.15)) + s.excitement * 85;
    const base_target_speed = mix(roam_speed, pursuit_speed, fm);
    const climb_pace = @min(@abs(climb_speed) / @sin(chase_climb_pitch), base_target_speed);
    const target_speed = @max(base_target_speed * (1.0 - mix(0.14, 0.32, fm) * turn_abs), fm * climb_pace);
    s.speed += (target_speed - s.speed) * @min(1.0, (if (is_giant) @as(f32, 2.2) else 4.8) * dt);

    const cos_p = @cos(s.pitch);
    const sin_p = @sin(s.pitch);
    const dir_x = -@sin(s.yaw) * cos_p;
    const dir_y = -sin_p;
    const dir_z = -@cos(s.yaw) * cos_p;
    s.x += dir_x * s.speed * near_k * dt;
    s.y += (dir_y * s.speed * near_k + @sin(s.wag_phase * 0.45) * (if (is_giant) @as(f32, 4.0) else 5.0)) * dt;
    const circling: f32 = if (s.leaving) 0.0 else fm;
    const depth_limit = if (s.follows_mouse) chase_depth_max else roam_depth_max;
    const dz_lo = @min(-depth_limit, s.dz);
    const dz_hi = @max(depth_limit, s.dz);
    s.dz += dir_z * s.speed * depth_speed_share / px_per_unit * dt;
    s.dz -= s.dz * @min(1.0, 0.85 * (1.0 - circling) * dt);
    s.dz = std.math.clamp(s.dz, dz_lo, dz_hi);
    s.depth_z = s.lane_z + s.dz;

    const whale_sway: f32 = if (is_giant) @sin(s.stroke_phase * std.math.tau) * 0.11 else 0.0;
    s.bank += ((turn_norm + whale_sway * 0.35) - s.bank) * @min(1.0, (if (is_giant) @as(f32, 3.0) else 7.0) * dt);
    s.turn_avg += (turn_norm - s.turn_avg) * @min(1.0, dt);
    const lean = std.math.clamp(turn_norm - s.turn_avg, -1.0, 1.0);
    s.turn_blend += (lean - s.turn_blend) * @min(1.0, (if (is_giant) @as(f32, 3.4) else 7.2) * dt);
    s.spine_bend += ((lean * (if (is_giant) @as(f32, 0.42) else 0.55) + whale_sway) - s.spine_bend) * @min(1.0, 6.5 * dt);
    s.spine_pitch += (pitch_norm * (if (is_giant) @as(f32, 0.35) else 0.70) - s.spine_pitch) * @min(1.0, 6.5 * dt);

    const fast_target = if (is_giant)
        @as(f32, 0.0)
    else
        std.math.clamp((s.speed - 210.0) / 160.0 + s.excitement * 0.55, 0.0, 1.0);
    const idle_target = if (is_giant)
        @as(f32, 0.0)
    else
        std.math.clamp((135.0 - s.speed) / 60.0, 0.0, 0.42);
    s.fast_blend += (fast_target - s.fast_blend) * @min(1.0, 4.8 * dt);
    s.idle_blend += (idle_target - s.idle_blend) * @min(1.0, 3.5 * dt);

    s.wag_phase += (if (is_giant) (3.4 + s.speed * 0.010) else (5.8 + s.speed * 0.016 + s.excitement * 4.0)) * dt;
    const beats_per_sec = if (is_giant)
        0.62 + (s.speed / 240.0) * 0.34
    else
        0.88 + (s.speed / 280.0) * 0.92 + s.fast_blend * 0.35 + @abs(s.turn_blend) * 0.16;
    s.stroke_phase += dt * beats_per_sec;

    if (!wants_mouse and at_rest) {
        const m = sharkMargins(is_giant);
        const outside = s.x < -m.x or s.x > self.width + m.x or s.y < -m.y or s.y > self.height + m.y;
        const far_outside = s.x < -(m.x + 180.0) or s.x > self.width + m.x + 180.0 or s.y < -(m.y + 160.0) or s.y > self.height + m.y + 160.0;
        const outward = (s.x - self.width * 0.5) * dir_x + (s.y - self.height * 0.5) * dir_y > 0.0;
        if ((outside and outward) or far_outside) {
            s.life = .grace;
            s.leaving = false;
            s.offscreen_timer = offscreen_grace_seconds;
        }
    }
}

pub fn stepChase(self: *Ocean, s: *Shark, aim: Point, dt: f32, fatigue: f32, px_per_unit: f32) f32 {
    const h = self.height;
    if (!s.chase_engaged) {
        s.chase_cx = aim.x;
        s.chase_cy = aim.y;
        s.chase_engaged = true;
    }
    const follow_k = @min(1.0, dt / chase_center_seconds);
    s.chase_cx += (aim.x - s.chase_cx) * follow_k;
    s.chase_cy += (aim.y - s.chase_cy) * follow_k;

    const radius = chase_orbit_share * h;
    const edge = chaseInset(h).x;
    const rx_min = chase_orbit_min_share * radius;
    const cx = insideBand(s.chase_cx, edge + rx_min, self.width);
    const rx = std.math.clamp(@min(cx - edge, self.width - edge - cx), rx_min, radius);
    const rz = chase_depth_share * radius;
    const depth_px = px_per_unit / depth_speed_share;

    const ex = (s.x - cx) / rx;
    const ez = s.dz * depth_px / rz;
    const r2 = ex * ex + ez * ez;
    const r = @sqrt(r2);
    const head_x = -@sin(s.yaw);
    const head_z = -@cos(s.yaw);
    if (r > 2.0) {
        const along = (head_x / rx) * -ez + (head_z / rz) * ex;
        if (@abs(along) > 1e-4) s.orbit_dir = std.math.sign(along);
    }
    var vx = head_x;
    var vz = head_z;
    if (r > 0.05) {
        const radial = -(r2 - 1.0) / ((r2 + 1.0) * r);
        const tangent = s.orbit_dir * 2.0 / (r2 + 1.0);
        vx = (radial * ex - tangent * ez) * rx;
        vz = (radial * ez + tangent * ex) * rz;
    }
    const limit = 0.5 * follow_body_half_x * h;
    const ahead_room = if (vx > 0) self.width - limit - s.x else s.x - limit;
    vx *= std.math.clamp(ahead_room / (0.1 * h), 0.0, 1.0);
    const len = @max(@sqrt(vx * vx + vz * vz), 1e-4);
    const lead: f32 = 200.0;
    s.follow_x = s.x + vx / len * lead;
    s.follow_dz = s.dz + vz / len * lead / px_per_unit;
    s.follow_y = s.chase_cy + @sin(self.time * 0.55) * 0.018 * h;

    const off_circle = if (r > 1.0) (1.0 - 1.0 / r) * @sqrt(ex * ex * rx * rx + ez * ez * rz * rz) else 0.0;
    const off_row = s.y - s.chase_cy;
    if (@sqrt(off_circle * off_circle + off_row * off_row) > 0.3 * h) s.excitement = @max(s.excitement, 0.65);
    s.excitement = @max(s.excitement, 0.2 * (1.0 - fatigue));
    const climb = @abs(chaseClimbSpeed(s.follow_y - s.y)) / @sin(chase_climb_pitch);
    const speed = std.math.clamp(@max(chase_orbit_speed + 1.2 * off_circle, climb), chase_orbit_speed, chase_max_speed);
    const across = -@sin(s.yaw) * @cos(s.pitch);
    const room = if (across > 0) self.width - limit - s.x else s.x - limit;
    const cap = if (@abs(across) > 0.15) (40.0 + 1.6 * @max(room, 0.0)) / @abs(across) else std.math.inf(f32);
    return @min((speed + s.excitement * 50) * (1.0 - 0.4 * fatigue), cap);
}

pub fn swimRows(self: *const Ocean, s: *const Shark) Rows {
    const band = sharkBand(self.height, s.lane_z, s.size);
    if (!s.clear_of_input) return band;
    const input = self.input_rows orelse return band;
    const top = @max(band.top, input.bottom + giant_half_body * s.size * laneUnitPx(self.height, s.lane_z));
    return .{ .top = @min(top, band.bottom), .bottom = band.bottom };
}

pub fn setForwardExitTarget(self: *Ocean, s: *Shark) void {
    var hx = -@sin(s.yaw);
    if (@abs(hx) < 0.35) hx = if (hx >= 0) 0.55 else -0.55;
    const hy = -@sin(s.pitch);
    const len = @max(@sqrt(hx * hx + hy * hy), 0.15);
    const dist = @max(self.width, self.height) + 420.0;
    s.target_x = s.x + (hx / len) * dist;
    const rows = self.swimRows(s);
    s.target_y = std.math.clamp(s.y + (hy / len) * dist * 0.55 + self.range(-85.0, 85.0), rows.top, rows.bottom);
    s.target_dz = self.range(-0.45, 0.45);
}

pub fn reenterToward(self: *Ocean, s: *Shark, tx: f32, ty: f32) void {
    const from_left = tx < self.width * 0.5;
    s.x = if (from_left) -175.0 else self.width + 175.0;
    s.y = std.math.clamp(ty + self.range(-90.0, 90.0), 80.0, @max(120.0, self.height - 80.0));
    s.dz = 0;
    s.depth_z = s.lane_z;
    const dx = tx - s.x;
    const dy = ty - s.y;
    const front_bias = @abs(dx) * 0.28;
    s.yaw = std.math.atan2(-dx, -front_bias);
    s.pitch = std.math.clamp(std.math.atan2(-dy, @max(@abs(dx), 60.0)), -0.45, 0.45);
    s.yaw_rate = 0;
    s.pitch_rate = 0;
    s.bank = 0;
    s.turn_blend = 0;
    s.spine_bend = 0;
    s.spine_pitch = 0;
    s.speed = s.base_speed * 195.0;
    s.life = .active;
    s.offscreen_timer = 0;
    s.arc_active = false;
    s.follow_x = tx;
    s.follow_y = ty;
    s.follow_mix = 1.0;
    s.chase_engaged = false;
    s.turn_avg = 0;
}
