const std = @import("std");
const motor = @import("motor");
const ops = motor.deck.ops;

pub const Vec = [2]f32;

pub const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
    rot: f32 = 0,

    pub fn center(r: Rect) Vec {
        return .{ r.x + r.w / 2, r.y + r.h / 2 };
    }
};

pub const Handle = enum(u3) { nw, n, ne, e, se, s, sw, w };

pub const handles = [8]Handle{ .nw, .n, .ne, .e, .se, .s, .sw, .w };

pub fn isCorner(h: Handle) bool {
    return switch (h) {
        .nw, .ne, .se, .sw => true,
        else => false,
    };
}

pub fn dir(h: Handle) Vec {
    return switch (h) {
        .nw => .{ -1, -1 },
        .n => .{ 0, -1 },
        .ne => .{ 1, -1 },
        .e => .{ 1, 0 },
        .se => .{ 1, 1 },
        .s => .{ 0, 1 },
        .sw => .{ -1, 1 },
        .w => .{ -1, 0 },
    };
}

pub fn rotate(p: Vec, c: Vec, deg: f32) Vec {
    if (deg == 0) return p;
    const a = deg * std.math.rad_per_deg;
    const co = @cos(a);
    const si = @sin(a);
    const dx = p[0] - c[0];
    const dy = p[1] - c[1];
    return .{ c[0] + dx * co - dy * si, c[1] + dx * si + dy * co };
}

pub fn handlePoint(r: Rect, h: Handle) Vec {
    const d = dir(h);
    const c = r.center();
    return rotate(.{ c[0] + d[0] * r.w / 2, c[1] + d[1] * r.h / 2 }, c, r.rot);
}

pub fn resize(r: Rect, h: Handle, p: Vec, keep_aspect: bool, min: f32) Rect {
    const d = dir(h);
    const c = r.center();
    const q = rotate(p, c, -r.rot);
    const lx = q[0] - c[0];
    const ly = q[1] - c[1];
    var nw = r.w;
    var nh = r.h;
    if (d[0] != 0) nw = @max((lx + d[0] * r.w / 2) * d[0], min);
    if (d[1] != 0) nh = @max((ly + d[1] * r.h / 2) * d[1], min);
    if (keep_aspect and d[0] != 0 and d[1] != 0 and r.w > 0 and r.h > 0) {
        const sc = @max(@max(nw / r.w, nh / r.h), @max(min / r.w, min / r.h));
        nw = r.w * sc;
        nh = r.h * sc;
    }
    const cl = [2]f32{ -d[0] * r.w / 2 + d[0] * nw / 2, -d[1] * r.h / 2 + d[1] * nh / 2 };
    const wc = rotate(.{ c[0] + cl[0], c[1] + cl[1] }, c, r.rot);
    return .{ .x = wc[0] - nw / 2, .y = wc[1] - nh / 2, .w = nw, .h = nh, .rot = r.rot };
}

pub fn angleOf(c: Vec, p: Vec) f32 {
    return std.math.atan2(p[1] - c[1], p[0] - c[0]) / std.math.rad_per_deg;
}

pub fn normAngle(deg: f32) f32 {
    var a = @mod(deg, 360);
    if (a > 180) a -= 360;
    if (a <= -180) a += 360;
    return a;
}

pub fn snapAngle(deg: f32, step: f32) f32 {
    return normAngle(@round(deg / step) * step);
}

pub fn normBox(a: Vec, b: Vec) ops.Box {
    return .{ .x0 = @min(a[0], b[0]), .y0 = @min(a[1], b[1]), .x1 = @max(a[0], b[0]), .y1 = @max(a[1], b[1]) };
}

/// The part of `b` inside the slide (0..w, 0..h): the selection box never
/// reaches past the white page.
pub fn clampBox(b: ops.Box, w: f32, h: f32) ops.Box {
    const x0 = std.math.clamp(b.x0, 0, w);
    const y0 = std.math.clamp(b.y0, 0, h);
    return .{ .x0 = x0, .y0 = y0, .x1 = std.math.clamp(b.x1, x0, w), .y1 = std.math.clamp(b.y1, y0, h) };
}

pub fn aabb(r: Rect) ops.Box {
    const c = r.center();
    const a = r.rot * std.math.rad_per_deg;
    const co = @abs(@cos(a));
    const si = @abs(@sin(a));
    const hw = (r.w * co + r.h * si) / 2;
    const hh = (r.w * si + r.h * co) / 2;
    return .{ .x0 = c[0] - hw, .y0 = c[1] - hh, .x1 = c[0] + hw, .y1 = c[1] + hh };
}

