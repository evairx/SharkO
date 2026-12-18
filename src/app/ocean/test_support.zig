const std = @import("std");
const ocean = @import("../ocean.zig");
const half_pi = ocean.half_pi;
const cam_z = ocean.cam_z;
const Species = ocean.Species;
const Shark = ocean.Shark;
const Ocean = ocean.Ocean;

pub fn makeTestOcean(a: std.mem.Allocator) Ocean {
    var o = Ocean{
        .a = a,
        .width = 1000,
        .height = 640,
        .rng = 0x5EED_CAFE,
        .intro = .{ .phase = .settled },
    };
    const all_species = [_]Species{
        .abyss_deep,
        .whale_shark,
        .far_deep,
        .far_mid,
        .mid_deep,
        .mid_ocean,
        .near_mid,
        .near_front,
        .curious,
    };
    for (all_species, 0..) |sp, i| {
        o.sharks[i] = .{
            .species = sp,
            .model_kind = o.pickSlotModel(sp),
            .x = 500,
            .y = 320,
            .yaw = -half_pi,
            .speed = 180,
            .base_speed = 1.0,
            .target_x = 1400,
            .target_y = 320,
        };
    }
    for (&o.schools) |*sc| {
        sc.* = .{ .cx = 300, .cy = 300 };
        for (&sc.fish) |*f| f.* = .{ .x = 300, .y = 300 };
    }
    o.seedKelp();
    for (&o.plankton) |*p| p.* = .{ .x = 200, .y = 200, .vy = 10 };
    return o;
}

pub fn laneScale(s: *const Shark) f32 {
    return (cam_z - s.lane_z) / (cam_z - s.depth_z);
}
