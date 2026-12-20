const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const frame = motor.window.frame;
const panel_anim = @import("panel_anim.zig");
const fx = @import("fx.zig");
const motion = @import("../motion.zig");

pub const bar_top: f32 = 12;
pub const height: f32 = bar_top + 38 + 6;

pub const icon_color: u32 = 0xB9DCF3;
pub const icon_hover_color: u32 = 0xF2FAFF;
pub const pill_bg: u32 = 0xFF030C16;
pub const button_hover_bg: u32 = 0xF0124266;
pub const close_hover_bg: u32 = 0xFFC2414B;
pub const chat_on_bg: u32 = 0xFF134A72;
pub const divider_color: u32 = 0x803A7AA8;

pub const pill_shadow: ui.Shadow = .{ .offset_x = 0, .offset_y = 2, .blur = 10, .spread = -2, .color = .{ .r = 0, .g = 0.02, .b = 0.05, .a = 0.3 } };

pub const close_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-x"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M18 6l-12 12" /><path d="M6 6l12 12" /></svg>
;

pub const maximize_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-crop-16-9"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M4 10a2 2 0 0 1 2 -2h12a2 2 0 0 1 2 2v4a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2l0 -4" /></svg>
;

pub const minimize_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-minus"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M5 12l14 0" /></svg>
;

pub const chat_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-message-circle"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M3 20l1.3 -3.9c-2.324 -3.437 -1.426 -7.872 2.1 -10.374c3.526 -2.501 8.59 -2.296 11.845 .48c3.255 2.777 3.695 7.266 1.029 10.501c-2.666 3.235 -7.615 4.215 -11.574 2.293l-4.7 1" /></svg>
;

/// Back to the first screen: the same arrow as the agent carousel.
pub const back_svg = @import("agents.zig").chevron_left_svg;

/// Slides button icon (user's choice, tabler layout-sidebar). Swap here.
pub const slides_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-layout-sidebar"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M4 6a2 2 0 0 1 2 -2h12a2 2 0 0 1 2 2v12a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2l0 -12" /><path d="M9 4l0 16" /></svg>
;

/// Planificación's pages and images button (tabler stack-2), beside the chat.
pub const pages_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-stack-2"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M12 4l-8 4l8 4l8 -4l-8 -4" /><path d="M4 12l8 4l8 -4" /><path d="M4 16l8 4l8 -4" /></svg>
;

/// An extra toggle in the pill, left of the chat, shown only in Planificación.
pub const PillToggle = struct {
    on: *ui.Store(bool),
    f: *const fn (?*anyopaque) void,
    ctx: ?*anyopaque,
};

pub const Action = struct {
    f: *const fn (?*anyopaque) void,
    ctx: ?*anyopaque,
};

/// Where the slides chip sits in the top bar. Change here only.
pub const SlidesSide = enum { left, right };
pub const slides_side: SlidesSide = .left;

/// Pause between the workspace standing still and its buttons popping in.
const settle_delay_ns: i64 = 220 * std.time.ns_per_ms;

/// The presentation's own pill (layers, background, play, undo, export)
/// sits left of the window pill and always stays outside the chat sidebar:
/// when the chat opens it is pushed left by the chat's edge and lands on a
/// spring with a little overshoot; when the chat closes it glides back.
/// While it flies it squeezes a little and lifts, so it feels alive.
pub const deck_gap: f32 = 8;
/// Space kept between the pill and the chat sidebar's edge.
pub const deck_chat_room: f32 = 14;
const bar_side: f32 = 8;
const deck_out = motion.SpringConfig.of(0.52, 0.34).withRest(0.25, 2);
const deck_back = motion.SpringConfig.of(0.46, 0.06).withRest(0.25, 2);
/// Speed (px/s) at which the squeeze and the lift are at their fullest.
const deck_fast: f32 = 2400;
const deck_squeeze: f32 = 0.05;
const deck_lift: f32 = 3;

/// Room at the bar's left kept for the back arrow and the slides chip: a
/// chat wide enough to push the deck pill into it (the chat pulled to the
/// whole window) fades the pill out over `deck_fade`, since the slides it
/// works on are behind the chat then.
const deck_left_room: f32 = 140;
const deck_fade: f32 = 60;

