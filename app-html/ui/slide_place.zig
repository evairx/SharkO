const std = @import("std");

pub const image_w: f32 = 280;
pub const cascade_step: f32 = 26;
pub const cascade_count = 5;

pub fn cascadeAt(free: f32, step_index: u32) f32 {
    const k: f32 = @floatFromInt(step_index % cascade_count);
    const centred = (k - @as(f32, cascade_count - 1) / 2) * cascade_step;
    return std.math.clamp(free * 0.5 + centred, 0, @max(0, free));
}

pub fn keepInside(pos: f32, old_free: f32, new_free: f32) f32 {
    const room = @max(0, new_free);
    if (!(old_free > 0)) return std.math.clamp(pos, 0, room);
    return std.math.clamp(pos / old_free * room, 0, room);
}

pub fn pickSlot(shown: []const bool, wanted: usize, stride: usize) ?usize {
    var j = wanted;
    while (j < shown.len) : (j += stride) {
        if (!shown[j]) return j;
    }
    for (shown, 0..) |taken, k| {
        if (!taken) return k;
    }
    return null;
}

pub fn imageSize(nat_w: f32, nat_h: f32) [2]f32 {
    if (!(nat_w > 0 and nat_h > 0)) return .{ image_w, image_w };
    const scale = image_w / @max(nat_w, nat_h);
    return .{ nat_w * scale, nat_h * scale };
}

test "new slide items appear near the centre and cascade without leaving the slide" {
    try std.testing.expectEqual(@as(f32, 148), cascadeAt(400, 0));
    try std.testing.expectEqual(@as(f32, 174), cascadeAt(400, 1));
    try std.testing.expectEqual(@as(f32, 200), cascadeAt(400, 2));
    try std.testing.expectEqual(@as(f32, 252), cascadeAt(400, 4));
    try std.testing.expectEqual(cascadeAt(400, 0), cascadeAt(400, 5));
    try std.testing.expectEqual(@as(f32, 100), cascadeAt(100, 4));
    try std.testing.expectEqual(@as(f32, 0), cascadeAt(20, 0));
    try std.testing.expectEqual(@as(f32, 0), cascadeAt(-40, 3));
}

test "slide items keep their place in proportion when the slide is resized" {
    try std.testing.expectEqual(@as(f32, 400), keepInside(800, 1000, 500));
    try std.testing.expectEqual(@as(f32, 500), keepInside(1000, 1000, 500));
    try std.testing.expectEqual(@as(f32, 0), keepInside(0, 1000, 500));
    try std.testing.expectEqual(@as(f32, 0), keepInside(30, 1000, -10));
    try std.testing.expectEqual(@as(f32, 20), keepInside(30, 0, 20));
}

test "a new shape takes a free slot of the colour whose turn it is, else any free slot" {
    var shown = [_]bool{false} ** 12;
    try std.testing.expectEqual(@as(?usize, 2), pickSlot(&shown, 2, 6));
    shown[2] = true;
    try std.testing.expectEqual(@as(?usize, 8), pickSlot(&shown, 2, 6));
    shown[8] = true;
    try std.testing.expectEqual(@as(?usize, 0), pickSlot(&shown, 2, 6));
    shown = [_]bool{true} ** 12;
    try std.testing.expectEqual(@as(?usize, null), pickSlot(&shown, 4, 6));
    shown[11] = false;
    try std.testing.expectEqual(@as(?usize, 11), pickSlot(&shown, 4, 6));
}

test "slide images fit a square box and keep their proportion" {
    const wide = imageSize(1920, 1080);
    try std.testing.expectEqual(image_w, wide[0]);
    try std.testing.expectApproxEqAbs(@as(f32, 157.5), wide[1], 0.001);
    const tall = imageSize(1080, 1920);
    try std.testing.expectApproxEqAbs(@as(f32, 157.5), tall[0], 0.001);
    try std.testing.expectEqual(image_w, tall[1]);
    try std.testing.expectEqual([2]f32{ image_w, image_w }, imageSize(24, 24));
    try std.testing.expectEqual([2]f32{ image_w, image_w }, imageSize(0, 0));
}
