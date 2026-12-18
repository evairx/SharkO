const std = @import("std");
const motor = @import("motor");
const easing = @import("easing.zig");
const ocean_file = @import("../ocean.zig");
const gpu = motor.renderer;
const smoothstep01 = easing.smoothstep01;
const cam_fov_y = ocean_file.cam_fov_y;
const intro_seconds = ocean_file.intro_seconds;
const intro_ease = ocean_file.intro_ease;
const intro_travel = ocean_file.intro_travel;
const intro_still_seconds = ocean_file.intro_still_seconds;
const intro_particle_near = ocean_file.intro_particle_near;
const intro_particle_far = ocean_file.intro_particle_far;
const intro_particle_exposure = ocean_file.intro_particle_exposure;
const water_visibility = ocean_file.water_visibility;
const premul = ocean_file.premul;
const Shark = ocean_file.Shark;
const Intro = ocean_file.Intro;
const IntroParticle = ocean_file.IntroParticle;
const Ocean = ocean_file.Ocean;

pub fn introPull(intro: *const Intro) f32 {
    return switch (intro.phase) {
        .loading, .waiting => intro_travel,
        .launch => intro_travel * (1.0 - intro_ease.progress(intro.elapsed / intro_seconds)),
        .settled => 0,
    };
}

/// True while the agent picker shows, and during the flight that follows it.
pub fn pickerScene(intro: *const Intro) bool {
    return intro.phase == .waiting or (intro.phase == .launch and intro.awake);
}

/// How far back the sharks are seen. The camera itself stays intro_travel back while the picker
/// waits; the sharks use a nearer view so they swim behind the cards, and they join the camera as
/// soon as its flight comes nearer than that.
pub fn sharkPull(intro: *const Intro) f32 {
    const pull = introPull(intro);
    return if (pickerScene(intro)) @min(pull, ocean_file.picker_shark_pull) else pull;
}

/// How far the picker's shadows have turned into 3D sharks: 0 while the picker waits, 1 once done.
pub fn pickerHandoff(intro: *const Intro) f32 {
    if (intro.phase != .launch) return 0;
    return smoothstep01(intro.elapsed / ocean_file.picker_handoff_seconds);
}

pub fn introStill(intro: *const Intro) f32 {
    return switch (intro.phase) {
        .loading => 1,
        .waiting => 1.0 - smoothstep01(intro.elapsed / intro_still_seconds),
        .launch => if (intro.awake) 0 else 1.0 - smoothstep01(intro.elapsed / intro_still_seconds),
        .settled => 0,
    };
}

pub fn introSpeed(intro: *const Intro) f32 {
    if (intro.phase != .launch) return 0;
    return intro_travel / intro_seconds * intro_ease.speed(intro.elapsed / intro_seconds);
}

pub fn pullScale(rest_dist: f32, pull: f32) f32 {
    return rest_dist / @max(rest_dist + pull, 0.001);
}

pub fn waterClarity(extra_dist: f32) f32 {
    return @exp(-@max(extra_dist, 0.0) / water_visibility);
}

pub fn rewindForFlight(s: *Shark) void {
    const back = s.speed * intro_seconds * 0.8;
    s.x += @sin(s.yaw) * @cos(s.pitch) * back;
    s.y += @sin(s.pitch) * back;
}

pub fn spawnIntroParticle(ocean: *Ocean, p: *IntroParticle, d: f32) void {
    const half_h = d * @tan(cam_fov_y * 0.5);
    const aspect = ocean.width / @max(ocean.height, 1.0);
    p.* = .{
        .x = ocean.range(-1.15, 1.15) * half_h * aspect,
        .y = ocean.range(-1.15, 1.15) * half_h,
        .d = d,
        .r = ocean.range(0.018, 0.05),
        .alpha = ocean.range(0.25, 0.6),
        .drift_x = ocean.range(-0.10, 0.10),
        .drift_y = ocean.range(-0.14, 0.04),
    };
}

