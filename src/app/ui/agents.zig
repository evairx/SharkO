const std = @import("std");
const motor = @import("motor");
const models = @import("models");
const app_state = @import("app_state.zig");
const codex_chat = @import("codex_chat.zig");
const cmdc_chat = @import("cmdc_chat.zig");
const agy_chat = @import("agy_chat.zig");
const ui_file = @import("../ui.zig");
const ui = motor.ui;
const AppState = app_state.AppState;
const wakeEffects = app_state.wakeEffects;
const control_bg = ui_file.control_bg;
const control_border = ui_file.control_border;
const control_hover_bg = ui_file.control_hover_bg;
const control_hover_border = ui_file.control_hover_border;
const control_shadow = ui_file.control_shadow;

pub const Agent = struct {
    name: []const u8,
    /// Stem of the logo inside assets.pak (src/app/logos/<logo>.png).
    logo: []const u8,
    /// Shown in a small badge only when the logo is missing from the pak.
    letter: []const u8,
    /// Size of the logo on the card. A wide logo gets more width so it looks as big as the square ones.
    logo_w: f32 = logo_px,
    logo_h: f32 = logo_px,
};

pub const agents = [_]Agent{
    .{ .name = "Antigravity", .logo = "logo-antigravity", .letter = "A" },
    .{ .name = "Codex", .logo = "logo-codex", .letter = "X" },
    .{ .name = "Claude", .logo = "logo-claude", .letter = "C", .logo_w = 66, .logo_h = 42 },
    .{ .name = "CommandCode", .logo = "logo-commandcode", .letter = "C" },
};

pub const agent_count = agents.len;
pub const per_page = 2;
pub const page_count = (agent_count + per_page - 1) / per_page;

pub const card_w: f32 = 236;
pub const card_h: f32 = 184;
pub const card_gap: f32 = 16;
pub const logo_px: f32 = 44;
pub const arrow_px: f32 = 56;
pub const arrow_icon_px: f32 = 40;
/// Arrows sit near the screen edges, this far in.
pub const arrow_edge: f32 = 48;
pub const heading_h: f32 = 30;
/// The heading sits this far below the top of the screen, well apart from the cards.
pub const heading_top: f32 = 64;
pub const dot_px: f32 = 8;
pub const dot_space: f32 = 10;
pub const dots_h: f32 = dot_px + 12;
/// The dots sit at the bottom, centered, on the same line as the version at the bottom left.
pub const dots_bottom: f32 = 22;
pub const dot_dim: f32 = 0.35;

pub const page_w: f32 = card_w * per_page + card_gap * (per_page - 1);
/// The cards stand in one row, one card_stride apart; a page change slides the whole row by page_stride.
pub const card_stride: f32 = card_w + card_gap;
pub const page_stride: f32 = card_stride * per_page;
/// A card fades out over this distance once it leaves the two-card window.
pub const fade_span: f32 = card_w * 0.9;
/// Stiffness of the critically damped spring that moves the row (rad/s). 13 settles in about half a second.
pub const spring_omega: f32 = 13;

pub const chevron_left_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M15 6l-6 6l6 6" /></svg>
;
pub const chevron_right_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M9 6l6 6l-6 6" /></svg>
;

/// Where the picker is: hidden until the backend is ready, shown while the intro waits, chosen once
/// a "Seleccionar" button was pressed (the cards fade out and the flight to the input starts).
pub const Phase = enum(u8) { hidden, shown, chosen };

pub const hidden_pose: ui.Motion = .{ .opacity = 0, .scale = 0.96 };

pub const AgentContext = struct {
    state: *AppState,
    index: usize,
};

pub const Nav = enum { prev, next, first, second };

pub const NavContext = struct {
    state: *AppState,
    nav: Nav,
};

/// Two arrows and one dot per page.
pub const nav_count = 2 + page_count;

/// The look of one card while the row slides: `t` runs from 0 (first page) to 1 (second).
/// The whole row moves together; a card is fully there inside the two-card window and fades
/// smoothly (smoothstep) as it slides out, so two cards never sit on top of each other.
pub fn cardPose(index: usize, t: f32) ui.Motion {
    const shift = -t * page_stride;
    const left = @as(f32, @floatFromInt(index)) * card_stride + shift;
    const out = @max(@as(f32, 0), @max(-left, left + card_w - page_w));
    const k = std.math.clamp(out / fade_span, 0, 1);
    const fade = k * k * (3 - 2 * k);
    // moveTo sets the card's left inside the window, so x is the card's own place in the row.
    return .{ .opacity = 1 - fade, .scale = 1 - 0.05 * fade, .x = left, .y = 0, .move = true };
}

