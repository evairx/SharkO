const std = @import("std");
const motor = @import("motor");
const easing = @import("easing.zig");
const paint_sharks = @import("paint_sharks.zig");
const ocean = @import("../ocean.zig");
const gpu = motor.renderer;
const model3d = motor.model3d;
const normalizeAngle = easing.normalizeAngle;
const smoothstep01 = easing.smoothstep01;
const catmullRom3 = easing.catmullRom3;
const selectSharkModel = paint_sharks.selectSharkModel;
const sampleSharkBones = paint_sharks.sampleSharkBones;
const cam_fov_y = ocean.cam_fov_y;
const cam_z = ocean.cam_z;
const pan_seconds = ocean.pan_seconds;
const pan_ease = ocean.pan_ease;
const pan_swipe_exposure = ocean.pan_swipe_exposure;
const rgbaA = ocean.rgbaA;
const premul = ocean.premul;
const Shark = ocean.Shark;
const transition_mote_capacity = ocean.transition_mote_capacity;
const panSpan = ocean.panSpan;
const Ocean = ocean.Ocean;

pub const TransitionPose = struct {
    pos: model3d.Vec3,
    yaw: f32,
    pitch: f32,
    bank: f32,
    yaw_rate: f32,
    pitch_rate: f32,
};

pub fn evalSplinePoint(s_raw: f32) model3d.Vec3 {
    const pts = [_]model3d.Vec3{
        .{ .x = -24.5, .y = 2.4, .z = -12.0 },
        .{ .x = -17.5, .y = 1.6, .z = -9.0 },
        .{ .x = -9.0, .y = 0.65, .z = -3.4 },
        .{ .x = -2.4, .y = -0.28, .z = 5.4 },
        .{ .x = 0.20, .y = -0.05, .z = 10.9 },
        .{ .x = 5.8, .y = 0.06, .z = 8.4 },
        .{ .x = 17.5, .y = 0.35, .z = 4.6 },
        .{ .x = 26.0, .y = 0.50, .z = 2.0 },
    };
    const seg_count: f32 = 5.0;
    const s = std.math.clamp(s_raw, 0.0, 1.0) * seg_count;
    const idx_f = @min(@floor(s), seg_count - 1.0);
    const idx: usize = @intFromFloat(idx_f);
    const local_t = s - idx_f;
    return catmullRom3(pts[idx], pts[idx + 1], pts[idx + 2], pts[idx + 3], local_t);
}

pub fn evalHeadingAt(s: f32) struct { yaw: f32, pitch: f32 } {
    const eps: f32 = 0.004;
    const a = evalSplinePoint(@max(s - eps, 0.0));
    const b = evalSplinePoint(@min(s + eps, 1.0));
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    const dz = b.z - a.z;
    const len = @max(@sqrt(dx * dx + dy * dy + dz * dz), 0.0001);
    const tx = dx / len;
    const ty = dy / len;
    const tz = dz / len;
    return .{
        .yaw = std.math.atan2(-tx, -tz),
        .pitch = std.math.asin(std.math.clamp(ty, -0.70, 0.70)),
    };
}

pub fn evalTransitionPose(u_raw: f32, duration: f32) TransitionPose {
    const u = std.math.clamp(u_raw, 0.0, 1.0);
    const s = 0.24 * u + 0.76 * smoothstep01(u);
    const pos = evalSplinePoint(s);
    const cur = evalHeadingAt(s);

    const eps: f32 = 0.012;
    const h_prev = evalHeadingAt(@max(s - eps, 0.0));
    const h_next = evalHeadingAt(@min(s + eps, 1.0));
    const ds = (@min(s + eps, 1.0) - @max(s - eps, 0.0)) * @max(duration, 0.5);
    const yaw_rate = normalizeAngle(h_next.yaw - h_prev.yaw) / @max(ds, 0.001);
    const pitch_rate = (h_next.pitch - h_prev.pitch) / @max(ds, 0.001);

    const bank = std.math.clamp(-yaw_rate * 0.34, -0.44, 0.44);
    return .{
        .pos = pos,
        .yaw = cur.yaw,
        .pitch = cur.pitch,
        .bank = bank,
        .yaw_rate = yaw_rate,
        .pitch_rate = pitch_rate,
    };
}

pub const TransitionEvent = struct {
    finished: bool = false,
};

