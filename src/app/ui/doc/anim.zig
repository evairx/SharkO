//! Motion of the Documento pages, stepped once per painted frame from
//! `paint.paint`. Fixed-size state, no allocation; settled springs cost a
//! branch.
//!
//! - A page that appears (added, or text flowing onto it) fades in while
//!   rising into place.
//! - A page being removed fades and shrinks first; only then is it taken
//!   out, and the pages under it glide up to close the gap.
//! - The caret glides to its new place instead of jumping.
//! - The scrollbar stays hidden; it fades in while the document scrolls
//!   (wheel, keyboard, a jump) and fades out after a short pause.
const std = @import("std");
const motion = @import("../../motion.zig");
const layout = @import("layout.zig");

const page_in = motion.SpringConfig.of(0.5, 0.16);
const page_out = motion.SpringConfig.of(0.24, 0);
const close_gap = motion.SpringConfig.of(0.46, 0.08).withRest(0.05, 0.5);
const caret_cfg: motion.SpringConfig = .{ .stiffness = 1500, .damping = 78, .rest_delta = 0.05, .rest_speed = 1 };

/// How far (document units) a new page rises from.
const rise: f32 = 36;

/// The scrollbar comes in quickly and leaves slowly, like a native overlay
/// scrollbar; it stays while scrolling and for `bar_hold_ns` after.
const bar_in = motion.SpringConfig.of(0.18, 0);
const bar_out = motion.SpringConfig.of(0.55, 0);
const bar_hold_ns: i64 = 750 * std.time.ns_per_ms;

