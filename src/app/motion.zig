//! The app's motion engine: every animation in the app is built from the
//! pieces in this file, so they all share one feel.
//!
//! - `Ease` / `ease`: the GSAP family (power1-4, sine, expo, circ, back,
//!   elastic, bounce; in, out and inOut) plus cubic-bezier presets.
//! - `Bezier`: any CSS `cubic-bezier(x1, y1, x2, y2)` curve.
//! - `Tween`: a value that eases to a target over a duration, keyed by the
//!   clock; retargeting starts from where it is, so it never jumps.
//! - `Spring` / `SpringN`: physical springs (stiffness, damping, mass). The
//!   velocity is carried when the target changes mid-flight, so interrupting
//!   a motion bends it instead of restarting it. Fixed sub-steps keep the
//!   result the same at 30, 60 or 120 frames per second.
//! - `ColorSpring`, `Vec2Spring`: springs on colors and points.
//! - `stagger`: delays for a list, from the start, end, centre or edges.
//! - `Timeline`: a sequence of segments placed like GSAP's position
//!   parameter (after the last one, with it, or at a fixed time).
//! - `Clock`: real frame time, clamped so a stalled frame never teleports.
//! - `damp`: frame-rate independent exponential follow.
//!
//! Nothing here allocates. A settled spring or a finished tween reports
//! `false` from `step`/`update`, so idle frames cost a branch.

const std = @import("std");

// ---------------------------------------------------------------- easing

pub const Ease = enum {
    linear,
    power1_in,
    power1_out,
    power1_in_out,
    power2_in,
    power2_out,
    power2_in_out,
    power3_in,
    power3_out,
    power3_in_out,
    power4_in,
    power4_out,
    power4_in_out,
    sine_in,
    sine_out,
    sine_in_out,
    expo_in,
    expo_out,
    expo_in_out,
    circ_in,
    circ_out,
    circ_in_out,
    back_in,
    back_out,
    back_in_out,
    /// back out with a smaller overshoot (s = 1.2).
    back_out_soft,
    elastic_in,
    elastic_out,
    elastic_in_out,
    bounce_in,
    bounce_out,
    bounce_in_out,
    /// cubic-bezier(0.22, 1, 0.36, 1): long, silky deceleration.
    smooth,
    /// cubic-bezier(0.2, 0, 0, 1): Material's emphasized curve.
    emphasized,
    /// cubic-bezier(0.4, 0, 0.2, 1): standard UI move.
    standard,
    /// cubic-bezier(0.3, 0, 0.8, 0.15): emphasized exit.
    exit,
};

const smooth_curve = Bezier.init(0.22, 1, 0.36, 1);
const emphasized_curve = Bezier.init(0.2, 0, 0, 1);
const standard_curve = Bezier.init(0.4, 0, 0.2, 1);
const exit_curve = Bezier.init(0.3, 0, 0.8, 0.15);

