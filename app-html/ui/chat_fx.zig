//! Chat sidebar motion: a new bubble pops in (fades, rises and grows with a
//! soft overshoot) and, when the oldest message leaves to make room, the
//! whole list glides up into place instead of jumping by a row.
//!
//! The list keeps fixed slots (`chat_slots`); messages shift down a slot when
//! the oldest one is dropped, so the layout jumps by that row's height. We
//! cancel the jump with a translate on the list (moveTo, no relayout) and
//! spring it back to 0.

const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const fx = @import("fx.zig");
const ui = motor.ui;

const max_rows = 32;

const pop_cfg = motion.SpringConfig.of(0.42, 0.28);
const flow_cfg = motion.SpringConfig.of(0.38, 0);

const State = struct {
    list: ?*ui.Element = null,
    list_store: ui.Store(ui.Motion) = undefined,
    offset: motion.Spring = motion.Spring.init(0, flow_cfg),
    rows: [max_rows]ui.Store(ui.Motion) = undefined,
    pop: motion.SpringN(max_rows) = undefined,
    n: usize = 0,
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
    }
    st.ready = true;
    try fx.custom(a, &st, stepFn);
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

/// The oldest row (`height` px plus the list gap) just left the top:
/// start the list that far down and glide it up.
pub fn shiftUp(height: f32) void {
    if (!st.ready or height <= 0) return;
    const v = st.offset.velocity();
    st.offset.snap(st.offset.value() + height);
    st.offset.kick(v);
    st.offset.to(0);
    st.list_store.set(.{ .move = true, .x = 0, .y = @round(st.offset.value() * 2) / 2 });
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
    if (st.pop.active) {
        _ = st.pop.step(dt);
        for (0..st.n) |i| st.rows[i].set(rowPose(st.pop.value[i]));
        moving = true;
    }
    if (st.offset.active()) {
        _ = st.offset.step(dt);
        st.list_store.set(.{ .move = true, .x = 0, .y = @round(st.offset.value() * 2) / 2 });
        moving = true;
    }
    return moving;
}
