//! Time-based tweens with GSAP-style easing curves, written from scratch.
//!
//! A `Tween` animates one f32 from where it is now to a target over a duration with an
//! easing curve. Retargeting mid-flight starts the new tween from the current value
//! (GSAP's `overwrite: "auto"`), so a menu closed half-way back does not jump.
const std = @import("std");

pub const Ease = enum {
    linear,
    power1_out,
    power2_in,
    power2_out,
    power3_out,
    power4_out,
    power2_in_out,
    expo_out,
    /// Overshoots a little past the target and settles (`back.out(1.7)`).
    back_out,
    /// A softer overshoot for large surfaces (`back.out(1.2)`).
    back_out_soft,
    /// Springs past the target and rings out (`elastic.out(1, 0.45)`).
    elastic_out,
};

/// Eased progress for `t` in 0..1.
pub fn ease(kind: Ease, t_raw: f32) f32 {
    const t = std.math.clamp(t_raw, 0, 1);
    return switch (kind) {
        .linear => t,
        .power1_out => 1 - (1 - t) * (1 - t),
        .power2_in => t * t * t,
        .power2_out => 1 - pow3(1 - t),
        .power3_out => 1 - pow4(1 - t),
        .power4_out => 1 - pow4(1 - t) * (1 - t),
        .power2_in_out => if (t < 0.5) 4 * t * t * t else 1 - pow3(-2 * t + 2) / 2,
        .expo_out => if (t >= 1) 1 else 1 - std.math.pow(f32, 2, -10 * t),
        .back_out => backOut(t, 1.70158),
        .back_out_soft => backOut(t, 1.2),
        .elastic_out => elasticOut(t, 0.45),
    };
}

fn pow3(x: f32) f32 {
    return x * x * x;
}

fn pow4(x: f32) f32 {
    return x * x * x * x;
}

fn backOut(t: f32, s: f32) f32 {
    const u = t - 1;
    return u * u * ((s + 1) * u + s) + 1;
}

fn elasticOut(t: f32, period: f32) f32 {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    const tau: f32 = 6.28318530718;
    const shift = period / 4;
    return std.math.pow(f32, 2, -10 * t) * @sin((t - shift) * tau / period) + 1;
}

pub const Tween = struct {
    value: f32,
    from: f32,
    to: f32,
    start_ns: i64 = 0,
    duration_ns: i64 = 1,
    delay_ns: i64 = 0,
    kind: Ease = .linear,
    active: bool = false,

    pub fn init(v: f32) Tween {
        return .{ .value = v, .from = v, .to = v };
    }

    /// Starts a tween from the current value to `to`. Does nothing when already heading there.
    pub fn animate(self: *Tween, to: f32, duration_ms: f32, kind: Ease, now: i64) void {
        self.animateDelayed(to, duration_ms, 0, kind, now);
    }

    pub fn animateDelayed(self: *Tween, to: f32, duration_ms: f32, delay_ms: f32, kind: Ease, now: i64) void {
        if (self.to == to and (self.active or self.value == to)) return;
        self.from = self.value;
        self.to = to;
        self.start_ns = now;
        self.delay_ns = @intFromFloat(@max(delay_ms, 0) * std.time.ns_per_ms);
        self.duration_ns = @max(1, @as(i64, @intFromFloat(@max(duration_ms, 1) * std.time.ns_per_ms)));
        self.kind = kind;
        self.active = true;
    }

    /// Plays from `from` to `to` even when already there (a pulse or a replay).
    pub fn play(self: *Tween, from: f32, to: f32, duration_ms: f32, kind: Ease, now: i64) void {
        self.value = from;
        self.to = from;
        self.active = false;
        self.animate(to, duration_ms, kind, now);
    }

    /// Jumps to `v` with no animation.
    pub fn set(self: *Tween, v: f32) void {
        self.value = v;
        self.from = v;
        self.to = v;
        self.active = false;
    }

    /// Advances to `now`. Returns true while the value is still changing.
    pub fn update(self: *Tween, now: i64) bool {
        if (!self.active) return false;
        const elapsed = now - self.start_ns - self.delay_ns;
        if (elapsed <= 0) return true;
        const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(self.duration_ns));
        if (t >= 1) {
            self.value = self.to;
            self.active = false;
            return true;
        }
        self.value = self.from + (self.to - self.from) * ease(self.kind, t);
        return true;
    }
};

test "eases start at 0 and end at 1" {
    inline for (@typeInfo(Ease).@"enum".fields) |f| {
        const kind: Ease = @enumFromInt(f.value);
        try std.testing.expectApproxEqAbs(@as(f32, 0), ease(kind, 0), 1e-5);
        try std.testing.expectApproxEqAbs(@as(f32, 1), ease(kind, 1), 1e-5);
    }
}

test "back out overshoots and settles" {
    var peak: f32 = 0;
    var i: usize = 0;
    while (i <= 100) : (i += 1) peak = @max(peak, ease(.back_out, @as(f32, @floatFromInt(i)) / 100));
    try std.testing.expect(peak > 1.05 and peak < 1.15);
}

test "retargeting continues from the current value" {
    var tw = Tween.init(0);
    tw.animate(1, 100, .linear, 0);
    _ = tw.update(50 * std.time.ns_per_ms);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), tw.value, 1e-4);
    tw.animate(0, 100, .linear, 50 * std.time.ns_per_ms);
    _ = tw.update(100 * std.time.ns_per_ms);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), tw.value, 1e-4);
    _ = tw.update(200 * std.time.ns_per_ms);
    try std.testing.expectEqual(@as(f32, 0), tw.value);
    try std.testing.expect(!tw.active);
}
