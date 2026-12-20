//! Shared open/close motion for the side panels (slide strip, chat sidebar),
//! ported from the cart drawer of the user's store (Preact `CartDesktop`):
//!
//! - One progress drives the panel: it slides in from off screen, by its own
//!   width, over 450 ms on cubic-bezier(0.25, 0.8, 0.35, 1) (quick start,
//!   long soft landing), the same curve both ways.
//! - Its opacity follows the same goal but on its own clock: linear over
//!   450 ms, starting at once when opening and 120 ms late when closing, so
//!   on close the panel starts leaving before it fades.
//! - `look = .card` adds the rest of the drawer: a card inset 20 px from the
//!   window edges with 20 px corners, over a black 60% dim that fades in
//!   300 ms and closes the panel when clicked. `.docked` (current) keeps the
//!   full-height panel that pushes the slide aside.
//!
//! A click mid-way turns the motion around from where it is (like CSS
//! transitions do), and a part trip takes part of the time.
//! Every number lives here so the feel can be tuned in one place.

const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const ui = motor.ui;

pub const Look = enum { docked, card };
/// One switch for the store's look: floating rounded card over a dim.
pub const look: Look = .docked;

pub const slide_s: f32 = 0.45;
pub const slide_curve = motion.Bezier.init(0.25, 0.8, 0.35, 1);
pub const fade_s: f32 = 0.45;
pub const fade_close_delay_s: f32 = 0.12;

pub const dim_s: f32 = 0.3;
pub const dim_alpha: f32 = 0.6;
pub const card_inset: f32 = 20;
pub const card_radius: f32 = 20;

// Items inside (chat messages, slide thumbnails) arrive one after another
// while the panel lands, and slip back out together when it leaves.
pub const item_lead_ms: f32 = 90;
pub const item_each_ms: f32 = 60;
/// The last item starts at most this long after the first.
pub const item_spread_max_ms: f32 = 260;
pub const item_ms: f32 = 380;
/// How far an item travels while it fades in (px, toward its resting place).
pub const item_shift: f32 = 18;

/// An item's offset (along the opening direction, negative = still behind)
/// and opacity.
pub const Item = struct { shift: f32 = 0, alpha: f32 = 1 };

/// A value going from `from` to `to` over `dur` seconds after `delay`,
/// shaped by `shape` (null = linear).
const Track = struct {
    value: f32 = 0,
    from: f32 = 0,
    to: f32 = 0,
    t: f32 = 0,
    dur: f32 = 0,
    delay: f32 = 0,
    shape: ?motion.Bezier = null,

    fn set(self: *Track, v: f32) void {
        const shape = self.shape;
        self.* = .{ .value = v, .from = v, .to = v, .shape = shape };
    }

    /// Heads for `to` from wherever it is; a part trip takes part of
    /// `full_s` (CSS's reversing shortening).
    fn go(self: *Track, to: f32, full_s: f32, delay: f32) void {
        self.from = self.value;
        self.to = to;
        self.t = 0;
        self.dur = full_s * @max(0.3, @abs(to - self.value));
        self.delay = delay;
    }

    fn step(self: *Track, dt: f32) void {
        if (self.value == self.to) return;
        self.t += dt;
        const run = self.t - self.delay;
        if (run <= 0) return;
        const p = if (self.dur > 0) run / self.dur else 1;
        if (p >= 1) {
            self.value = self.to;
            return;
        }
        const k = if (self.shape) |b| b.at(p) else p;
        self.value = self.from + (self.to - self.from) * k;
    }

    fn busy(self: *const Track) bool {
        return self.value != self.to;
    }
};

