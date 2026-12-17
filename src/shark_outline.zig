const std = @import("std");
const shapes_impl = @import("shark_outline/shapes.zig");
const projection = @import("shark_outline/projection.zig");
const paint = @import("shark_outline/paint.zig");
pub const cam_fov_y: f32 = 0.60;
pub const cam_z: f32 = 16.0;
pub const loading_pull: f32 = 30.0;
pub const Kind = enum(u8) { cute, hammerhead, tiger, basking, whale };

pub fn isGiant(kind: Kind) bool {
    return kind == .whale or kind == .basking;
}

pub const Pose = struct {
    kind: Kind,
    x: f32,
    y: f32,
    depth_z: f32,
    yaw: f32,
    pitch: f32,
    bank: f32 = 0,
    size: f32,
    follows_mouse: bool = false,
    lean: f32 = 0.12,
};

pub const Snapshot = extern struct {
    kind: u8 = 0,
    active: u8 = 0,
    _pad: [2]u8 = .{ 0, 0 },
    x: f32 = 0,
    y: f32 = 0,
    yaw: f32 = 0,
    pitch: f32 = 0,
    size: f32 = 1,
    speed: f32 = 0,
};

pub const slot_count = 9;
const body_ring = 12;
const fin_ring = 8;
const body_trig = ringTrig(body_ring);
const fin_trig = ringTrig(fin_ring);

fn ringTrig(comptime n: usize) [n][2]f32 {
    var t: [n][2]f32 = undefined;
    for (&t, 0..) |*e, k| {
        const a = 2.0 * std.math.pi * @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(n));
        e.* = .{ @cos(a), @sin(a) };
    }
    return t;
}

pub const Piece = struct {
    pts: [2 * body_ring][2]f32 = undefined,
    n: usize = 0,
    y0: f32 = 0,
    y1: f32 = 0,

    pub fn across(pc: *const Piece, y: f32) ?[2]f32 {
        var lo = std.math.inf(f32);
        var hi = -std.math.inf(f32);
        var a = pc.pts[pc.n - 1];
        for (pc.pts[0..pc.n]) |b| {
            if ((a[1] <= y and y < b[1]) or (b[1] <= y and y < a[1])) {
                const x = a[0] + (y - a[1]) * (b[0] - a[0]) / (b[1] - a[1]);
                lo = @min(lo, x);
                hi = @max(hi, x);
            }
            a = b;
        }
        return if (hi > lo) .{ lo, hi } else null;
    }
};

pub const max_pieces = blk: {
    var most: usize = 0;
    for (shapes.values) |s| {
        var n: usize = s.body.len - 1;
        for (s.fins) |f| n += (f.sections.len - 1) * (if (f.mirrored) 2 else 1);
        for (s.flats) |f| n += f.tris.len;
        most = @max(most, n);
    }
    break :blk most;
};

const max_flat_pts = blk: {
    var most: usize = 0;
    for (shapes.values) |s| {
        for (s.flats) |f| most = @max(most, f.pts.len);
    }
    break :blk most;
};

pub const Silhouette = struct {
    pieces: [max_pieces]Piece = undefined,
    n: usize = 0,
    x0: f32 = std.math.inf(f32),
    y0: f32 = std.math.inf(f32),
    x1: f32 = -std.math.inf(f32),
    y1: f32 = -std.math.inf(f32),
    mid_v: f32 = 0,

    fn addHull(s: *Silhouette, a: []const [2]f32, b: []const [2]f32) void {
        var pts: [2 * body_ring][2]f32 = undefined;
        const n = a.len + b.len;
        @memcpy(pts[0..a.len], a);
        @memcpy(pts[a.len..n], b);
        std.sort.insertion([2]f32, pts[0..n], {}, lessXY);
        var h: [4 * body_ring][2]f32 = undefined;
        var k: usize = 0;
        for (pts[0..n]) |p| {
            while (k >= 2 and turn(h[k - 2], h[k - 1], p) <= 0) k -= 1;
            h[k] = p;
            k += 1;
        }
        const lower = k + 1;
        var i: usize = n - 1;
        while (i > 0) {
            i -= 1;
            while (k >= lower and turn(h[k - 2], h[k - 1], pts[i]) <= 0) k -= 1;
            h[k] = pts[i];
            k += 1;
        }
        if (k >= 4) s.addPiece(h[0 .. k - 1]);
    }

    fn addPiece(s: *Silhouette, pts: []const [2]f32) void {
        if (s.n == s.pieces.len or pts.len < 3 or pts.len > 2 * body_ring) return;
        var pc = Piece{ .n = pts.len, .y0 = std.math.inf(f32), .y1 = -std.math.inf(f32) };
        var x0 = std.math.inf(f32);
        var x1 = -std.math.inf(f32);
        for (pts, pc.pts[0..pts.len]) |p, *d| {
            if (!(std.math.isFinite(p[0]) and std.math.isFinite(p[1]))) return;
            d.* = p;
            pc.y0 = @min(pc.y0, p[1]);
            pc.y1 = @max(pc.y1, p[1]);
            x0 = @min(x0, p[0]);
            x1 = @max(x1, p[0]);
        }
        if (!(pc.y1 > pc.y0)) return;
        s.x0 = @min(s.x0, x0);
        s.x1 = @max(s.x1, x1);
        s.y0 = @min(s.y0, pc.y0);
        s.y1 = @max(s.y1, pc.y1);
        s.pieces[s.n] = pc;
        s.n += 1;
    }
};