pub fn cardVisible(index: usize, t: f32) bool {
    return cardPose(index, t).opacity > 0.002;
}

/// A critically damped spring for the row's position, stepped with the real time between frames,
/// so it moves the same at 30 or 120 FPS and turns around smoothly if the page changes mid-slide.
pub const PageSpring = struct {
    x: f32 = 0,
    v: f32 = 0,
    target: f32 = 0,
    last_ns: i64 = 0,
    active: bool = false,

    pub fn retarget(self: *PageSpring, target: f32, now_ns: i64) void {
        self.target = target;
        if (!self.active) self.last_ns = now_ns;
        self.active = true;
    }

    /// Exact step of x'' = w^2 (target - x) - 2 w x'. Returns true while moving and on the frame it lands.
    pub fn step(self: *PageSpring, now_ns: i64) bool {
        if (!self.active) return false;
        const dt_raw: f32 = @as(f32, @floatFromInt(@max(now_ns - self.last_ns, 0))) / std.time.ns_per_s;
        const dt = @min(dt_raw, 0.25);
        self.last_ns = now_ns;
        const w = spring_omega;
        const d = self.x - self.target;
        const c = self.v + w * d;
        const e = @exp(-w * dt);
        self.x = self.target + (d + c * dt) * e;
        self.v = (self.v - w * c * dt) * e;
        if (@abs(self.x - self.target) < 0.0005 and @abs(self.v) < 0.005) {
            self.x = self.target;
            self.v = 0;
            self.active = false;
        }
        return true;
    }

    /// Where the row is, kept inside the two pages.
    pub fn value(self: *const PageSpring) f32 {
        return std.math.clamp(self.x, 0, @as(f32, @floatFromInt(page_count - 1)));
    }
};

fn arrowReach(right: bool, t: f32) f32 {
    return if (right) 1 - t else t;
}

/// An arrow fades out as its side runs out of pages, and is gone once there is nothing there.
pub fn arrowPose(right: bool, t: f32) ui.Motion {
    return .{ .opacity = arrowReach(right, t) };
}

pub fn arrowVisible(right: bool, t: f32) bool {
    return arrowReach(right, t) > 0.001;
}

/// A dot is bright and a bit bigger while its page shows.
pub fn dotPose(page: usize, t: f32) ui.Motion {
    const shown = if (page == 0) 1 - t else t;
    return .{ .opacity = dot_dim + (1 - dot_dim) * shown, .scale = 1 + 0.25 * shown };
}

/// Puts every piece of the carousel where `t` says. Called from the effects thread.
pub fn applyPage(self: *AppState, t: f32) void {
    for (0..agent_count) |i| {
        self.agent_card_motion[i].set(cardPose(i, t));
        self.agent_card_visible[i].set(cardVisible(i, t));
    }
    for (0..2) |side| {
        const right = side == 1;
        self.agent_arrow_motion[side].set(arrowPose(right, t));
        self.agent_arrow_visible[side].set(arrowVisible(right, t));
    }
    for (0..page_count) |p| self.agent_dot_motion[p].set(dotPose(p, t));
}

fn targetPage(current: u8, nav: Nav) u8 {
    return switch (nav) {
        .prev => if (current > 0) current - 1 else 0,
        .next => if (current + 1 < page_count) current + 1 else current,
        .first => 0,
        .second => 1,
    };
}

fn goTo(self: *AppState, nav: Nav) void {
    if (self.agents_phase.load(.acquire) != @intFromEnum(Phase.shown)) return;
    const current = self.agents_page.load(.acquire);
    const target = targetPage(current, nav);
    if (target == current) return;
    self.agents_page.store(target, .release);
    motor.devtrace.mark("agentes: página {d} de {d}.", .{ target + 1, page_count });
    wakeEffects(self);
}

fn onNav(ctx: ?*anyopaque) void {
    const nav: *NavContext = @ptrCast(@alignCast(ctx.?));
    goTo(nav.state, nav.nav);
}

fn onWheel(delta: f32, ctx: ?*anyopaque) void {
    const self: *AppState = @ptrCast(@alignCast(ctx.?));
    motor.devtrace.mark("agentes: rueda {d:.1}.", .{delta});
    if (delta < 0) goTo(self, .next) else if (delta > 0) goTo(self, .prev);
}