pub fn ease(kind: Ease, t_raw: f32) f32 {
    const t = std.math.clamp(t_raw, 0, 1);
    return switch (kind) {
        .linear => t,
        .power1_in => powIn(t, 2),
        .power1_out => powOut(t, 2),
        .power1_in_out => powInOut(t, 2),
        .power2_in => powIn(t, 3),
        .power2_out => powOut(t, 3),
        .power2_in_out => powInOut(t, 3),
        .power3_in => powIn(t, 4),
        .power3_out => powOut(t, 4),
        .power3_in_out => powInOut(t, 4),
        .power4_in => powIn(t, 5),
        .power4_out => powOut(t, 5),
        .power4_in_out => powInOut(t, 5),
        .sine_in => 1 - @cos(t * std.math.pi / 2),
        .sine_out => @sin(t * std.math.pi / 2),
        .sine_in_out => -(@cos(std.math.pi * t) - 1) / 2,
        .expo_in => if (t <= 0) 0 else std.math.pow(f32, 2, 10 * t - 10),
        .expo_out => if (t >= 1) 1 else 1 - std.math.pow(f32, 2, -10 * t),
        .expo_in_out => if (t <= 0) 0 else if (t >= 1) 1 else if (t < 0.5)
            std.math.pow(f32, 2, 20 * t - 10) / 2
        else
            (2 - std.math.pow(f32, 2, -20 * t + 10)) / 2,
        .circ_in => 1 - @sqrt(1 - t * t),
        .circ_out => @sqrt(1 - (t - 1) * (t - 1)),
        .circ_in_out => if (t < 0.5)
            (1 - @sqrt(1 - 4 * t * t)) / 2
        else
            (@sqrt(1 - (-2 * t + 2) * (-2 * t + 2)) + 1) / 2,
        .back_in => backIn(t, 1.70158),
        .back_out => 1 - backIn(1 - t, 1.70158),
        .back_out_soft => 1 - backIn(1 - t, 1.2),
        .back_in_out => if (t < 0.5) backIn(2 * t, 1.70158 * 1.525) / 2 else 1 - backIn(2 - 2 * t, 1.70158 * 1.525) / 2,
        .elastic_in => 1 - elasticOut(1 - t, 0.3),
        .elastic_out => elasticOut(t, 0.45),
        .elastic_in_out => if (t < 0.5) (1 - elasticOut(1 - 2 * t, 0.45)) / 2 else (1 + elasticOut(2 * t - 1, 0.45)) / 2,
        .bounce_in => 1 - bounceOut(1 - t),
        .bounce_out => bounceOut(t),
        .bounce_in_out => if (t < 0.5) (1 - bounceOut(1 - 2 * t)) / 2 else (1 + bounceOut(2 * t - 1)) / 2,
        .smooth => smooth_curve.at(t),
        .emphasized => emphasized_curve.at(t),
        .standard => standard_curve.at(t),
        .exit => exit_curve.at(t),
    };
}

fn powIn(t: f32, comptime n: u32) f32 {
    var r: f32 = 1;
    inline for (0..n) |_| r *= t;
    return r;
}

fn powOut(t: f32, comptime n: u32) f32 {
    return 1 - powIn(1 - t, n);
}

fn powInOut(t: f32, comptime n: u32) f32 {
    if (t < 0.5) return powIn(2 * t, n) / 2;
    return 1 - powIn(2 - 2 * t, n) / 2;
}

fn backIn(t: f32, s: f32) f32 {
    return t * t * ((s + 1) * t - s);
}

fn elasticOut(t: f32, period: f32) f32 {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    const tau: f32 = 6.28318530718;
    const shift = period / 4;
    return std.math.pow(f32, 2, -10 * t) * @sin((t - shift) * tau / period) + 1;
}

fn bounceOut(t: f32) f32 {
    const n: f32 = 7.5625;
    const d: f32 = 2.75;
    if (t < 1 / d) return n * t * t;
    if (t < 2 / d) {
        const u = t - 1.5 / d;
        return n * u * u + 0.75;
    }
    if (t < 2.5 / d) {
        const u = t - 2.25 / d;
        return n * u * u + 0.9375;
    }
    const u = t - 2.625 / d;
    return n * u * u + 0.984375;
}

