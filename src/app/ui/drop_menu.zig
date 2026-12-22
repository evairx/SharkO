//! A menu that behaves like a drop of slime (developer, 2026-12-22: fluid
//! and bubbly, with the finish of an Apple product). A drop leaves the
//! button, stays stuck to it by a neck that thins and lets go, and swells
//! into the menu, its width and height on their own springs so it wobbles.
//! The rows show as the slime reaches them. A soft pill rests on the chosen
//! row and flows to the one under the pointer: its front edge runs ahead and
//! its back edge catches up. Closing pours everything back into the button.
//!
//! The material is plain frosted glass with a hairline border: no shine, no
//! bright rim and no lens (those looked like Windows Vista).

const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const fx = @import("fx.zig");
const ui = motor.ui;
const gpu = motor.renderer;

/// The open menu, measured from the button's top left corner, and the point
/// of the button the drop hangs from.
pub const Place = struct {
    left: f32,
    top: f32,
    w: f32,
    h: f32,
    radius: f32,
    pad: f32,
    row_h: f32,
    from_x: f32,
    from_y: f32,
};

pub const Row = struct {
    el: *ui.Element,
    chosen: *ui.Store(bool),
};

/// Room around the menu for its shadow, the drop and the wobble.
const margin: f32 = 72;
const tint: u32 = 0x94276199;
/// Light from above, fading down the menu.
const light: u32 = 0x1FD6F1FF;
const hairline: u32 = 0x2BD9F1FF;
const shadow: u32 = 0x59000A18;
const pill: u32 = 0x2EE6F6FF;
const blur: f32 = 26;
const drop_r: f32 = 11;
const seed_r: f32 = 7;

const open_w = motion.SpringConfig.of(0.40, 0.30);
const open_h = motion.SpringConfig.of(0.48, 0.36);
const close_w = motion.SpringConfig.of(0.30, 0.04);
const close_h = motion.SpringConfig.of(0.26, 0);
const pill_front = motion.SpringConfig.of(0.24, 0.12).withRest(0.05, 0.5);
const pill_back = motion.SpringConfig.of(0.40, 0.20).withRest(0.05, 0.5);

fn smooth(p: f32) f32 {
    const o = std.math.clamp(p, 0, 1);
    return o * o * (3 - 2 * o);
}