pub const Panel = struct {
    /// Docked: the slot's width. Card: the sliding frame's width.
    width: ?*ui.Store(f32) = null,
    /// Docked: the width the panel shows (the slot's width unless capped).
    reach_width: ?*ui.Store(f32) = null,
    /// Docked: the most room the panel takes from the layout. A panel wider
    /// than this lies over what is beside it (the chat pulled to the whole
    /// window floats over the slide, which keeps its place behind it).
    layout_cap: ?f32 = null,
    /// Opens and closes with a fade alone, in place (the chat at the whole
    /// window: developer, 2026-12-20), not sliding in from the edge.
    fade_only: bool = false,
    applied_room: f32 = -1,
    panel_width: ?*ui.Store(f32) = null,
    content: ?*ui.Store(ui.Motion) = null,
    dim: ?*ui.Store(ui.Motion) = null,
    mounted: ?*ui.Store(bool) = null,
    full_w: f32 = 0,
    /// How far in the panel is, 0..1.
    slide: Track = .{ .shape = slide_curve },
    alpha: Track = .{},
    shade: Track = .{},
    goal: f32 = 0,
    /// Seconds since the panel last started opening or closing.
    since: f32 = 10,
    instant: bool = true,
    last_ns: i64 = 0,
    applied: f32 = -1,
    applied_alpha: f32 = -1,
    applied_dim: f32 = -1,

    pub fn jump(self: *Panel, shown: bool) void {
        const v: f32 = if (shown) 1 else 0;
        self.slide.set(v);
        self.alpha.set(v);
        self.shade.set(v);
        self.goal = v;
        self.since = 10;
        self.instant = true;
        self.apply();
    }

    pub fn setWidth(self: *Panel, w: f32) void {
        if (w == self.full_w) return;
        self.full_w = w;
        if (self.panel_width) |pw| pw.set(w);
        self.apply();
    }

    /// Caps the room the docked panel takes from the layout (null: all of
    /// its width). Past the cap the panel lies over its neighbour.
    pub fn setLayoutCap(self: *Panel, cap: ?f32) void {
        if (std.meta.eql(cap, self.layout_cap)) return;
        self.layout_cap = cap;
        self.applied = -1;
        self.apply();
    }

    pub fn opening(self: *const Panel) bool {
        return self.goal == 1;
    }

    /// True while the panel or anything inside is still moving.
    pub fn moving(self: *const Panel) bool {
        return self.slide.busy() or self.alpha.busy() or self.shade.busy() or
            self.since < (item_lead_ms + item_spread_max_ms + item_ms) / 1000;
    }

    pub fn step(self: *Panel, shown: bool, now_ns: i64) void {
        const goal: f32 = if (shown) 1 else 0;
        var dt: f32 = 0;
        if (self.last_ns != 0 and now_ns > self.last_ns) {
            dt = @floatCast(@as(f64, @floatFromInt(now_ns - self.last_ns)) / std.time.ns_per_s);
        }
        self.last_ns = now_ns;
        dt = @min(dt, 0.05);
        if (goal != self.goal) {
            self.goal = goal;
            // Fading only: the slide is already where it ends.
            if (self.fade_only) self.slide.set(goal) else self.slide.go(goal, slide_s, 0);
            self.alpha.go(goal, fade_s, if (shown) 0 else fade_close_delay_s);
            self.shade.go(goal, dim_s, 0);
            self.since = 0;
            self.instant = false;
        }
        if (self.since < 10) self.since += dt;
        self.slide.step(dt);
        self.alpha.step(dt);
        self.shade.step(dt);
        self.apply();
    }

    /// The panel's opacity (linear, on its own clock).
    pub fn contentAlpha(self: *const Panel) f32 {
        return std.math.clamp(self.alpha.value, 0, 1);
    }

    /// Item `index` (0 = first on screen) of `count` in a list inside the panel.
    pub fn item(self: *const Panel, index: usize, count: usize) Item {
        if (self.instant) return .{};
        if (self.opening()) {
            const ms = self.since * 1000 - item_lead_ms - itemDelayMs(index, count);
            const t = std.math.clamp(ms / item_ms, 0, 1);
            return .{
                .shift = -(1 - motion.ease(.smooth, t)) * item_shift,
                .alpha = motion.ease(.power2_out, t),
            };
        }
        const t = std.math.clamp(self.since / (slide_s * 0.6), 0, 1);
        return .{
            .shift = -motion.ease(.power2_in, t) * item_shift,
            .alpha = 1 - motion.ease(.power1_out, t),
        };
    }

    fn apply(self: *Panel) void {
        // Fading in place, the panel keeps its whole width while it shows.
        const open = if (self.fade_only)
            @as(f32, if (self.goal == 1 or self.alpha.value > 0) 1 else 0)
        else
            std.math.clamp(self.slide.value, 0, 1);
        // Fading in place, the room it takes from the layout changes only
        // while what is under it is hidden: given up the moment it starts
        // to fade out (the slide is still faded then), taken once it has
        // fully faded in (the slide has faded away by then). So the slide
        // never jumps in size while it can be seen.
        const room_open = if (self.fade_only)
            @as(f32, if (self.goal == 1 and self.alpha.value >= 0.98) 1 else 0)
        else
            open;
        if (self.width) |st| {
            const reach = self.full_w + if (look == .card) 2 * card_inset else 0;
            const width = @round(open * reach * 2) / 2;
            const room = layoutWidth(@round(room_open * reach * 2) / 2, self.layout_cap);
            if (width != self.applied or room != self.applied_room) {
                self.applied = width;
                self.applied_room = room;
                st.set(room);
                if (self.reach_width) |rw| rw.set(width);
            }
        }
        if (self.content) |cs| {
            const a = @round(self.contentAlpha() * 255) / 255;
            if (a != self.applied_alpha) {
                self.applied_alpha = a;
                cs.set(.{ .opacity = a });
            }
        }
        if (self.dim) |ds| {
            const d = @round(std.math.clamp(self.shade.value, 0, 1) * dim_alpha * 255) / 255;
            if (d != self.applied_dim) {
                self.applied_dim = d;
                ds.set(.{ .opacity = d });
            }
        }
        if (self.mounted) |m| m.set(open > 0 or self.alpha.value > 0 or self.shade.value > 0);
    }
};

