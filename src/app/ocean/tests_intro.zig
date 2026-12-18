const std = @import("std");
const easing = @import("easing.zig");
const intro_impl = @import("intro.zig");
const paint_sharks = @import("paint_sharks.zig");
const paint_impl = @import("paint.zig");
const test_support = @import("test_support.zig");
const ocean = @import("../ocean.zig");
const Ease = easing.Ease;
const composerScale = paint_impl.composerScale;
const View = paint_impl.View;
const kelp_near_clip = paint_impl.kelp_near_clip;
const kelp_clear_dist = paint_impl.kelp_clear_dist;
const introPull = intro_impl.introPull;
const introSpeed = intro_impl.introSpeed;
const spawnIntroParticle = intro_impl.spawnIntroParticle;
const advanceIntro = intro_impl.advanceIntro;
const sharkVisible = paint_sharks.sharkVisible;
const makeTestOcean = test_support.makeTestOcean;
const kelp_far_count = ocean.kelp_far_count;
const half_pi = ocean.half_pi;
const cam_fov_y = ocean.cam_fov_y;
const cam_z = ocean.cam_z;
const giant_half_body = ocean.giant_half_body;
const giant_return_pitch = ocean.giant_return_pitch;
const shark_margin_x = ocean.shark_margin_x;
const intro_ease = ocean.intro_ease;
const intro_travel = ocean.intro_travel;
const intro_particle_near = ocean.intro_particle_near;
const intro_particle_far = ocean.intro_particle_far;
const pan_ease = ocean.pan_ease;
const ocean_floor_depth = ocean.ocean_floor_depth;
const ocean_surface_height = ocean.ocean_surface_height;
const swimBand = ocean.swimBand;
const sharkBand = ocean.sharkBand;
const SharkLife = ocean.SharkLife;
const Shark = ocean.Shark;
const IntroPhase = ocean.IntroPhase;

test "the flight reaches 40 km/h, reveals the UI once, and stops exactly at rest" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    advanceIntro(&o, 0.016, true, true);
    var top_speed: f32 = 0;
    var reveals: usize = 1;
    _ = o.takeReveal();
    var last_pull = introPull(&o.intro);
    var steps: usize = 0;
    while (o.intro.phase != .settled and steps < 60 * 10) : (steps += 1) {
        advanceIntro(&o, 1.0 / 60.0, true, true);
        top_speed = @max(top_speed, introSpeed(&o.intro));
        if (o.takeReveal()) reveals += 1;
        const pull = introPull(&o.intro);
        try std.testing.expect(pull <= last_pull + 1e-4);
        last_pull = pull;
    }
    try std.testing.expectEqual(IntroPhase.settled, o.intro.phase);
    try std.testing.expect(top_speed >= 40.0 / 3.6);
    try std.testing.expectEqual(@as(usize, 1), reveals);
    try std.testing.expectEqual(@as(f32, 0), introSpeed(&o.intro));
    try std.testing.expectEqual(@as(f32, 0), introPull(&o.intro));
}

test "eased moves cover the whole way and their speed profiles match them" {
    for ([_]Ease{ intro_ease, pan_ease }) |ease| {
        try std.testing.expectApproxEqAbs(@as(f32, 0), ease.progress(0), 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 1), ease.progress(1), 1e-5);
        const a = ease.accel;
        const b = ease.brake;
        try std.testing.expectApproxEqAbs(ease.progress(a - 1e-4), ease.progress(a + 1e-4), 1e-3);
        try std.testing.expectApproxEqAbs(ease.progress(1 - b - 1e-4), ease.progress(1 - b + 1e-4), 1e-3);
        var u: f32 = 0.02;
        while (u < 0.98) : (u += 0.05) {
            const h: f32 = 1e-3;
            const slope = (ease.progress(u + h) - ease.progress(u - h)) / (2 * h);
            try std.testing.expectApproxEqAbs(ease.speed(u), slope, 0.02);
        }
    }
}

test "the input starts small and far away and arrives at full size" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    try std.testing.expect(composerScale(&o) < 0.2);
    advanceIntro(&o, 0.016, true, true);
    var last = composerScale(&o);
    while (o.intro.phase != .settled) {
        advanceIntro(&o, 1.0 / 60.0, true, true);
        const k = composerScale(&o);
        try std.testing.expect(k >= last - 1e-5);
        last = k;
    }
    try std.testing.expectEqual(@as(f32, 1), composerScale(&o));
}

test "path kelp is all behind the resting camera and edge kelp keeps its resting layout" {
    var o = makeTestOcean(std.testing.allocator);
    for (o.passby_kelp) |k| try std.testing.expect(k.dist + 0 < kelp_near_clip);
    for (o.passby_kelp) |k| try std.testing.expect(k.dist + intro_travel > 5.0);
    const view = View{ .x = 0, .y = 0, .w = 1000, .h = 640, .pull = 0 };
    for (o.kelp[kelp_far_count..]) |k| {
        if (k.dist > kelp_clear_dist) continue;
        const unit_px = view.focal() / k.dist;
        const root_y = view.centerY() + ocean_floor_depth * unit_px;
        const top_y = root_y - k.height * unit_px;
        try std.testing.expect(root_y > 640);
        try std.testing.expect(top_y < 640 and top_y > 640 - 300);
    }
    for (1..o.kelp.len) |i| try std.testing.expect(o.kelp[i - 1].dist >= o.kelp[i].dist);
}

