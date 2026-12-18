//! UI-thread animation layer built on `../motion.zig`.
//!
//! Every animated element gets a small component (`Hover`, `Presence`, or a
//! custom step function) that is registered once, when the UI is built, and
//! stepped every frame by `step(now)` from `scene.paintOcean`. A component
//! that has settled returns false and touches nothing, so idle frames only
//! walk the list. Values reach the elements through `ui.Store(ui.Motion)`,
//! which repaints without a relayout, and `Store.set` skips unchanged values.
//!
//! - `hover(a, el, style)`: hover / press / on-state for a button: a spring
//!   on its scale (lifts on hover, sinks on press, pops back with a bounce)
//!   and color springs on its background and icon/text color.
//! - `presence(a, el, shown, display, opts)`: replaces `ui.displayStore`:
//!   the element fades and scales in when `shown` turns true and is only
//!   removed from the layout once its exit has finished.
//! - `custom(a, ctx, f)`: any other per-frame motion (chat list, panels).

const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const ui = motor.ui;
const layout = motor.layout;

pub const Rgba = motion.ColorSpring.Rgba;

/// `0xAARRGGBB`, always read literally (0x00RRGGBB is fully transparent,
/// unlike `ui.rgba`, which reads a zero top byte as opaque).
pub fn argb(hex: u32) Rgba {
    return .{
        .a = @as(f32, @floatFromInt((hex >> 24) & 0xFF)) / 255,
        .r = @as(f32, @floatFromInt((hex >> 16) & 0xFF)) / 255,
        .g = @as(f32, @floatFromInt((hex >> 8) & 0xFF)) / 255,
        .b = @as(f32, @floatFromInt(hex & 0xFF)) / 255,
    };
}

fn toUi(c: Rgba) ui.Rgba {
    return .{ .r = c.r, .g = c.g, .b = c.b, .a = c.a };
}

fn clear(c: Rgba) Rgba {
    return .{ .r = c.r, .g = c.g, .b = c.b, .a = 0 };
}

// ---------------------------------------------------------------- registry

const StepFn = *const fn (ctx: *anyopaque, dt: f32, now_ns: i64) bool;

const Item = struct { ctx: *anyopaque, f: StepFn };

var items: std.ArrayListUnmanaged(Item) = .{};
var items_alloc: ?std.mem.Allocator = null;
var clock: motion.Clock = .{};
var moving_last: bool = false;

fn register(a: std.mem.Allocator, ctx: *anyopaque, f: StepFn) !void {
    items_alloc = a;
    try items.append(a, .{ .ctx = ctx, .f = f });
}

/// Steps every component. Call once per frame on the UI thread.
/// Returns true while anything moved this frame.
pub fn step(now_ns: i64) bool {
    const dt = clock.tick(now_ns);
    var moving = false;
    for (items.items) |it| {
        if (it.f(it.ctx, dt, now_ns)) moving = true;
    }
    moving_last = moving;
    return moving;
}

pub fn anyMoving() bool {
    return moving_last;
}

/// A per-frame function of your own, stepped with the others.
pub fn custom(a: std.mem.Allocator, ctx: *anyopaque, f: StepFn) !void {
    try register(a, ctx, f);
}

// ---------------------------------------------------------------- hover

pub const HoverStyle = struct {
    /// Background at rest. Null with `hover_bg` set: the hover color, clear.
    bg: ?u32 = null,
    hover_bg: ?u32 = null,
    press_bg: ?u32 = null,
    /// Background while `on` is true (toggles, the chosen tab).
    on_bg: ?u32 = null,
    /// Icon/text color at rest, on hover, while `on`.
    fg: ?u32 = null,
    hover_fg: ?u32 = null,
    on_fg: ?u32 = null,
    hover_scale: f32 = 1.06,
    press_scale: f32 = 0.9,
    on: ?*ui.Store(bool) = null,
};

pub const Hover = struct {
    el: *ui.Element,
    style: HoverStyle,
    store: ui.Store(ui.Motion),
    scale: motion.Spring,
    bg: ?motion.ColorSpring,
    fg: ?motion.ColorSpring,
    rest_bg: Rgba = .{},
    rest_fg: Rgba = .{},
    was_pressed: bool = false,
    primed: bool = false,

    fn bgFor(self: *const Hover, hovered: bool, pressed: bool, on: bool) Rgba {
        const s = self.style;
        if (pressed) if (s.press_bg orelse s.hover_bg) |c| return argb(c);
        if (hovered) if (s.hover_bg) |c| return argb(c);
        if (on) if (s.on_bg) |c| return argb(c);
        return self.rest_bg;
    }

    fn fgFor(self: *const Hover, hovered: bool, on: bool) Rgba {
        const s = self.style;
        if (hovered) if (s.hover_fg) |c| return argb(c);
        if (on) if (s.on_fg) |c| return argb(c);
        return self.rest_fg;
    }

    fn stepFn(raw: *anyopaque, dt: f32, _: i64) bool {
        const self: *Hover = @ptrCast(@alignCast(raw));
        const hovered = self.el.hovered;
        const pressed = self.el.pressed and hovered;
        const on = if (self.style.on) |s| s.get() else false;

        if (pressed != self.was_pressed) {
            // Sinks fast and stiff, comes back with a little bounce.
            self.scale.setConfig(if (pressed) motion.springs.press else motion.springs.bouncy);
            self.was_pressed = pressed;
        } else if (!pressed and !self.scale.active()) {
            self.scale.setConfig(motion.springs.snappy);
        }
        const s = self.style;
        self.scale.to(if (pressed) s.press_scale else if (hovered) s.hover_scale else 1);
        if (self.bg) |*b| b.to(self.bgFor(hovered, pressed, on));
        if (self.fg) |*f| f.to(self.fgFor(hovered, on));

        var moving = self.scale.step(dt);
        if (self.bg) |*b| moving = b.step(dt) or moving;
        if (self.fg) |*f| moving = f.step(dt) or moving;
        if (!moving and self.primed) return false;
        self.primed = true;
        self.store.set(.{
            .scale = self.scale.value(),
            .bg = if (self.bg) |b| toUi(b.value()) else null,
            .color = if (self.fg) |f| toUi(f.value()) else null,
        });
        return moving;
    }
};

