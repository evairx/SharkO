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
    slot: ?*ui.Element = null,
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

    fn apply(self: *Panel) void {
        const el = self.slot orelse return;
        const width = @round(self.value * self.full_w * 2) / 2;
        if (width == self.applied) return;
        const was_hidden = !(self.applied > 0);
        self.applied = width;
        _ = el.setBaseStyle(.{ .width = ui.px(width) }) catch {};
        if (width > 0) {
            if (was_hidden) _ = el.setBaseStyle(.{ .display = .flex }) catch {};
        } else {
            _ = el.setBaseStyle(.{ .display = .none }) catch {};
        }
    }
};

/// Wraps `panel_el` (fixed `full_w` wide) in a slot that clips nothing but
/// lets the panel slide in from the left (`from_left`) or right edge.
pub fn slot(a: std.mem.Allocator, panel: *Panel, panel_el: *ui.Element, full_w: f32, from_left: bool, shown: bool) !*ui.Element {
    _ = panel_el.absolute().top(0).bottom(0).w(ui.px(full_w));
    if (from_left) _ = panel_el.right(0) else _ = panel_el.left(0);
    const s = try ui.div(a);
    _ = s.relative().hFull().flexShrink(0).w(ui.px(0)).children(&.{panel_el});
    panel.slot = s;
    panel.full_w = full_w;
    panel.jump(shown);
    panel.apply();
    return s;
}
