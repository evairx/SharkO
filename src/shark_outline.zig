//! A far shark as the water shows it: the silhouette of its mesh, posed and projected the way
//! the app poses the mesh. The app (app-html/ocean.zig) paints its far sharks with it before the
//! GPU takes over, and the launcher exe paints the very same silhouettes on its CPU first frame,
//! so the sharks the exe shows are the ones the app goes on with.
//!
//! Each shark is measured on its .glb (app-html/models) in the mesh's rest pose, the straight
//! pose its swim cycle beats about: the body as cross-sections cut along its length, the
//! pectoral and pelvic fins (and the hammerhead's wings) as cross-sections cut along their span,
//! root to tip, and the flat fins (dorsal, second dorsal, anal and the forked tail) as outlines.
//! On the screen every two neighbouring stations make one convex piece (the hull of their two
//! rings), and the shark is the union of its pieces, filled with exact coverage across each row.
//!
//! Pure math with no imports beyond std, so both the exe and the app's DLL can build it.
const std = @import("std");

/// Camera of the app's ocean: field of view, and the distance of its resting point from z = 0.
pub const cam_fov_y: f32 = 0.60;
pub const cam_z: f32 = 16.0;
/// How far behind its resting point the camera waits while the app loads.
pub const loading_pull: f32 = 30.0;

pub const Kind = enum(u8) { cute, hammerhead, tiger, basking, whale };

pub fn isGiant(kind: Kind) bool {
    return kind == .whale or kind == .basking;
}

/// A shark as the silhouette needs it. `x` and `y` are its resting place in pixels of a view
/// `width` by `height`; the angles and depth are the app's.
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
    /// How far the shark rolls into its turns, times `bank`.
    lean: f32 = 0.12,
};

/// A shark seen from the launcher at one moment, handed to the app when it takes the window
/// over so its sharks carry on from there. Positions are shares of the view; `speed` is in
/// pixels per second at rest. Same layout as `abi.SeaShark`.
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

/// Slots of the app's ocean, back to front.
pub const slot_count = 9;

/// Points around each ring: the body's and the fins'.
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

