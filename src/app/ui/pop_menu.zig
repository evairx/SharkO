//! The motion of a menu that grows out of the button that opened it, like an
//! iOS menu (developer, 2026-12-22): the card springs open from its corner
//! with the same spring as the slide menus (`kit.panel_in`), and its rows
//! follow one after another. Turning back halfway keeps the speed it had.

const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const fx = @import("fx.zig");
const kit = @import("slides/kit.zig");
const ui = motor.ui;

/// Where the open menu sits in its parent, and its size (the corner at
/// `left`, `top` never moves while the card grows).
pub const Place = struct { left: f32, top: f32, w: f32, h: f32 };

const from_scale: f32 = 0.6;
const row_from_scale: f32 = 0.9;
const row_first_s: f32 = 0.03;
const row_step_s: f32 = 0.035;

fn smooth(p: f32) f32 {
    const o = std.math.clamp(p, 0, 1);
    return o * o * (3 - 2 * o);
}

pub fn cardPose(p: f32, at: Place) ui.Motion {
    const scale = from_scale + (1 - from_scale) * p;
    return .{
        .opacity = smooth(p * 1.6),
        .scale = scale,
        .x = at.left - (1 - scale) * at.w / 2,
        .y = at.top - (1 - scale) * at.h / 2,
        .move = true,
    };
}

fn rowPose(p: f32) ui.Motion {
    return .{ .opacity = smooth(p), .scale = row_from_scale + (1 - row_from_scale) * p };
}

const Row = struct { t: motion.Spring, store: ui.Store(ui.Motion) };

pub const PopMenu = struct {
    shown: *ui.Store(bool),
    mounted: ui.Store(bool),
    store: ui.Store(ui.Motion),
    t: motion.Spring,
    at: Place,
    rows: []Row,
    want: bool = false,
    open_s: f32 = 0,

    fn stepFn(raw: *anyopaque, dt: f32, _: i64) bool {
        const self: *PopMenu = @ptrCast(@alignCast(raw));
        const want = self.shown.get();
        if (want != self.want) {
            self.want = want;
            if (want and !self.mounted.get()) {
                self.t.snap(0);
                self.store.set(cardPose(0, self.at));
                for (self.rows) |*r| {
                    r.t.snap(0);
                    r.store.set(rowPose(0));
                }
                self.open_s = 0;
                self.mounted.set(true);
            }
            self.t.setConfig(if (want) kit.panel_in.enter else kit.panel_in.exit);
            self.t.to(if (want) 1 else 0);
        }
        if (!self.mounted.get()) return false;
        var moving = self.t.step(dt);
        if (!self.want and !self.t.active()) {
            self.mounted.set(false);
            return true;
        }
        if (moving) self.store.set(cardPose(self.t.value(), self.at));
        self.open_s += dt;
        for (self.rows, 0..) |*r, i| {
            const due = row_first_s + row_step_s * @as(f32, @floatFromInt(i));
            if (self.open_s < due) {
                moving = true;
                continue;
            }
            if (r.t.target() != 1) r.t.to(1);
            if (r.t.step(dt)) {
                moving = true;
                r.store.set(rowPose(r.t.value()));
            }
        }
        return moving;
    }
};

/// Shows `card` (absolute, at `at`) while `shown` is true. `rows` come in
/// after it, top to bottom.
pub fn attach(a: std.mem.Allocator, card: *ui.Element, rows: []const *ui.Element, shown: *ui.Store(bool), at: Place) !void {
    const m = try a.create(PopMenu);
    m.* = .{
        .shown = shown,
        .mounted = ui.stores(bool, a, false),
        .store = ui.stores(ui.Motion, a, cardPose(0, at)),
        .t = motion.Spring.init(0, kit.panel_in.enter),
        .at = at,
        .rows = try a.alloc(Row, rows.len),
    };
    for (m.rows, rows) |*r, el| {
        r.* = .{ .t = motion.Spring.init(0, kit.panel_in.enter), .store = ui.stores(ui.Motion, a, rowPose(0)) };
        try ui.motionStore(a, el, &r.store);
    }
    try ui.displayStore(a, card, &m.mounted, .flex, .none);
    try ui.motionStore(a, card, &m.store);
    try fx.custom(a, m, PopMenu.stepFn);
}

test "the menu grows out of its corner, which stays still" {
    const at: Place = .{ .left = -16, .top = 50, .w = 180, .h = 124 };
    for ([_]f32{ 0, 0.3, 0.8, 1, 1.05 }) |p| {
        const m = cardPose(p, at);
        // Scaled about its middle: the corner lands on `at` at any size.
        try std.testing.expectApproxEqAbs(at.left, m.x + (1 - m.scale) * at.w / 2, 0.001);
        try std.testing.expectApproxEqAbs(at.top, m.y + (1 - m.scale) * at.h / 2, 0.001);
    }
    try std.testing.expectEqual(@as(f32, 0), cardPose(0, at).opacity);
    try std.testing.expectEqual(@as(f32, 1), cardPose(1, at).opacity);
    try std.testing.expectApproxEqAbs(@as(f32, 1), cardPose(1, at).scale, 0.0001);
}
