//! Shared open/close motion for the side panels (slide strip, chat sidebar),
//! ported from the slide menu of the user's Astro site:
//!
//! - Open: the slot's width grows 0 -> full over 0.5 s on the Material
//!   "standard" curve (cubic-bezier(0.4, 0, 0.2, 1), Tailwind's default), so
//!   the panel is revealed, not pushed in. 100 ms in, the content fades up
//!   over 0.5 s, and its items fade in while sliding into place one after
//!   another (80 ms apart, capped so long lists stay quick).
//! - Close: items fade out sliding back, the content fades and the width
//!   collapses, all in 0.33 s (closing is quicker than opening).
//!
//! Unlike the site, a click mid-way is never ignored: the motion turns
//! around from where it is, and a partial trip takes part of the time.
//! Every number lives here so the feel can be tuned in one place.

const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const ui = motor.ui;

pub const open_s: f32 = 0.5;
pub const close_s: f32 = 0.33;
pub const width_ease: motion.Ease = .standard;

pub const content_delay_s: f32 = 0.1;
pub const content_fade_s: f32 = 0.5;

pub const item_lead_ms: f32 = 100;
pub const item_each_ms: f32 = 80;
/// The last item starts at most this long after the first.
pub const item_spread_max_ms: f32 = 320;
pub const item_ms: f32 = 380;
/// How far an item travels while it fades in (px, toward its resting place).
pub const item_shift: f32 = 22;

/// An item's offset (along the reveal direction, negative = still behind)
/// and opacity.
pub const Item = struct { shift: f32 = 0, alpha: f32 = 1 };

/// A panel slot whose width goes from 0 (hidden) to `full_w` (shown).
pub const Panel = struct {
    width: ?*ui.Store(f32) = null,
    content: ?*ui.Store(ui.Motion) = null,
    full_w: f32 = 0,
    /// Width progress 0..1 (before easing).
    value: f32 = 0,
    from: f32 = 0,
    target: f32 = 0,
    elapsed: f32 = 0,
    duration: f32 = open_s,
    /// Seconds since the panel last started opening or closing.
    since: f32 = 10,
    last_ns: i64 = 0,
    applied: f32 = -1,
    applied_alpha: f32 = -1,

    pub fn jump(self: *Panel, shown: bool) void {
        const v: f32 = if (shown) 1 else 0;
        self.value = v;
        self.from = v;
        self.target = v;
        self.elapsed = 0;
        self.duration = 0;
        self.since = 10;
        self.apply();
    }

    pub fn opening(self: *const Panel) bool {
        return self.target == 1;
    }

    /// True while the width or anything inside is still moving.
    pub fn moving(self: *const Panel) bool {
        return self.value != self.target or self.since < content_delay_s + content_fade_s + itemTotalMs(64) / 1000;
    }

    pub fn step(self: *Panel, shown: bool, now_ns: i64) void {
        const goal: f32 = if (shown) 1 else 0;
        var dt: f32 = 0;
        if (self.last_ns != 0 and now_ns > self.last_ns) {
            dt = @floatCast(@as(f64, @floatFromInt(now_ns - self.last_ns)) / std.time.ns_per_s);
        }
        self.last_ns = now_ns;
        dt = @min(dt, 0.05);
        if (goal != self.target) {
            // Turn around from wherever it is; a part trip takes part of
            // the time, so a quick re-click feels as fast as the full move.
            self.from = self.value;
            self.target = goal;
            self.elapsed = 0;
            const full: f32 = if (shown) open_s else close_s;
            self.duration = full * @max(0.35, @abs(self.target - self.from));
            self.since = 0;
        }
        if (self.since < 10) self.since += dt;
        if (self.value != self.target) {
            self.elapsed += dt;
            const t = if (self.duration > 0) self.elapsed / self.duration else 1;
            self.value = if (t >= 1) self.target else self.from + (self.target - self.from) * motion.ease(width_ease, t);
        }
        self.apply();
    }

    /// The content's opacity: fades up after a short wait when opening,
    /// and down with the width when closing.
    pub fn contentAlpha(self: *const Panel) f32 {
        if (self.opening()) {
            if (self.duration == 0) return 1;
            const t = (self.since - content_delay_s) / content_fade_s;
            return motion.ease(.power1_out, std.math.clamp(t, 0, 1));
        }
        return motion.ease(.power2_in, std.math.clamp(self.value, 0, 1));
    }

    /// Item `index` (0 = first on screen) of `count` in a list inside the panel.
    pub fn item(self: *const Panel, index: usize, count: usize) Item {
        if (self.opening()) {
            if (self.duration == 0) return .{};
            const ms = self.since * 1000 - item_lead_ms - itemDelayMs(index, count);
            const t = std.math.clamp(ms / item_ms, 0, 1);
            return .{
                .shift = -(1 - motion.ease(.smooth, t)) * item_shift,
                .alpha = motion.ease(.power2_out, t),
            };
        }
        // Closing: every item slips back out together, over the first part
        // of the collapse.
        const t = std.math.clamp(self.since / (close_s * 0.7), 0, 1);
        return .{
            .shift = -motion.ease(.power2_in, t) * item_shift,
            .alpha = 1 - motion.ease(.power1_out, t),
        };
    }

    fn apply(self: *Panel) void {
        if (self.width) |st| {
            const width = @round(std.math.clamp(self.value, 0, 1) * self.full_w * 2) / 2;
            if (width != self.applied) {
                self.applied = width;
                st.set(width);
            }
        }
        if (self.content) |cs| {
            const alpha = @round(self.contentAlpha() * 255) / 255;
            if (alpha != self.applied_alpha) {
                self.applied_alpha = alpha;
                cs.set(.{ .opacity = alpha });
            }
        }
    }
};

