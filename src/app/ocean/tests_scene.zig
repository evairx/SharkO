const std = @import("std");
const motor = @import("motor");
const intro_impl = @import("intro.zig");
const paint_sharks = @import("paint_sharks.zig");
const transition_impl = @import("transition.zig");
const paint_impl = @import("paint.zig");
const test_support = @import("test_support.zig");
const ocean = @import("../ocean.zig");
const gpu = motor.renderer;
const model3d = motor.model3d;
const shark_outline = motor.shark_outline;
const PaintCamera = paint_impl.PaintCamera;
const View = paint_impl.View;
const kelpRootX = paint_impl.kelpRootX;
const introPull = intro_impl.introPull;
const introStill = intro_impl.introStill;
const waterClarity = intro_impl.waterClarity;
const advanceIntro = intro_impl.advanceIntro;
const sampleSharkBones = paint_sharks.sampleSharkBones;
const sharkVisible = paint_sharks.sharkVisible;
const sharkModelMatrix = paint_sharks.sharkModelMatrix;
const sharkLiveFog = paint_sharks.sharkLiveFog;
const meshFogBlend = paint_sharks.meshFogBlend;
const projectPoint = paint_sharks.projectPoint;
const paintTransitionOverlay = transition_impl.paintTransitionOverlay;
const makeTestOcean = test_support.makeTestOcean;
const shark_count = ocean.shark_count;
const half_pi = ocean.half_pi;
const cam_z = ocean.cam_z;
const offscreen_grace_seconds = ocean.offscreen_grace_seconds;
const roam_depth_max = ocean.roam_depth_max;
const shark_margin_x = ocean.shark_margin_x;
const intro_travel = ocean.intro_travel;
const composer_rest_dist = ocean.composer_rest_dist;
const pan_seconds = ocean.pan_seconds;
const pan_ease = ocean.pan_ease;
const pan_swipe_exposure = ocean.pan_swipe_exposure;
const isGiant = ocean.isGiant;
const basking_mouth_open_rad = ocean.basking_mouth_open_rad;
const stepMouth = ocean.stepMouth;
const Species = ocean.Species;
const ModelKind = ocean.ModelKind;
const SharkLife = ocean.SharkLife;
const Shark = ocean.Shark;
const IntroPhase = ocean.IntroPhase;
const Intro = ocean.Intro;
const Ocean = ocean.Ocean;

test "the camera pan waits, eases in and out, and slides near swimmers farther than far ones" {
    var o = makeTestOcean(std.testing.allocator);
    for (&o.sharks, 0..) |*s, i| s.depth_z = -15.0 + 2.0 * @as(f32, @floatFromInt(i));
    var x0: [shark_count]f32 = undefined;
    for (o.sharks, 0..) |s, i| x0[i] = s.x;
    const school_x0 = o.schools[0].cx;

    o.panTo(1, 0.5);
    var steps: [240]f32 = undefined;
    var last: f32 = 0;
    for (&steps) |*step| {
        o.advancePan(1.0 / 60.0, true);
        step.* = o.panShare() - last;
        last = o.panShare();
    }
    try std.testing.expectEqual(@as(f32, 1), o.panShare());
    try std.testing.expect(!o.pan.moving);
    for (steps[0..29]) |step| try std.testing.expectEqual(@as(f32, 0), step);
    var fastest: f32 = 0;
    var first: f32 = 0;
    var final: f32 = 0;
    var moving_steps: usize = 0;
    for (steps) |step| {
        fastest = @max(fastest, step);
        if (step > 0 and first == 0) first = step;
        if (step > 0) final = step;
        if (step > 0) moving_steps += 1;
    }
    try std.testing.expect(first < 0.1 * fastest and final < 0.1 * fastest);
    try std.testing.expect(moving_steps <= @as(usize, @intFromFloat(@ceil(pan_seconds * 60))) + 1);
    var last_third: f32 = 0;
    var seen: usize = 0;
    for (steps) |step| {
        if (step == 0) continue;
        seen += 1;
        if (seen * 3 > moving_steps * 2) last_third += step;
    }
    try std.testing.expect(last_third > 0.05 and last_third < 0.2);

    for (o.sharks, 0..) |s, i| {
        const expected = o.width * composer_rest_dist / @max(cam_z - s.depth_z, 1.0);
        try std.testing.expectApproxEqAbs(x0[i] - expected, s.x, 0.05);
    }
    try std.testing.expect(x0[0] - o.sharks[0].x < x0[shark_count - 1] - o.sharks[shark_count - 1].x);
    try std.testing.expectApproxEqAbs(school_x0 - o.width * composer_rest_dist / o.schools[0].rest_dist, o.schools[0].cx, 0.05);

    var cpu_only = makeTestOcean(std.testing.allocator);
    cpu_only.panTo(1, 0.5);
    cpu_only.advancePan(1.0 / 60.0, false);
    try std.testing.expect(cpu_only.panShare() > 0);

    o.panTo(0, 0);
    for (0..240) |_| o.advancePan(1.0 / 60.0, true);
    try std.testing.expectEqual(@as(f32, 0), o.panShare());
    for (o.sharks, 0..) |s, i| try std.testing.expectApproxEqAbs(x0[i], s.x, 0.05);
}

