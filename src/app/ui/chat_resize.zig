const std = @import("std");
const motor = @import("motor");
const panel_anim = @import("panel_anim.zig");
const topbar = @import("topbar.zig");
const fx = @import("fx.zig");
const ui = motor.ui;
const gpu = motor.renderer;

pub const default_w: f32 = 360;
pub const min_w: f32 = 300;
pub const max_w: f32 = 560;
pub const max_share: f32 = 0.5;
pub const close_pull: f32 = 90;
pub const handle_w: f32 = 8;

const State = struct {
    bar: ?*topbar.TopBar = null,
    body: ?*ui.Element = null,
    handle: ?*ui.Element = null,
    start_x: f32 = 0,
    start_w: f32 = default_w,
    dragging: bool = false,
    restore: ?f32 = null,
};

var st: State = .{};

pub const Step = union(enum) { width: f32, close };

pub fn widthFor(start_w: f32, start_x: f32, x: f32, room: f32) Step {
    const raw = start_w + (start_x - x);
    if (raw < min_w - close_pull) return .close;
    const hi = @max(min_w, @min(max_w, room * max_share));
    return .{ .width = @round(std.math.clamp(raw, min_w, hi)) };
}

pub fn build(a: std.mem.Allocator, bar: *topbar.TopBar, body: *ui.Element) !*ui.Element {
    st.bar = bar;
    st.body = body;
    const handle = try ui.div(a);
    _ = handle.absolute().left(0).top(0).bottom(0).w(ui.px(handle_w))
        .cursorAt(cursorAt, null)
        .textSink(.{ .on_input = onInput, .on_pointer = onPointer, .on_wheel = onWheel, .on_focus = onFocus, .ctx = null });
    st.handle = handle;
    try fx.custom(a, &st, stepFn);
    return handle;
}

fn stepFn(_: *anyopaque, _: f32, _: i64) bool {
    const w = st.restore orelse return false;
    const bar = st.bar orelse return false;
    if (bar.chat_shown.get() or bar.chat_panel.moving()) return false;
    st.restore = null;
    bar.chat_panel.setWidth(w);
    return false;
}

fn cursorAt(_: f32, _: f32, _: ?*anyopaque) gpu.Cursor {
    return .ew_resize;
}

fn onInput(_: motor.window.InputEvent, _: ?*anyopaque) void {}

fn onWheel(_: f32, _: ?*anyopaque) void {}

fn onFocus(_: bool, _: ?*anyopaque) void {}

fn onPointer(kind: ui.TextPointerKind, x: f32, _: f32, _: bool, _: u8, _: ?*anyopaque) void {
    const bar = st.bar orelse return;
    const handle = st.handle orelse return;
    const gx = handle.node.getRect().x + x;
    switch (kind) {
        .down => {
            st.dragging = true;
            st.start_x = gx;
            st.start_w = bar.chat_panel.full_w;
        },
        .drag => {
            if (!st.dragging) return;
            const room = if (st.body) |b| b.node.getRect().w else 1366;
            switch (widthFor(st.start_w, st.start_x, gx, room)) {
                .width => |w| bar.chat_panel.setWidth(w),
                .close => {
                    st.dragging = false;
                    st.restore = st.start_w;
                    bar.showChat(false);
                },
            }
        },
        .up => st.dragging = false,
    }
}

test "dragging the chat edge resizes it within limits and closes it when pulled far right" {
    try std.testing.expectEqual(Step{ .width = 400 }, widthFor(360, 1000, 960, 1366));
    try std.testing.expectEqual(Step{ .width = min_w }, widthFor(360, 1000, 1100, 1366));
    try std.testing.expectEqual(Step.close, widthFor(360, 1000, 1000 + 360 - min_w + close_pull + 1, 1366));
    try std.testing.expectEqual(Step{ .width = 1366 * max_share }, widthFor(360, 1000, 500, 1366));
    try std.testing.expectEqual(Step{ .width = max_w }, widthFor(360, 1000, 100, 2560));
}