pub fn onSelect(ctx: ?*anyopaque) void {
    const agent: *AgentContext = @ptrCast(@alignCast(ctx.?));
    const self = agent.state;
    if (agent.index / per_page != self.agents_page.load(.acquire)) return;
    if (self.agents_phase.load(.acquire) != @intFromEnum(Phase.shown)) return;
    const codex_ok = codex_chat.select(self, agent.index);
    const cmdc_ok = cmdc_chat.select(self, agent.index);
    const agy_ok = agy_chat.select(self, agent.index);
    if (!codex_ok or !cmdc_ok or !agy_ok) return;
    choose(self, agent.index);
}

pub fn choose(self: *AppState, index: usize) void {
    if (self.agents_phase.cmpxchgStrong(@intFromEnum(Phase.shown), @intFromEnum(Phase.chosen), .acq_rel, .acquire) != null) return;
    self.chosen_agent.store(@intCast(index), .release);
    motor.devtrace.mark("agente elegido: {s}.", .{agents[index].name});
    self.ocean_mutex.lock();
    self.ocean.hold_intro = false;
    self.ocean_mutex.unlock();
    wakeEffects(self);
}

/// Called from the ocean's paint while its mutex is held: shows the cards once the intro waits.
pub fn revealWhenWaiting(self: *AppState) void {
    if (self.ocean.intro.phase != .waiting) return;
    if (self.agents_phase.cmpxchgStrong(@intFromEnum(Phase.hidden), @intFromEnum(Phase.shown), .acq_rel, .acquire) != null) return;
    self.agents_visible.set(true);
    wakeEffects(self);
}

/// The logo as a data URI, read from assets.pak. Null when it is missing (the card shows a letter).
pub fn logoSource(a: std.mem.Allocator, stem: []const u8) ?[]u8 {
    const p = models.find(stem) orelse {
        motor.devtrace.mark("ERROR: {s} no viene en assets.pak.", .{stem});
        return null;
    };
    const png = motor.packed_asset.inflate(a, p.data, p.size) catch |err| {
        motor.devtrace.mark("ERROR: no pude desempacar {s} ({s}).", .{ stem, @errorName(err) });
        return null;
    };
    defer a.free(png);
    const prefix = "data:image/png;base64,";
    const enc = std.base64.standard.Encoder;
    const out = a.alloc(u8, prefix.len + enc.calcSize(png.len)) catch return null;
    @memcpy(out[0..prefix.len], prefix);
    _ = enc.encode(out[prefix.len..], png);
    return out;
}

fn buildLogo(a: std.mem.Allocator, agent: Agent) !*ui.Element {
    if (logoSource(a, agent.logo)) |source| {
        defer a.free(source);
        const picture = try ui.image(a, source);
        _ = picture.w(ui.px(agent.logo_w)).h(ui.px(agent.logo_h)).flexShrink(0).with(.{ .pointer = false });
        const slot = try ui.div(a);
        _ = slot.h(ui.px(logo_px)).flexShrink(0).flex().itemsCenter().justifyCenter()
            .with(.{ .pointer = false })
            .children(&.{picture});
        return slot;
    }
    const letter = try ui.textNode(a, agent.letter);
    _ = letter.fontSize(24).fontWeight(900).colorHex(0xF4FAFF);
    const badge = try ui.div(a);
    _ = badge.w(ui.px(logo_px)).h(ui.px(logo_px)).flexShrink(0).rounded(16).flex().itemsCenter().justifyCenter()
        .bgColor(ui.rgba(0xFF1B6FA8)).border(1, 0xFF4E9CD3)
        .with(.{ .pointer = false })
        .children(&.{letter});
    return badge;
}

