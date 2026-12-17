pub const Vec3 = struct { x: f32 = 0, y: f32 = 0, z: f32 = 0 };

pub const Quat = struct { x: f32 = 0, y: f32 = 0, z: f32 = 0, w: f32 = 1 };

pub const Mat4 = struct {
    m: [16]f32 = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 },

    pub fn identity() Mat4 {
        return .{};
    }

    pub fn mul(a: Mat4, b: Mat4) Mat4 {
        var out = Mat4{ .m = undefined };
        var c: usize = 0;
        while (c < 4) : (c += 1) {
            var r: usize = 0;
            while (r < 4) : (r += 1) {
                var s: f32 = 0;
                var k: usize = 0;
                while (k < 4) : (k += 1) s += a.m[k * 4 + r] * b.m[c * 4 + k];
                out.m[c * 4 + r] = s;
            }
        }
        return out;
    }

    pub fn transformPoint(self: Mat4, p: Vec3) Vec3 {
        const x = self.m[0] * p.x + self.m[4] * p.y + self.m[8] * p.z + self.m[12];
        const y = self.m[1] * p.x + self.m[5] * p.y + self.m[9] * p.z + self.m[13];
        const z = self.m[2] * p.x + self.m[6] * p.y + self.m[10] * p.z + self.m[14];
        const w = self.m[3] * p.x + self.m[7] * p.y + self.m[11] * p.z + self.m[15];
        if (w != 0 and w != 1) return .{ .x = x / w, .y = y / w, .z = z / w };
        return .{ .x = x, .y = y, .z = z };
    }

    pub fn transformDir(self: Mat4, d: Vec3) Vec3 {
        return .{
            .x = self.m[0] * d.x + self.m[4] * d.y + self.m[8] * d.z,
            .y = self.m[1] * d.x + self.m[5] * d.y + self.m[9] * d.z,
            .z = self.m[2] * d.x + self.m[6] * d.y + self.m[10] * d.z,
        };
    }

    pub fn fromTrs(t: Vec3, q: Quat, s: Vec3) Mat4 {
        const xx = q.x * q.x;
        const yy = q.y * q.y;
        const zz = q.z * q.z;
        const xy = q.x * q.y;
        const xz = q.x * q.z;
        const yz = q.y * q.z;
        const wx = q.w * q.x;
        const wy = q.w * q.y;
        const wz = q.w * q.z;
        return .{ .m = .{
            (1 - 2 * (yy + zz)) * s.x, 2 * (xy + wz) * s.x,       2 * (xz - wy) * s.x,       0,
            2 * (xy - wz) * s.y,       (1 - 2 * (xx + zz)) * s.y, 2 * (yz + wx) * s.y,       0,
            2 * (xz + wy) * s.z,       2 * (yz - wx) * s.z,       (1 - 2 * (xx + yy)) * s.z, 0,
            t.x,                       t.y,                       t.z,                       1,
        } };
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

    pub fn perspective(fov_y: f32, aspect: f32, near: f32, far: f32) Mat4 {
        const f = 1.0 / @tan(fov_y * 0.5);
        const nf = 1.0 / (near - far);
        return .{ .m = .{
            f / aspect, 0, 0,                   0,
            0,          f, 0,                   0,
            0,          0, (far + near) * nf,   -1,
            0,          0, 2 * far * near * nf, 0,
        } };
    }

    pub fn perspectiveDx11(fov_y: f32, aspect: f32, near: f32, far: f32) Mat4 {
        const f = 1.0 / @tan(fov_y * 0.5);
        const nf = 1.0 / (near - far);
        return .{ .m = .{
            f / aspect, 0, 0,               0,
            0,          f, 0,               0,
            0,          0, far * nf,        -1,
            0,          0, far * near * nf, 0,
        } };
    }

    pub fn ortho(half_h: f32, aspect: f32, near: f32, far: f32) Mat4 {
        const half_w = half_h * aspect;
        const rl = 1.0 / half_w;
        const tb = 1.0 / half_h;
        const fn_ = 1.0 / (near - far);
        return .{ .m = .{
            rl, 0,  0,                        0,
            0,  tb, 0,                        0,
            0,  0,  fn_,                      0,
            0,  0,  (near + far) * 0.5 * fn_, 1,
        } };
    }

    pub fn lookAt(eye: Vec3, target: Vec3, up: Vec3) Mat4 {
        const f = normalize(.{ .x = target.x - eye.x, .y = target.y - eye.y, .z = target.z - eye.z });
        var s = cross(f, up);
        s = normalize(s);
        const u = cross(s, f);
        return .{ .m = .{
            s.x,          u.x,          -f.x,        0,
            s.y,          u.y,          -f.y,        0,
            s.z,          u.z,          -f.z,        0,
            -dot(s, eye), -dot(u, eye), dot(f, eye), 1,
        } };
    }
};

pub fn dot(a: Vec3, b: Vec3) f32 {
    return a.x * b.x + a.y * b.y + a.z * b.z;
}

pub fn cross(a: Vec3, b: Vec3) Vec3 {
    return .{ .x = a.y * b.z - a.z * b.y, .y = a.z * b.x - a.x * b.z, .z = a.x * b.y - a.y * b.x };
}

pub fn normalize(v: Vec3) Vec3 {
    const len = @sqrt(dot(v, v));
    if (len <= 1e-8) return .{ .x = 0, .y = 1, .z = 0 };
    return .{ .x = v.x / len, .y = v.y / len, .z = v.z / len };
}

pub fn slerp4(a: [4]f32, b_in: [4]f32, t: f32) [4]f32 {
    var b = b_in;
    const d = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
    if (d < 0) {
        b = .{ -b[0], -b[1], -b[2], -b[3] };
    }
    var out = [4]f32{
        a[0] + (b[0] - a[0]) * t,
        a[1] + (b[1] - a[1]) * t,
        a[2] + (b[2] - a[2]) * t,
        a[3] + (b[3] - a[3]) * t,
    };
    const len = @sqrt(out[0] * out[0] + out[1] * out[1] + out[2] * out[2] + out[3] * out[3]);
    if (len > 1e-8) {
        const inv = 1.0 / len;
        out[0] *= inv;
        out[1] *= inv;
        out[2] *= inv;
        out[3] *= inv;
    }
    return out;
}
