const std = @import("std");
const shark_outline = @import("../shark_outline.zig");
const cam_fov_y = shark_outline.cam_fov_y;
const cam_z = shark_outline.cam_z;
const isGiant = shark_outline.isGiant;
const Pose = shark_outline.Pose;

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

pub const Cam = struct {
    width: f32,
    height: f32,
    eye_z: f32,
    focal: f32,

    pub fn project(c: Cam, p: Vec3) ?struct { x: f32, y: f32 } {
        const d = c.eye_z - p.z;
        if (d < 0.5) return null;
        const k = c.focal / d;
        return .{ .x = c.width * 0.5 + p.x * k, .y = c.height * 0.5 - p.y * k };
    }
};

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
