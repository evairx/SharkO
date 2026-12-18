//! Motion of the board's painted content, stepped once per painted frame
//! from `paint.paint`. Fixed-size state only: no allocation, and a settled
//! spring costs one branch, so an idle board pays next to nothing.
//!
//! - selection: the outline closes in on the shape and the handles pop.
//! - glide: with the grid on, a dragged selection slides from cell to cell
//!   instead of jumping.
//! - land: a newly placed image drops into its cell and settles.
//! - grid: fades in and out, and its spacing springs when the size changes.
//! - drawer: slides in from the right with its entries cascading after it;
//!   a highlight glides to the entry under the pointer.
const std = @import("std");
const motion = @import("../../motion.zig");

pub const Drawer = enum(u8) { none, images, boards };

pub const sel_enter = motion.SpringConfig.of(0.34, 0.32);
pub const land_cfg = motion.SpringConfig.of(0.46, 0.3);
const glide_cfg: motion.SpringConfig = .{ .stiffness = 700, .damping = 46, .rest_delta = 0.05, .rest_speed = 0.5 };
const grid_fade = motion.SpringConfig.of(0.28, 0);
const grid_size = motion.SpringConfig.of(0.36, 0.14).withRest(0.01, 0.05);
const drawer_open = motion.SpringConfig.of(0.4, 0.1);
const drawer_close = motion.SpringConfig.of(0.2, 0);
const hl_move: motion.SpringConfig = .{ .stiffness = 620, .damping = 44, .rest_delta = 0.05, .rest_speed = 0.5 };

pub const Anim = struct {
    clock: motion.Clock = .{},
    primed: bool = false,
    now: i64 = 0,
    dt: f32 = 0,

    /// Hash of the selected ids; a new one replays the selection pop.
    sel_sig: u64 = 0,
    sel: motion.Spring = motion.Spring.init(1, sel_enter),

    glide: motion.Vec2Spring = motion.Vec2Spring.init(.{ 0, 0 }, glide_cfg),
    glide_to: @Vector(2, f32) = .{ 0, 0 },
    was_moving: bool = false,

    land_id: u32 = 0,
    land: motion.Spring = motion.Spring.init(1, land_cfg),

    grid_a: motion.Spring = motion.Spring.init(0, grid_fade),
    grid_g: motion.Spring = motion.Spring.init(20, grid_size),

    /// The drawer being painted: stays set while a closing drawer fades out.
    drawer: Drawer = .none,
    drawer_t: motion.Spring = motion.Spring.init(0, drawer_open),
    drawer_open_ns: i64 = 0,
    /// Sliding highlight: x, y (content coordinates, scroll not applied), w, h.
    hl: motion.SpringN(4) = motion.SpringN(4).init(.{ 0, 0, 0, 0 }, hl_move),
    hl_a: motion.Spring = motion.Spring.init(0, motion.springs.color),

    /// Starts the "drop into the cell" of item `id`.
    pub fn landed(self: *Anim, id: u32) void {
        self.land_id = id;
        self.land.snap(0);
        self.land.to(1);
    }

    /// Advances the clock; returns dt in seconds.
    pub fn tick(self: *Anim, now: i64) void {
        self.now = now;
        self.dt = self.clock.tick(now);
    }

    pub fn selection(self: *Anim, sig: u64, any: bool, banding: bool) void {
        if (sig != self.sel_sig) {
            self.sel_sig = sig;
            // A rubber band changes the set every frame: no replay then.
            if (any and !banding and self.primed) {
                self.sel.setConfig(sel_enter);
                self.sel.snap(0);
                self.sel.to(1);
            } else self.sel.snap(1);
            self.glide.snap(self.glide_to);
        }
        _ = self.sel.step(self.dt);
    }

    /// `moving`: a move drag is under way; `applied`: its snapped offset.
    pub fn moveGlide(self: *Anim, moving: bool, grid_on: bool, applied: @Vector(2, f32)) void {
        if (moving) {
            if (!self.was_moving or !grid_on) self.glide.snap(applied) else self.glide.to(applied);
            self.glide_to = applied;
        }
        self.was_moving = moving;
        _ = self.glide.step(self.dt);
    }

    /// World offset still to travel by the selected items (0 when settled).
    pub fn glideOffset(self: *const Anim) @Vector(2, f32) {
        if (!self.glide.active) return .{ 0, 0 };
        return self.glide.value - self.glide_to;
    }

    pub fn gridStep(self: *Anim, on: bool, size: f32) void {
        if (!self.primed) {
            self.grid_a.snap(if (on) 1 else 0);
            self.grid_g.snap(size);
            return;
        }
        self.grid_a.to(if (on) 1 else 0);
        // While hidden, the size just follows.
        if (self.grid_a.value() < 0.01 and !on) self.grid_g.snap(size) else self.grid_g.to(size);
        _ = self.grid_a.step(self.dt);
        _ = self.grid_g.step(self.dt);
    }

    pub fn drawerStep(self: *Anim, want: Drawer) void {
        if (want != .none) {
            if (self.drawer != want) {
                // Switching straight to the other list replays a short entrance.
                if (self.drawer != .none) self.drawer_t.snap(@min(self.drawer_t.value(), 0.55));
                self.drawer = want;
                self.drawer_open_ns = self.now;
                self.hl_a.snap(0);
            }
            self.drawer_t.setConfig(drawer_open);
            self.drawer_t.to(1);
        } else {
            self.drawer_t.setConfig(drawer_close);
            self.drawer_t.to(0);
        }
        _ = self.drawer_t.step(self.dt);
        if (want == .none and !self.drawer_t.active() and self.drawer_t.value() <= 0.001) self.drawer = .none;
    }

    /// Steers the highlight to `target` (or fades it out with null).
    pub fn highlight(self: *Anim, target: ?[4]f32) void {
        if (target) |t| {
            const v: @Vector(4, f32) = t;
            if (self.hl_a.value() < 0.05) self.hl.snap(v) else self.hl.to(v);
            self.hl_a.to(1);
        } else self.hl_a.to(0);
        _ = self.hl.step(self.dt);
        _ = self.hl_a.step(self.dt);
    }

    /// Entry `i` of the drawer: 0..1 progress of its staggered entrance.
    pub fn entryIn(self: *const Anim, i: usize) f32 {
        const delay_ns: i64 = 60 * std.time.ns_per_ms + @as(i64, @intCast(@min(i, 16))) * 28 * std.time.ns_per_ms;
        const t = @as(f32, @floatFromInt(self.now - self.drawer_open_ns - delay_ns)) / (320 * std.time.ns_per_ms);
        return motion.ease(.power3_out, t);
    }

    pub fn landScale(self: *const Anim, id: u32) ?f32 {
        if (id != self.land_id or (!self.land.active() and self.land.value() >= 1)) return null;
        return self.land.value();
    }
};

/// Order-independent hash of the selected ids.
pub fn mix(h: u64, id: u32) u64 {
    var x = @as(u64, id) *% 0x9E3779B97F4A7C15;
    x ^= x >> 29;
    return h +% (x *% 0xBF58476D1CE4E5B9);
}

test "selection replay and glide" {
    var a = Anim{};
    a.tick(1);
    a.primed = true;
    a.tick(1 + 16 * std.time.ns_per_ms);
    a.selection(mix(0, 3), true, false);
    try std.testing.expect(a.sel.value() < 1);
    a.moveGlide(true, true, .{ 0, 0 });
    a.moveGlide(true, true, .{ 20, 0 });
    try std.testing.expect(a.glideOffset()[0] < 0);
}