fn mix(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

pub const Rect = struct { x: f32, y: f32, w: f32, h: f32, r: f32 };

/// The body of slime, measured from the menu's corner, `pw` and `ph` of the
/// way to the open menu. It gets thinner while it grows fast (`speed`).
pub fn body(at: Place, pw: f32, ph: f32, speed: f32) Rect {
    const cx = at.from_x - at.left;
    const cy = at.from_y - at.top;
    const x0 = mix(cx - seed_r, 0, pw);
    const x1 = mix(cx + seed_r, at.w, pw);
    const y0 = mix(cy - seed_r, 0, pw);
    const y1 = mix(cy + seed_r, at.h, ph);
    const thin = std.math.clamp(speed * 0.006, -0.05, 0.07);
    const w = @max((x1 - x0) * (1 - thin), 1);
    const h = @max(y1 - y0, 1);
    const round = @min(w, h) / 2;
    return .{
        .x = (x0 + x1 - w) / 2,
        .y = y0,
        .w = w,
        .h = h,
        .r = @min(mix(round, at.radius, smooth(ph)), round),
    };
}

/// How big the drop on the button is: it swells at first and is gone, neck
/// and all, before the menu settles.
pub fn dropRadius(ph: f32) f32 {
    return drop_r * smooth(ph / 0.12) * (1 - smooth((ph - 0.35) / 0.5));
}

/// How much of a row (its top `y` px down the body) the slime covers.
fn reach(b: Rect, at: Place, y: f32) f32 {
    const down = (b.h - (y + at.row_h * 0.75)) / (at.row_h * 0.35);
    const across = (b.w / at.w - 0.84) / 0.14;
    return smooth(@min(down, across));
}

/// The pill's two ends, in px from the menu's top.
const Pill = struct {
    top: motion.Spring = motion.Spring.init(0, pill_front),
    bottom: motion.Spring = motion.Spring.init(0, pill_front),

    fn snap(self: *Pill, y: f32, h: f32) void {
        self.top.snap(y);
        self.bottom.snap(y + h);
    }

    fn to(self: *Pill, y: f32, h: f32) void {
        if (self.top.target() == y) return;
        const down = y > self.top.value();
        self.top.setConfig(if (down) pill_back else pill_front);
        self.bottom.setConfig(if (down) pill_front else pill_back);
        self.top.to(y);
        self.bottom.to(y + h);
    }

    fn step(self: *Pill, dt: f32) bool {
        const a = self.top.step(dt);
        const b = self.bottom.step(dt);
        return a or b;
    }

    /// Stretched it gets narrower, like the slime it is. It keeps inside the
    /// menu's body `b`.
    fn rect(self: *const Pill, at: Place, b: Rect) Rect {
        const end = @min(self.bottom.value(), b.h - at.pad);
        const h = @max(end - self.top.value(), 1);
        const inset = std.math.clamp((h - at.row_h) * 0.16, -2, 9);
        const w = @max(b.w - 2 * (at.pad + inset), 1);
        return .{ .x = b.x + at.pad + inset, .y = b.y + self.top.value(), .w = w, .h = h, .r = @min(at.radius - at.pad, h / 2) };
    }
};

pub const DropMenu = struct {
    shown: *ui.Store(bool),
    mounted: ui.Store(bool),
    /// Changes on every moving frame, so the slime is painted again.
    face: ui.Store(ui.Motion),
    /// The rows ride on the body.
    ride: ui.Store(ui.Motion),
    at: Place,
    pw: motion.Spring = motion.Spring.init(0, open_w),
    ph: motion.Spring = motion.Spring.init(0, open_h),
    pill: Pill = .{},
    rows: []const Row,
    poses: []ui.Store(ui.Motion),
    want: bool = false,

    fn rowY(self: *const DropMenu, i: usize) f32 {
        return self.at.pad + self.at.row_h * @as(f32, @floatFromInt(i));
    }

    fn pillRow(self: *const DropMenu, pointer: bool) usize {
        var chosen: usize = 0;
        for (self.rows, 0..) |row, i| {
            if (pointer and row.el.hovered) return i;
            if (row.chosen.get()) chosen = i;
        }
        return chosen;
    }

    fn shape(self: *const DropMenu) Rect {
        return body(self.at, self.pw.value(), self.ph.value(), self.ph.velocity());
    }

    fn stepFn(raw: *anyopaque, dt: f32, _: i64) bool {
        const self: *DropMenu = @ptrCast(@alignCast(raw));
        const want = self.shown.get();
        if (want != self.want) {
            self.want = want;
            if (want and !self.mounted.get()) {
                self.pw.snap(0);
                self.ph.snap(0);
                self.pill.snap(self.rowY(self.pillRow(false)), self.at.row_h);
                self.mounted.set(true);
            }
            self.pw.setConfig(if (want) open_w else close_w);
            self.ph.setConfig(if (want) open_h else close_h);
            self.pw.to(if (want) 1 else 0);
            self.ph.to(if (want) 1 else 0);
        }
        if (!self.mounted.get()) return false;
        if (self.want) self.pill.to(self.rowY(self.pillRow(true)), self.at.row_h);
        const wide = self.pw.step(dt);
        const tall = self.ph.step(dt);
        const slid = self.pill.step(dt);
        if (!self.want and !self.pw.active() and !self.ph.active()) {
            self.mounted.set(false);
            return true;
        }
        if (!(wide or tall or slid)) return false;
        const b = self.shape();
        for (self.poses, 0..) |*pose, i| {
            const r = reach(b, self.at, self.rowY(i));
            pose.set(.{ .opacity = r, .scale = 0.9 + 0.1 * r });
        }
        self.ride.set(.{ .x = b.x, .y = b.y, .move = true });
        // Too small to see: it only marks the canvas as changed.
        const now = self.face.get();
        self.face.set(.{ .opacity = if (now.opacity == 1) 0.9999 else 1 });
        return true;
    }

    fn paint(rr: *gpu.Renderer, x: f32, y: f32, _: f32, _: f32, k: f32, raw: ?*anyopaque) void {
        const self: *DropMenu = @ptrCast(@alignCast(raw.?));
        const at = self.at;
        const ph = self.ph.value();
        const b = self.shape();
        const ox = x + margin * k;
        const oy = y + margin * k;
        const bx = ox + b.x * k;
        const by = oy + b.y * k;
        const before = rr.alpha_mul;
        defer rr.alpha_mul = before;
        const seen = before * smooth(ph / 0.1);

        const radius = b.r * k;
        const radii: gpu.Radii = .{ .tl = radius, .tr = radius, .br = radius, .bl = radius };
        rr.alpha_mul = seen * smooth(ph);
        rr.boxShadow(bx, by + 14 * k, b.w * k, b.h * k, radii, 42 * k, ui.rgba(shadow).premul());
        rr.alpha_mul = seen;
        rr.frostedSlime(bx, by, b.w * k, b.h * k, radius, .{
            .x = ox + (at.from_x - at.left) * k,
            .y = oy + (at.from_y - at.top) * k,
            .r = dropRadius(ph) * k,
        }, 1 * k, ui.rgba(tint).premul(), ui.rgba(hairline).premul(), blur * k);

        rr.alpha_mul = seen * smooth((ph - 0.3) / 0.6);
        rr.linearGradient(bx, by, b.w * k, b.h * k, radii, ui.rgba(light).premul(), ui.rgba(0x01D6F1FF).premul(), std.math.pi / 2.0);
        const p = self.pill.rect(at, b);
        rr.alpha_mul = seen * reach(b, at, p.y - b.y + p.h - at.row_h);
        rr.rect(ox + p.x * k, oy + p.y * k, p.w * k, p.h * k, p.r * k, 0, ui.rgba(pill).premul(), .{});
    }
};

/// The menu's layer, to put next to the button in a relative parent that
/// starts at the button's top left corner. It shows while `shown` is true.
pub fn build(a: std.mem.Allocator, rows: []const Row, shown: *ui.Store(bool), at: Place) !*ui.Element {
    const m = try a.create(DropMenu);
    m.* = .{
        .shown = shown,
        .mounted = ui.stores(bool, a, false),
        .face = ui.stores(ui.Motion, a, .{}),
        .ride = ui.stores(ui.Motion, a, .{ .move = true }),
        .at = at,
        .rows = try a.dupe(Row, rows),
        .poses = try a.alloc(ui.Store(ui.Motion), rows.len),
    };
    const slime = try ui.canvas(a);
    _ = slime.absolute().left(-margin).top(-margin).w(ui.px(at.w + 2 * margin)).h(ui.px(at.h + 2 * margin))
        .with(.{ .pointer = false })
        .paintCanvas(DropMenu.paint, m, true);
    try ui.motionStore(a, slime, &m.face);

    const list = try ui.div(a);
    _ = list.absolute().left(0).top(0).w(ui.px(at.w)).h(ui.px(at.h)).p(at.pad).flexCol();
    try ui.motionStore(a, list, &m.ride);
    for (rows, m.poses) |row, *pose| {
        pose.* = ui.stores(ui.Motion, a, .{ .opacity = 0 });
        const slot = try ui.div(a);
        _ = slot.wFull().h(ui.px(at.row_h)).flexShrink(0).children(&.{row.el});
        try ui.motionStore(a, slot, pose);
        _ = list.children(&.{slot});
    }
    const layer = try ui.div(a);
    _ = layer.absolute().left(at.left).top(at.top).z(20).w(ui.px(at.w)).h(ui.px(at.h)).children(&.{ slime, list });
    try ui.displayStore(a, layer, &m.mounted, .flex, .none);
    try fx.custom(a, m, DropMenu.stepFn);
    return layer;
}

const test_place: Place = .{ .left = -18, .top = 53, .w = 220, .h = 138, .radius = 22, .pad = 6, .row_h = 42, .from_x = 100, .from_y = 30 };

test "the slime starts as a drop on the button and ends as the menu" {
    const at = test_place;
    const start = body(at, 0, 0, 0);
    try std.testing.expectApproxEqAbs(at.from_x - at.left, start.x + start.w / 2, 0.001);
    try std.testing.expectApproxEqAbs(at.from_y - at.top, start.y + start.h / 2, 0.001);
    try std.testing.expectApproxEqAbs(seed_r, start.r, 0.001);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 220, .h = 138, .r = 22 }, body(at, 1, 1, 0));
    try std.testing.expectEqual(@as(f32, 0), dropRadius(0));
    try std.testing.expect(dropRadius(0.25) > drop_r * 0.9);
    try std.testing.expectEqual(@as(f32, 0), dropRadius(1));
    // Growing fast it thins, evenly on both sides.
    const fast = body(at, 1, 1, 8);
    try std.testing.expect(fast.w < 220 and fast.w > 200);
    try std.testing.expectApproxEqAbs(@as(f32, 220), fast.w + 2 * fast.x, 0.001);
}

