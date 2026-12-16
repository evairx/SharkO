//! The outline of a far shark as the water shows it: a few ellipses on the screen, the image of
//! the shark's body, fins and tail posed as its mesh is. The app (app-html/ocean.zig) paints
//! its far sharks with it before the GPU takes over, and the launcher exe paints the very same
//! shapes on its CPU first frame, so the sharks the exe shows are the ones the app goes on with.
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

/// A shark as the outline needs it. `x` and `y` are its resting place in pixels of a view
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

/// A filled ellipse on the screen: centre, semi-axes and the angle of `rx`, in pixels from the
/// view's top-left corner.
pub const Ellipse = struct { cx: f32, cy: f32, rx: f32, ry: f32, angle: f32 };

pub const Outline = struct {
    parts: [7]Ellipse = undefined,
    n: usize = 0,
    /// Height of the body's centre in the view, 0 at the top and 1 at the bottom: the water
    /// colour there is the shark's colour.
    mid_v: f32 = 0,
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

/// Outline of shark `p` seen by the camera `pull` units behind its resting point, in a view
/// `width` by `height` pixels. Null when nothing of it would show.
pub fn outline(p: Pose, width: f32, height: f32, pull: f32) ?Outline {
    if (width <= 0 or height <= 0) return null;
    const o = sharkShape(p.kind);
    const len = o.tail_z - o.nose_z;
    // The body tapers into the tail stalk a quarter of the length from the tail tip.
    const stalk_z = o.tail_z - 0.25 * len;
    const body_y = (o.body_top + o.body_bottom) * 0.5;
    const up = Vec3{ .y = 1 };
    const side = Vec3{ .x = 1 };
    const fin_thick = 0.02 * len;

    var parts: [7]Ellipsoid = undefined;
    var n: usize = 0;
    parts[n] = .{
        .center = .{ .y = body_y, .z = (o.nose_z + stalk_z) * 0.5 },
        .axes = .{ .{ .x = o.body_half_w }, .{ .y = (o.body_top - o.body_bottom) * 0.5 }, .{ .z = (stalk_z - o.nose_z) * 0.5 } },
    };
    n += 1;
    // Pectoral fins, swept back from behind the head.
    for ([_]f32{ -1.0, 1.0 }) |sign| {
        parts[n] = finEllipsoid(
            .{ .x = sign * 0.8 * o.body_half_w, .y = o.body_bottom * 0.4, .z = o.nose_z + 0.33 * len },
            .{ .x = sign * o.fin_tip_x, .y = o.body_bottom * 0.6, .z = o.nose_z + 0.58 * len },
            0.09 * len,
            fin_thick,
            up,
        );
        n += 1;
    }
    parts[n] = finEllipsoid(.{ .y = o.body_top * 0.85, .z = o.nose_z + 0.50 * len }, .{ .y = o.dorsal_top, .z = o.nose_z + 0.66 * len }, 0.08 * len, fin_thick, side);
    n += 1;
    parts[n] = finEllipsoid(.{ .y = body_y, .z = stalk_z }, .{ .y = o.tail_top, .z = o.tail_z }, 0.05 * len, fin_thick, side);
    n += 1;
    parts[n] = finEllipsoid(.{ .y = body_y, .z = stalk_z }, .{ .y = o.tail_bottom, .z = o.tail_z - 0.06 * len }, 0.045 * len, fin_thick, side);
    n += 1;
    if (o.hammer_half_w > 0) {
        parts[n] = .{
            .center = .{ .y = body_y, .z = o.nose_z + 0.1 * len },
            .axes = .{ .{ .x = o.hammer_half_w }, .{ .y = 0.08 }, .{ .z = 0.06 * len } },
        };
        n += 1;
    }

    const cam = Cam{ .width = width, .height = height, .eye_z = cam_z + pull, .focal = height * 0.5 / @tan(cam_fov_y * 0.5) };
    const m = modelMatrix(p, width, height);
    const mid = cam.project(m.transformPoint(.{ .y = body_y })) orelse return null;
    var out = Outline{ .mid_v = mid.y / height };
    for (parts[0..n]) |*part| {
        if (ellipseOf(cam, m, part)) |e| {
            out.parts[out.n] = e;
            out.n += 1;
        }
    }
    return if (out.n > 0) out else null;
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

/// Outline of a shark model in its own units, nose toward -z, measured on the meshes in their
/// swim pose.
const Shape = struct {
    nose_z: f32,
    tail_z: f32,
    body_half_w: f32,
    body_top: f32,
    body_bottom: f32,
    /// Sideways reach of the pectoral fin tips.
    fin_tip_x: f32,
    dorsal_top: f32,
    /// Tips of the upper and lower lobes of the tail.
    tail_top: f32,
    tail_bottom: f32,
    /// Half the width of the hammerhead's head; 0 for the other sharks.
    hammer_half_w: f32 = 0,
};

fn sharkShape(kind: Kind) Shape {
    return switch (kind) {
        .cute => .{ .nose_z = -1.40, .tail_z = 1.43, .body_half_w = 0.48, .body_top = 0.38, .body_bottom = -0.27, .fin_tip_x = 1.25, .dorsal_top = 0.70, .tail_top = 0.65, .tail_bottom = -0.37 },
        .hammerhead => .{ .nose_z = -1.38, .tail_z = 1.47, .body_half_w = 0.45, .body_top = 0.36, .body_bottom = -0.27, .fin_tip_x = 1.26, .dorsal_top = 0.81, .tail_top = 0.77, .tail_bottom = -0.35, .hammer_half_w = 0.87 },
        .tiger => .{ .nose_z = -1.59, .tail_z = 1.74, .body_half_w = 0.58, .body_top = 0.42, .body_bottom = -0.31, .fin_tip_x = 1.42, .dorsal_top = 0.74, .tail_top = 0.89, .tail_bottom = -0.40 },
        .basking => .{ .nose_z = -2.11, .tail_z = 2.20, .body_half_w = 0.75, .body_top = 0.53, .body_bottom = -0.46, .fin_tip_x = 1.87, .dorsal_top = 1.08, .tail_top = 1.11, .tail_bottom = -0.74 },
        .whale => .{ .nose_z = -2.01, .tail_z = 2.17, .body_half_w = 0.78, .body_top = 0.47, .body_bottom = -0.38, .fin_tip_x = 1.96, .dorsal_top = 0.84, .tail_top = 1.11, .tail_bottom = -0.65 },
    };
}

/// An ellipsoid in model units: the image of the unit ball under its three semi-axes.
const Ellipsoid = struct {
    center: Vec3,
    axes: [3]Vec3,
};

/// A thin fin from `root` to `tip`, `chord` wide across, lying flat across `normal`.
fn finEllipsoid(root: Vec3, tip: Vec3, chord: f32, thickness: f32, normal: Vec3) Ellipsoid {
    const along = Vec3{ .x = (tip.x - root.x) * 0.5, .y = (tip.y - root.y) * 0.5, .z = (tip.z - root.z) * 0.5 };
    var across = Vec3{
        .x = normal.y * along.z - normal.z * along.y,
        .y = normal.z * along.x - normal.x * along.z,
        .z = normal.x * along.y - normal.y * along.x,
    };
    const across_len = @sqrt(across.x * across.x + across.y * across.y + across.z * across.z);
    if (across_len > 1e-6) {
        const k = chord / across_len;
        across = .{ .x = across.x * k, .y = across.y * k, .z = across.z * k };
    }
    return .{
        .center = .{ .x = (root.x + tip.x) * 0.5, .y = (root.y + tip.y) * 0.5, .z = (root.z + tip.z) * 0.5 },
        .axes = .{ along, across, .{ .x = normal.x * thickness, .y = normal.y * thickness, .z = normal.z * thickness } },
    };
}

/// The app's paint camera reduced to what the outline needs: it looks down -z from `eye_z`.
const Cam = struct {
    width: f32,
    height: f32,
    eye_z: f32,
    /// Pixels per scene unit at distance 1.
    focal: f32,

    /// Pixel position, distance ahead and pixels per unit of scene point `p`; null behind the
    /// near plane.
    fn project(c: Cam, p: Vec3) ?struct { x: f32, y: f32, d: f32, k: f32 } {
        const d = c.eye_z - p.z;
        if (d < 0.5) return null;
        const k = c.focal / d;
        return .{ .x = c.width * 0.5 + p.x * k, .y = c.height * 0.5 - p.y * k, .d = d, .k = k };
    }
};

/// Screen outline of ellipsoid `e` placed by `m`. Near its centre the camera maps the model
/// linearly, and the image of a ball under a linear map `A` is the ellipse whose shape matrix is
/// A Aᵀ: its eigenvalues are the squared semi-axes.
fn ellipseOf(cam: Cam, m: Mat4, e: *const Ellipsoid) ?Ellipse {
    const c = m.transformPoint(e.center);
    const at = cam.project(c) orelse return null;
    var p: f32 = 0;
    var q: f32 = 0;
    var r: f32 = 0;
    for (e.axes) |axis| {
        // Derivative of the projection along the axis: depth moves the point toward the centre.
        const a = m.transformDir(axis);
        const gx = (a.x + c.x * a.z / at.d) * at.k;
        const gy = -(a.y + c.y * a.z / at.d) * at.k;
        p += gx * gx;
        q += gx * gy;
        r += gy * gy;
    }
    const mean = (p + r) * 0.5;
    const half_diff = (p - r) * 0.5;
    const root = @sqrt(half_diff * half_diff + q * q);
    const rx = @sqrt(mean + root);
    if (rx < 0.5) return null;
    // A fin seen edge-on still covers a hairline.
    const ry = @max(@sqrt(@max(mean - root, 0.0)), 0.5);
    return .{ .cx = at.x, .cy = at.y, .rx = rx, .ry = ry, .angle = 0.5 * std.math.atan2(2.0 * q, p - r) };
}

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