test "the top overlay draws the camera pan as a swipe and finishes with it" {
    var o = makeTestOcean(std.testing.allocator);
    var rr = gpu.Renderer.init(std.testing.allocator);
    defer rr.deinit();
    rr.gpu_active = true;

    const cruise_frames: usize = @intFromFloat(0.5 * (pan_ease.accel + 1.0 - pan_ease.brake) * pan_seconds * 60);
    const cruise_blur = pan_ease.peak() / pan_seconds * 1000 * pan_swipe_exposure;
    o.panTo(1, 0);
    for (0..cruise_frames) |_| o.advancePan(1.0 / 60.0, true);
    rr.begin(1000, 640, 1);
    try std.testing.expect(!paintTransitionOverlay(&o, &rr, 0, 0, 1000, 640, 1, 0).finished);
    try std.testing.expectEqual(@as(usize, 2), rr.verts.items.len / gpu.floats_per_quad);
    try std.testing.expectEqual(gpu.OpKind.backdrop, rr.ops.items[0].kind);
    const picture = rr.verts.items[0..gpu.floats_per_quad];
    const light = rr.verts.items[gpu.floats_per_quad..];
    for ([_][]const f32{ picture, light }, 0..) |swipe, pass| {
        try std.testing.expectEqual(gpu.mode_swipe, swipe[11]);
        try std.testing.expectApproxEqAbs(-cruise_blur, swipe[10], 0.5);
        try std.testing.expectApproxEqAbs(@as(f32, 1), swipe[29], 1e-4);
        try std.testing.expectEqual(@as(f32, @floatFromInt(pass)), swipe[31]);
    }

    for (0..120) |_| o.advancePan(1.0 / 60.0, true);
    rr.begin(1000, 640, 1);
    try std.testing.expect(paintTransitionOverlay(&o, &rr, 0, 0, 1000, 640, 1, 0).finished);
    try std.testing.expectEqual(@as(usize, 0), rr.verts.items.len);

    o.panTo(0, 0);
    for (0..cruise_frames) |_| o.advancePan(1.0 / 60.0, true);
    rr.begin(1000, 640, 1);
    _ = paintTransitionOverlay(&o, &rr, 0, 0, 1000, 640, 1, 0);
    try std.testing.expectApproxEqAbs(cruise_blur, rr.verts.items[rr.verts.items.len - gpu.floats_per_quad + 10], 0.5);
}

test "the kelp at rest stands where its side puts it, and a pan slides it by its distance" {
    const o = makeTestOcean(std.testing.allocator);
    const view = View{ .x = 0, .y = 0, .w = 1000, .h = 640, .pull = 0 };
    for (o.kelp) |k| {
        try std.testing.expectApproxEqAbs(500 + k.side * 500 / k.dist, kelpRootX(view, k.side, k.dist), 0.01);
    }
    var panned = view;
    panned.pan_px = 1000;
    try std.testing.expectApproxEqAbs(@as(f32, -300), kelpRootX(panned, 2.0, composer_rest_dist), 0.01);
    panned.pan_px = 200;
    try std.testing.expectApproxEqAbs(@as(f32, 520), kelpRootX(panned, 2.4, 2.0 * composer_rest_dist), 0.01);
    panned.pan_px = 1500;
    try std.testing.expectApproxEqAbs(@as(f32, 1200), kelpRootX(panned, 2.0, composer_rest_dist), 0.01);
}

