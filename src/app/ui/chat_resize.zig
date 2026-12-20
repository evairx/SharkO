const std = @import("std");
const motor = @import("motor");
const panel_anim = @import("panel_anim.zig");
const topbar = @import("topbar.zig");
const fx = @import("fx.zig");
const motion = @import("../motion.zig");
const ui = motor.ui;
const gpu = motor.renderer;

pub const default_w: f32 = 360;
pub const min_w: f32 = 300;
/// The chat's edge moves freely up to half the room; pulled this much past
/// half, the chat takes the whole room (and leaves it when pulled back).
pub const max_share: f32 = 0.5;
pub const snap_past: f32 = 56;
pub const close_pull: f32 = 90;
pub const handle_w: f32 = 8;
/// The width glides to full and back on a spring, never jumps.
const snap_cfg = motion.SpringConfig.of(0.42, 0.08);
/// Pulled to the whole window, the chat turns to frosted glass over the
/// slide (developer, 2026-12-20): its color over a blur of what is
/// behind it. The slide keeps the room it had at half, behind the glass.
/// Darker than the first 20% so the agent's text reads well over it
/// (developer, 2026-12-20).
pub const glass_tint: u32 = 0x8C041524;
/// Frosted like the web's backdrop blur (developer, 2026-12-20: the ring
/// blur looked like pixelated glass and the slide still read through it):
/// a wide, smooth gaussian, no sheen.
pub const glass_blur: f32 = 44;
pub const glass_specular: f32 = 0;
pub const glass_frost: f32 = 1;
/// How wide each side of the glass fades to the clear ocean.
pub const glass_feather: f32 = 120;
const glass_cfg = motion.SpringConfig.of(0.38, 0);

const State = struct {
    bar: ?*topbar.TopBar = null,
    body: ?*ui.Element = null,
    handle: ?*ui.Element = null,
    start_x: f32 = 0,
    start_w: f32 = default_w,
    dragging: bool = false,
    restore: ?f32 = null,
    /// The chat fills the whole room (it follows the window's width).
    full: bool = false,
    width: motion.Spring = motion.Spring.init(default_w, snap_cfg),
    gliding: bool = false,
    /// 0 = solid sidebar, 1 = frosted glass (follows `full`).
    glass: motion.Spring = motion.Spring.init(0, glass_cfg),
    solid_store: ?*ui.Store(ui.Motion) = null,
    glass_on: ?*ui.Store(bool) = null,
    /// The modes (slide, document, board): gone while the glass chat shows,
    /// so only the ocean and its sharks are behind it.
    modes_store: ?*ui.Store(ui.Motion) = null,
    modes_alpha: f32 = 1,
};

var st: State = .{};

pub const Step = union(enum) { width: f32, full, close };

pub fn widthFor(start_w: f32, start_x: f32, x: f32, room: f32) Step {
    const raw = start_w + (start_x - x);
    if (raw < min_w - close_pull) return .close;
    const half = @max(min_w, room * max_share);
    if (raw > half + snap_past) return .full;
    return .{ .width = @round(std.math.clamp(raw, min_w, half)) };
}

/// Whether the chat fills the whole room now (the top bar keeps its pills
/// clear of it).
pub fn isFull() bool {
    return st.full;
}

/// How far the chat has turned to glass, 0..1 (the list's edge fades thin
/// out with it, so they never paint a solid band over the glass).
pub fn glassAmount() f32 {
    return std.math.clamp(st.glass.value(), 0, 1);
}

/// The sidebar's two backings: the solid color (fades out over the glass)
/// and the glass layer (mounted only while the chat is or turns to glass).
pub fn attachBackings(a: std.mem.Allocator, solid: *ui.Element, glass: *ui.Element) !void {
    const solid_store = try a.create(ui.Store(ui.Motion));
    solid_store.* = ui.Store(ui.Motion).init(a, .{});
    try ui.motionStore(a, solid, solid_store);
    const glass_on = try a.create(ui.Store(bool));
    glass_on.* = ui.Store(bool).init(a, false);
    try ui.displayStore(a, glass, glass_on, .flex, .none);
    st.solid_store = solid_store;
    st.glass_on = glass_on;
}

/// The modes' layer, faded out under the glass chat.
pub fn attachModes(a: std.mem.Allocator, modes: *ui.Element) !void {
    const store = try a.create(ui.Store(ui.Motion));
    store.* = ui.Store(ui.Motion).init(a, .{});
    try ui.motionStore(a, modes, store);
    st.modes_store = store;
}