pub fn lessXY(_: void, a: [2]f32, b: [2]f32) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}

fn turn(o: [2]f32, a: [2]f32, b: [2]f32) f32 {
    return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]);
}

pub fn silhouette(s: *Silhouette, p: Pose, width: f32, height: f32, pull: f32) bool {
    s.n = 0;
    if (!(width > 0 and height > 0)) return false;
    const shape = shapes.get(p.kind);
    const cam = Cam{ .width = width, .height = height, .eye_z = cam_z + pull, .focal = height * 0.5 / @tan(cam_fov_y * 0.5) };
    const m = modelMatrix(p, width, height);
    const mid = cam.project(m.transformPoint(.{ .y = shape.mid_y })) orelse return false;
    s.x0 = std.math.inf(f32);
    s.y0 = std.math.inf(f32);
    s.x1 = -std.math.inf(f32);
    s.y1 = -std.math.inf(f32);
    s.mid_v = mid.y / height;

    var prev: [body_ring][2]f32 = undefined;
    for (shape.body, 0..) |st, i| {
        var ring: [body_ring][2]f32 = undefined;
        for (body_trig, &ring) |cs, *at| {
            const half_h = if (cs[1] >= 0) st.top - st.y_wide else st.y_wide - st.bottom;
            const q = cam.project(m.transformPoint(.{ .x = st.half_w * cs[0], .y = st.y_wide + half_h * cs[1], .z = st.z })) orelse return empty(s);
            at.* = .{ q.x, q.y };
        }
        if (i > 0) s.addHull(&prev, &ring);
        prev = ring;
    }

    for (shape.fins) |fin| {
        const sides: []const f32 = if (fin.mirrored) &.{ 1, -1 } else &.{1};
        for (sides) |side| {
            var last: [fin_ring][2]f32 = undefined;
            for (fin.sections, 0..) |sec, i| {
                var ring: [fin_ring][2]f32 = undefined;
                for (fin_trig, &ring) |cs, *at| {
                    var v: [3]f32 = undefined;
                    for (&v, 0..) |*c, j| c.* = sec.c[j] + sec.chord[j] * cs[0] + sec.thick[j] * cs[1];
                    const q = cam.project(m.transformPoint(.{ .x = side * v[0], .y = v[1], .z = v[2] })) orelse return empty(s);
                    at.* = .{ q.x, q.y };
                }
                if (i > 0) s.addHull(&last, &ring);
                last = ring;
            }
        }
    }

    for (shape.flats) |f| {
        var flat: [max_flat_pts][2]f32 = undefined;
        for (f.pts, flat[0..f.pts.len]) |v, *at| {
            const q = cam.project(m.transformPoint(.{ .x = v[0], .y = v[1], .z = v[2] })) orelse return empty(s);
            at.* = .{ q.x, q.y };
        }
        for (f.tris) |t| s.addPiece(&.{ flat[t[0]], flat[t[1]], flat[t[2]] });
    }

    return s.n > 0;
}

fn empty(s: *Silhouette) bool {
    s.n = 0;
    return false;
}

pub fn midY(kind: Kind) f32 {
    return shapes.get(kind).mid_y;
}

pub const Clip = paint.Clip;
pub const bounds = paint.bounds;
pub const cover = paint.cover;
pub const shade = paint.shade;
pub const waterColorAt = paint.waterColorAt;
pub const modelMatrix = projection.modelMatrix;
const Cam = projection.Cam;
pub const Vec3 = projection.Vec3;
pub const Mat4 = projection.Mat4;
const shapes = shapes_impl.shapes;

const TestGrid = struct {
    w: usize,
    h: usize,
    cells: [64 * 64]f32 = [_]f32{0} ** (64 * 64),

    pub fn row(g: *TestGrid, y: i32, x0: i32, cov: []const f32) void {
        for (cov, 0..) |c, i| g.cells[@as(usize, @intCast(y)) * g.w + @as(usize, @intCast(x0)) + i] += c;
    }

    fn at(g: *const TestGrid, x: usize, y: usize) f32 {
        return g.cells[y * g.w + x];
    }
};