test "pickSlotModel gives basking to mid_deep and mixes the realistic species into the background" {
    var o = makeTestOcean(std.testing.allocator);
    try std.testing.expectEqual(ModelKind.basking, o.pickSlotModel(.mid_deep));
    try std.testing.expectEqual(ModelKind.whale, o.pickSlotModel(.whale_shark));
    try std.testing.expectEqual(ModelKind.cute, o.pickSlotModel(.curious));
    var seen = [_]usize{0} ** 5;
    for (0..400) |_| seen[@intFromEnum(o.pickSlotModel(.near_mid))] += 1;
    try std.testing.expect(seen[@intFromEnum(ModelKind.hammerhead)] > 0);
    try std.testing.expect(seen[@intFromEnum(ModelKind.tiger)] > 0);
    try std.testing.expect(seen[@intFromEnum(ModelKind.cute)] < 200);
    try std.testing.expectEqual(@as(usize, 0), seen[@intFromEnum(ModelKind.basking)]);
}

test "basking shark is sized like the whale shark at its depth" {
    var o = makeTestOcean(std.testing.allocator);
    for (0..50) |_| {
        const size = o.pickSlotSize(.mid_deep, .basking);
        try std.testing.expect(size >= 1.08 and size <= 1.18);
    }
    try std.testing.expect(isGiant(.basking));
    try std.testing.expect(isGiant(.whale));
    try std.testing.expect(!isGiant(.tiger));
}

test "U-turns start only where the whole bulge stays in the middle of the window" {
    var o = makeTestOcean(std.testing.allocator);
    var s = Shark{ .species = .near_mid, .model_kind = .tiger, .speed = 180, .yaw = -half_pi };
    s.x = 500;
    try std.testing.expect(o.arcFits(&s));
    s.x = 150;
    try std.testing.expect(!o.arcFits(&s));
    s.x = 780;
    try std.testing.expect(!o.arcFits(&s));
}

test "basking mouth stays closed off screen and opens while visible" {
    var s = Shark{ .species = .mid_deep, .model_kind = .basking, .x = -300, .y = 320 };
    for (0..120) |_| stepMouth(&s, 1000, 640, 1.0 / 60.0);
    try std.testing.expectEqual(@as(f32, 0), s.mouth);
    s.x = 500;
    for (0..30) |_| stepMouth(&s, 1000, 640, 1.0 / 60.0);
    try std.testing.expect(s.mouth > 0.3 * basking_mouth_open_rad);
    for (0..120) |_| stepMouth(&s, 1000, 640, 1.0 / 60.0);
    try std.testing.expectApproxEqAbs(basking_mouth_open_rad, s.mouth, 0.0001);
    s.x = -300;
    for (0..120) |_| stepMouth(&s, 1000, 640, 1.0 / 60.0);
    try std.testing.expectEqual(@as(f32, 0), s.mouth);
}

test "basking jaw is attached to the head and matches its clip while closed" {
    var o: Ocean = undefined;
    try o.init(std.testing.allocator, 1000, 640);
    defer o.deinit();
    const sm = &o.basking_model;
    const rig = sm.jaw orelse return error.TestUnexpectedResult;
    const jaw_node = sm.model.spine_bones.jaw orelse return error.TestUnexpectedResult;
    var s = Shark{ .species = .mid_deep, .model_kind = .basking, .x = 500, .y = 320 };
    var bones: [gpu.max_mesh_bones][16]f32 = undefined;
    _ = sampleSharkBones(sm, &s, bones[0..]);
    const clip_skin = sm.model.globals[jaw_node].mul(sm.model.skin_joints[rig.skin].inv_bind);
    for (clip_skin.m, bones[rig.skin]) |want, got| {
        try std.testing.expectApproxEqAbs(want, got, 0.003);
    }
}

test "active to grace transition lasts 1.5s and then sleeps" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[6];
    s.x = o.width + shark_margin_x + 20.0;
    s.y = 320.0;
    s.yaw = -half_pi;
    s.pitch = 0;
    s.speed = 160.0;

    const rng_before = o.rng;
    o.update(0.05);
    try std.testing.expectEqual(SharkLife.grace, s.life);
    try std.testing.expectApproxEqAbs(offscreen_grace_seconds, s.offscreen_timer, 0.0001);
    try std.testing.expectEqual(rng_before, o.rng);

    var i: usize = 0;
    while (i < 29) : (i += 1) o.update(0.05);
    try std.testing.expectEqual(SharkLife.grace, s.life);

    var extra: usize = 0;
    while (s.life == .grace and extra < 2) : (extra += 1) o.update(0.05);
    try std.testing.expectEqual(SharkLife.dormant, s.life);
    try std.testing.expect(s.offscreen_timer > 0.0);
    try std.testing.expectEqual(@as(usize, 1), o.countOffscreenSharks());
}