pub fn deckOpacity(x: f32, bar_left: f32) f32 {
    const t = std.math.clamp((x - (bar_left + deck_left_room)) / deck_fade, 0, 1);
    return @round(motion.ease(.power2_out, t) * 255) / 255;
}

/// Where the deck pill rests (left edge, window px): next to the window pill,
/// or left of the chat when that is further left.
pub fn deckLeft(pill_left: f32, deck_w: f32, win_right: f32, chat_w: f32) f32 {
    return @min(pill_left - deck_gap - deck_w, win_right - chat_w - deck_chat_room - deck_w);
}

pub const TopBar = struct {
    ready: bool = false,
    chat_shown: ui.Store(bool) = undefined,
    strip_shown: ui.Store(bool) = undefined,
    /// Screen-specific buttons: the bar itself is one for every screen and never
    /// moves; only these pop in when their screen opens and out when it closes.
    ws_shown: ui.Store(bool) = undefined,
    slides_on: ui.Store(bool) = undefined,
    pages_on: ui.Store(bool) = undefined,
    settled_since: i64 = 0,
    chat_panel: panel_anim.Panel = .{},
    chat_input: ?*ui.Element = null,
    strip_panel: panel_anim.Panel = .{},
    bar_el: ?*ui.Element = null,
    pill_el: ?*ui.Element = null,
    deck_el: ?*ui.Element = null,
    deck_motion: ui.Store(ui.Motion) = undefined,
    deck_x: motion.Spring = motion.Spring.init(0, deck_out),
    deck_placed: bool = false,
    deck_last_ns: i64 = 0,
    deck_applied: ui.Motion = .{},

    pub fn init(self: *TopBar, a: std.mem.Allocator) void {
        if (self.ready) return;
        self.chat_shown = ui.stores(bool, a, false);
        self.strip_shown = ui.stores(bool, a, false);
        self.ws_shown = ui.stores(bool, a, false);
        self.slides_on = ui.stores(bool, a, false);
        self.pages_on = ui.stores(bool, a, false);
        self.deck_motion = ui.stores(ui.Motion, a, .{ .move = true });
        self.ready = true;
    }

    pub fn deinit(self: *TopBar) void {
        if (!self.ready) return;
        self.chat_shown.deinit();
        self.strip_shown.deinit();
        self.ws_shown.deinit();
        self.slides_on.deinit();
        self.pages_on.deinit();
        self.deck_motion.deinit();
        self.ready = false;
    }

    /// Chat sidebar and slide strip are never open together.
    pub fn showChat(self: *TopBar, shown: bool) void {
        if (shown) self.strip_shown.set(false);
        self.chat_shown.set(shown);
        if (shown) {
            if (self.chat_input) |input| ui.requestFocus(input);
        }
    }

    /// For a panel's dim (card look): closes the chat.
    pub fn closeChat(ctx: ?*anyopaque) void {
        const self: *TopBar = @ptrCast(@alignCast(ctx.?));
        self.showChat(false);
    }

    pub fn closeStrip(ctx: ?*anyopaque) void {
        const self: *TopBar = @ptrCast(@alignCast(ctx.?));
        self.showStrip(false);
    }

    pub fn showStrip(self: *TopBar, shown: bool) void {
        if (shown) self.chat_shown.set(false);
        self.strip_shown.set(shown);
    }

    /// Runs every frame: moves both panels toward their state.
    pub fn animatePanels(self: *TopBar, now_ns: i64) void {
        if (!self.ready) return;
        self.chat_panel.step(self.chat_shown.get(), now_ns);
        self.strip_panel.step(self.strip_shown.get(), now_ns);
        self.followChat(now_ns);
    }

    /// Keeps the deck pill outside the chat sidebar (see `deck_gap`).
    fn followChat(self: *TopBar, now_ns: i64) void {
        var dt: f32 = 0;
        if (self.deck_last_ns != 0 and now_ns > self.deck_last_ns)
            dt = @floatCast(@as(f64, @floatFromInt(now_ns - self.deck_last_ns)) / std.time.ns_per_s);
        self.deck_last_ns = now_ns;
        dt = @min(dt, 0.05);
        const deck = self.deck_el orelse return;
        const bar = self.bar_el orelse return;
        const pill = self.pill_el orelse return;
        const dr = deck.node.getRect();
        const br = bar.node.getRect();
        const pr = pill.node.getRect();
        if (dr.w <= 0 or br.w <= 0 or pr.w <= 0) {
            self.deck_placed = false;
            return;
        }
        const win_right = br.x + br.w + bar_side;
        const full = self.chat_panel.full_w;
        const open_now = std.math.clamp(self.chat_panel.slide.value, 0, 1);
        // Where the chat's edge is now caps the pill, so the chat never
        // covers it; where the chat is going is where the spring heads.
        const limit = deckLeft(pr.x, dr.w, win_right, open_now * full);
        const target = deckLeft(pr.x, dr.w, win_right, self.chat_panel.goal * full);
        if (!self.deck_placed) {
            self.deck_x.snap(target);
            self.deck_placed = true;
        } else if (target != self.deck_x.target()) {
            self.deck_x.setConfig(if (target < self.deck_x.value()) deck_out else deck_back);
            self.deck_x.to(target);
        }
        _ = self.deck_x.step(dt);
        const x = @min(self.deck_x.value(), limit);
        const pace = std.math.clamp(@abs(self.deck_x.velocity()) / deck_fast, 0, 1);
        const m = ui.Motion{
            .move = true,
            .x = @round((x - br.x) * 2) / 2,
            .y = @round(-deck_lift * pace * 4) / 4,
            .scale = 1 - deck_squeeze * pace,
            .opacity = deckOpacity(x, br.x),
        };
        if (m.x == self.deck_applied.x and m.y == self.deck_applied.y and m.scale == self.deck_applied.scale and m.opacity == self.deck_applied.opacity and self.deck_applied.move) return;
        self.deck_applied = m;
        self.deck_motion.set(m);
    }

    /// Runs every frame: which screen-specific buttons the bar shows now.
    /// `settled` is true once the workspace has fully arrived; the buttons pop
    /// in a moment after that, and leave at once when it stops being true.
    pub fn sync(self: *TopBar, settled: bool, ppt: bool, board: bool, now_ns: i64) void {
        if (!self.ready) return;
        if (!settled) {
            self.settled_since = 0;
        } else if (self.settled_since == 0) {
            self.settled_since = now_ns;
        }
        const in_workspace = settled and now_ns - self.settled_since >= settle_delay_ns;
        setIf(&self.ws_shown, in_workspace);
        setIf(&self.slides_on, in_workspace and ppt);
        setIf(&self.pages_on, in_workspace and board);
    }

    fn setIf(store: *ui.Store(bool), v: bool) void {
        if (store.get() != v) store.set(v);
    }

    pub fn enterWorkspace(_: *TopBar) void {
        frame.setDragStrip(@intFromFloat(height));
    }

    fn onClose(_: ?*anyopaque) void {
        frame.request(.close);
    }

    fn onMaximize(_: ?*anyopaque) void {
        frame.request(.toggle_maximize);
    }

    fn onMinimize(_: ?*anyopaque) void {
        frame.request(.minimize);
    }

    fn onPill(_: ?*anyopaque) void {}

    fn onChat(ctx: ?*anyopaque) void {
        const self: *TopBar = @ptrCast(@alignCast(ctx.?));
        self.showChat(!self.chat_shown.get());
    }

    fn onSlides(ctx: ?*anyopaque) void {
        const self: *TopBar = @ptrCast(@alignCast(ctx.?));
        self.showStrip(!self.strip_shown.get());
    }
};

