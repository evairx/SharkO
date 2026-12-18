const std = @import("std");
const motion = @import("../../../motion.zig");

pub const Ease = motion.Ease;

pub const Fx = struct {
    opacity: f32 = 1,
    scale: f32 = 1,
    dx: f32 = 0,
    dy: f32 = 0,

    pub fn then(a: Fx, b: Fx) Fx {
        return .{ .opacity = a.opacity * b.opacity, .scale = a.scale * b.scale, .dx = a.dx + b.dx, .dy = a.dy + b.dy };
    }

    pub fn still(a: Fx) bool {
        return a.opacity >= 1 and a.scale == 1 and a.dx == 0 and a.dy == 0;
    }
};

pub fn elapsed(now: i64, t0: i64) f32 {
    return @as(f32, @floatFromInt(now - t0)) / std.time.ns_per_ms;
}

pub fn progress(now: i64, t0: i64, delay_ms: f32, dur_ms: f32) f32 {
    return std.math.clamp((elapsed(now, t0) - delay_ms) / @max(dur_ms, 1), 0, 1);
}

pub fn eased(kind: Ease, now: i64, t0: i64, delay_ms: f32, dur_ms: f32) f32 {
    return motion.ease(kind, progress(now, t0, delay_ms, dur_ms));
}

pub fn backOut(t_raw: f32, s: f32) f32 {
    const t = std.math.clamp(t_raw, 0, 1);
    const u = t - 1;
    return 1 + u * u * ((s + 1) * u + s);
}

pub fn back(now: i64, t0: i64, delay_ms: f32, dur_ms: f32, s: f32) f32 {
    return backOut(progress(now, t0, delay_ms, dur_ms), s);
}

pub fn lerp(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

pub fn done(now: i64, t0: i64, total_ms: f32) bool {
    return t0 == 0 or elapsed(now, t0) >= total_ms;
}

pub const close_ms: f32 = 140;

pub const Pop = struct {
    open: bool = false,
    t0: i64 = 0,
    c0: i64 = 0,
    up: bool = false,

    pub fn show(self: *Pop, now: i64, up: bool) void {
        self.open = true;
        self.t0 = now;
        self.c0 = 0;
        self.up = up;
    }

    pub fn hide(self: *Pop, now: i64) void {
        if (!self.open) return;
        self.open = false;
        self.c0 = now;
    }

    pub fn kill(self: *Pop) void {
        self.open = false;
        self.c0 = 0;
    }

    pub fn visible(self: *const Pop, now: i64) bool {
        return self.open or (self.c0 != 0 and elapsed(now, self.c0) < close_ms);
    }

    pub fn fx(self: *const Pop, now: i64) Fx {
        const dir: f32 = if (self.up) 1 else -1;
        if (!self.open) {
            const t = eased(.power3_in, now, self.c0, 0, close_ms);
            return .{ .opacity = 1 - t, .scale = lerp(1, 0.88, t), .dy = 6 * dir * t };
        }
        const o = eased(.power2_out, now, self.t0, 0, 160);
        const k = back(now, self.t0, 0, 340, 1.65);
        return .{ .opacity = o, .scale = lerp(0.82, 1, k), .dy = 10 * dir * (1 - k) };
    }

    pub fn item(self: *const Pop, now: i64, i: usize) Fx {
        if (!self.open) return .{};
        const dir: f32 = if (self.up) 1 else -1;
        const delay = 35 + 22 * @as(f32, @floatFromInt(i));
        const t = eased(.power3_out, now, self.t0, delay, 220);
        return .{ .opacity = t, .scale = lerp(0.95, 1, t), .dy = 5 * dir * (1 - t) };
    }

    pub fn moving(self: *const Pop, now: i64) bool {
        if (self.open) return elapsed(now, self.t0) < 35 + 22 * 12 + 340;
        return self.c0 != 0 and elapsed(now, self.c0) < close_ms;
    }

    pub fn caret(self: *const Pop, now: i64) f32 {
        if (self.open) return 180 * eased(.power3_out, now, self.t0, 0, 240);
        if (self.c0 == 0) return 0;
        return 180 * (1 - eased(.power2_out, now, self.c0, 0, 180));
    }
};

pub fn bounce(now: i64, t0: i64) f32 {
    if (t0 == 0) return 1;
    return lerp(0.92, 1, back(now, t0, 0, 240, 2.2));
}

pub fn entrance(now: i64, t0: i64, below: bool) Fx {
    if (t0 == 0) return .{};
    const o = eased(.power2_out, now, t0, 0, 150);
    const k = back(now, t0, 0, 300, 1.5);
    const dir: f32 = if (below) -1 else 1;
    return .{ .opacity = o, .scale = lerp(0.88, 1, k), .dy = 7 * dir * (1 - k) };
}

pub fn entranceItem(now: i64, t0: i64, i: usize) Fx {
    if (t0 == 0) return .{};
    const t = eased(.power3_out, now, t0, 30 + 14 * @as(f32, @floatFromInt(i)), 200);
    return .{ .opacity = t, .scale = lerp(0.92, 1, t), .dy = 3 * (1 - t) };
}

pub fn stagger(now: i64, t0: i64, i: usize, each_ms: f32, dur_ms: f32, s: f32, from_scale: f32, from_x: f32, from_y: f32) Fx {
    if (t0 == 0) return .{};
    const delay = each_ms * @as(f32, @floatFromInt(i));
    const o = eased(.power2_out, now, t0, delay, dur_ms * 0.6);
    const k = back(now, t0, delay, dur_ms, s);
    return .{ .opacity = o, .scale = lerp(from_scale, 1, k), .dx = from_x * (1 - k), .dy = from_y * (1 - k) };
}

test "back out overshoots and lands" {
    try std.testing.expectEqual(@as(f32, 0), backOut(0, 1.7));
    try std.testing.expectEqual(@as(f32, 1), backOut(1, 1.7));
    try std.testing.expect(backOut(0.6, 1.7) > 1);
}

test "a closed pop finishes after its exit" {
    var p: Pop = .{};
    p.show(1, false);
    try std.testing.expect(p.visible(2));
    p.hide(10);
    try std.testing.expect(p.visible(10 + 100 * std.time.ns_per_ms));
    try std.testing.expect(!p.visible(10 + 200 * std.time.ns_per_ms));
}