/// Animated hover/press/on state for `el`. Drop the element's `hover_of`
/// colors: this drives them now.
pub fn hover(a: std.mem.Allocator, el: *ui.Element, style: HoverStyle) !*Hover {
    const h = try a.create(Hover);
    const rest_bg: Rgba = if (style.bg) |c| argb(c) else if (style.hover_bg) |c| clear(argb(c)) else .{ .a = 0 };
    const rest_fg: Rgba = if (style.fg) |c| argb(c) else .{ .r = 1, .g = 1, .b = 1 };
    const has_bg = style.bg != null or style.hover_bg != null or style.on_bg != null;
    const has_fg = style.fg != null and (style.hover_fg != null or style.on_fg != null);
    const on = if (style.on) |st| st.get() else false;
    h.* = .{
        .el = el,
        .style = style,
        .store = ui.stores(ui.Motion, a, .{}),
        .scale = motion.Spring.init(1, motion.springs.snappy),
        .bg = if (has_bg) motion.ColorSpring.init(rest_bg) else null,
        .fg = if (has_fg) motion.ColorSpring.init(rest_fg) else null,
        .rest_bg = rest_bg,
        .rest_fg = rest_fg,
    };
    if (h.bg) |*b| b.snap(h.bgFor(false, false, on));
    if (h.fg) |*f| f.snap(h.fgFor(false, on));
    try ui.motionStore(a, el, &h.store);
    try register(a, h, Hover.stepFn);
    return h;
}

// ---------------------------------------------------------------- presence

pub const PresenceOpts = struct {
    /// Scale it grows from on enter and shrinks to on exit.
    from_scale: f32 = 0.96,
    enter: motion.SpringConfig = motion.springs.snappy,
    exit: motion.SpringConfig = motion.SpringConfig.of(0.22, 0),
    /// Delay before entering, in seconds (for staggers).
    delay_s: f32 = 0,
    /// Show without animating if `shown` is already true when built.
    instant_first: bool = true,
    /// Leave the layout at once when hidden (for views that share a slot,
    /// where two mounted at once would split the space).
    exit_instant: bool = false,
};

pub const Presence = struct {
    el: *ui.Element,
    shown: *ui.Store(bool),
    mounted: ui.Store(bool),
    store: ui.Store(ui.Motion),
    t: motion.Spring,
    opts: PresenceOpts,
    want: bool,
    wait_s: f32 = 0,

    fn pose(self: *const Presence) ui.Motion {
        const p = self.t.value();
        const o = std.math.clamp(p, 0, 1);
        return .{
            .opacity = o * o * (3 - 2 * o),
            .scale = self.opts.from_scale + (1 - self.opts.from_scale) * p,
        };
    }

    fn stepFn(raw: *anyopaque, dt: f32, _: i64) bool {
        const self: *Presence = @ptrCast(@alignCast(raw));
        const want = self.shown.get();
        if (want != self.want) {
            self.want = want;
            if (want) {
                if (!self.mounted.get()) {
                    self.t.snap(0);
                    self.store.set(self.pose());
                    self.mounted.set(true);
                }
                self.wait_s = self.opts.delay_s;
                self.t.setConfig(self.opts.enter);
            } else {
                self.wait_s = 0;
                if (self.opts.exit_instant) {
                    self.t.snap(0);
                    self.mounted.set(false);
                    return true;
                }
                self.t.setConfig(self.opts.exit);
                self.t.to(0);
            }
        }
        if (self.want and self.wait_s > 0) {
            self.wait_s -= dt;
            if (self.wait_s <= 0) self.t.to(1);
            return true;
        }
        if (self.want and self.t.target() != 1) self.t.to(1);
        const moving = self.t.step(dt);
        if (!moving) return false;
        if (!self.want and !self.t.active()) {
            self.mounted.set(false);
            return true;
        }
        self.store.set(self.pose());
        return true;
    }
};

/// Shows `el` (as `display`) while `shown` is true, with an enter and an
/// exit animation. Use instead of `ui.displayStore(a, el, shown, display, .none)`.
pub fn presence(a: std.mem.Allocator, el: *ui.Element, shown: *ui.Store(bool), display: layout.Display, opts: PresenceOpts) !*Presence {
    const p = try a.create(Presence);
    const now = shown.get();
    const start: f32 = if (now and opts.instant_first) 1 else 0;
    p.* = .{
        .el = el,
        .shown = shown,
        .mounted = ui.stores(bool, a, now and opts.instant_first),
        .store = ui.stores(ui.Motion, a, .{}),
        .t = motion.Spring.init(start, opts.enter),
        .opts = opts,
        .want = now and opts.instant_first,
    };
    p.store.set(p.pose());
    try ui.displayStore(a, el, &p.mounted, display, .none);
    try ui.motionStore(a, el, &p.store);
    try register(a, p, Presence.stepFn);
    return p;
}

test "argb reads the alpha byte literally" {
    const c = argb(0x00FF0000);
    try std.testing.expectEqual(@as(f32, 0), c.a);
    try std.testing.expectEqual(@as(f32, 1), c.r);
}