fn buildCard(a: std.mem.Allocator, state: *AppState, index: usize) !*ui.Element {
    const agent = agents[index];
    const logo = try buildLogo(a, agent);

    const name = try ui.textNode(a, agent.name);
    _ = name.fontSize(18).fontWeight(900).colorHex(0xF4FAFF).with(.{ .pointer = false });

    const top = try ui.div(a);
    _ = top.flexCol().itemsCenter().gap(12).with(.{ .pointer = false }).children(&.{ logo, name });

    state.agent_contexts[index] = .{ .state = state, .index = index };
    const select_button = try ui.button(a, "");
    _ = select_button.w(ui.px(124)).h(ui.px(34)).rounded(999)
        .bgColor(ui.rgba(control_bg)).border(1, control_border)
        .with(.{ .shadow = control_shadow })
        .colorHex(0xF4FAFF).fontSize(14).fontWeight(700)
        .hover_of(&.{ .{ .bg = ui.rgba(control_hover_bg) }, .{ .border = ui.border(1, control_hover_border) } })
        .on_click_fn(onSelect, &state.agent_contexts[index]);
    if (index == agy_chat.agy_index) {
        try agy_chat.buildSelectButtonContent(a, state, index, select_button);
    } else if (index == cmdc_chat.cmdc_index) {
        try cmdc_chat.buildSelectButtonContent(a, state, index, select_button);
    } else {
        try codex_chat.buildSelectButtonContent(a, state, index, select_button);
    }

    const card = try ui.div(a);
    _ = card.w(ui.px(card_w)).h(ui.px(card_h)).flexShrink(0).flexCol().itemsCenter()
        .with(.{ .justify = .space_between }).padding(.{ .top = 22, .right = 18, .bottom = 20, .left = 18 })
        .rounded(20).bgColor(ui.rgba(0x7A071E38)).border(1, 0x4E3B72A6)
        .with(.{ .glass = .{ .blur = 18, .specular = 0.36 } })
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 8, .blur = 28, .spread = -8, .color = ui.rgba(0x30010914) } })
        .hover_of(&.{.{ .border = ui.border(1, 0x8A5094CC) }})
        .children(&.{ top, select_button });
    _ = card.absolute().left(@as(f32, @floatFromInt(index)) * card_stride).top(0);
    try ui.motionStore(a, card, &state.agent_card_motion[index]);
    try ui.displayStore(a, card, &state.agent_card_visible[index], .flex, .none);
    return card;
}

/// A bare chevron near one edge of the screen, in a strip as tall as the screen so it stays
/// centered on the cards. Hidden when there is no page on its side.
fn buildArrow(a: std.mem.Allocator, state: *AppState, right: bool) !*ui.Element {
    const icon = try ui.svg(a, if (right) chevron_right_svg else chevron_left_svg);
    _ = icon.w(ui.px(arrow_icon_px)).h(ui.px(arrow_icon_px)).with(.{ .pointer = false });
    const slot: usize = if (right) 1 else 0;
    state.agent_nav[slot] = .{ .state = state, .nav = if (right) .next else .prev };
    const button = try ui.button(a, "");
    _ = button.w(ui.px(arrow_px)).h(ui.px(arrow_px)).flexShrink(0)
        .colorHex(0xC8E2F6)
        .hover_of(&.{.{ .color = ui.rgb(0xFFFFFF) }})
        .on_click_fn(onNav, &state.agent_nav[slot])
        .children(&.{icon});
    try ui.motionStore(a, button, &state.agent_arrow_motion[slot]);
    try ui.displayStore(a, button, &state.agent_arrow_visible[slot], .flex, .none);

    const strip = try ui.div(a);
    _ = strip.absolute().top(0).hFull().w(ui.px(arrow_px + arrow_edge * 2)).flex().itemsCenter().justifyCenter()
        .children(&.{button});
    if (right) _ = strip.right(0) else _ = strip.left(0);
    return strip;
}

fn buildDots(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    var dots: [page_count]*ui.Element = undefined;
    for (&dots, 0..) |*dot, page| {
        const mark = try ui.div(a);
        _ = mark.w(ui.px(dot_px)).h(ui.px(dot_px)).rounded(999).bgColor(ui.rgba(0xFFF4FAFF)).with(.{ .pointer = false });
        try ui.motionStore(a, mark, &state.agent_dot_motion[page]);
        state.agent_nav[2 + page] = .{ .state = state, .nav = if (page == 0) .first else .second };
        const hit = try ui.button(a, "");
        _ = hit.w(ui.px(dot_px + dot_space)).h(ui.px(dots_h)).flex().itemsCenter().justifyCenter()
            .on_click_fn(onNav, &state.agent_nav[2 + page])
            .children(&.{mark});
        dot.* = hit;
    }
    const row = try ui.div(a);
    _ = row.h(ui.px(dots_h)).flex().itemsCenter().children(&dots);
    return row;
}