test "warp particles keep flying in front of the camera and respawn far away" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    for (&o.intro_particles, 0..) |*p, i| {
        spawnIntroParticle(&o, p, intro_particle_near + 0.5 + @as(f32, @floatFromInt(i)) * 0.3);
    }
    advanceIntro(&o, 0.016, true, true);
    var steps: usize = 0;
    while (o.intro.phase == .launch and steps < 60 * 4) : (steps += 1) {
        advanceIntro(&o, 1.0 / 60.0, true, true);
        for (o.intro_particles) |p| {
            try std.testing.expect(p.d >= intro_particle_near and p.d <= intro_particle_far);
        }
    }
    try std.testing.expect(steps > 30);
}

test "no shark leaves while the camera flies in" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    o.sharks[6].x = 1150;
    advanceIntro(&o, 0.016, true, true);
    while (o.intro.phase == .launch) {
        advanceIntro(&o, 1.0 / 60.0, true, true);
        if (o.intro.phase != .launch) break;
        o.update(1.0 / 60.0);
        for (&o.sharks) |*s| try std.testing.expectEqual(SharkLife.active, s.life);
    }
}

test "far swim bands close in on the horizon and stay under the surface" {
    const near = swimBand(640, 12, 0.5, 0.5);
    const far = swimBand(640, 30, 0.5, 0.5);
    try std.testing.expect(far.top > near.top and far.bottom < near.bottom);
    try std.testing.expect(far.top < 320 and far.bottom > 320);
    const surface_row = 320 - ocean_surface_height * (320 / @tan(cam_fov_y * 0.5)) / 30;
    try std.testing.expect(far.top > surface_row);
}

test "sharks come in from the sides, under the surface and over the seafloor" {
    var o = makeTestOcean(std.testing.allocator);
    o.resize(1000, 640);
    const lanes = [_]f32{ -15.5, -12.6, -7.2, 0.6, 1.8 };
    for (lanes, 0..) |lane, i| {
        const s = &o.sharks[i];
        s.lane_z = lane;
        for (0..20) |_| {
            o.spawnOffscreenEntry(s);
            const band = sharkBand(640, s.lane_z, s.size);
            try std.testing.expect(s.x < 0 or s.x > 1000);
            try std.testing.expect(s.y >= band.top and s.y <= band.bottom);
            try std.testing.expect(s.target_y >= band.top and s.target_y <= band.bottom);
        }
    }
}

test "most giant crossings keep below the input, where the whole body shows" {
    var o = makeTestOcean(std.testing.allocator);
    o.resize(1000, 640);
    o.input_rows = .{ .top = 260, .bottom = 380 };
    const s = &o.sharks[4];
    s.species = .mid_deep;
    s.lane_z = -4.2;
    const n: usize = 400;
    var clear: usize = 0;
    for (0..n) |_| {
        o.spawnOffscreenEntry(s);
        const unit_px = 320 / @tan(cam_fov_y * 0.5) / (cam_z - s.lane_z);
        if (s.y - giant_half_body * s.size * unit_px >= 380 - 0.5) clear += 1;
    }
    try std.testing.expect(clear >= n * 70 / 100);
    try std.testing.expect(clear <= n * 95 / 100);
}

test "a giant in front of the input when it appears dives gently below it" {
    var o = makeTestOcean(std.testing.allocator);
    o.resize(1000, 640);
    const s = &o.sharks[1];
    s.model_kind = .whale;
    s.size = 1.6;
    s.lane_z = -12.6;
    s.clear_of_input = true;
    s.y = 320;
    s.target_y = 320;
    o.input_rows = .{ .top = 260, .bottom = 380 };
    const top = o.swimRows(s).top;
    var frames: usize = 0;
    var last_y = s.y;
    var steepest: f32 = 0;
    while (s.y < top and frames < 20 * 60) : (frames += 1) {
        o.update(1.0 / 60.0);
        steepest = @max(steepest, -s.pitch);
        try std.testing.expect(@abs(s.y - last_y) < 4.0);
        last_y = s.y;
    }
    try std.testing.expect(s.y >= top);
    try std.testing.expect(steepest <= giant_return_pitch + 0.01);
}

test "a roaming shark near the surface dives back into its swim band" {
    var o = makeTestOcean(std.testing.allocator);
    o.resize(1000, 640);
    for (&o.sharks) |*other| {
        other.life = .dormant;
        other.offscreen_timer = 1e6;
    }
    const s = &o.sharks[6];
    s.* = .{
        .species = .near_mid,
        .model_kind = .tiger,
        .x = 60,
        .y = 40,
        .yaw = -half_pi,
        .speed = 180,
        .base_speed = 1.0,
        .size = 0.53,
        .lane_z = 0.6,
        .target_x = 1400,
        .target_y = 20,
        .target_timer = 1e6,
        .style_timer = 1e6,
    };
    const band = sharkBand(640, s.lane_z, s.size);
    var t: f32 = 0;
    while (t < 6.5) : (t += 1.0 / 60.0) {
        o.update(1.0 / 60.0);
        if (t > 4.0 and s.life == .active and s.x < 1000) {
            try std.testing.expect(s.y >= band.top - 30 and s.y <= band.bottom + 30);
        }
    }
}

test "sharkVisible rejects grace and dormant slots and sees wider while the camera is back" {
    var s = Shark{
        .species = .near_mid,
        .model_kind = .tiger,
        .x = 500,
        .y = 320,
        .life = .active,
    };
    try std.testing.expect(sharkVisible(&s, 1000, 640, 0));

    s.x = 1000 + shark_margin_x + 400;
    try std.testing.expect(!sharkVisible(&s, 1000, 640, 0));
    try std.testing.expect(sharkVisible(&s, 1000, 640, intro_travel));
    s.x = 500;

    s.life = .grace;
    try std.testing.expect(!sharkVisible(&s, 1000, 640, 0));

    s.life = .dormant;
    try std.testing.expect(!sharkVisible(&s, 1000, 640, 0));
}