fn iconButton(a: std.mem.Allocator, svg_src: []const u8, hover_bg: u32, f: *const fn (?*anyopaque) void, ctx: ?*anyopaque) !*ui.Element {
    const icon = try ui.svg(a, svg_src);
    _ = icon.w(ui.px(17)).h(ui.px(17));
    const button = try ui.button(a, "");
    _ = button.relative().w(ui.px(32)).h(ui.px(32)).flexShrink(0).rounded(999).colorHex(icon_color)
        .children(&.{icon})
        .on_click_fn(f, ctx);
    _ = try fx.hover(a, button, .{
        .hover_bg = hover_bg,
        .fg = 0xFF000000 | icon_color,
        .hover_fg = 0xFF000000 | icon_hover_color,
        .hover_scale = 1.08,
        .press_scale = 0.86,
    });
    return button;
}

fn toggleButton(a: std.mem.Allocator, svg_src: []const u8, on: *ui.Store(bool), f: *const fn (?*anyopaque) void, ctx: ?*anyopaque) !*ui.Element {
    const on_bg = try ui.div(a);
    _ = on_bg.absolute().inset(2).rounded(999).bgColor(ui.rgba(chat_on_bg)).with(.{ .pointer = false });
    // The "on" disc grows out of the icon with a little bounce and shrinks
    // back into it when turned off.
    _ = try fx.presence(a, on_bg, on, .block, .{ .from_scale = 0.4, .enter = motion.springs.bouncy, .exit = motion.SpringConfig.of(0.2, 0) });
    const icon = try ui.svg(a, svg_src);
    _ = icon.w(ui.px(17)).h(ui.px(17));
    const button = try ui.button(a, "");
    _ = button.relative().w(ui.px(32)).h(ui.px(32)).flexShrink(0).rounded(999).colorHex(icon_color)
        .children(&.{ on_bg, icon })
        .on_click_fn(f, ctx);
    _ = try fx.hover(a, button, .{
        .hover_bg = button_hover_bg,
        .fg = 0xFF000000 | icon_color,
        .hover_fg = 0xFF000000 | icon_hover_color,
        .on_fg = 0xFF000000 | icon_hover_color,
        .hover_scale = 1.08,
        .press_scale = 0.86,
        .on = on,
    });
    return button;
}