/// The agent picker: the heading near the top, two cards in the middle, the dots at the bottom
/// center and an arrow near each screen edge. The arrows, the dots and the mouse wheel slide the
/// row of cards to the other two.
pub fn buildAgentPicker(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    var cards: [agent_count + 1]*ui.Element = undefined;
    for (cards[0..agent_count], 0..) |*card, i| card.* = try buildCard(a, state, i);
    cards[agent_count] = try codex_chat.buildLoginError(a, state);
    const viewport = try ui.div(a);
    _ = viewport.relative().w(ui.px(page_w)).h(ui.px(card_h)).flexShrink(0).children(&cards);
    const middle = try ui.div(a);
    _ = middle.absolute().left(0).top(0).wFull().hFull().flex().itemsCenter().justifyCenter()
        .children(&.{viewport});

    const heading_text = try ui.textNode(a, "Elige tu agente");
    _ = heading_text.fontSize(26).fontWeight(900).colorHex(0xF0F9FF);
    const heading = try ui.div(a);
    _ = heading.absolute().left(0).top(heading_top).wFull().h(ui.px(heading_h)).flex().itemsCenter().justifyCenter()
        .with(.{ .pointer = false })
        .children(&.{heading_text});

    const dots = try buildDots(a, state);
    const dots_row = try ui.div(a);
    _ = dots_row.absolute().left(0).bottom(dots_bottom).wFull().h(ui.px(dots_h)).flex().itemsCenter().justifyCenter()
        .children(&.{dots});

    const stage = try ui.div(a);
    _ = stage.absolute().left(0).top(0).wFull().hFull().children(&.{ middle, heading, dots_row });
    try ui.motionStore(a, stage, &state.agents_motion);

    const left = try buildArrow(a, state, false);
    const right = try buildArrow(a, state, true);

    const layer = try ui.div(a);
    _ = layer.absolute().left(0).top(0).wFull().hFull()
        .on_wheel_fn(onWheel, state)
        .children(&.{ stage, left, right });
    try ui.displayStore(a, layer, &state.agents_visible, .flex, .none);
    return layer;
}

test "the carousel shows Antigravity and Codex first, then Claude and CommandCode" {
    try std.testing.expectEqualStrings("Antigravity", agents[0].name);
    try std.testing.expectEqualStrings("Codex", agents[1].name);
    try std.testing.expectEqualStrings("Claude", agents[2].name);
    try std.testing.expectEqualStrings("CommandCode", agents[3].name);
    try std.testing.expectEqual(@as(usize, 2), page_count);
}

test "the row slides as one and only the two cards of the page show" {
    try std.testing.expectEqual(@as(f32, 1), cardPose(0, 0).opacity);
    try std.testing.expectEqual(@as(f32, 1), cardPose(1, 0).opacity);
    try std.testing.expect(!cardVisible(2, 0) and !cardVisible(3, 0));
    try std.testing.expect(!cardVisible(0, 1) and !cardVisible(1, 1));
    try std.testing.expectEqual(@as(f32, 1), cardPose(2, 1).opacity);
    try std.testing.expectEqual(@as(f32, 1), cardPose(3, 1).opacity);
    try std.testing.expectEqual(@as(f32, 0), cardPose(0, 0).x);
    try std.testing.expectEqual(card_stride, cardPose(1, 0).x);
    try std.testing.expectEqual(@as(f32, 0), cardPose(2, 1).x);
    try std.testing.expectEqual(cardPose(0, 0.5).x + 3 * card_stride, cardPose(3, 0.5).x);
    try std.testing.expect(!arrowVisible(false, 0) and arrowVisible(true, 0));
    try std.testing.expect(arrowVisible(false, 1) and !arrowVisible(true, 1));
    try std.testing.expectEqual(@as(u8, 1), targetPage(0, .next));
    try std.testing.expectEqual(@as(u8, 0), targetPage(1, .prev));
}

test "the spring lands on the page at any frame rate and never overshoots" {
    for ([_]i64{ 8, 16, 33, 100 }) |ms| {
        var s = PageSpring{};
        s.retarget(1, 0);
        var now: i64 = 0;
        var peak: f32 = 0;
        var frames: usize = 0;
        while (s.step(now) and frames < 1000) : (frames += 1) {
            peak = @max(peak, s.x);
            now += ms * std.time.ns_per_ms;
        }
        try std.testing.expectEqual(@as(f32, 1), s.x);
        try std.testing.expect(peak <= 1.0001);
        try std.testing.expect(@as(f32, @floatFromInt(now)) / std.time.ns_per_ms < 1500);
    }
}