/// One convex piece of a silhouette, in pixels of the view.
pub const Piece = struct {
    pts: [2 * body_ring][2]f32 = undefined,
    n: usize = 0,
    /// Rows it spans.
    y0: f32 = 0,
    y1: f32 = 0,

    /// Where the row at height `y` enters and leaves the piece. Edges own their top end and not
    /// their bottom one, so a row through a corner counts it once.
    fn across(pc: *const Piece, y: f32) ?[2]f32 {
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

/// The most pieces any shark is made of.
const max_pieces = blk: {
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

/// A shark on the screen: the convex pieces whose union it is, in pixels of the view.
pub const Silhouette = struct {
    pieces: [max_pieces]Piece = undefined,
    n: usize = 0,
    /// Bounds of all the pieces.
    x0: f32 = std.math.inf(f32),
    y0: f32 = std.math.inf(f32),
    x1: f32 = -std.math.inf(f32),
    y1: f32 = -std.math.inf(f32),
    /// Height of the body's middle in the view, 0 at the top and 1 at the bottom: the water
    /// colour there is the shark's colour.
    mid_v: f32 = 0,

    /// Adds the convex hull of rings `a` and `b` (Andrew's monotone chain).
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
        // The chain ends where it started.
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

fn lessXY(_: void, a: [2]f32, b: [2]f32) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}

fn turn(o: [2]f32, a: [2]f32, b: [2]f32) f32 {
    return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]);
}

/// Silhouette of shark `p` seen by the camera `pull` units behind its resting point, in a view
/// `width` by `height` pixels, written into `s`. False when nothing of it would show. It fills
/// the caller's silhouette instead of returning `?Silhouette`: returning null copies a whole
/// empty silhouette (some 22 KB of zeros, its pieces) that the binary would have to keep.
pub fn silhouette(s: *Silhouette, p: Pose, width: f32, height: f32, pull: f32) bool {
    s.n = 0;
    if (!(width > 0 and height > 0)) return false;
    const shape = shapes.get(p.kind);
    const cam = Cam{ .width = width, .height = height, .eye_z = cam_z + pull, .focal = height * 0.5 / @tan(cam_fov_y * 0.5) };
    const m = modelMatrix(p, width, height);
    const mid = cam.project(m.transformPoint(.{ .y = shape.mid_y })) orelse return false;
    // Field by field: `Silhouette{ ... }` would keep an empty silhouette in the binary too.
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

/// Height in the mesh, in its own units, of the middle of shark `kind`'s body.
pub fn midY(kind: Kind) f32 {
    return shapes.get(kind).mid_y;
}

/// Pixels a silhouette may cover: columns `x0..x1` of rows `y0..y1`.
pub const Clip = struct { x0: i32, y0: i32, x1: i32, y1: i32 };

/// Rows sampled within each pixel row; across a row the coverage is exact.
const sub_rows = 4;

/// The pixels silhouette `s`, moved by `dx`, `dy`, touches inside `clip`. Null when none.
pub fn bounds(s: *const Silhouette, dx: f32, dy: f32, clip: Clip) ?Clip {
    if (s.n == 0) return null;
    const b = Clip{
        .x0 = @max(clip.x0, toPixel(@floor(s.x0 + dx))),
        .y0 = @max(clip.y0, toPixel(@floor(s.y0 + dy))),
        .x1 = @min(clip.x1, toPixel(@ceil(s.x1 + dx))),
        .y1 = @min(clip.y1, toPixel(@ceil(s.y1 + dy))),
    };
    return if (b.x0 < b.x1 and b.y0 < b.y1) b else null;
}

fn toPixel(v: f32) i32 {
    return @intFromFloat(std.math.clamp(v, -1_000_000.0, 1_000_000.0));
}

/// How much of each pixel inside `clip` silhouette `s`, moved by `dx`, `dy`, covers: calls
/// `sink.row(y, x0, cov)` for every pixel row it touches, `cov[i]` being the share of pixel
/// `x0 + i` it covers, 0 to 1. `scratch` holds one row; a wider silhouette comes in strips.
/// Allocates nothing.
pub fn cover(s: *const Silhouette, dx: f32, dy: f32, clip: Clip, scratch: []f32, sink: anytype) void {
    const b = bounds(s, dx, dy, clip) orelse return;
    if (scratch.len == 0) return;
    const strip: i32 = @intCast(@min(scratch.len, 1 << 20));
    var spans: [max_pieces][2]f32 = undefined;
    var x0 = b.x0;
    while (x0 < b.x1) : (x0 += strip) {
        const cov = scratch[0..@intCast(@min(strip, b.x1 - x0))];
        const left: f32 = @floatFromInt(x0);
        var y = b.y0;
        while (y < b.y1) : (y += 1) {
            @memset(cov, 0);
            var any = false;
            for (0..sub_rows) |k| {
                const sy = @as(f32, @floatFromInt(y)) + (@as(f32, @floatFromInt(k)) + 0.5) / sub_rows - dy;
                var n: usize = 0;
                for (s.pieces[0..s.n]) |*pc| {
                    if (sy < pc.y0 or sy >= pc.y1) continue;
                    const span = pc.across(sy) orelse continue;
                    spans[n] = .{ span[0] + dx - left, span[1] + dx - left };
                    n += 1;
                }
                if (n == 0) continue;
                any = true;
                // The union of the pieces: overlapping spans merge, so nothing counts twice.
                std.sort.insertion([2]f32, spans[0..n], {}, lessXY);
                var run = spans[0];
                for (spans[1..n]) |sp| {
                    if (sp[0] <= run[1]) {
                        run[1] = @max(run[1], sp[1]);
                    } else {
                        addSpan(cov, run[0], run[1]);
                        run = sp;
                    }
                }
                addSpan(cov, run[0], run[1]);
            }
            if (any) sink.row(y, x0, cov);
        }
    }
}

/// Adds one sub-row's coverage of the span from `l` to `r` (pixels from the row's start).
fn addSpan(cov: []f32, l_raw: f32, r_raw: f32) void {
    const w: f32 = 1.0 / @as(f32, sub_rows);
    const len: f32 = @floatFromInt(cov.len);
    const l = @max(l_raw, 0);
    const r = @min(r_raw, len);
    if (!(r > l)) return;
    const il: usize = @intFromFloat(l);
    const ir: usize = @intFromFloat(r);
    if (il == ir) {
        cov[il] += (r - l) * w;
        return;
    }
    cov[il] += (@as(f32, @floatFromInt(il + 1)) - l) * w;
    for (cov[il + 1 .. ir]) |*c| c.* += w;
    if (ir < cov.len) cov[ir] += (r - @as(f32, @floatFromInt(ir))) * w;
}

/// The premultiplied 8-bit pixel (r, g, b, a) a silhouette of premultiplied colour `c` paints
/// where it covers `cov` of the pixel. The exe and the app both paint with it, so their frames
/// match pixel for pixel.
pub fn shade(c: [4]f32, cov: f32) [4]u8 {
    return .{ unit8(c[0] * cov), unit8(c[1] * cov), unit8(c[2] * cov), unit8(c[3] * cov) };
}

fn unit8(f: f32) u8 {
    if (!(f > 0)) return 0;
    if (f >= 1) return 255;
    return @intFromFloat(f * 255 + 0.5);
}

/// Where the mesh of shark `p` stands and how it is posed: the app's `sharkModelMatrix`.
pub fn modelMatrix(p: Pose, width: f32, height: f32) Mat4 {
    const aspect = width / height;
    const tan_half_fov = @tan(cam_fov_y * 0.5);
    const dist = cam_z - p.depth_z;
    const vis_half_h = dist * tan_half_fov;
    const vis_half_w = vis_half_h * aspect;
    const nx = (p.x / width) * 2.0 - 1.0;
    const ny = 1.0 - (p.y / height) * 2.0;
    const wx = nx * vis_half_w;
    const wy = ny * vis_half_h;

    const ray_pitch = std.math.atan2(wy, dist);
    const giant = isGiant(p.kind);
    const hero_elev_rad: f32 = 0.42;
    const elev_base: f32 = if (giant) 0.10 else if (p.follows_mouse) hero_elev_rad else 0.22;
    const ray_pitch_scale: f32 = if (giant) 0.35 else if (p.follows_mouse) 1.0 else 0.68;
    const elev_m = Mat4.rotateX(elev_base * @cos(p.pitch) + ray_pitch * ray_pitch_scale);
    const ray_yaw = std.math.atan2(wx, dist);

    const scale_m = Mat4.scaleUniform(p.size);
    const rot_z = Mat4.rotateZ(p.bank * p.lean);
    const rot_x = Mat4.rotateX(p.pitch);
    const rot_y = Mat4.rotateY(p.yaw - ray_yaw * (if (giant) @as(f32, 0.14) else 0.25));
    const trans = Mat4.translate(.{ .x = wx, .y = wy, .z = p.depth_z });
    const local_orient = Mat4.mul(rot_y, Mat4.mul(rot_x, Mat4.mul(rot_z, scale_m)));
    return Mat4.mul(trans, Mat4.mul(elev_m, local_orient));
}

/// The app's paint camera reduced to what the silhouette needs: it looks down -z from `eye_z`.
const Cam = struct {
    width: f32,
    height: f32,
    eye_z: f32,
    /// Pixels per scene unit at distance 1.
    focal: f32,

    /// Pixel position of scene point `p`; null behind the near plane.
    fn project(c: Cam, p: Vec3) ?struct { x: f32, y: f32 } {
        const d = c.eye_z - p.z;
        if (d < 0.5) return null;
        const k = c.focal / d;
        return .{ .x = c.width * 0.5 + p.x * k, .y = c.height * 0.5 - p.y * k };
    }
};

/// The water colour the app's backdrop shows at height `v` (0 top, 1 bottom) before light
/// detail, which is the colour a far shark takes. Linear 0..1 RGB, as the app paints it.
pub fn waterColorAt(v_raw: f32) [3]f32 {
    const v = std.math.clamp(v_raw, 0.0, 1.0);
    const top = [3]f32{ 0.056, 0.335, 0.525 };
    const mid = [3]f32{ 0.022, 0.155, 0.285 };
    const bot = [3]f32{ 0.008, 0.054, 0.120 };
    const glow = @exp(-v * 3.4);
    var c: [3]f32 = undefined;
    for (0..3) |i| {
        c[i] = if (v < 0.44) mix(top[i], mid[i], smooth01(v / 0.44)) else mix(mid[i], bot[i], smooth01((v - 0.44) / 0.56));
    }
    return .{ c[0] + 0.040 * glow, c[1] + 0.20 * glow, c[2] + 0.30 * glow };
}

fn mix(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

fn smooth01(x_raw: f32) f32 {
    const x = std.math.clamp(x_raw, 0.0, 1.0);
    return x * x * (3.0 - 2.0 * x);
}

// ---- the shapes, measured on the meshes -----------------------------------------------------

/// Across the body at `z`: `half_w` to each side at height `y_wide`, from `bottom` to `top`.
const Station = struct { z: f32, half_w: f32, top: f32, bottom: f32, y_wide: f32 };

/// Across a fin: an ellipse about `c` with semi-axes `chord` and `thick`.
const Section = struct { c: [3]f32, chord: [3]f32, thick: [3]f32 };

const Fin = struct {
    /// Drawn on the right side as measured and mirrored on the left.
    mirrored: bool,
    /// Root to tip.
    sections: []const Section,
};

/// A flat fin: its outline in triangles.
const Flat = struct {
    pts: []const [3]f32,
    tris: []const [3]u8,
};

/// One shark model in its own units, nose toward -z.
const Shape = struct {
    /// Nose to tail stalk.
    body: []const Station,
    /// Height of the body's middle.
    mid_y: f32,
    fins: []const Fin,
    flats: []const Flat,
};

const shapes = std.enums.EnumArray(Kind, Shape).init(.{
    .cute = .{
        .body = &.{
            .{ .z = -1.4, .half_w = 0.0, .top = 0.042, .bottom = 0.042, .y_wide = 0.042 },
            .{ .z = -1.386, .half_w = 0.096, .top = 0.104, .bottom = -0.004, .y_wide = 0.039 },
            .{ .z = -1.362, .half_w = 0.153, .top = 0.145, .bottom = -0.034, .y_wide = 0.039 },
            .{ .z = -1.324, .half_w = 0.218, .top = 0.193, .bottom = -0.069, .y_wide = 0.039 },
            .{ .z = -1.269, .half_w = 0.285, .top = 0.241, .bottom = -0.107, .y_wide = 0.037 },
            .{ .z = -1.197, .half_w = 0.344, .top = 0.282, .bottom = -0.142, .y_wide = 0.033 },
            .{ .z = -1.102, .half_w = 0.396, .top = 0.318, .bottom = -0.18, .y_wide = 0.107 },
            .{ .z = -0.995, .half_w = 0.432, .top = 0.342, .bottom = -0.219, .y_wide = 0.115 },
            .{ .z = -0.852, .half_w = 0.451, .top = 0.36, .bottom = -0.252, .y_wide = 0.003 },
            .{ .z = -0.67, .half_w = 0.442, .top = 0.369, .bottom = -0.273, .y_wide = -0.006 },
            .{ .z = -0.487, .half_w = 0.445, .top = 0.365, .bottom = -0.276, .y_wide = -0.011 },
            .{ .z = -0.305, .half_w = 0.442, .top = 0.348, .bottom = -0.267, .y_wide = -0.021 },
            .{ .z = -0.123, .half_w = 0.443, .top = 0.321, .bottom = -0.25, .y_wide = -0.189 },
            .{ .z = 0.06, .half_w = 0.318, .top = 0.307, .bottom = -0.226, .y_wide = -0.012 },
            .{ .z = 0.242, .half_w = 0.27, .top = 0.302, .bottom = -0.197, .y_wide = -0.011 },
            .{ .z = 0.424, .half_w = 0.22, .top = 0.211, .bottom = -0.163, .y_wide = -0.009 },
            .{ .z = 0.607, .half_w = 0.164, .top = 0.17, .bottom = -0.125, .y_wide = -0.006 },
            .{ .z = 0.789, .half_w = 0.091, .top = 0.144, .bottom = -0.126, .y_wide = 0.001 },
            .{ .z = 0.971, .half_w = 0.035, .top = 0.092, .bottom = -0.042, .y_wide = 0.009 },
        },
        .mid_y = 0.046,
        .fins = &.{
            // pectoral
            .{ .mirrored = true, .sections = &.{
                .{ .c = .{ 0.2, -0.072, -0.58 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
                .{ .c = .{ 0.29, -0.075, -0.32 }, .chord = .{ 0.069, 0.009, -0.221 }, .thick = .{ 0.011, 0.069, 0.006 } },
                .{ .c = .{ 0.421, -0.135, -0.231 }, .chord = .{ 0.079, 0.011, -0.255 }, .thick = .{ 0.011, 0.071, 0.006 } },
                .{ .c = .{ 0.567, -0.161, -0.173 }, .chord = .{ 0.074, 0.01, -0.239 }, .thick = .{ 0.01, 0.064, 0.006 } },
                .{ .c = .{ 0.704, -0.178, -0.101 }, .chord = .{ 0.107, 0.008, -0.2 }, .thick = .{ 0.002, 0.057, 0.003 } },
                .{ .c = .{ 0.845, -0.185, -0.027 }, .chord = .{ 0.094, 0.007, -0.176 }, .thick = .{ 0.002, 0.05, 0.003 } },
                .{ .c = .{ 0.974, -0.183, 0.061 }, .chord = .{ 0.099, 0.005, -0.132 }, .thick = .{ -0.002, 0.043, 0.0 } },
                .{ .c = .{ 1.104, -0.172, 0.153 }, .chord = .{ 0.07, 0.003, -0.093 }, .thick = .{ -0.002, 0.031, 0.0 } },
                .{ .c = .{ 1.24, -0.159, 0.237 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
            } },
            // pelvic
            .{ .mirrored = true, .sections = &.{
                .{ .c = .{ 0.09, -0.09, 0.18 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
                .{ .c = .{ 0.155, -0.096, 0.307 }, .chord = .{ 0.043, 0.007, -0.075 }, .thick = .{ 0.005, 0.043, 0.007 } },
                .{ .c = .{ 0.233, -0.139, 0.397 }, .chord = .{ 0.059, 0.01, -0.103 }, .thick = .{ 0.005, 0.036, 0.006 } },
                .{ .c = .{ 0.331, -0.152, 0.455 }, .chord = .{ 0.063, 0.008, -0.076 }, .thick = .{ -0.002, 0.027, 0.001 } },
                .{ .c = .{ 0.427, -0.149, 0.524 }, .chord = .{ 0.046, 0.006, -0.056 }, .thick = .{ -0.002, 0.021, 0.001 } },
                .{ .c = .{ 0.52, -0.139, 0.595 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
            } },
        },
        .flats = &.{
            // dorsal
            .{
                .pts = &.{ .{ 0.014, 0.591, 0.143 }, .{ 0.0, 0.537, 0.043 }, .{ 0.0, 0.432, -0.114 }, .{ 0.0, 0.376, -0.185 }, .{ 0.0, 0.316, -0.251 }, .{ 0.0, 0.252, -0.306 }, .{ 0.0, 0.236, 0.225 }, .{ 0.0, 0.301, 0.261 }, .{ 0.0, 0.381, 0.316 }, .{ 0.0, 0.585, 0.479 }, .{ 0.0, 0.626, 0.503 }, .{ 0.0, 0.666, 0.516 }, .{ 0.0, 0.701, 0.502 }, .{ 0.0, 0.701, 0.455 }, .{ 0.007, 0.669, 0.337 }, .{ 0.011, 0.632, 0.236 } },
                .tris = &.{ .{ 15, 0, 1 }, .{ 15, 1, 2 }, .{ 15, 2, 3 }, .{ 15, 3, 4 }, .{ 15, 4, 5 }, .{ 15, 5, 6 }, .{ 15, 6, 7 }, .{ 15, 7, 8 }, .{ 15, 8, 9 }, .{ 15, 9, 10 }, .{ 15, 10, 11 }, .{ 15, 11, 12 }, .{ 15, 12, 13 }, .{ 13, 14, 15 } },
            },
            // dorsal2
            .{
                .pts = &.{ .{ 0.0, 0.113, 0.803 }, .{ 0.0, 0.191, 0.865 }, .{ 0.0, 0.212, 0.861 }, .{ 0.0, 0.22, 0.835 }, .{ -0.005, 0.201, 0.776 }, .{ 0.0, 0.176, 0.724 }, .{ 0.0, 0.121, 0.643 }, .{ 0.01, 0.118, 0.648 }, .{ 0.011, 0.09, 0.615 }, .{ -0.025, 0.086, 0.716 }, .{ 0.022, 0.116, 0.743 } },
                .tris = &.{ .{ 10, 0, 1 }, .{ 10, 1, 2 }, .{ 10, 2, 3 }, .{ 10, 3, 4 }, .{ 10, 4, 5 }, .{ 10, 5, 6 }, .{ 10, 6, 7 }, .{ 10, 7, 8 }, .{ 8, 9, 10 } },
            },
            // anal
            .{
                .pts = &.{ .{ -0.005, -0.073, 0.76 }, .{ -0.004, -0.101, 0.782 }, .{ 0.0, -0.101, 0.79 }, .{ 0.0, -0.152, 0.836 }, .{ 0.0, -0.172, 0.835 }, .{ 0.0, -0.177, 0.825 }, .{ 0.0, -0.18, 0.811 }, .{ 0.005, -0.161, 0.75 }, .{ 0.0, -0.136, 0.696 }, .{ 0.0, -0.109, 0.651 }, .{ 0.0, -0.08, 0.61 } },
                .tris = &.{ .{ 10, 0, 1 }, .{ 1, 2, 3 }, .{ 10, 1, 3 }, .{ 10, 3, 4 }, .{ 10, 4, 5 }, .{ 10, 5, 6 }, .{ 10, 6, 7 }, .{ 10, 7, 8 }, .{ 8, 9, 10 } },
            },
            // caudal
            .{
                .pts = &.{ .{ 0.0, -0.425, 1.614 }, .{ 0.002, -0.425, 1.569 }, .{ 0.0, -0.388, 1.523 }, .{ -0.006, -0.275, 1.285 }, .{ 0.0, -0.161, 1.116 }, .{ 0.0, -0.044, 0.996 }, .{ 0.0, -0.047, 0.945 }, .{ 0.0, 0.098, 0.946 }, .{ 0.0, 0.086, 1.001 }, .{ 0.0, 0.19, 1.089 }, .{ 0.0, 0.267, 1.177 }, .{ 0.0, 0.405, 1.378 }, .{ 0.0, 0.569, 1.705 }, .{ 0.0, 0.616, 1.767 }, .{ 0.0, 0.615, 1.814 }, .{ 0.0, 0.57, 1.771 }, .{ 0.0, 0.465, 1.765 }, .{ 0.0, 0.4, 1.732 }, .{ 0.0, 0.277, 1.636 }, .{ 0.0, 0.105, 1.533 }, .{ 0.0, 0.015, 1.433 }, .{ 0.0, -0.049, 1.484 }, .{ 0.0, -0.167, 1.514 }, .{ 0.0, -0.273, 1.579 }, .{ 0.0, -0.312, 1.593 }, .{ 0.0, -0.387, 1.583 } },
                .tris = &.{ .{ 25, 0, 1 }, .{ 25, 1, 2 }, .{ 25, 2, 3 }, .{ 25, 3, 4 }, .{ 25, 4, 5 }, .{ 5, 6, 7 }, .{ 25, 5, 7 }, .{ 25, 7, 8 }, .{ 25, 8, 9 }, .{ 25, 9, 10 }, .{ 10, 11, 12 }, .{ 12, 13, 14 }, .{ 10, 12, 14 }, .{ 10, 14, 15 }, .{ 10, 15, 16 }, .{ 10, 16, 17 }, .{ 10, 17, 18 }, .{ 10, 18, 19 }, .{ 10, 19, 20 }, .{ 25, 10, 20 }, .{ 20, 21, 22 }, .{ 25, 20, 22 }, .{ 25, 22, 23 }, .{ 23, 24, 25 } },
            },
        },
    },
    .hammerhead = .{
        .body = &.{
            .{ .z = -1.379, .half_w = 0.0, .top = 0.053, .bottom = 0.053, .y_wide = 0.053 },
            .{ .z = -1.364, .half_w = 0.272, .top = 0.084, .bottom = 0.022, .y_wide = 0.052 },
            .{ .z = -1.341, .half_w = 0.436, .top = 0.113, .bottom = -0.006, .y_wide = 0.049 },
            .{ .z = -1.302, .half_w = 0.508, .top = 0.127, .bottom = -0.02, .y_wide = 0.048 },
            .{ .z = -1.248, .half_w = 0.511, .top = 0.165, .bottom = -0.029, .y_wide = 0.048 },
            .{ .z = -1.176, .half_w = 0.536, .top = 0.207, .bottom = -0.059, .y_wide = 0.049 },
            .{ .z = -1.081, .half_w = 0.541, .top = 0.251, .bottom = -0.099, .y_wide = 0.048 },
            .{ .z = -0.974, .half_w = 0.478, .top = 0.289, .bottom = -0.146, .y_wide = 0.043 },
            .{ .z = -0.831, .half_w = 0.482, .top = 0.33, .bottom = -0.223, .y_wide = 0.022 },
            .{ .z = -0.649, .half_w = 0.4, .top = 0.353, .bottom = -0.264, .y_wide = -0.009 },
            .{ .z = -0.467, .half_w = 0.41, .top = 0.359, .bottom = -0.271, .y_wide = -0.011 },
            .{ .z = -0.284, .half_w = 0.438, .top = 0.348, .bottom = -0.265, .y_wide = -0.036 },
            .{ .z = -0.102, .half_w = 0.386, .top = 0.323, .bottom = -0.251, .y_wide = -0.012 },
            .{ .z = 0.08, .half_w = 0.441, .top = 0.317, .bottom = -0.229, .y_wide = -0.164 },
            .{ .z = 0.262, .half_w = 0.271, .top = 0.252, .bottom = -0.201, .y_wide = -0.011 },
            .{ .z = 0.444, .half_w = 0.22, .top = 0.211, .bottom = -0.168, .y_wide = -0.009 },
            .{ .z = 0.627, .half_w = 0.161, .top = 0.17, .bottom = -0.129, .y_wide = -0.006 },
            .{ .z = 0.809, .half_w = 0.087, .top = 0.155, .bottom = -0.086, .y_wide = 0.002 },
            .{ .z = 0.991, .half_w = 0.032, .top = 0.091, .bottom = -0.042, .y_wide = 0.01 },
        },
        .mid_y = 0.044,
        .fins = &.{
            // hammer
            .{ .mirrored = true, .sections = &.{
                .{ .c = .{ 0.15, -0.155, -0.928 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
                .{ .c = .{ 0.251, 0.042, -1.093 }, .chord = .{ 0.0, 0.0, -0.274 }, .thick = .{ 0.0, 0.185, 0.0 } },
                .{ .c = .{ 0.352, 0.043, -1.065 }, .chord = .{ 0.0, 0.0, -0.29 }, .thick = .{ 0.0, 0.145, 0.0 } },
                .{ .c = .{ 0.452, 0.041, -1.07 }, .chord = .{ 0.0, 0.0, -0.267 }, .thick = .{ 0.0, 0.114, 0.0 } },
                .{ .c = .{ 0.553, 0.039, -1.074 }, .chord = .{ 0.0, 0.0, -0.24 }, .thick = .{ 0.0, 0.091, 0.0 } },
                .{ .c = .{ 0.654, 0.039, -1.076 }, .chord = .{ 0.0, 0.0, -0.211 }, .thick = .{ 0.0, 0.077, 0.0 } },
                .{ .c = .{ 0.754, 0.042, -1.075 }, .chord = .{ 0.0, 0.0, -0.173 }, .thick = .{ 0.0, 0.073, 0.0 } },
            } },
            // pectoral
            .{ .mirrored = true, .sections = &.{
                .{ .c = .{ 0.195, -0.028, -0.455 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
                .{ .c = .{ 0.288, -0.082, -0.23 }, .chord = .{ -0.065, -0.008, 0.208 }, .thick = .{ -0.011, -0.062, -0.006 } },
                .{ .c = .{ 0.423, -0.141, -0.146 }, .chord = .{ -0.073, -0.009, 0.234 }, .thick = .{ -0.012, -0.065, -0.006 } },
                .{ .c = .{ 0.572, -0.168, -0.087 }, .chord = .{ -0.067, -0.008, 0.217 }, .thick = .{ -0.011, -0.059, -0.006 } },
                .{ .c = .{ 0.71, -0.187, -0.014 }, .chord = .{ -0.098, -0.006, 0.179 }, .thick = .{ -0.002, -0.053, -0.003 } },
                .{ .c = .{ 0.853, -0.195, 0.063 }, .chord = .{ -0.085, -0.005, 0.156 }, .thick = .{ -0.002, -0.046, -0.002 } },
                .{ .c = .{ 0.984, -0.194, 0.152 }, .chord = .{ -0.09, -0.003, 0.115 }, .thick = .{ 0.002, -0.04, 0.001 } },
                .{ .c = .{ 1.116, -0.182, 0.246 }, .chord = .{ -0.062, -0.002, 0.079 }, .thick = .{ 0.001, -0.029, 0.0 } },
                .{ .c = .{ 1.25, -0.169, 0.337 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
            } },
            // pelvic
            .{ .mirrored = true, .sections = &.{
                .{ .c = .{ 0.09, -0.09, 0.2 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
                .{ .c = .{ 0.146, -0.104, 0.345 }, .chord = .{ 0.054, 0.009, -0.093 }, .thick = .{ 0.006, 0.046, 0.008 } },
                .{ .c = .{ 0.239, -0.139, 0.415 }, .chord = .{ 0.057, 0.01, -0.098 }, .thick = .{ 0.004, 0.034, 0.006 } },
                .{ .c = .{ 0.34, -0.152, 0.475 }, .chord = .{ 0.059, 0.008, -0.073 }, .thick = .{ -0.002, 0.026, 0.001 } },
                .{ .c = .{ 0.437, -0.149, 0.546 }, .chord = .{ 0.043, 0.006, -0.053 }, .thick = .{ -0.002, 0.02, 0.001 } },
                .{ .c = .{ 0.53, -0.139, 0.62 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
            } },
        },
        .flats = &.{
            // dorsal
            .{
                .pts = &.{ .{ 0.0, 0.643, 0.094 }, .{ 0.0, 0.523, -0.066 }, .{ 0.0, 0.462, -0.134 }, .{ 0.0, 0.332, -0.247 }, .{ 0.0, 0.253, -0.294 }, .{ 0.0, 0.238, 0.213 }, .{ 0.0, 0.322, 0.24 }, .{ 0.0, 0.437, 0.297 }, .{ 0.0, 0.734, 0.491 }, .{ 0.0, 0.772, 0.507 }, .{ 0.0, 0.811, 0.505 }, .{ 0.0, 0.812, 0.462 }, .{ 0.0, 0.777, 0.356 }, .{ 0.0, 0.736, 0.261 } },
                .tris = &.{ .{ 13, 0, 1 }, .{ 13, 1, 2 }, .{ 13, 2, 3 }, .{ 13, 3, 4 }, .{ 13, 4, 5 }, .{ 13, 5, 6 }, .{ 13, 6, 7 }, .{ 13, 7, 8 }, .{ 13, 8, 9 }, .{ 13, 9, 10 }, .{ 13, 10, 11 }, .{ 11, 12, 13 } },
            },
            // dorsal2
            .{
                .pts = &.{ .{ 0.0, 0.121, 0.814 }, .{ 0.0, 0.209, 0.879 }, .{ 0.0, 0.232, 0.873 }, .{ 0.0, 0.24, 0.847 }, .{ 0.0, 0.216, 0.779 }, .{ 0.0, 0.161, 0.688 }, .{ 0.0, 0.129, 0.646 }, .{ 0.019, 0.125, 0.676 }, .{ 0.022, 0.093, 0.643 }, .{ -0.025, 0.09, 0.722 }, .{ 0.022, 0.124, 0.75 } },
                .tris = &.{ .{ 10, 0, 1 }, .{ 10, 1, 2 }, .{ 10, 2, 3 }, .{ 10, 3, 4 }, .{ 10, 4, 5 }, .{ 10, 5, 6 }, .{ 10, 6, 7 }, .{ 10, 7, 8 }, .{ 8, 9, 10 } },
            },
            // anal
            .{
                .pts = &.{ .{ 0.0, -0.077, 0.778 }, .{ 0.0, -0.11, 0.8 }, .{ 0.0, -0.169, 0.85 }, .{ 0.0, -0.192, 0.848 }, .{ 0.0, -0.197, 0.836 }, .{ 0.0, -0.2, 0.823 }, .{ 0.005, -0.178, 0.758 }, .{ 0.0, -0.148, 0.702 }, .{ 0.0, -0.118, 0.655 }, .{ 0.0, -0.085, 0.612 } },
                .tris = &.{ .{ 9, 0, 1 }, .{ 9, 1, 2 }, .{ 9, 2, 3 }, .{ 9, 3, 4 }, .{ 9, 4, 5 }, .{ 9, 5, 6 }, .{ 9, 6, 7 }, .{ 7, 8, 9 } },
            },
            // caudal
            .{
                .pts = &.{ .{ 0.0, -0.414, 1.614 }, .{ -0.002, -0.415, 1.568 }, .{ 0.0, -0.379, 1.524 }, .{ 0.0, -0.298, 1.347 }, .{ 0.0, -0.205, 1.194 }, .{ 0.007, -0.039, 1.002 }, .{ 0.0, 0.015, 0.98 }, .{ 0.025, 0.052, 1.002 }, .{ 0.0, 0.089, 1.003 }, .{ 0.007, 0.086, 1.022 }, .{ 0.0, 0.221, 1.128 }, .{ 0.0, 0.392, 1.339 }, .{ 0.0, 0.542, 1.577 }, .{ 0.0, 0.662, 1.823 }, .{ 0.0, 0.716, 1.898 }, .{ 0.0, 0.715, 1.942 }, .{ 0.0, 0.661, 1.886 }, .{ 0.0, 0.544, 1.85 }, .{ 0.0, 0.463, 1.797 }, .{ 0.0, 0.318, 1.671 }, .{ 0.0, 0.12, 1.549 }, .{ 0.0, 0.015, 1.444 }, .{ 0.0, -0.049, 1.499 }, .{ 0.0, -0.163, 1.519 }, .{ 0.0, -0.302, 1.593 }, .{ 0.0, -0.383, 1.584 } },
                .tris = &.{ .{ 25, 0, 1 }, .{ 25, 1, 2 }, .{ 25, 2, 3 }, .{ 25, 3, 4 }, .{ 25, 4, 5 }, .{ 25, 5, 6 }, .{ 25, 6, 7 }, .{ 25, 7, 8 }, .{ 25, 8, 9 }, .{ 25, 9, 10 }, .{ 10, 11, 12 }, .{ 10, 12, 13 }, .{ 13, 14, 15 }, .{ 10, 13, 15 }, .{ 10, 15, 16 }, .{ 10, 16, 17 }, .{ 10, 17, 18 }, .{ 10, 18, 19 }, .{ 10, 19, 20 }, .{ 10, 20, 21 }, .{ 25, 10, 21 }, .{ 21, 22, 23 }, .{ 25, 21, 23 }, .{ 23, 24, 25 } },
            },
        },
    },
    .tiger = .{
        .body = &.{
            .{ .z = -1.59, .half_w = 0.0, .top = 0.04, .bottom = 0.04, .y_wide = 0.04 },
            .{ .z = -1.574, .half_w = 0.168, .top = 0.127, .bottom = -0.023, .y_wide = 0.039 },
            .{ .z = -1.546, .half_w = 0.244, .top = 0.177, .bottom = -0.062, .y_wide = 0.039 },
            .{ .z = -1.502, .half_w = 0.331, .top = 0.236, .bottom = -0.109, .y_wide = 0.039 },
            .{ .z = -1.439, .half_w = 0.409, .top = 0.288, .bottom = -0.153, .y_wide = 0.037 },
            .{ .z = -1.356, .half_w = 0.468, .top = 0.333, .bottom = -0.19, .y_wide = 0.033 },
            .{ .z = -1.246, .half_w = 0.518, .top = 0.371, .bottom = -0.239, .y_wide = 0.196 },
            .{ .z = -1.122, .half_w = 0.543, .top = 0.393, .bottom = -0.275, .y_wide = 0.014 },
            .{ .z = -0.957, .half_w = 0.54, .top = 0.406, .bottom = -0.305, .y_wide = 0.003 },
            .{ .z = -0.746, .half_w = 0.505, .top = 0.405, .bottom = -0.32, .y_wide = -0.007 },
            .{ .z = -0.535, .half_w = 0.515, .top = 0.388, .bottom = -0.315, .y_wide = -0.078 },
            .{ .z = -0.324, .half_w = 0.481, .top = 0.357, .bottom = -0.298, .y_wide = -0.013 },
            .{ .z = -0.114, .half_w = 0.508, .top = 0.318, .bottom = -0.271, .y_wide = -0.211 },
            .{ .z = 0.097, .half_w = 0.317, .top = 0.301, .bottom = -0.238, .y_wide = -0.013 },
            .{ .z = 0.308, .half_w = 0.26, .top = 0.232, .bottom = -0.201, .y_wide = -0.012 },
            .{ .z = 0.519, .half_w = 0.202, .top = 0.188, .bottom = -0.167, .y_wide = -0.05 },
            .{ .z = 0.729, .half_w = 0.136, .top = 0.146, .bottom = -0.119, .y_wide = -0.007 },
            .{ .z = 0.94, .half_w = 0.068, .top = 0.174, .bottom = -0.127, .y_wide = 0.001 },
            .{ .z = 1.151, .half_w = 0.024, .top = 0.076, .bottom = -0.035, .y_wide = 0.01 },
        },
        .mid_y = 0.043,
        .fins = &.{
            // pectoral
            .{ .mirrored = true, .sections = &.{
                .{ .c = .{ 0.245, 0.0, -0.54 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
                .{ .c = .{ 0.368, -0.119, -0.407 }, .chord = .{ -0.059, -0.009, 0.194 }, .thick = .{ -0.012, -0.084, -0.008 } },
                .{ .c = .{ 0.503, -0.166, -0.275 }, .chord = .{ -0.08, -0.013, 0.263 }, .thick = .{ -0.011, -0.072, -0.007 } },
                .{ .c = .{ 0.662, -0.193, -0.212 }, .chord = .{ -0.074, -0.012, 0.245 }, .thick = .{ -0.01, -0.066, -0.006 } },
                .{ .c = .{ 0.815, -0.212, -0.135 }, .chord = .{ -0.106, -0.01, 0.205 }, .thick = .{ -0.002, -0.059, -0.004 } },
                .{ .c = .{ 0.968, -0.22, -0.055 }, .chord = .{ -0.094, -0.008, 0.181 }, .thick = .{ -0.001, -0.051, -0.003 } },
                .{ .c = .{ 1.111, -0.218, 0.038 }, .chord = .{ -0.099, -0.006, 0.136 }, .thick = .{ 0.002, -0.044, -0.001 } },
                .{ .c = .{ 1.254, -0.205, 0.135 }, .chord = .{ -0.069, -0.004, 0.095 }, .thick = .{ 0.001, -0.032, -0.001 } },
                .{ .c = .{ 1.4, -0.191, 0.227 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
            } },
            // pelvic
            .{ .mirrored = true, .sections = &.{
                .{ .c = .{ 0.109, -0.031, 0.42 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
                .{ .c = .{ 0.199, -0.118, 0.45 }, .chord = .{ -0.048, -0.009, 0.087 }, .thick = .{ -0.006, -0.047, -0.009 } },
                .{ .c = .{ 0.275, -0.149, 0.532 }, .chord = .{ -0.061, -0.012, 0.11 }, .thick = .{ -0.005, -0.036, -0.007 } },
                .{ .c = .{ 0.368, -0.16, 0.585 }, .chord = .{ -0.063, -0.01, 0.085 }, .thick = .{ 0.003, -0.028, -0.001 } },
                .{ .c = .{ 0.458, -0.156, 0.647 }, .chord = .{ -0.047, -0.007, 0.063 }, .thick = .{ 0.002, -0.021, -0.001 } },
                .{ .c = .{ 0.549, -0.146, 0.709 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
            } },
        },
        .flats = &.{
            // dorsal
            .{
                .pts = &.{ .{ 0.014, 0.634, 0.094 }, .{ 0.0, 0.535, -0.068 }, .{ 0.0, 0.431, -0.204 }, .{ 0.0, 0.32, -0.316 }, .{ 0.0, 0.249, -0.371 }, .{ 0.0, 0.232, 0.243 }, .{ 0.0, 0.359, 0.301 }, .{ 0.0, 0.616, 0.443 }, .{ 0.0, 0.662, 0.453 }, .{ 0.0, 0.706, 0.452 }, .{ 0.0, 0.741, 0.428 }, .{ 0.0, 0.741, 0.374 }, .{ 0.0, 0.709, 0.267 }, .{ 0.0, 0.674, 0.177 } },
                .tris = &.{ .{ 13, 0, 1 }, .{ 13, 1, 2 }, .{ 13, 2, 3 }, .{ 13, 3, 4 }, .{ 13, 4, 5 }, .{ 13, 5, 6 }, .{ 13, 6, 7 }, .{ 13, 7, 8 }, .{ 13, 8, 9 }, .{ 13, 9, 10 }, .{ 13, 10, 11 }, .{ 11, 12, 13 } },
            },
            // dorsal2
            .{
                .pts = &.{ .{ -0.018, 0.096, 0.891 }, .{ 0.013, 0.102, 0.714 }, .{ 0.011, 0.139, 0.751 }, .{ 0.0, 0.143, 0.745 }, .{ 0.0, 0.216, 0.835 }, .{ 0.0, 0.274, 0.966 }, .{ -0.001, 0.266, 0.994 }, .{ 0.0, 0.238, 1.008 }, .{ 0.0, 0.207, 0.996 }, .{ 0.0, 0.134, 0.951 }, .{ 0.016, 0.135, 0.911 } },
                .tris = &.{ .{ 10, 0, 1 }, .{ 10, 1, 2 }, .{ 10, 2, 3 }, .{ 10, 3, 4 }, .{ 10, 4, 5 }, .{ 10, 5, 6 }, .{ 10, 6, 7 }, .{ 10, 7, 8 }, .{ 8, 9, 10 } },
            },
            // anal
            .{
                .pts = &.{ .{ 0.0, -0.086, 0.935 }, .{ 0.0, -0.127, 0.956 }, .{ 0.0, -0.165, 0.982 }, .{ 0.0, -0.196, 0.999 }, .{ 0.0, -0.224, 0.988 }, .{ 0.0, -0.23, 0.976 }, .{ 0.0, -0.233, 0.961 }, .{ 0.0, -0.204, 0.881 }, .{ 0.0, -0.172, 0.826 }, .{ 0.0, -0.135, 0.776 }, .{ 0.0, -0.095, 0.729 } },
                .tris = &.{ .{ 10, 0, 1 }, .{ 10, 1, 2 }, .{ 10, 2, 3 }, .{ 10, 3, 4 }, .{ 10, 4, 5 }, .{ 10, 5, 6 }, .{ 10, 6, 7 }, .{ 10, 7, 8 }, .{ 8, 9, 10 } },
            },
            // caudal
            .{
                .pts = &.{ .{ 0.0, 0.076, 1.153 }, .{ -0.006, -0.032, 1.151 }, .{ 0.0, -0.039, 1.195 }, .{ 0.0, -0.112, 1.257 }, .{ 0.009, -0.204, 1.367 }, .{ 0.0, -0.326, 1.557 }, .{ 0.0, -0.413, 1.743 }, .{ 0.0, -0.453, 1.789 }, .{ 0.0, -0.451, 1.838 }, .{ 0.0, -0.417, 1.806 }, .{ 0.0, -0.329, 1.816 }, .{ 0.0, -0.175, 1.739 }, .{ 0.0, -0.051, 1.718 }, .{ 0.0, 0.022, 1.659 }, .{ 0.0, 0.14, 1.78 }, .{ 0.0, 0.383, 1.938 }, .{ 0.0, 0.643, 2.156 }, .{ 0.002, 0.781, 2.214 }, .{ 0.001, 0.847, 2.286 }, .{ 0.0, 0.848, 2.237 }, .{ 0.0, 0.785, 2.146 }, .{ 0.0, 0.642, 1.863 }, .{ 0.0, 0.466, 1.585 }, .{ 0.0, 0.262, 1.338 }, .{ 0.0, 0.154, 1.242 }, .{ 0.0, 0.078, 1.197 } },
                .tris = &.{ .{ 25, 0, 1 }, .{ 25, 1, 2 }, .{ 25, 2, 3 }, .{ 25, 3, 4 }, .{ 25, 4, 5 }, .{ 25, 5, 6 }, .{ 25, 6, 7 }, .{ 25, 7, 8 }, .{ 25, 8, 9 }, .{ 25, 9, 10 }, .{ 25, 10, 11 }, .{ 25, 11, 12 }, .{ 25, 12, 13 }, .{ 25, 13, 14 }, .{ 25, 14, 15 }, .{ 25, 15, 16 }, .{ 25, 16, 17 }, .{ 25, 17, 18 }, .{ 25, 18, 19 }, .{ 25, 19, 20 }, .{ 25, 20, 21 }, .{ 25, 21, 22 }, .{ 25, 22, 23 }, .{ 23, 24, 25 } },
            },
        },
    },
    .basking = .{
        .body = &.{
            .{ .z = -2.109, .half_w = 0.0, .top = 0.105, .bottom = 0.105, .y_wide = 0.105 },
            .{ .z = -2.087, .half_w = 0.045, .top = 0.12, .bottom = 0.092, .y_wide = 0.102 },
            .{ .z = -2.05, .half_w = 0.121, .top = 0.144, .bottom = 0.07, .y_wide = 0.096 },
            .{ .z = -1.992, .half_w = 0.222, .top = 0.186, .bottom = 0.041, .y_wide = 0.086 },
            .{ .z = -1.908, .half_w = 0.312, .top = 0.233, .bottom = -0.029, .y_wide = 0.063 },
            .{ .z = -1.799, .half_w = 0.389, .top = 0.27, .bottom = -0.152, .y_wide = 0.087 },
            .{ .z = -1.653, .half_w = 0.463, .top = 0.319, .bottom = -0.262, .y_wide = -0.029 },
            .{ .z = -1.489, .half_w = 0.565, .top = 0.384, .bottom = -0.334, .y_wide = -0.077 },
            .{ .z = -1.27, .half_w = 0.661, .top = 0.45, .bottom = -0.404, .y_wide = -0.075 },
            .{ .z = -0.991, .half_w = 0.704, .top = 0.502, .bottom = -0.454, .y_wide = -0.013 },
            .{ .z = -0.712, .half_w = 0.677, .top = 0.519, .bottom = -0.468, .y_wide = -0.015 },
            .{ .z = -0.433, .half_w = 0.691, .top = 0.505, .bottom = -0.459, .y_wide = -0.017 },
            .{ .z = -0.154, .half_w = 0.572, .top = 0.467, .bottom = -0.436, .y_wide = -0.065 },
            .{ .z = 0.125, .half_w = 0.507, .top = 0.443, .bottom = -0.399, .y_wide = -0.017 },
            .{ .z = 0.405, .half_w = 0.43, .top = 0.353, .bottom = -0.348, .y_wide = -0.015 },
            .{ .z = 0.684, .half_w = 0.344, .top = 0.286, .bottom = -0.288, .y_wide = -0.013 },
            .{ .z = 0.963, .half_w = 0.252, .top = 0.219, .bottom = -0.216, .y_wide = -0.007 },
            .{ .z = 1.242, .half_w = 0.153, .top = 0.198, .bottom = -0.149, .y_wide = 0.004 },
            .{ .z = 1.521, .half_w = 0.073, .top = 0.097, .bottom = -0.061, .y_wide = 0.016 },
        },
        .mid_y = 0.026,
        .fins = &.{
            // pectoral
            .{ .mirrored = true, .sections = &.{
                .{ .c = .{ 0.341, -0.131, -0.795 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
                .{ .c = .{ 0.463, -0.149, -0.436 }, .chord = .{ 0.103, 0.013, -0.302 }, .thick = .{ 0.015, 0.109, 0.01 } },
                .{ .c = .{ 0.655, -0.219, -0.313 }, .chord = .{ 0.117, 0.015, -0.345 }, .thick = .{ 0.013, 0.098, 0.009 } },
                .{ .c = .{ 0.867, -0.256, -0.232 }, .chord = .{ 0.11, 0.014, -0.322 }, .thick = .{ 0.012, 0.087, 0.008 } },
                .{ .c = .{ 1.072, -0.283, -0.131 }, .chord = .{ 0.146, 0.011, -0.274 }, .thick = .{ 0.002, 0.078, 0.004 } },
                .{ .c = .{ 1.276, -0.295, -0.026 }, .chord = .{ 0.129, 0.009, -0.243 }, .thick = .{ 0.002, 0.068, 0.004 } },
                .{ .c = .{ 1.467, -0.294, 0.1 }, .chord = .{ 0.133, 0.006, -0.184 }, .thick = .{ -0.001, 0.058, 0.001 } },
                .{ .c = .{ 1.659, -0.279, 0.226 }, .chord = .{ 0.093, 0.004, -0.128 }, .thick = .{ -0.001, 0.042, 0.001 } },
                .{ .c = .{ 1.846, -0.264, 0.358 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
            } },
            // pelvic
            .{ .mirrored = true, .sections = &.{
                .{ .c = .{ 0.156, -0.142, 0.426 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
                .{ .c = .{ 0.227, -0.156, 0.6 }, .chord = .{ 0.059, 0.011, -0.113 }, .thick = .{ 0.011, 0.072, 0.013 } },
                .{ .c = .{ 0.317, -0.205, 0.715 }, .chord = .{ 0.082, 0.015, -0.156 }, .thick = .{ 0.008, 0.051, 0.009 } },
                .{ .c = .{ 0.432, -0.223, 0.779 }, .chord = .{ 0.094, 0.012, -0.118 }, .thick = .{ -0.004, 0.04, 0.001 } },
                .{ .c = .{ 0.55, -0.221, 0.856 }, .chord = .{ 0.069, 0.009, -0.087 }, .thick = .{ -0.003, 0.029, 0.001 } },
                .{ .c = .{ 0.667, -0.208, 0.933 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
            } },
        },
        .flats = &.{
            // dorsal
            .{
                .pts = &.{ .{ 0.0, 0.924, 0.017 }, .{ 0.0, 0.851, -0.071 }, .{ 0.0, 0.783, -0.138 }, .{ 0.0, 0.708, -0.2 }, .{ 0.0, 0.544, -0.32 }, .{ 0.0, 0.361, -0.421 }, .{ 0.0, 0.342, 0.357 }, .{ 0.0, 0.773, 0.463 }, .{ 0.0, 0.833, 0.471 }, .{ 0.0, 0.917, 0.467 }, .{ 0.0, 0.979, 0.454 }, .{ 0.0, 1.029, 0.433 }, .{ 0.0, 1.08, 0.39 }, .{ 0.0, 1.081, 0.288 }, .{ 0.0, 1.035, 0.186 } },
                .tris = &.{ .{ 14, 0, 1 }, .{ 14, 1, 2 }, .{ 14, 2, 3 }, .{ 14, 3, 4 }, .{ 14, 4, 5 }, .{ 14, 5, 6 }, .{ 14, 6, 7 }, .{ 14, 7, 8 }, .{ 14, 8, 9 }, .{ 14, 9, 10 }, .{ 14, 10, 11 }, .{ 14, 11, 12 }, .{ 12, 13, 14 } },
            },
            // dorsal2
            .{
                .pts = &.{ .{ 0.0, 0.154, 1.29 }, .{ 0.0, 0.23, 1.336 }, .{ 0.0, 0.265, 1.344 }, .{ 0.0, 0.293, 1.328 }, .{ 0.0, 0.305, 1.281 }, .{ 0.0, 0.243, 1.14 }, .{ 0.0, 0.165, 1.042 }, .{ 0.026, 0.16, 1.087 }, .{ 0.03, 0.12, 1.055 }, .{ -0.035, 0.115, 1.165 }, .{ 0.03, 0.158, 1.196 } },
                .tris = &.{ .{ 10, 0, 1 }, .{ 10, 1, 2 }, .{ 10, 2, 3 }, .{ 10, 3, 4 }, .{ 10, 4, 5 }, .{ 10, 5, 6 }, .{ 10, 6, 7 }, .{ 10, 7, 8 }, .{ 8, 9, 10 } },
            },
            // anal
            .{
                .pts = &.{ .{ 0.0, -0.103, 1.257 }, .{ 0.0, -0.149, 1.279 }, .{ 0.0, -0.189, 1.302 }, .{ 0.0, -0.225, 1.312 }, .{ 0.0, -0.255, 1.294 }, .{ 0.0, -0.263, 1.274 }, .{ 0.0, -0.267, 1.25 }, .{ 0.0, -0.235, 1.164 }, .{ 0.0, -0.199, 1.101 }, .{ 0.0, -0.159, 1.05 }, .{ 0.0, -0.114, 1.002 } },
                .tris = &.{ .{ 10, 0, 1 }, .{ 10, 1, 2 }, .{ 10, 2, 3 }, .{ 10, 3, 4 }, .{ 10, 4, 5 }, .{ 10, 5, 6 }, .{ 10, 6, 7 }, .{ 10, 7, 8 }, .{ 8, 9, 10 } },
            },
            // caudal
            .{
                .pts = &.{ .{ 0.0, -0.8, 2.42 }, .{ 0.0, -0.801, 2.352 }, .{ 0.0, -0.734, 2.296 }, .{ 0.0, -0.591, 2.06 }, .{ 0.0, -0.419, 1.841 }, .{ 0.0, -0.198, 1.629 }, .{ -0.015, -0.053, 1.53 }, .{ 0.0, 0.023, 1.508 }, .{ 0.0, 0.191, 1.578 }, .{ 0.0, 0.548, 1.883 }, .{ 0.0, 0.806, 2.186 }, .{ 0.0, 0.998, 2.48 }, .{ 0.004, 1.075, 2.552 }, .{ 0.0, 1.081, 2.586 }, .{ 0.0, 1.073, 2.619 }, .{ 0.0, 0.99, 2.575 }, .{ 0.0, 0.815, 2.594 }, .{ 0.0, 0.702, 2.565 }, .{ 0.0, 0.471, 2.443 }, .{ 0.0, 0.187, 2.331 }, .{ 0.0, 0.022, 2.191 }, .{ 0.0, -0.1, 2.286 }, .{ 0.0, -0.312, 2.329 }, .{ 0.0, -0.505, 2.412 }, .{ 0.0, -0.592, 2.425 }, .{ 0.0, -0.738, 2.389 } },
                .tris = &.{ .{ 25, 0, 1 }, .{ 25, 1, 2 }, .{ 25, 2, 3 }, .{ 25, 3, 4 }, .{ 25, 4, 5 }, .{ 25, 5, 6 }, .{ 25, 6, 7 }, .{ 25, 7, 8 }, .{ 25, 8, 9 }, .{ 9, 10, 11 }, .{ 11, 12, 13 }, .{ 11, 13, 14 }, .{ 9, 11, 14 }, .{ 9, 14, 15 }, .{ 9, 15, 16 }, .{ 9, 16, 17 }, .{ 9, 17, 18 }, .{ 9, 18, 19 }, .{ 9, 19, 20 }, .{ 25, 9, 20 }, .{ 25, 20, 21 }, .{ 25, 21, 22 }, .{ 25, 22, 23 }, .{ 23, 24, 25 } },
            },
        },
    },
    .whale = .{
        .body = &.{
            .{ .z = -2.008, .half_w = 0.0, .top = -0.008, .bottom = -0.008, .y_wide = -0.008 },
            .{ .z = -1.987, .half_w = 0.302, .top = 0.074, .bottom = -0.088, .y_wide = -0.01 },
            .{ .z = -1.951, .half_w = 0.441, .top = 0.102, .bottom = -0.11, .y_wide = -0.013 },
            .{ .z = -1.895, .half_w = 0.555, .top = 0.142, .bottom = -0.142, .y_wide = -0.009 },
            .{ .z = -1.813, .half_w = 0.676, .top = 0.185, .bottom = -0.201, .y_wide = -0.024 },
            .{ .z = -1.707, .half_w = 0.756, .top = 0.233, .bottom = -0.244, .y_wide = 0.094 },
            .{ .z = -1.565, .half_w = 0.779, .top = 0.295, .bottom = -0.296, .y_wide = -0.018 },
            .{ .z = -1.405, .half_w = 0.75, .top = 0.36, .bottom = -0.343, .y_wide = -0.013 },
            .{ .z = -1.192, .half_w = 0.699, .top = 0.429, .bottom = -0.38, .y_wide = -0.01 },
            .{ .z = -0.921, .half_w = 0.665, .top = 0.456, .bottom = -0.387, .y_wide = -0.011 },
            .{ .z = -0.65, .half_w = 0.616, .top = 0.439, .bottom = -0.378, .y_wide = -0.013 },
            .{ .z = -0.378, .half_w = 0.562, .top = 0.406, .bottom = -0.356, .y_wide = -0.022 },
            .{ .z = -0.107, .half_w = 0.554, .top = 0.361, .bottom = -0.325, .y_wide = -0.03 },
            .{ .z = 0.164, .half_w = 0.409, .top = 0.348, .bottom = -0.286, .y_wide = 0.003 },
            .{ .z = 0.436, .half_w = 0.333, .top = 0.412, .bottom = -0.243, .y_wide = 0.002 },
            .{ .z = 0.707, .half_w = 0.265, .top = 0.406, .bottom = -0.224, .y_wide = -0.023 },
            .{ .z = 0.979, .half_w = 0.175, .top = 0.153, .bottom = -0.144, .y_wide = 0.015 },
            .{ .z = 1.25, .half_w = 0.085, .top = 0.207, .bottom = -0.15, .y_wide = 0.01 },
            .{ .z = 1.521, .half_w = 0.029, .top = 0.076, .bottom = -0.038, .y_wide = 0.016 },
        },
        .mid_y = 0.035,
        .fins = &.{
            // pectoral
            .{ .mirrored = true, .sections = &.{
                .{ .c = .{ 0.355, -0.116, -0.937 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
                .{ .c = .{ 0.471, -0.16, -0.519 }, .chord = .{ 0.115, 0.017, -0.368 }, .thick = .{ 0.018, 0.13, 0.012 } },
                .{ .c = .{ 0.691, -0.2, -0.442 }, .chord = .{ 0.114, 0.016, -0.363 }, .thick = .{ 0.014, 0.097, 0.009 } },
                .{ .c = .{ 0.913, -0.232, -0.363 }, .chord = .{ 0.107, 0.015, -0.341 }, .thick = .{ 0.012, 0.087, 0.008 } },
                .{ .c = .{ 1.131, -0.256, -0.261 }, .chord = .{ 0.146, 0.013, -0.292 }, .thick = .{ 0.002, 0.078, 0.004 } },
                .{ .c = .{ 1.344, -0.266, -0.158 }, .chord = .{ 0.131, 0.011, -0.26 }, .thick = .{ 0.002, 0.068, 0.004 } },
                .{ .c = .{ 1.55, -0.263, -0.035 }, .chord = .{ 0.123, 0.009, -0.206 }, .thick = .{ -0.003, 0.058, 0.001 } },
                .{ .c = .{ 1.751, -0.248, 0.089 }, .chord = .{ 0.085, 0.006, -0.143 }, .thick = .{ -0.002, 0.041, 0.0 } },
                .{ .c = .{ 1.945, -0.233, 0.225 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
            } },
            // pelvic
            .{ .mirrored = true, .sections = &.{
                .{ .c = .{ 0.156, -0.128, 0.398 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
                .{ .c = .{ 0.221, -0.151, 0.606 }, .chord = .{ 0.069, 0.013, -0.148 }, .thick = .{ 0.011, 0.074, 0.012 } },
                .{ .c = .{ 0.334, -0.192, 0.698 }, .chord = .{ 0.076, 0.015, -0.163 }, .thick = .{ 0.008, 0.052, 0.008 } },
                .{ .c = .{ 0.451, -0.209, 0.766 }, .chord = .{ 0.1, 0.012, -0.12 }, .thick = .{ -0.004, 0.04, 0.001 } },
                .{ .c = .{ 0.573, -0.206, 0.847 }, .chord = .{ 0.074, 0.009, -0.089 }, .thick = .{ -0.003, 0.03, 0.001 } },
                .{ .c = .{ 0.696, -0.194, 0.927 }, .chord = .{ 0.0, 0.0, 0.0 }, .thick = .{ 0.0, 0.0, 0.0 } },
            } },
        },
        .flats = &.{
            // dorsal
            .{
                .pts = &.{ .{ 0.0, 0.334, 0.775 }, .{ 0.0, 0.583, 0.918 }, .{ 0.0, 0.646, 0.938 }, .{ 0.0, 0.695, 0.94 }, .{ 0.0, 0.775, 0.919 }, .{ 0.0, 0.821, 0.869 }, .{ -0.005, 0.823, 0.726 }, .{ 0.01, 0.791, 0.611 }, .{ 0.0, 0.743, 0.49 }, .{ 0.0, 0.701, 0.398 }, .{ 0.0, 0.599, 0.235 }, .{ 0.0, 0.428, 0.053 }, .{ 0.0, 0.278, -0.054 }, .{ -0.103, 0.267, 0.429 }, .{ -0.08, 0.341, 0.478 } },
                .tris = &.{ .{ 14, 0, 1 }, .{ 14, 1, 2 }, .{ 14, 2, 3 }, .{ 14, 3, 4 }, .{ 14, 4, 5 }, .{ 14, 5, 6 }, .{ 14, 6, 7 }, .{ 14, 7, 8 }, .{ 14, 8, 9 }, .{ 14, 9, 10 }, .{ 14, 10, 11 }, .{ 14, 11, 12 }, .{ 12, 13, 14 } },
            },
            // dorsal2
            .{
                .pts = &.{ .{ 0.0, 0.159, 1.321 }, .{ 0.0, 0.24, 1.368 }, .{ 0.0, 0.277, 1.376 }, .{ 0.0, 0.308, 1.356 }, .{ 0.0, 0.319, 1.304 }, .{ 0.0, 0.253, 1.15 }, .{ 0.0, 0.17, 1.047 }, .{ 0.014, 0.167, 1.057 }, .{ 0.016, 0.124, 1.015 }, .{ -0.036, 0.117, 1.184 }, .{ 0.031, 0.164, 1.217 } },
                .tris = &.{ .{ 10, 0, 1 }, .{ 10, 1, 2 }, .{ 10, 2, 3 }, .{ 10, 3, 4 }, .{ 10, 4, 5 }, .{ 10, 5, 6 }, .{ 10, 6, 7 }, .{ 10, 7, 8 }, .{ 8, 9, 10 } },
            },
            // anal
            .{
                .pts = &.{ .{ 0.0, -0.103, 1.272 }, .{ 0.0, -0.149, 1.295 }, .{ 0.0, -0.189, 1.321 }, .{ 0.0, -0.225, 1.332 }, .{ 0.0, -0.255, 1.314 }, .{ 0.0, -0.263, 1.292 }, .{ 0.0, -0.267, 1.266 }, .{ 0.0, -0.236, 1.176 }, .{ 0.0, -0.2, 1.11 }, .{ 0.0, -0.158, 1.056 }, .{ 0.0, -0.114, 1.005 } },
                .tris = &.{ .{ 10, 0, 1 }, .{ 10, 1, 2 }, .{ 10, 2, 3 }, .{ 10, 3, 4 }, .{ 10, 4, 5 }, .{ 10, 5, 6 }, .{ 10, 6, 7 }, .{ 10, 7, 8 }, .{ 8, 9, 10 } },
            },
            // caudal
            .{
                .pts = &.{ .{ 0.0, 0.078, 1.52 }, .{ 0.0, 0.025, 1.505 }, .{ 0.007, -0.037, 1.519 }, .{ 0.0, -0.292, 1.734 }, .{ -0.009, -0.468, 1.954 }, .{ 0.0, -0.654, 2.263 }, .{ 0.0, -0.715, 2.321 }, .{ 0.0, -0.714, 2.392 }, .{ 0.0, -0.657, 2.357 }, .{ 0.0, -0.526, 2.392 }, .{ 0.0, -0.452, 2.379 }, .{ 0.0, -0.277, 2.306 }, .{ 0.0, -0.088, 2.275 }, .{ 0.0, 0.02, 2.191 }, .{ 0.0, 0.184, 2.336 }, .{ 0.0, 0.454, 2.457 }, .{ 0.0, 0.699, 2.598 }, .{ 0.0, 0.814, 2.634 }, .{ -0.003, 0.996, 2.623 }, .{ 0.0, 1.074, 2.675 }, .{ 0.0, 1.075, 2.605 }, .{ 0.0, 0.997, 2.528 }, .{ 0.0, 0.809, 2.221 }, .{ 0.0, 0.592, 1.944 }, .{ 0.0, 0.334, 1.684 }, .{ 0.0, 0.189, 1.577 } },
                .tris = &.{ .{ 25, 0, 1 }, .{ 25, 1, 2 }, .{ 25, 2, 3 }, .{ 25, 3, 4 }, .{ 25, 4, 5 }, .{ 25, 5, 6 }, .{ 25, 6, 7 }, .{ 25, 7, 8 }, .{ 25, 8, 9 }, .{ 25, 9, 10 }, .{ 25, 10, 11 }, .{ 25, 11, 12 }, .{ 25, 12, 13 }, .{ 25, 13, 14 }, .{ 25, 14, 15 }, .{ 25, 15, 16 }, .{ 25, 16, 17 }, .{ 25, 17, 18 }, .{ 25, 18, 19 }, .{ 19, 20, 21 }, .{ 25, 19, 21 }, .{ 25, 21, 22 }, .{ 25, 22, 23 }, .{ 23, 24, 25 } },
            },
        },
    },
});

// ---- the few matrix helpers the pose needs, as model3d.zig has them (column-major) ---------

pub const Vec3 = struct { x: f32 = 0, y: f32 = 0, z: f32 = 0 };

pub const Mat4 = struct {
    m: [16]f32 = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 },

    pub fn mul(a: Mat4, b: Mat4) Mat4 {
        var out = Mat4{ .m = undefined };
        for (0..4) |c| {
            for (0..4) |r| {
                var s: f32 = 0;
                for (0..4) |k| s += a.m[k * 4 + r] * b.m[c * 4 + k];
                out.m[c * 4 + r] = s;
            }
        }
        return out;
    }

    pub fn transformPoint(self: Mat4, p: Vec3) Vec3 {
        return .{
            .x = self.m[0] * p.x + self.m[4] * p.y + self.m[8] * p.z + self.m[12],
            .y = self.m[1] * p.x + self.m[5] * p.y + self.m[9] * p.z + self.m[13],
            .z = self.m[2] * p.x + self.m[6] * p.y + self.m[10] * p.z + self.m[14],
        };
    }

    pub fn transformDir(self: Mat4, d: Vec3) Vec3 {
        return .{
            .x = self.m[0] * d.x + self.m[4] * d.y + self.m[8] * d.z,
            .y = self.m[1] * d.x + self.m[5] * d.y + self.m[9] * d.z,
            .z = self.m[2] * d.x + self.m[6] * d.y + self.m[10] * d.z,
        };
    }

    pub fn translate(t: Vec3) Mat4 {
        var out = Mat4{};
        out.m[12] = t.x;
        out.m[13] = t.y;
        out.m[14] = t.z;
        return out;
    }

    pub fn scaleUniform(s: f32) Mat4 {
        var out = Mat4{};
        out.m[0] = s;
        out.m[5] = s;
        out.m[10] = s;
        return out;
    }

    pub fn rotateX(rad: f32) Mat4 {
        const c = @cos(rad);
        const s = @sin(rad);
        return .{ .m = .{ 1, 0, 0, 0, 0, c, s, 0, 0, -s, c, 0, 0, 0, 0, 1 } };
    }

    pub fn rotateY(rad: f32) Mat4 {
        const c = @cos(rad);
        const s = @sin(rad);
        return .{ .m = .{ c, 0, -s, 0, 0, 1, 0, 0, s, 0, c, 0, 0, 0, 0, 1 } };
    }

    pub fn rotateZ(rad: f32) Mat4 {
        const c = @cos(rad);
        const s = @sin(rad);
        return .{ .m = .{ c, s, 0, 0, -s, c, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 } };
    }
};

// ---- tests ------------------------------------------------------------------------------------

/// Collects coverage into a small grid, for the tests.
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
        // Seen from the side, swimming to the right, at the depth of the app's slots.
        const p = Pose{ .kind = kind, .x = 683, .y = 340, .depth_z = if (giant) -4.2 else 0.6, .yaw = -std.math.pi / 2.0, .pitch = 0, .size = if (giant) 1.1 else 0.53 };
        var s: Silhouette = undefined;
        if (!silhouette(&s, p, w, h, 0)) return error.TestUnexpectedResult;
        try std.testing.expect(s.n > 20);
        try std.testing.expect(s.x0 < 683 and s.x1 > 683 and s.y0 < 340 and s.y1 > 340);
        try std.testing.expect(s.mid_v > 0.4 and s.mid_v < 0.6);
        // Nose to tail tip, as the stations and the tail outline reach.
        const shape = shapes.get(kind);
        var tail: f32 = shape.body[shape.body.len - 1].z;
        for (shape.flats) |f| {
            for (f.pts) |v| tail = @max(tail, v[2]);
        }
        const len_units = (tail - shape.body[0].z) * p.size;
        const px_per_unit = h * 0.5 / @tan(cam_fov_y * 0.5) / (cam_z - p.depth_z);
        const len_px = len_units * px_per_unit;
        try std.testing.expect(s.x1 - s.x0 > 0.9 * len_px and s.x1 - s.x0 < 1.25 * len_px);
        // The body's middle is filled.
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