const pop_in: fx.PresenceOpts = .{ .from_scale = 0.6, .enter = motion.springs.bouncy, .exit = motion.SpringConfig.of(0.18, 0) };

/// The one bar of the app, shared by every screen and drawn above them, so it
/// stays still while screens slide. The window buttons are always there; the
/// back arrow, chat, slides and pages buttons pop in only on the screens that
/// use them (see `TopBar.sync`).
///
/// `deck` is the presentation's own pill (layers, background, play, undo,
/// export): it pops in with the slides button and keeps itself outside the
/// chat (see `TopBar.followChat`).
pub fn buildTopBar(a: std.mem.Allocator, bar_state: *TopBar, pages: ?PillToggle, back: Action, deck: ?*ui.Element) !*ui.Element {
    bar_state.init(a);
    frame.setDragStrip(@intFromFloat(height));

    const close_btn = try iconButton(a, close_svg, close_hover_bg, TopBar.onClose, null);
    const maximize_btn = try iconButton(a, maximize_svg, button_hover_bg, TopBar.onMaximize, null);
    const minimize_btn = try iconButton(a, minimize_svg, button_hover_bg, TopBar.onMinimize, null);

    const divider = try ui.div(a);
    _ = divider.w(ui.px(1)).h(ui.px(18)).flexShrink(0).margin(.{ .left = 4, .right = 4 }).bgColor(ui.rgba(divider_color));

    const chat_btn = try toggleButton(a, chat_svg, &bar_state.chat_shown, TopBar.onChat, bar_state);
    const chat_hold = try ui.div(a);
    _ = chat_hold.flexShrink(0).flex().itemsCenter().gap(2).children(&.{ chat_btn, divider });
    _ = try fx.presence(a, chat_hold, &bar_state.ws_shown, .flex, pop_in);

    // The pages button slides in left of the chat while the board is open.
    const pages_hold = try ui.div(a);
    _ = pages_hold.flexShrink(0).flex().itemsCenter();
    if (pages) |pg| {
        const pages_btn = try toggleButton(a, pages_svg, pg.on, pg.f, pg.ctx);
        _ = pages_hold.children(&.{pages_btn});
        _ = try fx.presence(a, pages_hold, &bar_state.pages_on, .flex, .{ .from_scale = 0.5, .enter = motion.springs.bouncy, .exit = motion.SpringConfig.of(0.16, 0) });
    } else {
        _ = pages_hold.w(ui.px(0));
    }

    const pill = try ui.div(a);
    _ = pill.flexShrink(0).flex().itemsCenter().p(3).gap(2).rounded(999)
        .bgColor(ui.rgba(pill_bg)).with(.{ .shadow = pill_shadow })
        .children(&.{ pages_hold, chat_hold, minimize_btn, maximize_btn, close_btn })
        .on_click_fn(TopBar.onPill, null).cursorArrow();

    // Back arrow and, in PPT mode, the slides button share one pill, split by
    // a thin line like the window pill.
    const back_btn = try iconButton(a, back_svg, button_hover_bg, back.f, back.ctx);
    const slides_divider = try ui.div(a);
    _ = slides_divider.w(ui.px(1)).h(ui.px(18)).flexShrink(0).margin(.{ .left = 4, .right = 4 }).bgColor(ui.rgba(divider_color));
    const slides_btn = try toggleButton(a, slides_svg, &bar_state.strip_shown, TopBar.onSlides, bar_state);
    const slides_hold = try ui.div(a);
    _ = slides_hold.flexShrink(0).flex().itemsCenter().gap(2).children(&.{ slides_divider, slides_btn });
    _ = try fx.presence(a, slides_hold, &bar_state.slides_on, .flex, pop_in);
    const nav_pill = try ui.div(a);
    _ = nav_pill.flexShrink(0).flex().itemsCenter().p(3).gap(2).rounded(999)
        .bgColor(ui.rgba(pill_bg)).with(.{ .shadow = pill_shadow })
        .children(&.{ back_btn, slides_hold })
        .on_click_fn(TopBar.onPill, null).cursorArrow();
    _ = try fx.presence(a, nav_pill, &bar_state.ws_shown, .flex, pop_in);

    const bar = try ui.div(a);
    bar_state.bar_el = bar;
    bar_state.pill_el = pill;
    // Positioned by `TopBar.followChat`, out of the bar's row.
    const deck_pos = try ui.div(a);
    _ = deck_pos.absolute().left(0).top(0).flex().itemsCenter();
    if (deck) |d| {
        const deck_hold = try ui.div(a);
        _ = deck_hold.flexShrink(0).flex().itemsCenter().children(&.{d});
        _ = try fx.presence(a, deck_hold, &bar_state.slides_on, .flex, pop_in);
        _ = deck_pos.children(&.{deck_hold});
        try ui.motionStore(a, deck_pos, &bar_state.deck_motion);
        bar_state.deck_el = deck_hold;
    }
    switch (slides_side) {
        .right => {
            const spacer = try ui.div(a);
            _ = spacer.flex1().h(ui.px(1)).passThrough();
            _ = bar.absolute().top(bar_top).left(8).right(8).z(90).flex().itemsCenter().gap(8).passThrough()
                .children(&.{ spacer, nav_pill, pill, deck_pos });
            return bar;
        },
        .left => {
            const spacer = try ui.div(a);
            _ = spacer.flex1().h(ui.px(1)).passThrough();
            // Spans the width only to push the chips apart: its empty middle
            // must not swallow clicks meant for what lies under it.
            _ = bar.absolute().top(bar_top).left(8).right(8).z(90).flex().itemsCenter().gap(8).passThrough()
                .children(&.{ nav_pill, spacer, pill, deck_pos });
            return bar;
        },
    }
}

test "the deck pill rests by the window pill and moves left of the chat" {
    // Chat closed: right next to the window pill.
    try std.testing.expectEqual(@as(f32, 1000 - deck_gap - 200), deckLeft(1000, 200, 1366, 0));
    // Chat open (400 wide): left of the chat's edge, never under it.
    try std.testing.expectEqual(@as(f32, 1366 - 400 - deck_chat_room - 200), deckLeft(1000, 200, 1366, 400));
}
