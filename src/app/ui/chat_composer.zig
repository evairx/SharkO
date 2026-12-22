//! The message box of the chat and of the first screen (home_composer.zig
//! puts its mode menu in it and makes it glass; developer, 2026-12-22), true to the Codex desktop app's (developer,
//! 2026-12-20), in SharkO's ocean colors: one rounded box with the text on
//! top and a row under it with a bare "+" (attach) on the left and, on the right,
//! the agent's logo with its model (agent_badge.zig, developer, 2026-12-21)
//! and one round button. That button sends (an arrow,
//! dimmed and inert while there is nothing to send) and becomes a stop
//! button (a square) while the agent works; a click on it stops the turn.
//! While the agent works and the user has written something, it sends again
//! (the message joins the running turn, chat_steer.zig), with the arc still
//! running round it. The arrow and the square cross on springs, the color
//! follows the state.

const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const app_state = @import("app_state.zig");
const agent_badge = @import("agent_badge.zig");
const chat = @import("chat.zig");
const fx = @import("fx.zig");
const ui = motor.ui;
const AppState = app_state.AppState;

pub const box_radius: f32 = 22;
pub const button_size: f32 = 32;
const icon_size: f32 = 18;
const plus_size: f32 = 24;

pub const box_bg: u32 = 0xFF103A5E;
pub const box_border: u32 = 0xFF1F5283;
pub const box_focus_border: u32 = 0xFF3A84BE;
const ghost_icon: u32 = 0xFFB9DAEE;
const ghost_hover: u32 = 0xFFFFFFFF;

/// The round button, as Codex's: a light disc with a dark glyph when it can
/// send or stop, a faint one while there is nothing to send.
/// Disabled, it still stands out from the sea-blue box: a lighter disc with
/// a soft glyph (developer, 2026-12-20: it blended into the box).
const idle_bg: u32 = 0xFF2E6594;
const idle_fg: u32 = 0xFFA9C9E2;
const ready_bg: u32 = 0xFFE6F4FB;
const ready_hover_bg: u32 = 0xFFFFFFFF;
const ready_fg: u32 = 0xFF041524;
/// While the agent works: a darker blue disc, a little see-through, with a
/// big white square and a light arc running round its border (developer,
/// 2026-12-20).
const stop_bg: u32 = 0xB80C4470;
const stop_hover_bg: u32 = 0xCC125488;
const stop_fg: u32 = 0xFFFFFFFF;
/// The box is the Codex desktop app's (developer, 2026-12-20, from a
/// picture of it: the openai/codex repository holds the terminal client, not
/// the desktop app): tall, sea blue in place of its grey, the same in the
/// sidebar and at the whole window, with nothing above it but the files.
const box_extra_h: f32 = 22;
/// The words sit this far in from the box's own padding.
pub const text_pad: f32 = 6;
const ring_pad: f32 = 3;
const ring_thick: f32 = 2;
const ring_turn_s: f32 = 1.1;

const plus_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 5l0 14" /><path d="M5 12l14 0" /></svg>
;
const arrow_up_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.25" stroke-linecap="round" stroke-linejoin="round"><path d="M12 5l0 14" /><path d="M18 11l-6 -6" /><path d="M6 11l6 -6" /></svg>
;
/// Tabler's player-stop-filled, full size so the square reads at a glance.
const stop_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="currentColor"><path d="M17 4h-10a3 3 0 0 0 -3 3v10a3 3 0 0 0 3 3h10a3 3 0 0 0 3 -3v-10a3 3 0 0 0 -3 -3z" /></svg>
;

const state_cfg = motion.SpringConfig.of(0.26, 0);
const cross_cfg = motion.SpringConfig.of(0.32, 0.12);

pub const Place = enum(u1) { home, chat };

