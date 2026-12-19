//! The chat's scroll, with the reading contract of the Codex app: the list
//! follows the newest message (the reply being written, the message just
//! sent) until the reader scrolls up; from then on new text arrives below
//! without moving what they are reading, and a "back to the newest" button
//! shows (with a dot when something new arrived meanwhile). Scrolling back
//! to the bottom, pressing that button or sending a message follows again.
//! It works for every agent: it only reads the canvas's content height.

const std = @import("std");
const motion = @import("../motion.zig");
const app_state = @import("app_state.zig");
const fx = @import("fx.zig");
const AppState = app_state.AppState;

pub const wheel_step: f32 = 72;
pub const bottom_eps: f32 = 2;
/// How far above the bottom the view must be before the button shows.
pub const jump_after: f32 = 48;

/// Chasing the reply while it streams: quick enough that the newest line is
/// never left below the edge, critically damped so it glides, never bounces.
const follow_cfg = motion.SpringConfig.of(0.26, 0);
/// The reader's own moves (wheel, the button): a touch longer and softer.
const reader_cfg = motion.SpringConfig.of(0.34, 0);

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

/// Following the newest message, or reading at a fixed place.
pub const Follow = struct {
    following: bool = true,
    /// Something new arrived below while the reader was up.
    unseen: bool = false,
    /// Where the list is heading (px from the top of the content).
    target: f32 = 0,
    /// The content's overflow at the last update.
    max: f32 = 0,
    shown: motion.Spring = motion.Spring.init(0, follow_cfg),

    /// Once per frame with the overflow the canvas measured. Returns true
    /// while the list moves.
    pub fn update(self: *Follow, max: f32, dt: f32) bool {
        if (!self.following and max > self.max + 0.5) self.unseen = true;
        self.max = max;
        if (self.following) {
            self.target = max;
        } else {
            // Content only grows below the reader, so their offset from the
            // top keeps the same text in view; it only moves if the content
            // shrank under them (undo, a shorter regenerated reply).
            self.target = @min(self.target, max);
            if (atBottom(self.target, max)) self.follow();
        }
        if (self.shown.value() > max) self.shown.snap(max);
        self.shown.to(self.target);
        return self.shown.step(dt);
    }

    /// A wheel turn (positive = up). Up always hands the list to the reader,
    /// even mid-reply; down to the bottom gives it back to the newest message.
    pub fn wheel(self: *Follow, notches: f32) void {
        if (self.max <= 0 or notches == 0) return;
        if (notches > 0) {
            // Start from what is on screen, so a turn during a quick follow
            // never jumps down first.
            const base = if (self.following) @min(self.target, self.shown.value()) else self.target;
            self.following = false;
            self.shown.setConfig(reader_cfg);
            self.target = wheeled(base, notches, self.max);
        } else {
            if (self.following) return;
            self.target = wheeled(self.target, notches, self.max);
            if (atBottom(self.target, self.max)) self.follow();
        }
        self.shown.to(self.target);
    }

    /// Back to the newest message (the button, a message sent).
    pub fn jumpToLatest(self: *Follow) void {
        self.follow();
        self.target = self.max;
        self.shown.to(self.target);
    }

    fn follow(self: *Follow) void {
        if (!self.following) self.shown.setConfig(follow_cfg);
        self.following = true;
        self.unseen = false;
    }

    /// The "back to the newest" button is wanted.
    pub fn showsJump(self: *const Follow) bool {
        return !self.following and self.max - self.shown.value() > jump_after;
    }

    /// Messages were removed from the top: keep the same text in view.
    pub fn dropped(self: *Follow, span: f32) void {
        self.target = @max(0, self.target - span);
        self.shown.snap(@max(0, self.shown.value() - span));
    }

    pub fn reset(self: *Follow) void {
        self.* = .{};
    }
};

const State = struct {
    app: ?*AppState = null,
    follow: Follow = .{},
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
    return maxScroll(state.chat_view.content_h, ab.h);
}

fn stepFn(_: *anyopaque, dt: f32, _: i64) bool {
    const state = st.app orelse return false;
    const max = measure(state) orelse return false;
    return st.follow.update(max, dt);
}

pub fn onWheel(notches: f32, _: ?*anyopaque) void {
    st.follow.wheel(notches);
}