test "grace cancels back to active when shark re-enters bounds without respawn" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[4];
    s.life = .grace;
    s.offscreen_timer = 1.0;
    s.x = o.width + shark_margin_x + 2.0;
    s.y = 320.0;
    s.yaw = half_pi;
    s.pitch = 0;
    s.speed = 200.0;
    const saved_target_x = s.target_x;

    o.update(0.05);
    try std.testing.expectEqual(SharkLife.active, s.life);
    try std.testing.expectEqual(@as(f32, 0.0), s.offscreen_timer);
    try std.testing.expectEqual(saved_target_x, s.target_x);
}

test "dormant freezes state except countdown and respawns once on expiry" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[6];
    s.life = .dormant;
    s.offscreen_timer = 0.12;
    s.x = 1500.0;
    s.y = 300.0;
    s.stroke_phase = 2.5;
    s.excitement = 0.8;

    o.update(0.05);
    try std.testing.expectEqual(SharkLife.dormant, s.life);
    try std.testing.expectEqual(@as(f32, 1500.0), s.x);
    try std.testing.expectEqual(@as(f32, 2.5), s.stroke_phase);
    try std.testing.expectEqual(@as(f32, 0.8), s.excitement);

    o.update(0.05);
    o.update(0.05);
    try std.testing.expectEqual(SharkLife.active, s.life);
    try std.testing.expectEqual(@as(f32, 0.0), s.offscreen_timer);
    try std.testing.expectEqual(Species.near_mid, s.species);
    try std.testing.expect(s.model_kind != .whale and s.model_kind != .basking);
    try std.testing.expect(s.speed > 0.0);
}

test "the camera waits far back until the backend settles, then flies" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    advanceIntro(&o, 0.5, false, true);
    try std.testing.expectEqual(IntroPhase.loading, o.intro.phase);
    try std.testing.expectEqual(intro_travel, introPull(&o.intro));
    advanceIntro(&o, 0.016, true, true);
    try std.testing.expectEqual(IntroPhase.launch, o.intro.phase);
    try std.testing.expect(o.takeReveal());
}

test "with the intro held, the camera waits far back with the water awake until it is let go" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    o.hold_intro = true;
    advanceIntro(&o, 0.016, true, true);
    try std.testing.expectEqual(IntroPhase.waiting, o.intro.phase);
    try std.testing.expect(!o.takeReveal());
    for (0..120) |_| advanceIntro(&o, 1.0 / 60.0, true, true);
    try std.testing.expectEqual(IntroPhase.waiting, o.intro.phase);
    try std.testing.expectEqual(intro_travel, introPull(&o.intro));
    try std.testing.expectEqual(@as(f32, 0), introStill(&o.intro));
    o.hold_intro = false;
    advanceIntro(&o, 0.016, true, true);
    try std.testing.expectEqual(IntroPhase.launch, o.intro.phase);
    try std.testing.expect(o.takeReveal());
    try std.testing.expectEqual(@as(f32, 0), introStill(&o.intro));
    try std.testing.expectEqual(intro_travel, introPull(&o.intro));
}

test "sharks already swim far away in the first frames, before the flight" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    const s = &o.sharks[6];
    const x0 = s.x;
    for (0..30) |_| o.update(1.0 / 60.0);
    try std.testing.expectEqual(IntroPhase.loading, o.intro.phase);
    try std.testing.expect(@abs(s.x - x0) > 20.0);
    try std.testing.expect(sharkVisible(s, o.width, o.height, introPull(&o.intro)));
}

test "while silhouettes stand in for the sharks, the haze hides all the shading of the meshes" {
    const s = Shark{ .species = .curious, .fog_amount = 0.0, .dz = roam_depth_max };
    var intro = Intro{};
    try std.testing.expectEqual(@as(f32, 1), meshFogBlend(sharkLiveFog(&s, waterClarity(introPull(&intro)))));
    intro = .{ .phase = .launch };
    while (introStill(&intro) > 0) : (intro.elapsed += 1.0 / 240.0) {
        try std.testing.expectEqual(@as(f32, 1), meshFogBlend(sharkLiveFog(&s, waterClarity(introPull(&intro)))));
    }
}