const Send = struct {
    state: *AppState,
    place: Place,
    btn: *ui.Element,
    store: ui.Store(ui.Motion),
    arrow: ui.Store(ui.Motion),
    stop: ui.Store(ui.Motion),
    /// 0..1: nothing to send .. can send (or stop).
    ready: motion.Spring = motion.Spring.init(0, state_cfg),
    /// 0..1: the arrow .. the stop square.
    working: motion.Spring = motion.Spring.init(0, cross_cfg),
    /// 0..1: the arc round the button (the agent works).
    spin: motion.Spring = motion.Spring.init(0, cross_cfg),
    hover: motion.Spring = motion.Spring.init(0, motion.springs.color),
    scale: motion.Spring = motion.Spring.init(1, motion.springs.snappy),
    was_pressed: bool = false,
    primed: bool = false,
    /// The arc round the stop button shows while the agent works.
    ring_on: ui.Store(bool),
};

/// The agent is writing a reply (or signing in to send one): the button
/// stops it.
pub fn working(state: *AppState) bool {
    return chat.agentWorking(state);
}

/// The button stops the agent: it works and nothing is written.
fn stops(s: *const Send) bool {
    return busyAt(s) and !canSend(s);
}

/// The first screen starts a chat: no agent works there yet.
fn busyAt(s: *const Send) bool {
    return s.place == .chat and working(s.state);
}

/// There is something to send: words (chips count, they sit in the text)
/// or a file.
pub fn hasContent(value: []const u8, files: bool) bool {
    return files or std.mem.trim(u8, value, " \t\r\n").len > 0;
}

fn canSend(s: *const Send) bool {
    const state = s.state;
    const input = (if (s.place == .home) state.chat_input else state.sidebar_input) orelse return false;
    return hasContent(input.getValue(), hasFiles(s));
}

fn hasFiles(s: *const Send) bool {
    if (s.place == .chat) return s.state.chat_files_any.get();
    for (&s.state.attachment_visible) |*visible| if (visible.get()) return true;
    return false;
}

fn mix(a: u32, b: u32, t: f32) ui.Rgba {
    const k = std.math.clamp(t, 0, 1);
    const ca = fx.argb(a);
    const cb = fx.argb(b);
    return .{ .r = ca.r + (cb.r - ca.r) * k, .g = ca.g + (cb.g - ca.g) * k, .b = ca.b + (cb.b - ca.b) * k, .a = ca.a + (cb.a - ca.a) * k };
}

fn blend(a: ui.Rgba, b: anytype, t: f32) ui.Rgba {
    const k = std.math.clamp(t, 0, 1);
    return .{ .r = a.r + (b.r - a.r) * k, .g = a.g + (b.g - a.g) * k, .b = a.b + (b.b - a.b) * k, .a = a.a + (b.a - a.a) * k };
}

/// A light arc running round the stop button's border, fading in with it.
fn paintRing(rr: *motor.renderer.Renderer, x: f32, y: f32, width: f32, height: f32, k: f32, raw: ?*anyopaque) void {
    const s: *Send = @ptrCast(@alignCast(raw.?));
    const fade = motion.ease(.power2_out, std.math.clamp(s.spin.value(), 0, 1));
    if (fade < 0.01) return;
    const size = @min(width, height);
    const thick = ring_thick * k;
    const radius = size * 0.5 - thick;
    if (!(radius > 0)) return;
    const cx = x + width * 0.5;
    const cy = y + height * 0.5;
    const tau: f32 = std.math.tau;
    const ns = @as(f64, @floatFromInt(@mod(motor.win32.clockNow(), 3600 * std.time.ns_per_s)));
    const turns: f32 = @floatCast(@mod(ns / (@as(f64, ring_turn_s) * std.time.ns_per_s), 1.0));
    const head = turns * tau;
    const sweep = tau * 0.3;
    const dots = 26;
    const dot = thick * 0.5;
    var i: usize = 0;
    while (i < dots) : (i += 1) {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(dots - 1));
        const angle = head - sweep * (1.0 - t) - tau * 0.25;
        const px = cx + @cos(angle) * radius;
        const py = cy + @sin(angle) * radius;
        const a = fade * (0.08 + 0.92 * t * t);
        rr.ellipse(px - dot - 0.5, py - dot - 0.5, dot * 2 + 1, dot * 2 + 1, dot, dot, 0, .{ .r = 0.62 * a, .g = 0.86 * a, .b = 1.0 * a, .a = a });
    }
}

