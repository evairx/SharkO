const std = @import("std");
const paint_sharks = @import("paint_sharks.zig");
const paint_impl = @import("paint.zig");
const test_support = @import("test_support.zig");
const ocean = @import("../ocean.zig");
const PaintCamera = paint_impl.PaintCamera;
const sharkModelMatrix = paint_sharks.sharkModelMatrix;
const makeTestOcean = test_support.makeTestOcean;
const laneScale = test_support.laneScale;
const follow_body_half_y = ocean.follow_body_half_y;
const chase_depth_max = ocean.chase_depth_max;
const chase_max_pitch = ocean.chase_max_pitch;
const chaseAim = ocean.chaseAim;
const SharkLife = ocean.SharkLife;

test "chase aim keeps the hero body inside the window" {
    const corner = chaseAim(0, 0, 1000, 640);
    try std.testing.expectApproxEqAbs(@as(f32, 80.64), corner.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 96.0), corner.y, 0.01);
    const far = chaseAim(1000, 640, 1000, 640);
    try std.testing.expectApproxEqAbs(@as(f32, 919.36), far.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 544.0), far.y, 0.01);
    const mid = chaseAim(500, 320, 1000, 640);
    try std.testing.expectApproxEqAbs(@as(f32, 500), mid.x, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 320), mid.y, 0.0001);
    const tiny = chaseAim(3, 3, 20, 100);
    try std.testing.expectApproxEqAbs(@as(f32, 10), tiny.x, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 15), tiny.y, 0.0001);
}

test "pointerLeft fades the pointer chase out at once" {
    var o = makeTestOcean(std.testing.allocator);
    o.sharks[8].follows_mouse = true;
    o.pointerMoved(500, 320, 1_000_000_000);
    for (0..60) |_| o.update(1.0 / 60.0);
    try std.testing.expect(o.sharks[8].follow_mix > 0.99);
    o.pointerLeft();
    for (0..60) |_| o.update(1.0 / 60.0);
    try std.testing.expectApproxEqAbs(@as(f32, 0), o.sharks[8].follow_mix, 0.0001);
}

test "a shark that stops chasing heads out of the window instead of turning back" {
    var o = makeTestOcean(std.testing.allocator);
    o.sharks[8].follows_mouse = true;
    o.pointerMoved(500, 320, 1_000_000_000);
    for (0..60) |_| o.update(1.0 / 60.0);
    o.pointerLeft();
    var frames: usize = 0;
    while (o.sharks[8].life == .active and frames < 15 * 60) : (frames += 1) o.update(1.0 / 60.0);
    try std.testing.expect(o.sharks[8].life != .active);
}

test "a chaser swims out at its own depth when the pointer goes into the input" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[8];
    s.follows_mouse = true;
    s.lane_z = 3.2;
    s.depth_z = 3.2;
    var now: i64 = 1_000_000_000;
    for (0..150) |_| {
        now += 16_666_667;
        o.pointerMoved(500, 80, now);
        o.update(1.0 / 60.0);
    }
    try std.testing.expect(s.follow_mix > 0.99);
    for (0..24) |i| {
        now += 16_666_667;
        o.pointerMoved(500, 80 + @as(f32, @floatFromInt(i)) * 250.0 / 24.0, now);
        o.update(1.0 / 60.0);
    }
    o.mouse_in_composer = true;

    var frames: usize = 0;
    while (s.life == .active and frames < 10 * 60) : (frames += 1) {
        o.update(1.0 / 60.0);
        try std.testing.expect(@abs(laneScale(s) - 1.0) < 0.06);
    }
    try std.testing.expect(frames < 6 * 60);
    try std.testing.expect(s.x < 0 or s.x > o.width);

    for (0..10 * 60) |_| o.update(1.0 / 60.0);
    try std.testing.expectEqual(SharkLife.dormant, s.life);
    o.mouse_in_composer = false;
    o.pointerMoved(500, 320, now);
    o.update(1.0 / 60.0);
    try std.testing.expectEqual(SharkLife.active, s.life);
}

test "the chaser keeps its distance from the viewer as the pointer goes up and down" {
    for ([_]f32{ 150, 500 }) |x| {
        var o = makeTestOcean(std.testing.allocator);
        const s = &o.sharks[8];
        s.follows_mouse = true;
        s.lane_z = 3.2;
        s.depth_z = 3.2;
        var now: i64 = 1_000_000_000;
        var last_scale: ?f32 = null;
        var last_pitch: f32 = 0;
        var checked: usize = 0;
        for (0..50 * 60) |frame| {
            now += 16_666_667;
            o.last_ns = now;
            const t = @as(f32, @floatFromInt(frame)) / 60.0;
            const y = 320 - 200 * @cos(t * std.math.tau / 4.7);
            o.mouse_in_composer = x > 250 and x < 750 and y > 260 and y < 380;
            o.pointerMoved(x, y, now);
            o.update(1.0 / 60.0);
            if (s.life != .active) {
                last_scale = null;
                continue;
            }
            const scale = laneScale(s);
            try std.testing.expect(@abs(scale - 1.0) < 0.06);
            if (last_scale) |last| {
                try std.testing.expect(@abs(scale / last - 1.0) < 0.004);
                try std.testing.expect(@abs(s.pitch - last_pitch) < 0.1);
            }
            last_scale = scale;
            last_pitch = s.pitch;
            checked += 1;
        }
        try std.testing.expect(checked > 30 * 60);
    }
}