/// How far the messages are scrolled up, in px (0 shows their top).
pub fn offset() f32 {
    return st.follow.shown.value();
}

/// A message was sent: follow it and the reply that comes after it.
pub fn pin() void {
    st.follow.jumpToLatest();
}

pub fn jumpToLatest() void {
    st.follow.jumpToLatest();
}

pub fn showsJump() bool {
    return st.follow.showsJump();
}

pub fn unseen() bool {
    return st.follow.unseen;
}

pub fn dropped(span: f32) void {
    st.follow.dropped(span);
}

pub fn reset() void {
    st.follow.reset();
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

fn settle(f: *Follow, max: f32) void {
    var i: usize = 0;
    while (i < 240) : (i += 1) _ = f.update(max, 1.0 / 60.0);
}

test "a streaming reply is followed down smoothly to its last line" {
    var f = Follow{};
    var max: f32 = 0;
    var i: usize = 0;
    var last: f32 = 0;
    // A line every 6 frames for two seconds.
    while (i < 120) : (i += 1) {
        if (i % 6 == 0) max += 22;
        _ = f.update(max, 1.0 / 60.0);
        try std.testing.expect(f.shown.value() >= last - 0.001);
        try std.testing.expect(f.shown.value() <= max + 0.001);
        last = f.shown.value();
    }
    try std.testing.expect(max - f.shown.value() < 22);
    settle(&f, max);
    try std.testing.expectApproxEqAbs(max, f.shown.value(), 0.5);
    try std.testing.expect(f.following and !f.showsJump());
}

test "scrolling up mid-reply keeps the reader's text still while the reply grows" {
    var f = Follow{};
    settle(&f, 600);
    f.wheel(2);
    try std.testing.expect(!f.following);
    settle(&f, 600);
    const read_at = f.shown.value();
    try std.testing.expectApproxEqAbs(600 - 2 * wheel_step, read_at, 0.5);
    var max: f32 = 600;
    var i: usize = 0;
    while (i < 30) : (i += 1) {
        max += 22;
        _ = f.update(max, 1.0 / 60.0);
    }
    try std.testing.expectApproxEqAbs(read_at, f.shown.value(), 0.5);
    try std.testing.expect(f.unseen and f.showsJump());
}

test "a wheel turn up during a fast follow starts from what is on screen" {
    var f = Follow{};
    settle(&f, 100);
    _ = f.update(1000, 1.0 / 60.0);
    const on_screen = f.shown.value();
    f.wheel(1);
    try std.testing.expect(f.target <= on_screen);
    try std.testing.expect(!f.following);
}

test "scrolling back to the bottom follows again and clears the dot" {
    var f = Follow{};
    settle(&f, 600);
    f.wheel(1);
    settle(&f, 700);
    try std.testing.expect(f.unseen);
    f.wheel(-1);
    try std.testing.expect(!f.following and f.unseen);
    f.wheel(-2);
    try std.testing.expect(f.following and !f.unseen);
    settle(&f, 760);
    try std.testing.expectApproxEqAbs(@as(f32, 760), f.shown.value(), 0.5);
}

test "the button and a sent message go back to the newest" {
    var f = Follow{};
    settle(&f, 900);
    f.wheel(5);
    settle(&f, 900);
    try std.testing.expect(f.showsJump());
    f.jumpToLatest();
    settle(&f, 940);
    try std.testing.expect(f.following and !f.showsJump());
    try std.testing.expectApproxEqAbs(@as(f32, 940), f.shown.value(), 0.5);
}

test "wheel down while following and content that fits change nothing" {
    var f = Follow{};
    settle(&f, 300);
    f.wheel(-3);
    try std.testing.expect(f.following);
    var g = Follow{};
    settle(&g, 0);
    g.wheel(2);
    try std.testing.expect(g.following);
    try std.testing.expectEqual(@as(f32, 0), g.shown.value());
}

test "content that shrinks under the reader brings the list back to the bottom" {
    var f = Follow{};
    settle(&f, 800);
    f.wheel(1);
    settle(&f, 800);
    settle(&f, 300);
    try std.testing.expect(f.following);
    try std.testing.expectApproxEqAbs(@as(f32, 300), f.shown.value(), 0.5);
}
