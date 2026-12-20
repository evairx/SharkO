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
/// The chat's edge follows the hand anywhere; let go past half the room it
/// settles on half or on the whole window (`settlesFull`).
pub const max_share: f32 = 0.5;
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
    /// While the edge is held between half and the whole window, the glass
    /// follows the edge instead of its spring.
    glass_held: bool = false,
    /// The edge's last place and time, for the flick's speed on release.
    last_x: f32 = 0,
    last_ns: i64 = 0,
    /// Width per second the edge moved at, smoothed (positive: widening).
    speed: f32 = 0,
};

var st: State = .{};

/// Where the held edge puts the chat: it follows the pointer from the first
/// pixel (developer, 2026-12-20: "que desde el principio se note que se
/// está deslizando"), from a sliver to the whole window, and never closes
/// or changes mode while held, however fast the hand goes: what happens is
/// decided when it lets go (`releaseFor`).
pub fn widthFor(start_w: f32, start_x: f32, x: f32, room: f32) f32 {
    const raw = start_w + (start_x - x);
    return @round(std.math.clamp(raw, drag_floor, @max(room, min_w)));
}

/// The narrowest the held chat gets: a sliver that still reads as the chat.
pub const drag_floor: f32 = 120;

pub const Release = enum { stay, narrowest, half, full, close };

/// What the chat does when the hand lets go at width `w` moving at `speed`
/// (width per second): closes when pulled far right (or flung there),
/// springs back to the narrowest, stays where it is up to half, and past
/// half settles on half or the whole window.
pub fn releaseFor(w: f32, speed: f32, room: f32) Release {
    const thrown = w + speed * fling_s;
    if (@min(w, thrown) < min_w - close_pull) return .close;
    if (w < min_w) return .narrowest;
    const half = @max(min_w, room * max_share);
    if (w <= half) return .stay;
    return if (settlesFull(w, speed, room)) .full else .half;
}

/// Let go between half and the whole window, the chat settles on the
/// nearer of the two, carried by the flick (`speed`, width per second) the
/// way iOS throws a sheet.
pub fn settlesFull(w: f32, speed: f32, room: f32) bool {
    const half = @max(min_w, room * max_share);
    if (w <= half) return false;
    const thrown = w + speed * fling_s;
    return thrown > (half + room) / 2;
}

/// How far ahead a flick carries the edge, in seconds of its speed.
const fling_s: f32 = 0.18;

/// How far the chat has turned to glass at width `w`: none at half, all at
/// the whole window.
pub fn glassAt(w: f32, room: f32) f32 {
    const half = @max(min_w, room * max_share);
    if (room <= half) return 0;
    return std.math.clamp((w - half) / (room - half), 0, 1);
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
    var moving = false;
    if (!st.glass_held) {
        st.glass.to(if (st.full) 1 else 0);
        moving = st.glass.step(dt);
    }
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
    if (st.restore) |w| {
        // Closed by the edge: it comes back at its old width, set before
        // it shows again (also when it is opened again mid-close).
        if (bar.chat_shown.get() or !bar.chat_panel.moving()) {
            st.restore = null;
            setFull(bar, false);
            bar.chat_panel.setWidth(w);
        }
        return glass_moving;
    }
    // Never a chat across the whole window without its glass.
    if (!st.dragging and !st.full and bar.chat_shown.get() and bar.chat_panel.full_w >= @round(roomWidth()) - 1) {
        setFull(bar, true);
        return true;
    }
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
            // A grab mid-glide catches the chat where it is.
            st.start_w = if (st.gliding) @round(st.width.value()) else bar.chat_panel.full_w;
            st.gliding = false;
            st.last_x = gx;
            st.last_ns = motor.win32.clockNow();
            st.speed = 0;
        },
        .drag => {
            if (!st.dragging) return;
            trackSpeed(gx);
            const r = roomWidth();
            follow(bar, widthFor(st.start_w, st.start_x, gx, r), r);
        },
        .up => {
            if (!st.dragging) return;
            st.dragging = false;
            st.glass_held = false;
            const r = roomWidth();
            const w = bar.chat_panel.full_w;
            const half = @round(@max(min_w, r * max_share));
            switch (releaseFor(w, st.speed, r)) {
                .stay => {},
                .narrowest => {
                    setFull(bar, false);
                    glideTo(w, min_w);
                },
                .close => {
                    // Back at its old width next time (the narrowest up to
                    // half when it started wider than that).
                    setFull(bar, false);
                    st.gliding = false;
                    st.restore = std.math.clamp(if (st.start_w > half) default_w else st.start_w, min_w, half);
                    bar.showChat(false);
                },
                .half => {
                    setFull(bar, false);
                    // Back to half, the slide keeps its half of the room
                    // the whole way instead of following the chat's edge.
                    bar.chat_panel.setLayoutCap(half);
                    glideTo(w, half);
                },
                .full => {
                    setFull(bar, true);
                    glideTo(w, @round(r));
                },
            }
        },
    }
}