test "a chaser called back from leaving turns and swims back without snapping its size or nose" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[8];
    s.follows_mouse = true;
    var now: i64 = 1_000_000_000;
    for (0..150) |_| {
        now += 16_666_667;
        o.pointerMoved(500, 80, now);
        o.update(1.0 / 60.0);
    }
    for (0..24) |i| {
        now += 16_666_667;
        o.pointerMoved(500, 80 + @as(f32, @floatFromInt(i)) * 250.0 / 24.0, now);
        o.update(1.0 / 60.0);
    }
    o.mouse_in_composer = true;
    for (0..60) |_| o.update(1.0 / 60.0);
    try std.testing.expect(s.leaving);
    try std.testing.expect(s.life == .active);

    o.mouse_in_composer = false;
    var last_scale = laneScale(s);
    var last_pitch = s.pitch;
    var last_x = s.x;
    var last_y = s.y;
    const anchor = chaseAim(500, 320, o.width, o.height);
    var nearest: f32 = std.math.inf(f32);
    for (0..4 * 60) |frame| {
        now += 16_666_667;
        o.pointerMoved(500, 320, now);
        o.update(1.0 / 60.0);
        try std.testing.expectEqual(SharkLife.active, s.life);
        if (frame >= 2 * 60) nearest = @min(nearest, @sqrt((s.x - anchor.x) * (s.x - anchor.x) + (s.y - anchor.y) * (s.y - anchor.y)));
        const scale = laneScale(s);
        try std.testing.expect(@abs(scale / last_scale - 1.0) < 0.01);
        try std.testing.expect(@abs(s.pitch - last_pitch) < 0.1);
        try std.testing.expect(@abs(s.x - last_x) < 14.0 and @abs(s.y - last_y) < 14.0);
        last_scale = scale;
        last_pitch = s.pitch;
        last_x = s.x;
        last_y = s.y;
    }
    try std.testing.expect(@abs(s.dz) <= chase_depth_max + 1e-3);
    try std.testing.expect(s.follow_mix > 0.99);
    try std.testing.expect(nearest < 110);
}

test "resizing the window keeps every swimmer at its place in the water" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[3];
    s.x = 130;
    s.y = 410;
    s.depth_z = 0.6;
    s.target_x = 1400;
    const before_cam = PaintCamera.init(1000, 640, 0);
    const before = sharkModelMatrix(s, &before_cam, 1000, 640);
    const fish_x = o.schools[0].fish[0].x;
    o.resize(1600, 900);
    const after_cam = PaintCamera.init(1600, 900, 0);
    const after = sharkModelMatrix(s, &after_cam, 1600, 900);
    try std.testing.expectApproxEqAbs(before.m[12], after.m[12], 1e-4);
    try std.testing.expectApproxEqAbs(before.m[13], after.m[13], 1e-4);
    try std.testing.expectApproxEqAbs(before.m[14], after.m[14], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 800 + 900 * 900.0 / 640.0), s.target_x, 1e-2);
    try std.testing.expectApproxEqAbs(800 + (fish_x - 500) * 900.0 / 640.0, o.schools[0].fish[0].x, 1e-2);
    o.resize(1000, 640);
    try std.testing.expectApproxEqAbs(@as(f32, 130), s.x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 410), s.y, 1e-3);
}

test "the chaser comes up to a pointer at the window edge and keeps its body in view" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[8];
    s.follows_mouse = true;
    var now: i64 = 1_000_000_000;
    var nearest: f32 = std.math.inf(f32);
    for (0..10 * 60) |frame| {
        now += 16_666_667;
        o.last_ns = now;
        if (frame % 90 == 0) o.pointerMoved(if (frame % 180 == 0) 997 else 996, 320, now);
        o.update(1.0 / 60.0);
        if (frame < 3 * 60) continue;
        nearest = @min(nearest, @abs(997 - s.x) + @abs(320 - s.y));
        try std.testing.expect(s.x > 20 and s.x < o.width - 20);
        try std.testing.expect(s.y > 0.5 * follow_body_half_y * o.height and s.y < o.height * (1 - 0.5 * follow_body_half_y));
    }
    try std.testing.expect(nearest < 150);
}

