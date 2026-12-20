//! The chat's message box, after the Codex desktop app's (developer,
//! 2026-12-20), in SharkO's ocean colors: one rounded box with the text on
//! top and a row under it with "+" (attach), the agent at work (its logo and
//! name) and one round button on the right. That button sends (an arrow,
//! dimmed and inert while there is nothing to send) and becomes a stop
//! button (a square) while the agent works; a click on it stops the turn.
//! The arrow and the square cross on springs, the color follows the state.

const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const app_state = @import("app_state.zig");
const agents = @import("agents.zig");
const chat = @import("chat.zig");
const codex_chat = @import("codex_chat.zig");
const cmdc_chat = @import("cmdc_chat.zig");
const fx = @import("fx.zig");
const ui = motor.ui;
const AppState = app_state.AppState;

pub const box_radius: f32 = 22;
pub const button_size: f32 = 32;
const icon_size: f32 = 18;
const agent_logo: f32 = 16;

pub const box_bg: u32 = 0xFF072138;
pub const box_border: u32 = 0xFF173F61;
pub const box_focus_border: u32 = 0xFF2C72A6;
const ghost_icon: u32 = 0xFFB9DAEE;
const ghost_hover_bg: u32 = 0xFF103352;
const agent_text: u32 = 0xFF9EC3DC;

/// The round button: muted while there is nothing to send, the app's ocean
/// blue when it can send or stop.
const idle_bg: u32 = 0xFF0F2C45;
const idle_fg: u32 = 0xFF4D7391;
const ready_bg: u32 = 0xFF1B9BD0;
const ready_hover_bg: u32 = 0xFF2BB0E6;
const ready_fg: u32 = 0xFFFFFFFF;

const plus_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 5l0 14" /><path d="M5 12l14 0" /></svg>
;
const arrow_up_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.25" stroke-linecap="round" stroke-linejoin="round"><path d="M12 5l0 14" /><path d="M18 11l-6 -6" /><path d="M6 11l6 -6" /></svg>
;
/// Tabler's player-stop-filled.
const stop_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="currentColor"><path d="M17 4h-10a3 3 0 0 0 -3 3v10a3 3 0 0 0 3 3h10a3 3 0 0 0 3 -3v-10a3 3 0 0 0 -3 -3z" /></svg>
;

const state_cfg = motion.SpringConfig.of(0.26, 0);
const cross_cfg = motion.SpringConfig.of(0.32, 0.12);

const Send = struct {
    state: *AppState,
    btn: *ui.Element,
    store: ui.Store(ui.Motion),
    arrow: ui.Store(ui.Motion),
    stop: ui.Store(ui.Motion),
    /// 0..1: nothing to send .. can send (or stop).
    ready: motion.Spring = motion.Spring.init(0, state_cfg),
    /// 0..1: the arrow .. the stop square.
    working: motion.Spring = motion.Spring.init(0, cross_cfg),
    hover: motion.Spring = motion.Spring.init(0, motion.springs.color),
    scale: motion.Spring = motion.Spring.init(1, motion.springs.snappy),
    was_pressed: bool = false,
    primed: bool = false,
    agent_shown: [agents.agent_count]ui.Store(bool),
};

var send: ?*Send = null;

/// The agent is writing a reply (or signing in to send one): the button
/// stops it.
pub fn working(state: *AppState) bool {
    return state.codex_ui.live.active or codex_chat.blocksSend(state) or cmdc_chat.blocksSend(state);
}

/// There is something to send: words (chips count, they sit in the text)
/// or a file.
pub fn hasContent(value: []const u8, files: bool) bool {
    return files or std.mem.trim(u8, value, " \t\r\n").len > 0;
}

fn canSend(state: *AppState) bool {
    const input = state.sidebar_input orelse return false;
    return hasContent(input.getValue(), state.chat_files_any.get());
}