/// From the hand's width `from` on to `to`, on a spring that starts with
/// the hand's own speed.
fn glideTo(from: f32, to: f32) void {
    st.width.snap(from);
    st.width.kick(st.speed);
    st.gliding = true;
    st.width.to(to);
}

/// The chat under the hand: its edge is the pointer; past half the slide
/// keeps half the room behind it and the glass and the slide's fade follow
/// how far it is toward the whole window, live.
fn follow(bar: *topbar.TopBar, w: f32, room: f32) void {
    const half = @max(min_w, room * max_share);
    st.full = false;
    bar.chat_panel.fade_only = false;
    bar.chat_panel.setLayoutCap(if (w > half) @round(half) else null);
    st.glass_held = true;
    st.glass.snap(glassAt(w, room));
    st.width.snap(w);
    bar.chat_panel.setWidth(w);
}

/// The edge's speed in width per second, lightly smoothed.
fn trackSpeed(gx: f32) void {
    const now = motor.win32.clockNow();
    const dt_ns = now - st.last_ns;
    if (dt_ns <= 0) return;
    const dt: f32 = @floatCast(@as(f64, @floatFromInt(dt_ns)) / std.time.ns_per_s);
    // Moving left widens the chat.
    const v = (st.last_x - gx) / @max(dt, 0.001);
    st.speed = if (dt > 0.1) v else st.speed * 0.4 + v * 0.6;
    st.last_x = gx;
    st.last_ns = now;
}

test "the held edge follows the pointer from a sliver to the whole window and never closes while held" {
    try std.testing.expectEqual(@as(f32, 400), widthFor(360, 1000, 960, 1366));
    // Pulled far right, fast or slow, it is a sliver until let go.
    try std.testing.expectEqual(drag_floor, widthFor(360, 1000, 2000, 1366));
    try std.testing.expectEqual(drag_floor, widthFor(1366, 0, 1366, 1366));
    // Past half it keeps following, up to the whole window.
    try std.testing.expectEqual(@as(f32, 900), widthFor(360, 1000, 1000 - 540, 1366));
    try std.testing.expectEqual(@as(f32, 1366), widthFor(360, 1000, -100, 1366));
    // From full, the first pixels of a pull already narrow it.
    try std.testing.expectEqual(@as(f32, 1360), widthFor(1366, 0, 6, 1366));
}

test "letting go decides: close far right, back to the narrowest, stay, half or full" {
    try std.testing.expectEqual(Release.close, releaseFor(drag_floor, 0, 1366));
    try std.testing.expectEqual(Release.narrowest, releaseFor(min_w - 20, 0, 1366));
    // A fling right from near the narrowest closes it.
    try std.testing.expectEqual(Release.close, releaseFor(min_w + 10, -2000, 1366));
    try std.testing.expectEqual(Release.stay, releaseFor(500, 0, 1366));
    try std.testing.expectEqual(Release.half, releaseFor(800, 0, 1366));
    try std.testing.expectEqual(Release.full, releaseFor(1300, 0, 1366));
    // A fast throw right from full lands on half, not closed.
    try std.testing.expectEqual(Release.half, releaseFor(1200, -3000, 1366));
}

test "let go past half, the chat settles on the nearer side unless flicked" {
    try std.testing.expect(settlesFull(1300, 0, 1366));
    try std.testing.expect(!settlesFull(800, 0, 1366));
    try std.testing.expect(!settlesFull(1200, -3000, 1366));
    try std.testing.expect(settlesFull(780, 2500, 1366));
    try std.testing.expect(!settlesFull(683, 5000, 1366));
}

test "the glass follows the edge between half and the whole window" {
    try std.testing.expectEqual(@as(f32, 0), glassAt(683, 1366));
    try std.testing.expectEqual(@as(f32, 1), glassAt(1366, 1366));
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), glassAt(1024.5, 1366), 0.001);
}