pub fn boxRect(b: ops.Box) Rect {
    return .{ .x = b.x0, .y = b.y0, .w = b.x1 - b.x0, .h = b.y1 - b.y0 };
}

fn near(a: f32, b: f32) bool {
    return @abs(a - b) < 0.01;
}

test "resize without rotation moves the dragged corner only" {
    const r = Rect{ .x = 100, .y = 100, .w = 200, .h = 100 };
    const n = resize(r, .se, .{ 330, 220 }, false, 8);
    try std.testing.expect(near(n.x, 100) and near(n.y, 100));
    try std.testing.expect(near(n.w, 230) and near(n.h, 120));
}

test "resize from the north west keeps the south east corner fixed" {
    const r = Rect{ .x = 100, .y = 100, .w = 200, .h = 100 };
    const n = resize(r, .nw, .{ 60, 70 }, false, 8);
    try std.testing.expect(near(n.x + n.w, 300) and near(n.y + n.h, 200));
    try std.testing.expect(near(n.w, 240) and near(n.h, 130));
}

test "edge handle changes one dimension" {
    const r = Rect{ .x = 0, .y = 0, .w = 100, .h = 50 };
    const n = resize(r, .e, .{ 160, 999 }, false, 8);
    try std.testing.expect(near(n.w, 160) and near(n.h, 50) and near(n.x, 0) and near(n.y, 0));
}

test "resize in the local frame of a rotated element" {
    const r = Rect{ .x = 0, .y = 0, .w = 100, .h = 50, .rot = 90 };
    const before = handlePoint(r, .w);
    const hp = handlePoint(r, .e);
    const target = Vec{ hp[0], hp[1] + 30 };
    const n = resize(r, .e, target, false, 8);
    try std.testing.expect(near(n.w, 130) and near(n.h, 50));
    const after = handlePoint(n, .w);
    try std.testing.expect(near(before[0], after[0]) and near(before[1], after[1]));
}

test "aspect locked corner resize scales both sides equally" {
    const r = Rect{ .x = 0, .y = 0, .w = 200, .h = 100 };
    const n = resize(r, .se, .{ 400, 110 }, true, 8);
    try std.testing.expect(near(n.w, 400) and near(n.h, 200));
}

test "minimum size is respected" {
    const r = Rect{ .x = 0, .y = 0, .w = 100, .h = 100 };
    const n = resize(r, .se, .{ -50, -50 }, false, 8);
    try std.testing.expect(near(n.w, 8) and near(n.h, 8));
    const k = resize(r, .se, .{ -50, -50 }, true, 8);
    try std.testing.expect(k.w >= 8 and k.h >= 8);
}

test "rotation snaps to 15 degrees and normalizes" {
    try std.testing.expect(near(snapAngle(52, 15), 45));
    try std.testing.expect(near(snapAngle(-4, 15), 0));
    try std.testing.expect(near(snapAngle(-16, 15), -15));
    try std.testing.expect(near(normAngle(270), -90) and near(normAngle(180), 180) and near(normAngle(-180), 180));
    try std.testing.expect(near(angleOf(.{ 0, 0 }, .{ 0, 10 }), 90));
}

test "marquee box is normalized from any drag direction" {
    const b = normBox(.{ 50, 80 }, .{ 10, 20 });
    try std.testing.expect(b.x0 == 10 and b.y0 == 20 and b.x1 == 50 and b.y1 == 80);
}

test "the marquee box stays inside the slide" {
    const b = clampBox(normBox(.{ -40, 900 }, .{ 300, 200 }), 1280, 720);
    try std.testing.expect(b.x0 == 0 and b.y0 == 200 and b.x1 == 300 and b.y1 == 720);
    const out = clampBox(normBox(.{ -90, -50 }, .{ -10, -5 }), 1280, 720);
    try std.testing.expect(out.x1 - out.x0 == 0 and out.y1 - out.y0 == 0);
}

test "rotated bounds of a quarter turn swap the sides" {
    const b = aabb(.{ .x = 0, .y = 0, .w = 100, .h = 40, .rot = 90 });
    try std.testing.expect(near(b.x1 - b.x0, 40) and near(b.y1 - b.y0, 100));
}