fn testSquare(s: *Silhouette, x0: f32, y0: f32, x1: f32, y1: f32) void {
    s.addPiece(&.{ .{ x0, y0 }, .{ x1, y0 }, .{ x1, y1 }, .{ x0, y1 } });
}

test "coverage is exact across a row and counts overlapping pieces once" {
    var s = Silhouette{};
    testSquare(&s, 2.25, 3, 5.5, 7);
    testSquare(&s, 2.25, 3, 5.5, 7);
    testSquare(&s, 4, 3, 5.5, 7);
    var g = TestGrid{ .w = 16, .h = 16 };
    var scratch: [16]f32 = undefined;
    cover(&s, 0, 0, .{ .x0 = 0, .y0 = 0, .x1 = 16, .y1 = 16 }, &scratch, &g);
    for (0..16) |y| {
        const inside = y >= 3 and y < 7;
        try std.testing.expectApproxEqAbs(@as(f32, if (inside) 0.75 else 0), g.at(2, y), 1e-5);
        try std.testing.expectApproxEqAbs(@as(f32, if (inside) 1 else 0), g.at(3, y), 1e-5);
        try std.testing.expectApproxEqAbs(@as(f32, if (inside) 1 else 0), g.at(4, y), 1e-5);
        try std.testing.expectApproxEqAbs(@as(f32, if (inside) 0.5 else 0), g.at(5, y), 1e-5);
        try std.testing.expectEqual(@as(f32, 0), g.at(6, y));
        try std.testing.expectEqual(@as(f32, 0), g.at(1, y));
    }
}

test "a silhouette wider than the scratch row comes in strips" {
    var s = Silhouette{};
    testSquare(&s, 1, 1, 30, 2.5);
    var g = TestGrid{ .w = 32, .h = 8 };
    var scratch: [7]f32 = undefined;
    cover(&s, 0, 0, .{ .x0 = 0, .y0 = 0, .x1 = 32, .y1 = 8 }, &scratch, &g);
    for (1..30) |x| {
        try std.testing.expectApproxEqAbs(@as(f32, 1), g.at(x, 1), 1e-5);
        try std.testing.expectApproxEqAbs(@as(f32, 0.5), g.at(x, 2), 1e-5);
    }
    try std.testing.expectEqual(@as(f32, 0), g.at(0, 1));
    try std.testing.expectEqual(@as(f32, 0), g.at(30, 1));
}

test "every shark's silhouette is whole, in place, and as long as its mesh" {
    const w: f32 = 1366;
    const h: f32 = 680;
    for (std.enums.values(Kind)) |kind| {
        const giant = isGiant(kind);
        const p = Pose{ .kind = kind, .x = 683, .y = 340, .depth_z = if (giant) -4.2 else 0.6, .yaw = -std.math.pi / 2.0, .pitch = 0, .size = if (giant) 1.1 else 0.53 };
        var s: Silhouette = undefined;
        if (!silhouette(&s, p, w, h, 0)) return error.TestUnexpectedResult;
        try std.testing.expect(s.n > 20);
        try std.testing.expect(s.x0 < 683 and s.x1 > 683 and s.y0 < 340 and s.y1 > 340);
        try std.testing.expect(s.mid_v > 0.4 and s.mid_v < 0.6);
        const shape = shapes.get(kind);
        var tail: f32 = shape.body[shape.body.len - 1].z;
        for (shape.flats) |f| {
            for (f.pts) |v| tail = @max(tail, v[2]);
        }
        const len_units = (tail - shape.body[0].z) * p.size;
        const px_per_unit = h * 0.5 / @tan(cam_fov_y * 0.5) / (cam_z - p.depth_z);
        const len_px = len_units * px_per_unit;
        try std.testing.expect(s.x1 - s.x0 > 0.9 * len_px and s.x1 - s.x0 < 1.25 * len_px);
        var g = TestGrid{ .w = 64, .h = 64 };
        var scratch: [64]f32 = undefined;
        cover(&s, 32 - 683, 32 - 340, .{ .x0 = 0, .y0 = 0, .x1 = 64, .y1 = 64 }, &scratch, &g);
        try std.testing.expectApproxEqAbs(@as(f32, 1), g.at(32, 32), 1e-5);
    }
}

test "the painted pixel is premultiplied 8-bit colour scaled by coverage" {
    const p = shade(.{ 0.5, 0.25, 1, 1 }, 0.5);
    try std.testing.expectEqual([4]u8{ 64, 32, 128, 128 }, p);
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 0 }, shade(.{ 1, 1, 1, 1 }, 0));
}