/// The room a docked panel `width` wide takes from the layout under `cap`.
pub fn layoutWidth(width: f32, cap: ?f32) f32 {
    const c = cap orelse return width;
    return @min(width, @max(c, 0));
}

/// Delay of item `index` in a list of `count`, squeezed so the last one
/// never starts more than `item_spread_max_ms` after the first.
pub fn itemDelayMs(index: usize, count: usize) f32 {
    const n: f32 = @floatFromInt(@max(count, 1));
    const each = @min(item_each_ms, item_spread_max_ms / @max(n - 1, 1));
    return @as(f32, @floatFromInt(@min(index, count))) * each;
}

pub const Close = struct {
    f: *const fn (?*anyopaque) void,
    ctx: ?*anyopaque,
};

/// Builds the panel's place in the layout. `panel_el` is always laid out at
/// its full width (fixed and min width), so its text never wraps to an
/// animated width; it is pinned to the inner edge of a frame whose width
/// animates, which slides it in from the left (`from_left`) or right edge.
/// The panel's opacity follows `Panel.contentAlpha`, so `panel_el` must not
/// have a motion binding of its own. `close` runs when the dim is clicked
/// (card look only). The parent must be `relative()` for the card look.
pub fn slot(a: std.mem.Allocator, panel: *Panel, panel_el: *ui.Element, full_w: f32, from_left: bool, shown: bool, close: Close) !*ui.Element {
    _ = panel_el.absolute().w(ui.px(full_w)).flexShrink(0);
    const inset: f32 = if (look == .card) card_inset else 0;
    _ = panel_el.top(inset).bottom(inset);
    if (from_left) _ = panel_el.right(inset) else _ = panel_el.left(inset);
    if (look == .card) _ = panel_el.rounded(card_radius);

    const frame = try ui.div(a);
    const width = try a.create(ui.Store(f32));
    width.* = ui.Store(f32).init(a, 0);
    const content = try a.create(ui.Store(ui.Motion));
    content.* = ui.Store(ui.Motion).init(a, .{});
    try ui.motionStore(a, panel_el, content);
    const panel_width = try a.create(ui.Store(f32));
    panel_width.* = ui.Store(f32).init(a, full_w);
    try ui.widthStore(a, panel_el, panel_width);
    panel.panel_width = panel_width;
    panel.width = width;
    panel.content = content;
    panel.full_w = full_w;

    switch (look) {
        .docked => {
            // The frame is the panel's room in the layout; `reach` is as
            // wide as the panel shows, pinned to the window's edge, so a
            // capped frame lets the panel lie over its neighbour.
            const reach = try ui.div(a);
            _ = reach.absolute().top(0).bottom(0).w(ui.px(0)).children(&.{panel_el});
            if (from_left) _ = reach.left(0) else _ = reach.right(0);
            const reach_width = try a.create(ui.Store(f32));
            reach_width.* = ui.Store(f32).init(a, 0);
            try ui.widthStore(a, reach, reach_width);
            panel.reach_width = reach_width;
            _ = frame.relative().hFull().flexShrink(0).w(ui.px(0)).children(&.{reach});
            try ui.widthStore(a, frame, width);
            panel.jump(shown);
            return frame;
        },
        .card => {
            // Over the content, not beside it: a dim the size of the parent
            // and a frame along one edge that the card slides in with.
            _ = frame.absolute().top(0).bottom(0).w(ui.px(0)).children(&.{panel_el});
            if (from_left) _ = frame.left(0) else _ = frame.right(0);
            try ui.widthStore(a, frame, width);
            const dim = try ui.div(a);
            _ = dim.absolute().inset(0).bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 })
                .on_click_fn(close.f, close.ctx).cursorArrow();
            const dim_store = try a.create(ui.Store(ui.Motion));
            dim_store.* = ui.Store(ui.Motion).init(a, .{ .opacity = 0 });
            try ui.motionStore(a, dim, dim_store);
            const layer = try ui.div(a);
            _ = layer.absolute().inset(0).z(60).children(&.{ dim, frame });
            const mounted = try a.create(ui.Store(bool));
            mounted.* = ui.Store(bool).init(a, shown);
            try ui.displayStore(a, layer, mounted, .block, .none);
            panel.dim = dim_store;
            panel.mounted = mounted;
            panel.jump(shown);
            return layer;
        },
    }
}

test "a capped docked panel takes at most the cap from the layout" {
    try std.testing.expectEqual(@as(f32, 360), layoutWidth(360, null));
    try std.testing.expectEqual(@as(f32, 683), layoutWidth(1366, 683));
    try std.testing.expectEqual(@as(f32, 200), layoutWidth(200, 683));
}

test "items start 60 ms apart, squeezed for long lists" {
    try std.testing.expectEqual(@as(f32, 120), itemDelayMs(2, 3));
    try std.testing.expect(itemDelayMs(59, 60) <= item_spread_max_ms + 0.01);
}