fn stepFn(raw: *anyopaque, dt: f32, _: i64) bool {
    const s: *Send = @ptrCast(@alignCast(raw));
    const busy = busyAt(s);
    const ready = busy or canSend(s);
    s.ready.to(if (ready) 1 else 0);
    s.working.to(if (stops(s)) 1 else 0);
    s.spin.to(if (busy) 1 else 0);
    const hovered = s.btn.hovered and ready;
    const pressed = s.btn.pressed and hovered;
    if (pressed != s.was_pressed) {
        s.scale.setConfig(if (pressed) motion.springs.press else motion.springs.bouncy);
        s.was_pressed = pressed;
    }
    s.scale.to(if (pressed) 0.86 else if (hovered) 1.08 else 1);
    s.hover.to(if (hovered) 1 else 0);

    var moving = s.ready.step(dt);
    moving = s.working.step(dt) or moving;
    moving = s.spin.step(dt) or moving;
    moving = s.hover.step(dt) or moving;
    moving = s.scale.step(dt) or moving;
    if (!moving and s.primed) return false;
    s.primed = true;
    const r = s.ready.value();
    const wk = std.math.clamp(s.working.value(), 0, 1);
    s.ring_on.set(s.spin.value() > 0.01);
    const base = mix(idle_bg, ready_bg, r);
    const hov = mix(ready_bg, ready_hover_bg, s.hover.value());
    const send_bg: ui.Rgba = if (r > 0.999) hov else base;
    const stop_c = mix(stop_bg, stop_hover_bg, s.hover.value());
    const bg = blend(send_bg, stop_c, wk);
    const fg = blend(mix(idle_fg, ready_fg, r), fx.argb(stop_fg), wk);
    s.store.set(.{ .scale = s.scale.value(), .bg = bg, .color = fg });
    const k = motion.ease(.power2_out, wk);
    s.arrow.set(.{ .opacity = 1 - k, .scale = 1 - 0.45 * k });
    s.stop.set(.{ .opacity = k, .scale = 0.55 + 0.45 * k });
    return moving;
}

fn cursorAt(_: f32, _: f32, ctx: ?*anyopaque) motor.renderer.Cursor {
    const s: *Send = @ptrCast(@alignCast(ctx.?));
    return if (busyAt(s) or canSend(s)) .pointer else .arrow;
}

fn onClick(ctx: ?*anyopaque) void {
    const s: *Send = @ptrCast(@alignCast(ctx.?));
    const state = s.state;
    if (stops(s)) {
        chat.stopReply(state);
        return;
    }
    if (s.place == .chat) {
        AppState.onChatSend(state);
        return;
    }
    if (!canSend(s)) return;
    const input = state.chat_input orelse return;
    AppState.onSubmit(input.getValue(), state);
}

fn glyph(a: std.mem.Allocator, source: []const u8, store: *ui.Store(ui.Motion)) !*ui.Element {
    const icon = try ui.svg(a, source);
    _ = icon.absolute().inset(0).w(ui.px(icon_size)).h(ui.px(icon_size)).with(.{ .pointer = false });
    try ui.motionStore(a, icon, store);
    return icon;
}

/// The "+" that attaches files: the bare icon, no disc (developer,
/// 2026-12-22).
pub fn buildPlus(a: std.mem.Allocator, state: *AppState, place: Place) !*ui.Element {
    const icon = try ui.svg(a, plus_svg);
    _ = icon.w(ui.px(plus_size)).h(ui.px(plus_size)).with(.{ .pointer = false });
    const plus = try ui.button(a, "");
    _ = plus.w(ui.px(button_size)).h(ui.px(button_size)).flexShrink(0)
        .colorHex(ghost_icon)
        .children(&.{icon})
        .on_click_fn(if (place == .home) AppState.onAttachClick else AppState.onChatAttachClick, state);
    _ = try fx.hover(a, plus, .{ .fg = ghost_icon, .hover_fg = ghost_hover, .hover_scale = 1.1, .press_scale = 0.86 });
    return plus;
}