/// Delay of item `index` in a list of `count`: 80 ms apart, squeezed so the
/// last one never starts more than `item_spread_max_ms` after the first.
pub fn itemDelayMs(index: usize, count: usize) f32 {
    const n: f32 = @floatFromInt(@max(count, 1));
    const each = @min(item_each_ms, item_spread_max_ms / @max(n - 1, 1));
    return @as(f32, @floatFromInt(@min(index, count))) * each;
}

fn itemTotalMs(count: usize) f32 {
    return item_lead_ms + itemDelayMs(count, count) + item_ms;
}

/// Wraps `panel_el` in a slot whose width animates from 0 to `full_w`.
/// The panel itself is always laid out at its full width (fixed and
/// min width, never shrinking), so its text never wraps to the animated
/// width; the slot only reveals it from the left (`from_left`) or right edge.
/// The panel's opacity follows `Panel.contentAlpha`, so `panel_el` must not
/// have a motion binding of its own.
pub fn slot(a: std.mem.Allocator, panel: *Panel, panel_el: *ui.Element, full_w: f32, from_left: bool, shown: bool) !*ui.Element {
    _ = panel_el.absolute().top(0).bottom(0).w(ui.px(full_w)).minW(ui.px(full_w)).flexShrink(0);
    if (from_left) _ = panel_el.right(0) else _ = panel_el.left(0);
    const s = try ui.div(a);
    _ = s.relative().hFull().flexShrink(0).w(ui.px(0)).children(&.{panel_el});
    const st = try a.create(ui.Store(f32));
    st.* = ui.Store(f32).init(a, if (shown) full_w else 0);
    try ui.widthStore(a, s, st);
    const cs = try a.create(ui.Store(ui.Motion));
    cs.* = ui.Store(ui.Motion).init(a, .{});
    try ui.motionStore(a, panel_el, cs);
    panel.width = st;
    panel.content = cs;
    panel.full_w = full_w;
    panel.jump(shown);
    panel.applied = if (shown) full_w else 0;
    return s;
}

test "items start 80 ms apart, squeezed for long lists" {
    try std.testing.expectEqual(@as(f32, 160), itemDelayMs(2, 3));
    try std.testing.expect(itemDelayMs(59, 60) <= item_spread_max_ms + 0.01);
}