/// A CSS cubic-bezier curve from (0,0) to (1,1). `at(x)` solves the curve's
/// x for the parameter with Newton steps (bisection as a fallback) and
/// returns its y.
pub const Bezier = struct {
    cx: f32,
    bx: f32,
    ax: f32,
    cy: f32,
    by: f32,
    ay: f32,

    pub fn init(x1: f32, y1: f32, x2: f32, y2: f32) Bezier {
        const cx = 3 * x1;
        const bx = 3 * (x2 - x1) - cx;
        const cy = 3 * y1;
        const by = 3 * (y2 - y1) - cy;
        return .{ .cx = cx, .bx = bx, .ax = 1 - cx - bx, .cy = cy, .by = by, .ay = 1 - cy - by };
    }

    fn sampleX(self: Bezier, u: f32) f32 {
        return ((self.ax * u + self.bx) * u + self.cx) * u;
    }

    fn sampleY(self: Bezier, u: f32) f32 {
        return ((self.ay * u + self.by) * u + self.cy) * u;
    }

    fn slopeX(self: Bezier, u: f32) f32 {
        return (3 * self.ax * u + 2 * self.bx) * u + self.cx;
    }

    pub fn at(self: Bezier, x: f32) f32 {
        if (x <= 0) return 0;
        if (x >= 1) return 1;
        var u = x;
        var i: usize = 0;
        while (i < 6) : (i += 1) {
            const err = self.sampleX(u) - x;
            if (@abs(err) < 1e-5) return self.sampleY(u);
            const d = self.slopeX(u);
            if (@abs(d) < 1e-6) break;
            u -= err / d;
        }
        var lo: f32 = 0;
        var hi: f32 = 1;
        u = x;
        i = 0;
        while (i < 24) : (i += 1) {
            const v = self.sampleX(u);
            if (@abs(v - x) < 1e-5) break;
            if (v < x) lo = u else hi = u;
            u = (lo + hi) / 2;
        }
        return self.sampleY(u);
    }
};

// ---------------------------------------------------------------- helpers