pub const Anim = struct {
    clock: motion.Clock = .{},
    primed: bool = false,
    dt: f32 = 0,

    pages_seen: u32 = 0,
    new_from: u32 = std.math.maxInt(u32),
    new_t: motion.Spring = motion.Spring.init(1, page_in),

    removing: ?u32 = null,
    rm_version: u64 = 0,
    rm_t: motion.Spring = motion.Spring.init(1, page_out),

    collapse_from: u32 = std.math.maxInt(u32),
    collapse: motion.Spring = motion.Spring.init(0, close_gap),

    caret: motion.Vec2Spring = motion.Vec2Spring.init(.{ 0, 0 }, caret_cfg),
    caret_ready: bool = false,

    bar: motion.Spring = motion.Spring.init(0, bar_in),
    bar_scroll: f32 = 0,
    bar_seen: bool = false,
    bar_moved_ns: i64 = 0,
    now: i64 = 0,

    pub fn tick(self: *Anim, now: i64) void {
        self.dt = self.clock.tick(now);
        self.now = now;
    }

    /// Visibility of the scrollbar (0 hidden, 1 shown) for this frame, given
    /// the document's current scroll. The first frame never shows it.
    pub fn scrollbar(self: *Anim, scroll: f32) f32 {
        if (self.bar_seen and @abs(scroll - self.bar_scroll) > 0.01) self.bar_moved_ns = self.now;
        self.bar_seen = true;
        self.bar_scroll = scroll;
        const shown = self.bar_moved_ns != 0 and self.now - self.bar_moved_ns < bar_hold_ns;
        const target: f32 = if (shown) 1 else 0;
        if (self.bar.target() != target) {
            self.bar.setConfig(if (shown) bar_in else bar_out);
            self.bar.to(target);
        }
        _ = self.bar.step(self.dt);
        return std.math.clamp(self.bar.value(), 0, 1);
    }

    /// Starts the exit of `page`; the caller removes it once `removeDue`.
    pub fn startRemove(self: *Anim, page: u32, version: u64) void {
        self.removing = page;
        self.rm_version = version;
        self.rm_t.snap(1);
        self.rm_t.to(0);
    }

    /// The page whose exit just finished, if any (cleared on return).
    pub fn removeDue(self: *Anim, version: u64, page_count: u32) ?u32 {
        const pg = self.removing orelse return null;
        if (version != self.rm_version or pg >= page_count) {
            // The document changed under it: drop the removal.
            self.removing = null;
            self.rm_t.snap(1);
            return null;
        }
        _ = self.rm_t.step(self.dt);
        if (self.rm_t.active() or self.rm_t.value() > 0.001) return null;
        self.removing = null;
        self.rm_t.snap(1);
        return pg;
    }

    /// The pages from `page` on start one page lower and glide up.
    pub fn closeGap(self: *Anim, page: u32) void {
        self.collapse_from = page;
        self.collapse.snap(layout.page_h + layout.page_gap);
        self.collapse.to(0);
    }

    /// Call after the layout is current: notices new pages.
    pub fn pages(self: *Anim, count: u32) void {
        if (self.primed and count > self.pages_seen and self.pages_seen > 0) {
            self.new_from = self.pages_seen;
            self.new_t.snap(0);
            self.new_t.to(1);
        }
        self.pages_seen = count;
        _ = self.new_t.step(self.dt);
        if (!self.new_t.active()) self.new_from = std.math.maxInt(u32);
        _ = self.collapse.step(self.dt);
        if (!self.collapse.active()) self.collapse_from = std.math.maxInt(u32);
        self.primed = true;
    }

    /// Extra downward shift of `page` (document units).
    pub fn pageDy(self: *const Anim, page: u32) f32 {
        var dy: f32 = 0;
        if (page >= self.new_from) dy += (1 - self.new_t.value()) * rise;
        if (page >= self.collapse_from) dy += self.collapse.value();
        return dy;
    }

    pub fn pageAlpha(self: *const Anim, page: u32) f32 {
        var a: f32 = 1;
        if (page >= self.new_from) a = std.math.clamp(self.new_t.value() * 1.5, 0, 1);
        if (self.removing) |r| {
            if (r == page) a *= std.math.clamp(self.rm_t.value(), 0, 1);
        }
        return a;
    }

    /// Scale of a page while it leaves (1 otherwise).
    pub fn pageScale(self: *const Anim, page: u32) f32 {
        if (self.removing) |r| {
            if (r == page) return 0.92 + 0.08 * std.math.clamp(self.rm_t.value(), 0, 1);
        }
        return 1;
    }

    /// Glides the caret to `to`; returns where to draw it.
    pub fn caretAt(self: *Anim, to: [2]f32) [2]f32 {
        const v: @Vector(2, f32) = to;
        const d = self.caret.value - v;
        // Jumps far away (a click on another page, Ctrl+End) snap.
        if (!self.caret_ready or @abs(d[1]) > 240 or @abs(d[0]) > 400) {
            self.caret.snap(v);
            self.caret_ready = true;
        } else self.caret.to(v);
        _ = self.caret.step(self.dt);
        return self.caret.value;
    }

    pub fn caretMoving(self: *const Anim) bool {
        return self.caret.active;
    }
};

test "a new page rises, a removed page closes its gap" {
    var a = Anim{};
    a.tick(1);
    a.pages(1);
    a.tick(1 + 16 * std.time.ns_per_ms);
    a.pages(2);
    try std.testing.expect(a.pageDy(1) > 0);
    try std.testing.expectEqual(@as(f32, 0), a.pageDy(0));
    a.closeGap(1);
    try std.testing.expect(a.pageDy(1) > layout.page_h);
}

test "the scrollbar shows only while scrolling, then fades out" {
    var a = Anim{};
    const ms = std.time.ns_per_ms;
    var now: i64 = 1;
    a.tick(now);
    try std.testing.expectEqual(@as(f32, 0), a.scrollbar(0));
    var i: usize = 0;
    var v: f32 = 0;
    while (i < 20) : (i += 1) {
        now += 16 * ms;
        a.tick(now);
        v = a.scrollbar(@as(f32, @floatFromInt(i + 1)) * 40);
    }
    try std.testing.expect(v > 0.9);
    i = 0;
    while (i < 120) : (i += 1) {
        now += 16 * ms;
        a.tick(now);
        v = a.scrollbar(800);
    }
    try std.testing.expect(v < 0.02);
}