pub fn paintTransitionOverlay(
    self: *Ocean,
    rr: *gpu.Renderer,
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    scale: f32,
    now_ns: i64,
) TransitionEvent {
    if (width <= 0 or height <= 0) return .{};
    const swipe = panSwipeNow(self, width);
    if (swipe) |s| rr.panSwipe(x, y, width, height, s.blur, s.strength, s.progress, s.time);
    if (self.transition.active) paintWhalePass(self, rr, x, y, width, height, scale, now_ns);
    if (swipe) |s| rr.panSwipeLight(x, y, width, height, s.blur, s.strength, s.progress, s.time);
    return .{ .finished = !self.transition.active and !self.pan.moving };
}

pub fn paintWhalePass(self: *Ocean, rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, now_ns: i64) void {
    const tr = &self.transition;
    const dt = if (tr.last_ns == 0)
        0.016
    else
        @min(@max(@as(f32, @floatFromInt(now_ns - tr.last_ns)) / @as(f32, std.time.ns_per_s), 0.0), 0.04);
    tr.last_ns = now_ns;
    tr.elapsed += dt;
    self.time += dt * 0.25;

    const u = std.math.clamp(tr.elapsed / tr.duration, 0.0, 1.0);

    const pose = evalTransitionPose(u, tr.duration);
    const aspect = width / height;
    const tan_half_fov = @tan(cam_fov_y * 0.5);
    const dist = @max(cam_z - pose.pos.z, 3.0);
    const vis_half_h = dist * tan_half_fov;
    const vis_half_w = vis_half_h * aspect;
    const cam_x = self.pan.at * panSpan(width, height);
    const sx_px = (0.5 + 0.5 * ((pose.pos.x - cam_x) / vis_half_w)) * width;
    const sy_px = (0.5 - 0.5 * (pose.pos.y / vis_half_h)) * height;

    const power = 1.0 + 0.35 * @sin(u * std.math.pi);
    tr.stroke_phase += dt * (0.72 * power);

    if (u > 0.14 and u < 0.88) {
        tr.mote_acc += dt * 58.0;
        while (tr.mote_acc >= 1.0) : (tr.mote_acc -= 1.0) {
            if (tr.mote_count < transition_mote_capacity) {
                const spread_x = self.range(-180.0, 140.0) * scale;
                const spread_y = self.range(-110.0, 110.0) * scale;
                tr.motes[tr.mote_count] = .{
                    .x = sx_px + spread_x,
                    .y = sy_px + spread_y,
                    .vx = self.range(-48.0, -10.0),
                    .vy = self.range(-38.0, 12.0),
                    .r = self.range(0.9, 2.2) * scale,
                    .age = 0,
                    .max_age = self.range(0.55, 1.10),
                };
                tr.mote_count += 1;
            }
        }
    }
    var mi: usize = 0;
    while (mi < tr.mote_count) {
        const m = &tr.motes[mi];
        m.age += dt;
        m.x += m.vx * dt;
        m.y += m.vy * dt;
        if (m.age >= m.max_age) {
            tr.mote_count -= 1;
            if (mi != tr.mote_count) tr.motes[mi] = tr.motes[tr.mote_count];
            continue;
        }
        mi += 1;
    }

    if (u > 0.16 and u < 0.58) {
        const sh_fade = smoothstep01((u - 0.16) / 0.14) * (1.0 - smoothstep01((u - 0.44) / 0.14));
        if (sh_fade > 0.01) {
            const persp = cam_z / dist;
            const sh_rx = (165.0 * persp) * scale;
            const sh_ry = (56.0 * persp) * scale;
            const scx = x + sx_px + 16.0 * scale;
            const scy = y + sy_px + 48.0 * persp * scale;
            rr.radialGradientEx(
                scx - sh_rx,
                scy - sh_ry,
                sh_rx * 2.0,
                sh_ry * 2.0,
                .{},
                premul(rgbaA(0x010914, 0.32 * sh_fade)),
                .{ .r = 0, .g = 0, .b = 0, .a = 0 },
                0,
                0,
                sh_rx,
                sh_ry,
                -0.08,
            );
        }
    }

    if (rr.gpu_active) {
        if (selectSharkModel(self, .whale)) |sm| {
            if (sm.model.ensureGpuMesh()) |gpu_mesh| {
                const cam_eye = model3d.Vec3{ .x = cam_x, .y = 0, .z = cam_z };
                const view = model3d.Mat4.lookAt(cam_eye, .{ .x = cam_x, .y = 0, .z = 0 }, .{ .x = 0, .y = 1, .z = 0 });
                const proj = model3d.Mat4.perspectiveDx11(cam_fov_y, aspect, 0.12, 60.0);
                const view_proj = model3d.Mat4.mul(proj, view);

                const physical_scale: f32 = 2.25;
                const max_safe_z = cam_z - physical_scale * 2.02 - 0.30;
                const safe_pos = model3d.Vec3{
                    .x = pose.pos.x,
                    .y = pose.pos.y,
                    .z = @min(pose.pos.z, max_safe_z),
                };
                const scale_m = model3d.Mat4.scaleUniform(physical_scale);
                const rot_z = model3d.Mat4.rotateZ(pose.bank);
                const rot_x = model3d.Mat4.rotateX(pose.pitch);
                const rot_y = model3d.Mat4.rotateY(pose.yaw);
                const trans = model3d.Mat4.translate(safe_pos);
                const local_orient = model3d.Mat4.mul(rot_y, model3d.Mat4.mul(rot_x, model3d.Mat4.mul(rot_z, scale_m)));
                const model_mat = model3d.Mat4.mul(trans, local_orient);

                const turn_norm = std.math.clamp(pose.yaw_rate * 0.90, -1.0, 1.0);
                var proxy = Shark{
                    .species = .whale_shark,
                    .model_kind = .whale,
                    .stroke_phase = tr.stroke_phase,
                    .turn_blend = turn_norm,
                    .spine_bend = turn_norm * 0.56 + @sin(tr.stroke_phase * std.math.tau) * 0.08,
                    .spine_pitch = std.math.clamp(pose.pitch_rate * 0.45, -0.35, 0.35),
                    .fast_blend = 0.28 * @sin(u * std.math.pi),
                    .idle_blend = 0.0,
                };
                var bones: [gpu.max_mesh_bones][16]f32 = undefined;
                const bone_count = sampleSharkBones(sm, &proxy, &bones);

                const dist_fog = std.math.clamp((9.5 - pose.pos.z) * 0.024, 0.01, 0.46);
                rr.drawMesh(.{
                    .mesh = gpu_mesh,
                    .model_mat = model_mat.m,
                    .view_proj = view_proj.m,
                    .cam_pos = .{ cam_eye.x, cam_eye.y, cam_eye.z },
                    .light_dir = .{ 0.26, 0.88, 0.44 },
                    .fog_rgb = .{ 0.022, 0.155, 0.285 },
                    .fog_amount = dist_fog,
                    .alpha = 1.0,
                    .time = self.time,
                    .viewport_x = x,
                    .viewport_y = y,
                    .viewport_w = width,
                    .viewport_h = height,
                    .clear_depth = true,
                    .uploaded_flag = &sm.gpu_uploaded,
                }, bones[0..bone_count]);
            }
        }
    }

    rr.transitionWave(x, y, width, height, self.time, u);

    for (tr.motes[0..tr.mote_count]) |*m| {
        const life = 1.0 - std.math.clamp(m.age / @max(m.max_age, 0.01), 0.0, 1.0);
        const alpha = life * life * 0.58;
        if (alpha < 0.02) continue;
        const col = premul(rgbaA(0xD6F4FF, alpha));
        const d = m.r * 2.0;
        rr.linearGradient(x + m.x - m.r, y + m.y - m.r, d, d, .{ .tl = m.r, .tr = m.r, .br = m.r, .bl = m.r }, col, col, 0);
    }

    if (tr.elapsed >= tr.duration) tr.active = false;
}

pub const PanSwipe = struct {
    blur: f32,
    strength: f32,
    progress: f32,
    time: f32,
};

pub fn panSwipeNow(self: *const Ocean, width: f32) ?PanSwipe {
    const p = &self.pan;
    if (!p.moving or p.elapsed <= 0) return null;
    const u = p.elapsed / pan_seconds;
    const speed = pan_ease.speed(u);
    const pan_rate = (p.to - p.from) / pan_seconds * speed;
    const max_blur = 0.08 * width;
    return .{
        .blur = std.math.clamp(-pan_rate * width * pan_swipe_exposure, -max_blur, max_blur),
        .strength = speed / pan_ease.peak(),
        .progress = pan_ease.progress(u),
        .time = p.elapsed,
    };
}
