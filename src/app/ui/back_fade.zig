const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const fx = @import("fx.zig");
const ui = motor.ui;

pub const cover_color: u32 = 0x031528;
/// Going back to the first screen: the cover rises over the workspace, the
/// screens swap under it, then it clears. Slow enough to read as a fade
/// (it was 0.15 s + 0.24 s, too quick to see).
pub const out_s: f32 = 0.28;
pub const in_s: f32 = 0.42;

pub const Swap = struct {
    f: *const fn (?*anyopaque) void,
    ctx: ?*anyopaque,
};

const State = struct {
    motion: ui.Store(ui.Motion) = undefined,
    mounted: ui.Store(bool) = undefined,
    swap: ?Swap = null,
    t: f32 = 0,
    active: bool = false,
    swapped: bool = false,
    ready: bool = false,
};

var st: State = .{};

pub fn build(a: std.mem.Allocator, swap: Swap) !*ui.Element {
    st.motion = ui.stores(ui.Motion, a, .{ .opacity = 0 });
    st.mounted = ui.stores(bool, a, false);
    st.swap = swap;
    const cover = try ui.div(a);
    _ = cover.absolute().inset(0).wFull().hFull().bg(cover_color);
    try ui.motionStore(a, cover, &st.motion);
    try ui.displayStore(a, cover, &st.mounted, .block, .none);
    try fx.custom(a, &st, stepFn);
    st.ready = true;
    return cover;
}

pub fn active() bool {
    return st.active;
}

pub fn start() bool {
    if (!st.ready or st.active) return false;
    st.active = true;
    st.swapped = false;
    st.t = 0;
    st.motion.set(.{ .opacity = 0 });
    st.mounted.set(true);
    return true;
}

pub fn opacityAt(t: f32) f32 {
    if (t <= out_s) return motion.ease(.power2_in_out, t / out_s);
    return 1 - motion.ease(.smooth, std.math.clamp((t - out_s) / in_s, 0, 1));
}

fn stepFn(_: *anyopaque, dt: f32, _: i64) bool {
    if (!st.active) return false;
    st.t += @min(dt, 0.05);
    if (!st.swapped and st.t >= out_s) {
        st.swapped = true;
        if (st.swap) |s| s.f(s.ctx);
    }
    if (st.t >= out_s + in_s) {
        st.active = false;
        st.motion.set(.{ .opacity = 0 });
        st.mounted.set(false);
        return false;
    }
    st.motion.set(.{ .opacity = @round(opacityAt(st.t) * 255) / 255 });
    return true;
}

test "the cover rises to full, then clears" {
    try std.testing.expectEqual(@as(f32, 0), opacityAt(0));
    try std.testing.expectApproxEqAbs(@as(f32, 1), opacityAt(out_s), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0), opacityAt(out_s + in_s), 0.001);
    try std.testing.expect(opacityAt(out_s * 0.25) < opacityAt(out_s * 0.5));
    try std.testing.expect(opacityAt(out_s * 0.75) > 0.5);
    try std.testing.expect(out_s + in_s >= 0.6);
}