/// Full: the slide keeps the room it had at half the window (hidden behind
/// the glass), and the chat fades in and out in place.
fn setFull(bar: *topbar.TopBar, full: bool) void {
    st.full = full;
    bar.chat_panel.fade_only = full;
    bar.chat_panel.setLayoutCap(if (full) @round(roomWidth() * max_share) else null);
}

/// How far the modes show: hidden while the glass chat is open over them.
fn stepModes(bar: *topbar.TopBar) bool {
    const shown = glassAmount() * bar.chat_panel.contentAlpha();
    const alpha = @round((1 - motion.ease(.power2_out, shown)) * 255) / 255;
    if (alpha == st.modes_alpha) return false;
    st.modes_alpha = alpha;
    if (st.modes_store) |s| s.set(.{ .opacity = alpha });
    return true;
}

fn stepGlass(dt: f32) bool {
    st.glass.to(if (st.full) 1 else 0);
    const moving = st.glass.step(dt);
    const g = glassAmount();
    if (st.glass_on) |on| on.set(g > 0.001);
    if (st.solid_store) |s| s.set(.{ .opacity = 1 - motion.ease(.power2_out, g) });
    return moving;
}

fn roomWidth() f32 {
    const b = st.body orelse return 1366;
    const w = b.node.getRect().w;
    return if (w > 0) w else 1366;
}

/// Heads the width to `w`: on a spring when it changes mode (to or from
/// full), at once while the edge simply follows the pointer.
fn goTo(bar: *topbar.TopBar, w: f32, glide: bool) void {
    if (glide or st.gliding) {
        if (!st.gliding) st.width.snap(bar.chat_panel.full_w);
        st.gliding = true;
        st.width.to(w);
        return;
    }
    st.width.snap(w);
    bar.chat_panel.setWidth(w);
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

fn stepFn(_: *anyopaque, dt: f32, _: i64) bool {
    const bar = st.bar orelse return false;
    const glass_step = stepGlass(dt);
    const glass_moving = stepModes(bar) or glass_step;
    // Full: the chat follows the window's width.
    if (st.full and !st.dragging) {
        const r = @round(roomWidth());
        if (!st.gliding and r != bar.chat_panel.full_w) bar.chat_panel.setWidth(r);
        if (st.gliding and st.width.target() != r) st.width.to(r);
        bar.chat_panel.setLayoutCap(@round(r * max_share));
    }
    if (st.gliding) {
        const moving = st.width.step(dt);
        bar.chat_panel.setWidth(@round(st.width.value()));
        if (!moving) st.gliding = false;
        return moving or glass_moving;
    }
    const w = st.restore orelse return glass_moving;
    if (bar.chat_shown.get() or bar.chat_panel.moving()) return glass_moving;
    st.restore = null;
    setFull(bar, false);
    bar.chat_panel.setWidth(w);
    return glass_moving;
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
            const r = roomWidth();
            switch (widthFor(st.start_w, st.start_x, gx, r)) {
                .width => |w| {
                    const was_full = st.full;
                    setFull(bar, false);
                    goTo(bar, w, was_full);
                },
                .full => {
                    const was_full = st.full;
                    setFull(bar, true);
                    goTo(bar, @round(r), !was_full);
                },
                .close => {
                    st.dragging = false;
                    st.restore = if (st.full) default_w else st.start_w;
                    st.gliding = false;
                    bar.showChat(false);
                },
            }
        },
        .up => st.dragging = false,
    }
}

test "dragging the chat edge resizes it up to half, snaps to full past it and closes far right" {
    try std.testing.expectEqual(Step{ .width = 400 }, widthFor(360, 1000, 960, 1366));
    try std.testing.expectEqual(Step{ .width = min_w }, widthFor(360, 1000, 1100, 1366));
    try std.testing.expectEqual(Step.close, widthFor(360, 1000, 1000 + 360 - min_w + close_pull + 1, 1366));
    // Up to half the room the edge follows the pointer.
    try std.testing.expectEqual(Step{ .width = 1366 * max_share }, widthFor(360, 1000, 1000 - (683 - 360) - 20, 1366));
    // A bit more than half: the whole room.
    try std.testing.expectEqual(Step.full, widthFor(360, 1000, 1000 - (683 - 360) - snap_past - 1, 1366));
    // From full, pulling back under half plus the margin gives the half.
    try std.testing.expectEqual(Step{ .width = 683 }, widthFor(1366, 300, 300 + 1366 - 683 - 10, 1366));
    try std.testing.expectEqual(Step.full, widthFor(1366, 300, 320, 1366));
}