test "rows show once the slime reaches them, the first one first" {
    const at = test_place;
    const half = body(at, 0.95, 0.6, 0);
    try std.testing.expect(reach(half, at, 6) > reach(half, at, 90));
    for ([_]f32{ 6, 48, 90 }) |y| {
        try std.testing.expectEqual(@as(f32, 0), reach(body(at, 0, 0, 0), at, y));
        try std.testing.expectEqual(@as(f32, 1), reach(body(at, 1, 1, 0), at, y));
    }
}

test "the pill stretches on its way and lands on its row" {
    const at = test_place;
    const open = body(at, 1, 1, 0);
    var p: Pill = .{};
    p.snap(6, at.row_h);
    p.to(90, at.row_h);
    var longest: f32 = 0;
    for (0..240) |_| {
        _ = p.step(1.0 / 120.0);
        longest = @max(longest, p.rect(at, open).h);
    }
    try std.testing.expect(longest > at.row_h + 15);
    // A shorter body cuts it: it never hangs out below.
    const short = body(at, 1, 0.8, 0);
    try std.testing.expect(p.rect(at, short).y + p.rect(at, short).h <= short.y + short.h - at.pad + 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 90), p.rect(at, open).y, 0.1);
    try std.testing.expectApproxEqAbs(at.row_h, p.rect(at, open).h, 0.1);
}