pub fn lerp(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

/// Exponential follow that lands the same at any frame rate:
/// after `half_life` seconds, half the distance is left.
pub fn damp(current: f32, target: f32, half_life: f32, dt: f32) f32 {
    if (half_life <= 0) return target;
    const k = 1 - std.math.pow(f32, 2, -dt / half_life);
    const next = current + (target - current) * k;
    return if (@abs(next - target) < 1e-4) target else next;
}

/// Real frame time for one animated thing: seconds since the last tick,
/// 0 on the first tick, never more than `max_dt` (a stalled frame, a
/// dragged window or a breakpoint must not throw a motion across the screen).
pub const Clock = struct {
    last_ns: i64 = 0,
    pub const max_dt: f32 = 1.0 / 20.0;

    pub fn tick(self: *Clock, now_ns: i64) f32 {
        defer self.last_ns = now_ns;
        if (self.last_ns == 0 or now_ns <= self.last_ns) return 0;
        const dt: f32 = @floatCast(@as(f64, @floatFromInt(now_ns - self.last_ns)) / std.time.ns_per_s);
        return @min(dt, max_dt);
    }

    pub fn reset(self: *Clock) void {
        self.last_ns = 0;
    }
};

// ---------------------------------------------------------------- stagger

pub const StaggerFrom = enum { start, end, center, edges };

/// Delay in ms for item `i` of `n`, `each_ms` apart, counted from `from`.
/// `ease_kind` spreads the delays along a curve the way GSAP's
/// `stagger: { each, from, ease }` does (linear keeps them even).
pub fn stagger(i: usize, n: usize, each_ms: f32, from: StaggerFrom, ease_kind: Ease) f32 {
    if (n <= 1) return 0;
    const fi: f32 = @floatFromInt(i);
    const last: f32 = @floatFromInt(n - 1);
    const mid = last / 2;
    const dist: f32 = switch (from) {
        .start => fi,
        .end => last - fi,
        .center => @abs(fi - mid),
        .edges => mid - @abs(fi - mid),
    };
    const span: f32 = switch (from) {
        .start, .end => last,
        .center, .edges => mid,
    };
    if (span <= 0) return 0;
    return ease(ease_kind, dist / span) * span * each_ms;
}

// ---------------------------------------------------------------- tween

/// A float that eases to its target. Keyed by the clock (ns), so it needs no
/// dt and lands exactly on time at any frame rate.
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

    pub fn play(self: *Tween, from: f32, to: f32, duration_ms: f32, kind: Ease, now: i64) void {
        self.value = from;
        self.to = from;
        self.active = false;
        self.animate(to, duration_ms, kind, now);
    }

    pub fn playDelayed(self: *Tween, from: f32, to: f32, duration_ms: f32, delay_ms: f32, kind: Ease, now: i64) void {
        self.value = from;
        self.to = from;
        self.active = false;
        self.animateDelayed(to, duration_ms, delay_ms, kind, now);
    }

    pub fn set(self: *Tween, v: f32) void {
        self.value = v;
        self.from = v;
        self.to = v;
        self.active = false;
    }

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

// ---------------------------------------------------------------- springs

/// Spring physics: stiffness k (N/m), damping c (N·s/m), mass m (kg).
/// Damping ratio ζ = c / (2·√(k·m)): below 1 it overshoots and rings,
/// 1 lands as fast as possible without overshoot, above 1 creeps in.
pub const SpringConfig = struct {
    stiffness: f32 = 260,
    damping: f32 = 30,
    mass: f32 = 1,
    /// Snaps to the target once both are this small (in the value's units).
    rest_delta: f32 = 0.0005,
    rest_speed: f32 = 0.005,

    /// SwiftUI-style: settles in about `duration_s`; `bounce` 0 = no
    /// overshoot, 0.3 = a visible bounce, 0.6 = springy.
    pub fn of(duration_s: f32, bounce: f32) SpringConfig {
        const omega = 2 * std.math.pi / @max(duration_s, 0.01);
        const zeta = 1 - std.math.clamp(bounce, 0, 0.95);
        return .{ .stiffness = omega * omega, .damping = 2 * zeta * omega };
    }

    pub fn withRest(self: SpringConfig, delta: f32, speed: f32) SpringConfig {
        var c = self;
        c.rest_delta = delta;
        c.rest_speed = speed;
        return c;
    }

    pub fn dampingRatio(self: SpringConfig) f32 {
        return self.damping / (2 * @sqrt(self.stiffness * self.mass));
    }
};

/// Ready-made feels. Pick by intent, not by numbers.
pub const springs = struct {
    /// Crisp UI response (hover, toggles): fast, a hair of overshoot.
    pub const snappy: SpringConfig = .{ .stiffness = 520, .damping = 38 };
    /// Panels and large surfaces: unhurried, no overshoot.
    pub const smooth: SpringConfig = .{ .stiffness = 210, .damping = 29 };
    /// Gentle drift: lists flowing into place.
    pub const gentle: SpringConfig = .{ .stiffness = 170, .damping = 24 };
    /// Playful pop: things appearing, a press being released.
    pub const bouncy: SpringConfig = .{ .stiffness = 420, .damping = 19 };
    /// Press feedback: very stiff so a click feels physical.
    pub const press: SpringConfig = .{ .stiffness = 900, .damping = 42 };
    /// Colors: fast, never overshoots (an overshooting color looks wrong).
    pub const color: SpringConfig = .{ .stiffness = 380, .damping = 40, .rest_delta = 0.002, .rest_speed = 0.01 };
};

/// N springs that share one config, stepped together with SIMD.
pub fn SpringN(comptime N: usize) type {
    return struct {
        const Self = @This();
        pub const V = @Vector(N, f32);

        value: V,
        velocity: V = @splat(0),
        target: V,
        config: SpringConfig,
        active: bool = false,

        pub fn init(v: V, config: SpringConfig) Self {
            return .{ .value = v, .target = v, .config = config };
        }

        /// New goal; the current value and velocity are kept, so the
        /// motion curves toward the new goal instead of restarting.
        pub fn to(self: *Self, target: V) void {
            if (@reduce(.And, self.target == target) and (self.active or @reduce(.And, self.value == target))) return;
            self.target = target;
            self.active = true;
        }

        /// Adds velocity, like a flick or a hit (units per second).
        pub fn kick(self: *Self, v: V) void {
            self.velocity += v;
            self.active = true;
        }

        pub fn snap(self: *Self, v: V) void {
            self.value = v;
            self.target = v;
            self.velocity = @splat(0);
            self.active = false;
        }

        /// Steps `dt` seconds. True while moving and on the frame it lands.
        pub fn step(self: *Self, dt: f32) bool {
            if (!self.active) return false;
            if (dt <= 0) return true;
            const max_h: f32 = 1.0 / 480.0;
            const n: u32 = @max(1, @as(u32, @intFromFloat(@ceil(dt / max_h))));
            const h: f32 = dt / @as(f32, @floatFromInt(n));
            const k: V = @splat(self.config.stiffness / self.config.mass);
            const c: V = @splat(self.config.damping / self.config.mass);
            const hv: V = @splat(h);
            var x = self.value;
            var v = self.velocity;
            var i: u32 = 0;
            while (i < n) : (i += 1) {
                const a = k * (self.target - x) - c * v;
                v += a * hv;
                x += v * hv;
            }
            self.value = x;
            self.velocity = v;
            const rd: V = @splat(self.config.rest_delta);
            const rs: V = @splat(self.config.rest_speed);
            if (@reduce(.And, @abs(self.target - x) < rd) and @reduce(.And, @abs(v) < rs)) {
                self.value = self.target;
                self.velocity = @splat(0);
                self.active = false;
            }
            return true;
        }
    };
}

/// One float on a spring.
pub const Spring = struct {
    inner: SpringN(1),

    pub fn init(v: f32, config: SpringConfig) Spring {
        return .{ .inner = SpringN(1).init(.{v}, config) };
    }

    pub fn value(self: *const Spring) f32 {
        return self.inner.value[0];
    }

    pub fn target(self: *const Spring) f32 {
        return self.inner.target[0];
    }

    pub fn velocity(self: *const Spring) f32 {
        return self.inner.velocity[0];
    }

    pub fn active(self: *const Spring) bool {
        return self.inner.active;
    }

    pub fn to(self: *Spring, t: f32) void {
        self.inner.to(.{t});
    }

    pub fn kick(self: *Spring, v: f32) void {
        self.inner.kick(.{v});
    }

    pub fn snap(self: *Spring, v: f32) void {
        self.inner.snap(.{v});
    }

    pub fn setConfig(self: *Spring, config: SpringConfig) void {
        self.inner.config = config;
    }

    pub fn step(self: *Spring, dt: f32) bool {
        return self.inner.step(dt);
    }
};

/// A point on a spring.
pub const Vec2Spring = SpringN(2);

/// A straight RGBA color on a spring (channels 0..1).
pub const ColorSpring = struct {
    inner: SpringN(4),

    pub const Rgba = struct { r: f32 = 0, g: f32 = 0, b: f32 = 0, a: f32 = 1 };

    pub fn init(c: Rgba) ColorSpring {
        return .{ .inner = SpringN(4).init(.{ c.r, c.g, c.b, c.a }, springs.color) };
    }

    pub fn to(self: *ColorSpring, c: Rgba) void {
        self.inner.to(.{ c.r, c.g, c.b, c.a });
    }

    pub fn snap(self: *ColorSpring, c: Rgba) void {
        self.inner.snap(.{ c.r, c.g, c.b, c.a });
    }

    pub fn value(self: *const ColorSpring) Rgba {
        const v = self.inner.value;
        return .{
            .r = std.math.clamp(v[0], 0, 1),
            .g = std.math.clamp(v[1], 0, 1),
            .b = std.math.clamp(v[2], 0, 1),
            .a = std.math.clamp(v[3], 0, 1),
        };
    }

    pub fn step(self: *ColorSpring, dt: f32) bool {
        return self.inner.step(dt);
    }
};

pub fn mixColor(a: ColorSpring.Rgba, b: ColorSpring.Rgba, t: f32) ColorSpring.Rgba {
    return .{ .r = lerp(a.r, b.r, t), .g = lerp(a.g, b.g, t), .b = lerp(a.b, b.b, t), .a = lerp(a.a, b.a, t) };
}

// ---------------------------------------------------------------- timeline

pub const Segment = struct {
    at_ms: f32 = 0,
    dur_ms: f32 = 1,
    kind: Ease = .linear,
};

/// Where a new segment goes, like GSAP's position parameter.
pub const Place = union(enum) {
    /// After the end of the timeline so far, plus a gap ("+=gap").
    after: f32,
    /// With the previous segment's start, plus an offset ("<offset").
    with_prev: f32,
    /// At a fixed time from the timeline's start.
    at: f32,
};

/// Up to `N` segments laid out on one clock. `progress(i, now)` is the
/// eased 0..1 of segment `i`; play it forwards or reverse it from where it is.
pub fn Timeline(comptime N: usize) type {
    return struct {
        const Self = @This();

        segs: [N]Segment = undefined,
        len: usize = 0,
        start_ns: i64 = 0,
        /// Head position in ms, frozen while not playing.
        head_ms: f32 = 0,
        dir: f32 = 1,
        playing: bool = false,

        pub fn add(self: *Self, place: Place, dur_ms: f32, kind: Ease) usize {
            std.debug.assert(self.len < N);
            const at: f32 = switch (place) {
                .after => |gap| self.total() + gap,
                .with_prev => |off| (if (self.len > 0) self.segs[self.len - 1].at_ms else 0) + off,
                .at => |t| t,
            };
            self.segs[self.len] = .{ .at_ms = @max(at, 0), .dur_ms = @max(dur_ms, 1), .kind = kind };
            self.len += 1;
            return self.len - 1;
        }

        pub fn total(self: *const Self) f32 {
            var end: f32 = 0;
            for (self.segs[0..self.len]) |s| end = @max(end, s.at_ms + s.dur_ms);
            return end;
        }

        fn headAt(self: *const Self, now_ns: i64) f32 {
            if (!self.playing) return self.head_ms;
            const ms: f32 = @floatCast(@as(f64, @floatFromInt(now_ns - self.start_ns)) / std.time.ns_per_ms);
            return std.math.clamp(self.head_ms + ms * self.dir, 0, self.total());
        }

        pub fn play(self: *Self, now_ns: i64) void {
            self.head_ms = self.headAt(now_ns);
            self.start_ns = now_ns;
            self.dir = 1;
            self.playing = true;
        }

        pub fn reverse(self: *Self, now_ns: i64) void {
            self.head_ms = self.headAt(now_ns);
            self.start_ns = now_ns;
            self.dir = -1;
            self.playing = true;
        }

        pub fn restart(self: *Self, now_ns: i64) void {
            self.head_ms = 0;
            self.playing = false;
            self.play(now_ns);
        }

        pub fn seek(self: *Self, ms: f32) void {
            self.head_ms = std.math.clamp(ms, 0, self.total());
            self.playing = false;
        }

        /// Eased progress of segment `i` at `now_ns`.
        pub fn progress(self: *const Self, i: usize, now_ns: i64) f32 {
            const s = self.segs[i];
            const t = (self.headAt(now_ns) - s.at_ms) / s.dur_ms;
            return ease(s.kind, t);
        }

        /// True while the head still moves; stops itself at either end.
        pub fn update(self: *Self, now_ns: i64) bool {
            if (!self.playing) return false;
            const h = self.headAt(now_ns);
            if ((self.dir > 0 and h >= self.total()) or (self.dir < 0 and h <= 0)) {
                self.head_ms = h;
                self.playing = false;
            }
            return true;
        }
    };
}

// ---------------------------------------------------------------- tests

test "eases start at 0 and end at 1" {
    inline for (@typeInfo(Ease).@"enum".fields) |f| {
        const kind: Ease = @enumFromInt(f.value);
        try std.testing.expectApproxEqAbs(@as(f32, 0), ease(kind, 0), 1e-4);
        try std.testing.expectApproxEqAbs(@as(f32, 1), ease(kind, 1), 1e-4);
    }
}

test "back out overshoots and settles" {
    var peak: f32 = 0;
    var i: usize = 0;
    while (i <= 100) : (i += 1) peak = @max(peak, ease(.back_out, @as(f32, @floatFromInt(i)) / 100));
    try std.testing.expect(peak > 1.05 and peak < 1.15);
}

test "bezier is monotonic for a standard curve" {
    var prev: f32 = 0;
    var i: usize = 0;
    while (i <= 200) : (i += 1) {
        const v = ease(.standard, @as(f32, @floatFromInt(i)) / 200);
        try std.testing.expect(v + 1e-4 >= prev);
        prev = v;
    }
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), Bezier.init(0.25, 0.25, 0.75, 0.75).at(0.5), 1e-3);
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