fn mix(a: u32, b: u32, t: f32) ui.Rgba {
    const k = std.math.clamp(t, 0, 1);
    const ca = fx.argb(a);
    const cb = fx.argb(b);
    return .{ .r = ca.r + (cb.r - ca.r) * k, .g = ca.g + (cb.g - ca.g) * k, .b = ca.b + (cb.b - ca.b) * k, .a = ca.a + (cb.a - ca.a) * k };
}

fn stepFn(raw: *anyopaque, dt: f32, _: i64) bool {
    const s: *Send = @ptrCast(@alignCast(raw));
    const busy = working(s.state);
    const ready = busy or canSend(s.state);
    s.ready.to(if (ready) 1 else 0);
    s.working.to(if (busy) 1 else 0);
    const hovered = s.btn.hovered and ready;
    const pressed = s.btn.pressed and hovered;
    if (pressed != s.was_pressed) {
        s.scale.setConfig(if (pressed) motion.springs.press else motion.springs.bouncy);
        s.was_pressed = pressed;
    }
    s.scale.to(if (pressed) 0.86 else if (hovered) 1.08 else 1);
    s.hover.to(if (hovered) 1 else 0);
    // The agent's logo and name: the one at work.
    const chosen = s.state.agents_phase.load(.acquire) == @intFromEnum(agents.Phase.chosen);
    const who = s.state.chosen_agent.load(.acquire);
    for (&s.agent_shown, 0..) |*shown, i| shown.set(chosen and who == i);

    var moving = s.ready.step(dt);
    moving = s.working.step(dt) or moving;
    moving = s.hover.step(dt) or moving;
    moving = s.scale.step(dt) or moving;
    if (!moving and s.primed) return false;
    s.primed = true;
    const r = s.ready.value();
    const base = mix(idle_bg, ready_bg, r);
    const hov = mix(ready_bg, ready_hover_bg, s.hover.value());
    const bg: ui.Rgba = if (r > 0.999) hov else base;
    const fg = mix(idle_fg, ready_fg, r);
    s.store.set(.{ .scale = s.scale.value(), .bg = bg, .color = fg });
    const wk = std.math.clamp(s.working.value(), 0, 1);
    const k = motion.ease(.power2_out, wk);
    s.arrow.set(.{ .opacity = 1 - k, .scale = 1 - 0.45 * k });
    s.stop.set(.{ .opacity = k, .scale = 0.55 + 0.45 * k });
    return moving;
}

fn cursorAt(_: f32, _: f32, ctx: ?*anyopaque) motor.renderer.Cursor {
    const state: *AppState = @ptrCast(@alignCast(ctx.?));
    return if (working(state) or canSend(state)) .pointer else .arrow;
}

fn onClick(ctx: ?*anyopaque) void {
    const state: *AppState = @ptrCast(@alignCast(ctx.?));
    if (working(state)) {
        chat.stopReply(state);
        return;
    }
    AppState.onChatSend(state);
}

fn agentPill(a: std.mem.Allocator, index: usize, shown: *ui.Store(bool)) !*ui.Element {
    const agent = agents.agents[index];
    const pill = try ui.div(a);
    var logo: *ui.Element = undefined;
    if (agents.logoSource(a, agent.logo)) |source| {
        defer a.free(source);
        logo = try ui.image(a, source);
        const lw = agent_logo * agent.logo_w / agent.logo_h;
        _ = logo.w(ui.px(lw)).h(ui.px(agent_logo)).flexShrink(0).with(.{ .pointer = false });
    } else {
        logo = try ui.textNode(a, agent.letter);
        _ = logo.fontSize(12).fontWeight(900).colorHex(0xF4FAFF);
    }
    const name = try ui.textNode(a, agent.name);
    _ = name.fontSize(13).fontWeight(700).colorHex(agent_text).with(.{ .pointer = false });
    _ = pill.h(ui.px(button_size)).flex().itemsCenter().gap(7).px(8).flexShrink(0)
        .with(.{ .pointer = false })
        .children(&.{ logo, name });
    try ui.displayStore(a, pill, shown, .flex, .none);
    return pill;
}

