const std = @import("std");
const motion = @import("../motion.zig");
const app_state = @import("app_state.zig");
const chat_fx = @import("chat_fx.zig");
const fx = @import("fx.zig");
const ui_file = @import("../ui.zig");
const AppState = app_state.AppState;

pub const wheel_step: f32 = 72;
pub const bottom_eps: f32 = 2;

const scroll_cfg = motion.SpringConfig.of(0.3, 0);

pub fn stackHeight(rows_sum: f32, count: usize, gap: f32, pad_top: f32, pad_bottom: f32) f32 {
    const gaps: f32 = if (count > 1) gap * @as(f32, @floatFromInt(count - 1)) else 0;
    return pad_top + rows_sum + gaps + pad_bottom;
}

pub fn maxScroll(content_h: f32, view_h: f32) f32 {
    return @max(0, content_h - view_h);
}

pub fn atBottom(scroll: f32, max: f32) bool {
    return scroll >= max - bottom_eps;
}

pub fn wheeled(scroll: f32, notches: f32, max: f32) f32 {
    return std.math.clamp(scroll - notches * wheel_step, 0, max);
}

const State = struct {
    app: ?*AppState = null,
    target: f32 = 0,
    shown: motion.Spring = motion.Spring.init(0, scroll_cfg),
    pinned: bool = true,
    max: f32 = 0,
};

var st: State = .{};

pub fn init(a: std.mem.Allocator, state: *AppState) !void {
    st = .{ .app = state };
    try fx.custom(a, &st, stepFn);
}

fn measure(state: *AppState) ?f32 {
    const area = state.chat_area orelse return null;
    const ab = area.node.getRect();
    if (ab.h <= 0 or ab.w <= 0) return null;
    var rows_sum: f32 = 0;
    for (state.chat_rows[0..state.chat_count]) |row| rows_sum += row.node.getRect().h;
    const content_h = stackHeight(rows_sum, state.chat_count, ui_file.chat_list_gap, ui_file.chat_list_pad_top, ui_file.chat_list_pad_bottom);
    return maxScroll(content_h, ab.h);
}

fn stepFn(_: *anyopaque, dt: f32, _: i64) bool {
    const state = st.app orelse return false;
    const max = measure(state) orelse return false;
    st.max = max;
    st.target = if (st.pinned) max else @min(st.target, max);
    if (!st.pinned and atBottom(st.target, max)) st.pinned = true;
    st.shown.to(st.target);
    const moving = st.shown.step(dt);
    chat_fx.setScroll(st.shown.value());
    return moving;
}

pub fn onWheel(notches: f32, _: ?*anyopaque) void {
    if (st.max <= 0) return;
    st.target = wheeled(st.target, notches, st.max);
    st.pinned = atBottom(st.target, st.max);
    st.shown.to(st.target);
}

pub fn pin() void {
    st.pinned = true;
}

pub fn dropped(span: f32) void {
    st.target = @max(0, st.target - span);
    st.shown.snap(@max(0, st.shown.value() - span));
}

pub fn reset() void {
    st.pinned = true;
    st.target = 0;
    st.shown.snap(0);
}

test "the content height adds the rows, the gaps between them and both paddings" {
    try std.testing.expectEqual(@as(f32, 100 + 14), stackHeight(0, 0, 8, 100, 14));
    try std.testing.expectEqual(@as(f32, 100 + 50 + 14), stackHeight(50, 1, 8, 100, 14));
    try std.testing.expectEqual(@as(f32, 100 + 120 + 16 + 14), stackHeight(120, 3, 8, 100, 14));
}

test "nothing scrolls while the content fits and the maximum is the overflow" {
    try std.testing.expectEqual(@as(f32, 0), maxScroll(300, 500));
    try std.testing.expectEqual(@as(f32, 200), maxScroll(700, 500));
}

test "the wheel scrolls up and down inside the limits" {
    try std.testing.expectEqual(@as(f32, 200 - wheel_step), wheeled(200, 1, 200));
    try std.testing.expectEqual(@as(f32, 0), wheeled(10, 1, 200));
    try std.testing.expectEqual(@as(f32, 200), wheeled(190, -1, 200));
}

test "only the bottom counts as pinned" {
    try std.testing.expect(atBottom(200, 200));
    try std.testing.expect(atBottom(199, 200));
    try std.testing.expect(!atBottom(150, 200));
    try std.testing.expect(atBottom(0, 0));
}