fn runSpring(s: *Spring, fps: f32, seconds: f32) void {
    const dt = 1 / fps;
    var t: f32 = 0;
    while (t < seconds) : (t += dt) _ = s.step(dt);
}

test "spring settles and lands the same at 30 and 120 fps" {
    var a = Spring.init(0, springs.bouncy);
    var b = Spring.init(0, springs.bouncy);
    a.to(1);
    b.to(1);
    runSpring(&a, 30, 0.2);
    runSpring(&b, 120, 0.2);
    try std.testing.expectApproxEqAbs(a.value(), b.value(), 0.03);
    runSpring(&a, 30, 3);
    try std.testing.expectEqual(@as(f32, 1), a.value());
    try std.testing.expect(!a.active());
}

test "spring keeps its velocity when retargeted" {
    var s = Spring.init(0, springs.smooth);
    s.to(1);
    runSpring(&s, 60, 0.1);
    const v = s.velocity();
    try std.testing.expect(v > 0);
    s.to(0);
    try std.testing.expectEqual(v, s.velocity());
}

test "bouncy spring overshoots, smooth does not" {
    var a = Spring.init(0, springs.bouncy);
    var b = Spring.init(0, springs.smooth);
    a.to(1);
    b.to(1);
    var peak_a: f32 = 0;
    var peak_b: f32 = 0;
    var i: usize = 0;
    while (i < 240) : (i += 1) {
        _ = a.step(1.0 / 120.0);
        _ = b.step(1.0 / 120.0);
        peak_a = @max(peak_a, a.value());
        peak_b = @max(peak_b, b.value());
    }
    try std.testing.expect(peak_a > 1.02);
    try std.testing.expect(peak_b <= 1.001);
}

test "stagger spreads from the centre" {
    try std.testing.expectEqual(@as(f32, 0), stagger(2, 5, 40, .center, .linear));
    try std.testing.expectEqual(@as(f32, 80), stagger(0, 5, 40, .center, .linear));
    try std.testing.expectEqual(@as(f32, 160), stagger(4, 5, 40, .start, .linear));
}

test "timeline places segments and reverses from where it is" {
    var tl: Timeline(4) = .{};
    const a = tl.add(.{ .after = 0 }, 100, .linear);
    const b = tl.add(.{ .with_prev = 50 }, 100, .linear);
    try std.testing.expectEqual(@as(f32, 150), tl.total());
    tl.play(0);
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), tl.progress(a, 75 * std.time.ns_per_ms), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), tl.progress(b, 75 * std.time.ns_per_ms), 1e-4);
    tl.reverse(75 * std.time.ns_per_ms);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), tl.progress(a, 100 * std.time.ns_per_ms), 1e-4);
    _ = tl.update(500 * std.time.ns_per_ms);
    try std.testing.expect(!tl.playing);
}
