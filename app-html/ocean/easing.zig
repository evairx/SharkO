const std = @import("std");
const motor = @import("motor");
const model3d = motor.model3d;

pub fn mix(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

pub fn moveToward(value: f32, goal: f32, step: f32) f32 {
    if (value < goal) return @min(goal, value + step);
    return @max(goal, value - step);
}

pub fn normalizeAngle(a: f32) f32 {
    return std.math.atan2(@sin(a), @cos(a));
}

pub const Ease = struct {
    accel: f32,
    brake: f32,

    pub fn peak(self: Ease) f32 {
        return 1.0 / (1.0 - 0.5 * self.accel - 0.5 * self.brake);
    }

    pub fn progress(self: Ease, u_raw: f32) f32 {
        const u = std.math.clamp(u_raw, 0.0, 1.0);
        const a = self.accel;
        const b = self.brake;
        const k = self.peak();
        if (u < a) return k * a * smoothstepIntegral(u / a);
        if (u <= 1.0 - b) return k * (0.5 * a + (u - a));
        return k * (0.5 * a + (1.0 - b - a) + b * (0.5 - smoothstepIntegral((1.0 - u) / b)));
    }

    pub fn speed(self: Ease, u: f32) f32 {
        if (u <= 0 or u >= 1) return 0;
        const k = self.peak();
        if (u < self.accel) return k * smoothstep01(u / self.accel);
        if (u <= 1.0 - self.brake) return k;
        return k * smoothstep01((1.0 - u) / self.brake);
    }
};

pub fn smoothstepIntegral(x: f32) f32 {
    return x * x * x - 0.5 * x * x * x * x;
}

pub fn smoothstep01(x: f32) f32 {
    const t = std.math.clamp(x, 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

pub fn catmullRom3(p0: model3d.Vec3, p1: model3d.Vec3, p2: model3d.Vec3, p3: model3d.Vec3, t: f32) model3d.Vec3 {
    const t2 = t * t;
    const t3 = t2 * t;
    return .{
        .x = 0.5 * ((2.0 * p1.x) + (-p0.x + p2.x) * t + (2.0 * p0.x - 5.0 * p1.x + 4.0 * p2.x - p3.x) * t2 + (-p0.x + 3.0 * p1.x - 3.0 * p2.x + p3.x) * t3),
        .y = 0.5 * ((2.0 * p1.y) + (-p0.y + p2.y) * t + (2.0 * p0.y - 5.0 * p1.y + 4.0 * p2.y - p3.y) * t2 + (-p0.y + 3.0 * p1.y - 3.0 * p2.y + p3.y) * t3),
        .z = 0.5 * ((2.0 * p1.z) + (-p0.z + p2.z) * t + (2.0 * p0.z - 5.0 * p1.z + 4.0 * p2.z - p3.z) * t2 + (-p0.z + 3.0 * p1.z - 3.0 * p2.z + p3.z) * t3),
    };
}
