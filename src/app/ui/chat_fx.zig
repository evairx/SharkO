//! Chat sidebar motion: a new bubble pops in (fades, rises and grows with a
//! soft overshoot) and the list is scrolled by translating it up (moveTo, no
//! relayout) by the offset `chat_scroll.zig` computes each frame.

const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const fx = @import("fx.zig");
const panel_anim = @import("panel_anim.zig");
const ui_file = @import("../ui.zig");
const ui = motor.ui;

const max_rows = ui_file.chat_slots;

const pop_cfg = motion.SpringConfig.of(0.42, 0.28);

const State = struct {
    list: ?*ui.Element = null,
    list_store: ui.Store(ui.Motion) = undefined,
    rows: [max_rows]ui.Store(ui.Motion) = undefined,
    pop: motion.SpringN(max_rows) = undefined,
    n: usize = 0,
    row_els: [max_rows]*ui.Element = undefined,
    footer_store: ui.Store(ui.Motion) = undefined,
    has_footer: bool = false,
    /// The sidebar's open/close motion (top bar), read for the cascade.
    panel: ?*const panel_anim.Panel = null,
    /// The cascade wrote poses last frame (so the rest pose is written once).
    cascading: bool = false,
    list_x: f32 = 0,
    list_y: f32 = 0,
    scroll_y: f32 = 0,
    ready: bool = false,
};

var st: State = .{};

/// Hooks the chat rows and list. `rows` are the slot rows, top to bottom;
/// `list` is the absolutely placed column holding them.
pub fn init(a: std.mem.Allocator, list: *ui.Element, rows: []const *ui.Element) !void {
    st.n = @min(rows.len, max_rows);
    st.list = list;
    st.list_store = ui.stores(ui.Motion, a, .{ .move = true });
    try ui.motionStore(a, list, &st.list_store);
    st.pop = motion.SpringN(max_rows).init(@splat(1), pop_cfg);
    for (rows[0..st.n], 0..) |row, i| {
        st.rows[i] = ui.stores(ui.Motion, a, .{});
        try ui.motionStore(a, row, &st.rows[i]);
        st.row_els[i] = row;
    }
    st.ready = true;
    try fx.custom(a, &st, stepFn);
}

/// The sidebar's panel and its footer (the message box), so both join the
/// Astro-style cascade when the sidebar opens.
pub fn attachPanel(a: std.mem.Allocator, panel: *const panel_anim.Panel, footer: *ui.Element) !void {
    st.panel = panel;
    st.footer_store = ui.stores(ui.Motion, a, .{});
    try ui.motionStore(a, footer, &st.footer_store);
    st.has_footer = true;
}

/// A message just appeared in slot `index`: pop it in.
pub fn popIn(index: usize) void {
    if (!st.ready or index >= st.n) return;
    st.pop.value[index] = 0;
    st.pop.velocity[index] = 0;
    st.pop.target[index] = 1;
    st.pop.active = true;
    // Shown at its first pose right away, so it never flashes at full size.
    st.rows[index].set(rowPose(0));
}

/// How far the list is scrolled up, in px (0 shows its top).
pub fn setScroll(y: f32) void {
    st.scroll_y = y;
}

fn rowPose(p: f32) ui.Motion {
    const t = std.math.clamp(p, 0, 1.2);
    return .{
        .opacity = std.math.clamp(motion.ease(.power2_out, std.math.clamp(p * 1.4, 0, 1)), 0, 1),
        .scale = 0.9 + 0.1 * t,
    };
}

fn stepFn(_: *anyopaque, dt: f32, _: i64) bool {
    var moving = false;
    const cascade = if (st.panel) |p| p.moving() else false;
    if (st.pop.active) {
        _ = st.pop.step(dt);
        moving = true;
    }
    if (st.pop.active or cascade or st.cascading) {
        // Rows on screen fade in one after another from the top as the
        // sidebar opens (panel_anim's items), on top of any pop.
        var shown: usize = 0;
        for (0..st.n) |i| {
            if (st.row_els[i].node.getRect().h > 0) shown += 1;
        }
        const count = shown + 1;
        var k: usize = 0;
        for (0..st.n) |i| {
            var pose = rowPose(st.pop.value[i]);
            if (cascade and st.row_els[i].node.getRect().h > 0) {
                pose.opacity *= st.panel.?.item(k, count).alpha;
                k += 1;
            }
            st.rows[i].set(pose);
        }
        if (st.has_footer) {
            const it = if (cascade) st.panel.?.item(count - 1, count) else panel_anim.Item{};
            st.footer_store.set(.{ .opacity = it.alpha });
        }
        st.cascading = cascade;
        moving = true;
    }
    const slide_x: f32 = if (cascade) -st.panel.?.item(0, 1).shift else 0;
    const slide_y = -st.scroll_y;
    if (cascade or st.list_x != slide_x or st.list_y != slide_y) {
        st.list_x = slide_x;
        st.list_y = slide_y;
        st.list_store.set(.{ .move = true, .x = @round(slide_x * 2) / 2, .y = @round(slide_y * 2) / 2 });
        moving = true;
    }
    return moving;
}
