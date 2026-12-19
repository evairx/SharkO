//! Chat sidebar motion that lives outside the message canvas: the message
//! box joins the Astro-style cascade when the sidebar opens. The messages
//! themselves (pop in, scroll, cascade) are painted by `chat_list.zig`, which
//! reads the same panel through `cascade`.

const std = @import("std");
const motor = @import("motor");
const fx = @import("fx.zig");
const panel_anim = @import("panel_anim.zig");
const ui = motor.ui;

const State = struct {
    footer_store: ui.Store(ui.Motion) = undefined,
    has_footer: bool = false,
    /// The sidebar's open/close motion (top bar), read for the cascade.
    panel: ?*const panel_anim.Panel = null,
    cascading: bool = false,
    /// Messages on screen the canvas reported last frame (the footer comes
    /// after them in the cascade).
    shown: usize = 0,
};

var st: State = .{};

/// The sidebar's panel and its footer (the message box), so both join the
/// cascade when the sidebar opens.
pub fn attachPanel(a: std.mem.Allocator, panel: *const panel_anim.Panel, footer: *ui.Element) !void {
    st.panel = panel;
    st.footer_store = ui.stores(ui.Motion, a, .{});
    try ui.motionStore(a, footer, &st.footer_store);
    st.has_footer = true;
    try fx.custom(a, &st, stepFn);
}

pub const Cascade = struct {
    alpha: f32 = 1,
    shift: f32 = 0,
};

/// Pose of the `k`-th message on screen while the sidebar opens or closes.
pub fn cascade(k: usize, count: usize) Cascade {
    const p = st.panel orelse return .{};
    if (!p.moving()) return .{};
    const it = p.item(k, count + 1);
    return .{ .alpha = it.alpha, .shift = -p.item(0, 1).shift };
}

/// The canvas tells how many messages it showed, for the footer's turn.
pub fn reportShown(n: usize) void {
    st.shown = n;
}

fn stepFn(_: *anyopaque, _: f32, _: i64) bool {
    const moving = if (st.panel) |p| p.moving() else false;
    if (!moving and !st.cascading) return false;
    if (st.has_footer) {
        const count = st.shown + 1;
        const it = if (moving) st.panel.?.item(count - 1, count) else panel_anim.Item{};
        st.footer_store.set(.{ .opacity = it.alpha });
    }
    st.cascading = moving;
    return true;
}