test "the chaser loops round the pointer calmly, in front of it and behind it, keeping its distance" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[8];
    s.follows_mouse = true;
    s.lane_z = 3.2;
    s.depth_z = 3.2;
    var now: i64 = 1_000_000_000;
    var crossings: usize = 0;
    var side: f32 = 0;
    var turn_sum: f32 = 0;
    var turn_change: f32 = 0;
    var last_rate = s.yaw_rate;
    var dz_lo: f32 = 0;
    var dz_hi: f32 = 0;
    var n: f32 = 0;
    for (0..14 * 60) |frame| {
        now += 16_666_667;
        o.last_ns = now;
        if (frame % 60 == 0) o.pointerMoved(if (frame % 120 == 0) 500 else 501, 320, now);
        o.update(1.0 / 60.0);
        if (frame < 4 * 60) {
            last_rate = s.yaw_rate;
            continue;
        }
        const now_side = std.math.sign(s.x - 500);
        if (now_side != 0 and now_side != side) {
            if (side != 0) crossings += 1;
            side = now_side;
        }
        turn_sum += @abs(s.yaw_rate);
        turn_change = @max(turn_change, @abs(s.yaw_rate - last_rate) * 60);
        last_rate = s.yaw_rate;
        dz_lo = @min(dz_lo, s.dz);
        dz_hi = @max(dz_hi, s.dz);
        n += 1;
        try std.testing.expect(@abs(s.x - 500) < 0.4 * o.height);
        try std.testing.expect(@abs(s.y - 320) < 0.12 * o.height);
        try std.testing.expect(@abs(laneScale(s) - 1.0) < 0.06);
    }
    try std.testing.expect(crossings >= 2);
    try std.testing.expect(dz_lo < -0.1 and dz_hi > 0.1);
    try std.testing.expect(turn_sum / n < 1.3);
    try std.testing.expect(turn_change < 6.0);
}

test "a chaser facing the viewer when the pointer leaves the window still swims out" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[8];
    s.follows_mouse = true;
    o.pointerMoved(500, 320, 1_000_000_000);
    for (0..120) |_| o.update(1.0 / 60.0);
    s.yaw = std.math.pi;
    s.yaw_rate = 0;
    s.x = 500;
    o.pointerLeft();
    var frames: usize = 0;
    while (s.life == .active and frames < 10 * 60) : (frames += 1) o.update(1.0 / 60.0);
    try std.testing.expect(s.life != .active);
}

test "the chaser swoops up and down to the pointer's height smoothly, in the middle and by the edges" {
    const rows = [_]f32{ 500, 140, 500, 140, 500 };
    for ([_]f32{ 120, 500, 900 }) |x| {
        var o = makeTestOcean(std.testing.allocator);
        const s = &o.sharks[8];
        s.follows_mouse = true;
        s.lane_z = 3.2;
        s.depth_z = 3.2;
        var now: i64 = 1_000_000_000;
        for (0..5 * 60) |_| {
            now += 16_666_667;
            o.last_ns = now;
            o.pointerMoved(x, rows[0], now);
            o.update(1.0 / 60.0);
        }
        var last_rate = s.pitch_rate;
        for (rows[0 .. rows.len - 1], rows[1..]) |from, to| {
            var arrived: ?f32 = null;
            var overshoot: f32 = 0;
            for (0..210) |frame| {
                const t = @as(f32, @floatFromInt(frame + 1)) / 60.0;
                const k = std.math.clamp(t / 0.35, 0.0, 1.0);
                now += 16_666_667;
                o.last_ns = now;
                o.pointerMoved(x, from + (to - from) * k * k * (3 - 2 * k), now);
                o.update(1.0 / 60.0);
                if (arrived == null and @abs(s.y - to) < 40) arrived = t;
                overshoot = @max(overshoot, (s.y - to) * std.math.sign(to - from));
                try std.testing.expect(@abs(s.pitch) <= chase_max_pitch + 1e-3);
                try std.testing.expect(@abs(s.pitch_rate - last_rate) * 60 < 25);
                last_rate = s.pitch_rate;
            }
            try std.testing.expect((arrived orelse 99) < 2.1);
            try std.testing.expect(overshoot < 20);
            try std.testing.expect(@abs(s.pitch) < 0.1);
        }
    }
}

test "with the pointer still the chaser rises and falls slowly instead of nodding" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[8];
    s.follows_mouse = true;
    var now: i64 = 1_000_000_000;
    var last_follow_y: ?f32 = null;
    for (0..15 * 60) |frame| {
        now += 16_666_667;
        o.last_ns = now;
        if (frame % 60 == 0) o.pointerMoved(if (frame % 120 == 0) 500 else 501, 320, now);
        o.update(1.0 / 60.0);
        if (frame < 2 * 60) continue;
        if (last_follow_y) |last| try std.testing.expect(@abs(s.follow_y - last) < 0.3);
        last_follow_y = s.follow_y;
        try std.testing.expect(@abs(s.pitch) < 0.1);
        try std.testing.expect(@abs(s.pitch_rate) < 0.4);
    }
}