fn glyph(a: std.mem.Allocator, source: []const u8, store: *ui.Store(ui.Motion)) !*ui.Element {
    const icon = try ui.svg(a, source);
    _ = icon.absolute().inset(0).w(ui.px(icon_size)).h(ui.px(icon_size)).with(.{ .pointer = false });
    try ui.motionStore(a, icon, store);
    return icon;
}

/// The message box around `input` (and the file chips over it), sized up to
/// `max_w`.
pub fn build(a: std.mem.Allocator, state: *AppState, chips_row: *ui.Element, input: *ui.Element, max_w: f32) !*ui.Element {
    const plus_icon = try ui.svg(a, plus_svg);
    _ = plus_icon.w(ui.px(icon_size)).h(ui.px(icon_size)).with(.{ .pointer = false });
    const plus = try ui.button(a, "");
    _ = plus.w(ui.px(button_size)).h(ui.px(button_size)).flexShrink(0).rounded(999)
        .colorHex(ghost_icon)
        .children(&.{plus_icon})
        .on_click_fn(AppState.onChatAttachClick, state);
    _ = try fx.hover(a, plus, .{ .hover_bg = ghost_hover_bg, .hover_scale = 1.06, .press_scale = 0.88 });

    const s = try a.create(Send);
    s.* = .{
        .state = state,
        .btn = undefined,
        .store = ui.stores(ui.Motion, a, .{}),
        .arrow = ui.stores(ui.Motion, a, .{}),
        .stop = ui.stores(ui.Motion, a, .{ .opacity = 0, .scale = 0.55 }),
        .agent_shown = undefined,
    };
    for (&s.agent_shown) |*st| st.* = ui.stores(bool, a, false);

    var pills: [agents.agent_count]*ui.Element = undefined;
    for (&pills, 0..) |*p, i| p.* = try agentPill(a, i, &s.agent_shown[i]);
    const agent_slot = try ui.div(a);
    _ = agent_slot.flex().itemsCenter().minW(ui.px(0)).with(.{ .pointer = false }).children(&pills);

    const glyphs = try ui.div(a);
    _ = glyphs.relative().w(ui.px(icon_size)).h(ui.px(icon_size)).with(.{ .pointer = false })
        .children(&.{ try glyph(a, arrow_up_svg, &s.arrow), try glyph(a, stop_svg, &s.stop) });
    const btn = try ui.button(a, "");
    _ = btn.w(ui.px(button_size)).h(ui.px(button_size)).flexShrink(0).rounded(999)
        .bgColor(ui.rgba(idle_bg)).colorHex(idle_fg)
        .children(&.{glyphs})
        .cursorAt(cursorAt, state)
        .on_click_fn(onClick, state);
    try ui.motionStore(a, btn, &s.store);
    s.btn = btn;
    send = s;
    try fx.custom(a, s, stepFn);

    const left = try ui.div(a);
    _ = left.flex().itemsCenter().gap(2).minW(ui.px(0)).children(&.{ plus, agent_slot });
    const row = try ui.div(a);
    _ = row.wFull().flex().itemsCenter().with(.{ .justify = .space_between }).children(&.{ left, btn });

    _ = input.px(6);
    const box = try ui.div(a);
    _ = box.wFull().maxW(ui.px(max_w)).p4(12, 10, 10, 10).flexCol().gap(6).rounded(box_radius)
        .bgColor(ui.rgba(box_bg)).border(1, box_border)
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 10, .blur = 30, .spread = -8, .color = .{ .r = 0, .g = 0.02, .b = 0.06, .a = 0.45 } } })
        .focus_within_of(&.{.{ .border = ui.border(1, box_focus_border) }})
        .children(&.{ chips_row, input, row });
    return box;
}

test "the send button wakes up only with something to send" {
    try std.testing.expect(!hasContent("", false));
    try std.testing.expect(!hasContent("  \n\t", false));
    try std.testing.expect(hasContent("hola", false));
    try std.testing.expect(hasContent("", true));
    // A chip handed over with "Asistente" sits in the text as a character.
    try std.testing.expect(hasContent("\u{E000}", false));
}
