const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;

/// Shared open/close motion for the side panels (slide strip, chat sidebar).
/// Swap `curve` (or `duration_s`) to change how every panel moves.
pub const duration_s: f32 = 0.34;

pub fn curve(t: f32) f32 {
    const u = 1 - std.math.clamp(t, 0, 1);
    return 1 - u * u * u;
}

/// A panel slot whose width goes from 0 (hidden) to `full_w` (shown).
/// The tween restarts from the current value whenever the target flips,
/// so reversing mid-way never jumps.
pub const Panel = struct {
    width: ?*ui.Store(f32) = null,
    full_w: f32 = 0,
    value: f32 = 0,
    from: f32 = 0,
    target: f32 = 0,
    elapsed: f32 = 0,
    last_ns: i64 = 0,
    applied: f32 = -1,

    pub fn jump(self: *Panel, shown: bool) void {
        const v: f32 = if (shown) 1 else 0;
        self.value = v;
        self.from = v;
        self.target = v;
        self.elapsed = duration_s;
        self.apply();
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
            self.from = self.value;
            self.target = goal;
            self.elapsed = 0;
        }
        if (self.value != self.target) {
            self.elapsed += dt;
            const t = self.elapsed / duration_s;
            self.value = if (t >= 1) self.target else self.from + (self.target - self.from) * curve(t);
        }
        self.apply();
    }

    /// Publishes the current width through a store binding, so the UI
    /// marks the slot's layout dirty and relayouts on the very next frame.
    /// (Setting the style directly skipped that, so the width only moved
    /// when some other input happened to trigger a layout.)
    fn apply(self: *Panel) void {
        const st = self.width orelse return;
        const width = @round(self.value * self.full_w * 2) / 2;
        if (width == self.applied) return;
        self.applied = width;
        st.set(width);
    }
};

/// Wraps `panel_el` in a slot whose width animates from 0 to `full_w`.
/// The panel itself is always laid out at its full width (fixed and
/// min width, never shrinking), so its text never wraps to the animated
/// width; the slot only reveals it from the left (`from_left`) or right edge.
pub fn slot(a: std.mem.Allocator, panel: *Panel, panel_el: *ui.Element, full_w: f32, from_left: bool, shown: bool) !*ui.Element {
    _ = panel_el.absolute().top(0).bottom(0).w(ui.px(full_w)).minW(ui.px(full_w)).flexShrink(0);
    if (from_left) _ = panel_el.right(0) else _ = panel_el.left(0);
    const s = try ui.div(a);
    _ = s.relative().hFull().flexShrink(0).w(ui.px(0)).children(&.{panel_el});
    const st = try a.create(ui.Store(f32));
    st.* = ui.Store(f32).init(a, if (shown) full_w else 0);
    try ui.widthStore(a, s, st);
    panel.width = st;
    panel.full_w = full_w;
    panel.jump(shown);
    panel.applied = if (shown) full_w else 0;
    return s;
}