pub fn advanceIntro(ocean: *Ocean, dt: f32, backend_settled: bool, gpu_ready: bool) void {
    const intro = &ocean.intro;
    switch (intro.phase) {
        .loading => {
            if (!backend_settled) return;
            if (ocean.hold_intro) {
                intro.* = .{ .phase = .waiting, .gpu = gpu_ready };
                motor.devtrace.mark("la intro espera a que se elija un agente.", .{});
                return;
            }
            intro.* = .{ .phase = if (gpu_ready) .launch else .settled, .reveal_pending = true };
            motor.devtrace.mark("la intro deja de esperar: {s}.", .{if (gpu_ready) "empieza el vuelo con la GPU" else "sin GPU, la vista queda quieta"});
        },
        .waiting => {
            intro.elapsed += dt;
            for (&ocean.intro_particles) |*p| stepIntroParticle(ocean, p, 0, dt);
            if (ocean.hold_intro) return;
            const had_gpu = intro.gpu;
            intro.* = .{ .phase = if (had_gpu) .launch else .settled, .reveal_pending = true, .awake = true };
            motor.devtrace.mark("la intro sigue tras elegir agente: {s}.", .{if (had_gpu) "empieza el vuelo con la GPU" else "sin GPU, la vista queda quieta"});
        },
        .launch => {
            intro.elapsed += dt;
            if (intro.elapsed >= intro_seconds) {
                intro.phase = .settled;
                return;
            }
            const speed = introSpeed(intro);
            for (&ocean.intro_particles) |*p| stepIntroParticle(ocean, p, speed, dt);
        },
        .settled => {
            for (&ocean.intro_particles) |*p| stepIntroParticle(ocean, p, 0, dt);
        },
    }
}

pub fn stepIntroParticle(ocean: *Ocean, p: *IntroParticle, speed: f32, dt: f32) void {
    p.d -= speed * dt;
    p.x += p.drift_x * dt;
    p.y += p.drift_y * dt;
    if (p.d < intro_particle_near) spawnIntroParticle(ocean, p, intro_particle_far - ocean.range(0, 2));
}

pub fn paintMarineSnow(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, ocean: *const Ocean, near: f32, far: f32) void {
    const focal = height * 0.5 / @tan(cam_fov_y * 0.5);
    const cx = x + width * 0.5;
    const cy = y + height * 0.5;
    const speed = introSpeed(&ocean.intro);
    const live = 1.0 - introStill(&ocean.intro);
    for (&ocean.intro_particles) |*p| {
        if (p.d < near or p.d >= far) continue;
        const k = focal / p.d;
        const sx = cx + p.x * k;
        const sy = cy - p.y * k;
        const alpha = live * p.alpha * std.math.clamp((intro_particle_far - p.d) / 6.0, 0.0, 1.0) *
            std.math.clamp((p.d - intro_particle_near) / 2.5, 0.0, 1.0);
        if (alpha <= 0.01) continue;

        const thick = std.math.clamp(p.r * k * scale * 0.35, 0.6 * scale, 2.2 * scale);
        const dx = sx - cx;
        const dy = sy - cy;
        const from_center = @sqrt(dx * dx + dy * dy);
        const len = @min(from_center * speed / p.d * intro_particle_exposure, 70.0 * scale);
        if (sx + len + thick < x or sx - len - thick > x + width or
            sy + len + thick < y or sy - len - thick > y + height) continue;

        const core = premul(.{ .r = 0.80, .g = 0.96, .b = 1.0, .a = alpha * 0.90 });
        if (len < 2.0 * scale) {
            rr.ellipse(sx - thick * 1.25, sy - thick * 1.25, thick * 2.5, thick * 2.5, thick * 1.25, thick * 1.25, 0, core);
            continue;
        }
        const ux = if (from_center > 0.5) dx / from_center else 1;
        const uy = if (from_center > 0.5) dy / from_center else 0;
        const mx = sx - ux * len * 0.5;
        const my = sy - uy * len * 0.5;
        const rx = len * 0.5 + thick;
        const angle = std.math.atan2(uy, ux);
        const glow = premul(.{ .r = 0.66, .g = 0.92, .b = 1.0, .a = alpha * 0.30 });
        rr.ellipse(mx - rx, my - thick * 2.0, rx * 2, thick * 4.0, rx, thick * 2.0, angle, glow);
        rr.ellipse(mx - rx, my - thick, rx * 2, thick * 2.0, rx, thick, angle, core);
    }
}