test "a silhouette is placed by the same camera as the meshes" {
    const view = View{ .x = 0, .y = 0, .w = 1000, .h = 640, .pull = 12 };
    const cam = PaintCamera.init(view.w, view.h, view.pull);
    const points = [_]model3d.Vec3{ .{}, .{ .x = 3.1, .y = -1.2, .z = -9.5 }, .{ .x = -6.0, .y = 2.2, .z = 4.0 } };
    for (points) |p| {
        const at = projectPoint(view, &cam, p) orelse return error.TestUnexpectedResult;
        const clip = cam.view_proj.transformPoint(p);
        try std.testing.expectApproxEqAbs((clip.x * 0.5 + 0.5) * view.w, at.x, 0.05);
        try std.testing.expectApproxEqAbs((0.5 - clip.y * 0.5) * view.h, at.y, 0.05);
    }
}

test "the launcher's silhouettes are posed as the meshes" {
    const view = View{ .x = 0, .y = 0, .w = 1366, .h = 680, .pull = shark_outline.loading_pull };
    const cam = PaintCamera.init(view.w, view.h, view.pull);
    const s = Shark{ .species = .near_mid, .model_kind = .tiger, .x = 300, .y = 420, .depth_z = 0.6, .yaw = -1.9, .pitch = 0.2, .size = 0.53 };
    const a = sharkModelMatrix(&s, &cam, view.w, view.h);
    const b = shark_outline.modelMatrix(.{ .kind = .tiger, .x = 300, .y = 420, .depth_z = 0.6, .yaw = -1.9, .pitch = 0.2, .size = 0.53 }, view.w, view.h);
    for (a.m, b.m) |x, y| try std.testing.expectApproxEqAbs(x, y, 1e-5);
    var o: shark_outline.Silhouette = undefined;
    if (!shark_outline.silhouette(&o, .{ .kind = .tiger, .x = 300, .y = 420, .depth_z = 0.6, .yaw = -1.9, .pitch = 0.2, .size = 0.53 }, view.w, view.h, view.pull)) return error.TestUnexpectedResult;
    const at = projectPoint(view, &cam, a.transformPoint(.{ .y = shark_outline.midY(.tiger) })) orelse return error.TestUnexpectedResult;
    try std.testing.expectApproxEqAbs(at.y / view.h, o.mid_v, 1e-4);
    try std.testing.expect(at.x > o.x0 and at.x < o.x1 and at.y > o.y0 and at.y < o.y1);
}

test "without the GPU the view starts at rest" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    advanceIntro(&o, 0.016, true, false);
    try std.testing.expectEqual(IntroPhase.settled, o.intro.phase);
    try std.testing.expectEqual(@as(f32, 0), introPull(&o.intro));
    try std.testing.expect(o.takeReveal());
}

test "behind the agent picker the sharks swim nearer than the waiting camera, then join its flight" {
    var intro = Intro{ .phase = .waiting };
    try std.testing.expectEqual(ocean.picker_shark_pull, intro_impl.sharkPull(&intro));
    try std.testing.expectEqual(intro_travel, introPull(&intro));
    try std.testing.expectEqual(@as(f32, 0), intro_impl.pickerHandoff(&intro));
    intro = .{ .phase = .launch, .awake = true };
    try std.testing.expectEqual(ocean.picker_shark_pull, intro_impl.sharkPull(&intro));
    intro.elapsed = ocean.intro_seconds;
    try std.testing.expect(intro_impl.sharkPull(&intro) < 0.01);
    try std.testing.expectEqual(@as(f32, 1), intro_impl.pickerHandoff(&intro));
    intro = .{ .phase = .launch };
    try std.testing.expectEqual(intro_travel, intro_impl.sharkPull(&intro));
}

test "behind the agent picker far sharks are shadows and near ones are 3D, and after Seleccionar all turn 3D" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{ .phase = .waiting };
    const far = paint_sharks.sharkLayers(&o, 0, 0);
    const near = paint_sharks.sharkLayers(&o, shark_count - 1, 0);
    try std.testing.expect(far.outline > 0 and far.mesh == 0);
    try std.testing.expect(near.outline == 0 and near.mesh > 0 and near.mesh < 1);
    o.intro = .{ .phase = .launch, .awake = true, .elapsed = ocean.picker_handoff_seconds };
    const after = paint_sharks.sharkLayers(&o, 0, 0);
    try std.testing.expect(after.outline == 0 and after.mesh == 1);
}