/// The right end of the row: the agent's logo and model, and the round
/// button.
pub fn buildRight(a: std.mem.Allocator, state: *AppState, place: Place) !*ui.Element {
    const s = try a.create(Send);
    s.* = .{
        .state = state,
        .place = place,
        .btn = undefined,
        .store = ui.stores(ui.Motion, a, .{}),
        .arrow = ui.stores(ui.Motion, a, .{}),
        .stop = ui.stores(ui.Motion, a, .{ .opacity = 0, .scale = 0.55 }),
        .ring_on = ui.stores(bool, a, false),
    };

    const glyphs = try ui.div(a);
    _ = glyphs.relative().w(ui.px(icon_size)).h(ui.px(icon_size)).with(.{ .pointer = false })
        .children(&.{ try glyph(a, arrow_up_svg, &s.arrow), try glyph(a, stop_svg, &s.stop) });
    const btn = try ui.button(a, "");
    _ = btn.w(ui.px(button_size)).h(ui.px(button_size)).flexShrink(0).rounded(999)
        .bgColor(ui.rgba(idle_bg)).colorHex(idle_fg)
        .children(&.{glyphs})
        .cursorAt(cursorAt, s)
        .on_click_fn(onClick, s);
    try ui.motionStore(a, btn, &s.store);
    s.btn = btn;
    try fx.custom(a, s, stepFn);

    const ring = try ui.canvas(a);
    _ = ring.absolute().left(-ring_pad).top(-ring_pad).w(ui.px(button_size + 2 * ring_pad)).h(ui.px(button_size + 2 * ring_pad))
        .passThrough()
        .paintCanvas(paintRing, s, true);
    try ui.displayStore(a, ring, &s.ring_on, .block, .none);
    const btn_slot = try ui.div(a);
    _ = btn_slot.relative().w(ui.px(button_size)).h(ui.px(button_size)).flexShrink(0).children(&.{ btn, ring });

    const right = try ui.div(a);
    _ = right.flexShrink(0).flex().itemsCenter().gap(20)
        .children(&.{ try agent_badge.build(a, state, @intFromEnum(place)), btn_slot });
    return right;
}

/// The box itself: `text` on top, room, and a row with `left` and `right`
/// at its ends.
pub fn buildBox(a: std.mem.Allocator, text: *ui.Element, left: *ui.Element, right: *ui.Element) !*ui.Element {
    const row = try ui.div(a);
    _ = row.wFull().flex().itemsCenter().with(.{ .justify = .space_between }).children(&.{ left, right });
    // Codex-tall: room between the words and the buttons.
    const extra = try ui.div(a);
    _ = extra.wFull().h(ui.px(box_extra_h)).flexShrink(0).with(.{ .pointer = false });
    const box = try ui.div(a);
    _ = box.wFull().p4(12, 10, 10, 10).flexCol().gap(6).rounded(box_radius)
        .bgColor(ui.rgba(box_bg)).border(1, box_border)
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 10, .blur = 30, .spread = -8, .color = .{ .r = 0, .g = 0.02, .b = 0.06, .a = 0.45 } } })
        .focus_within_of(&.{.{ .border = ui.border(1, box_focus_border) }})
        .children(&.{ text, extra, row });
    return box;
}

/// The chat's message box around `input` (and the file chips over it),
/// sized up to `max_w`.
pub fn build(a: std.mem.Allocator, state: *AppState, chips_row: *ui.Element, input: *ui.Element, max_w: f32) !*ui.Element {
    _ = input.px(text_pad);
    const box = try buildBox(a, input, try buildPlus(a, state, .chat), try buildRight(a, state, .chat));
    _ = box.maxW(ui.px(max_w));
    // The files wait above the box, on the right, as small squares.
    const wrap = try ui.div(a);
    _ = wrap.wFull().maxW(ui.px(max_w)).flexCol().gap(8).children(&.{ chips_row, box });
    return wrap;
}

test "the send button wakes up only with something to send" {
    try std.testing.expect(!hasContent("", false));
    try std.testing.expect(!hasContent("  \n\t", false));
    try std.testing.expect(hasContent("hola", false));
    try std.testing.expect(hasContent("", true));
    // A chip handed over with "Asistente" sits in the text as a character.
    try std.testing.expect(hasContent("\u{E000}", false));
}
