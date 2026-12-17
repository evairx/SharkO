const std = @import("std");
const motor = @import("motor");
const models = @import("models");
const app_state = @import("app_state.zig");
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
    /// Stem of the logo inside assets.pak (app-html/logos/<logo>.png).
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
pub const heading_gap: f32 = 26;
pub const dot_px: f32 = 8;
pub const dot_space: f32 = 10;
pub const dots_h: f32 = dot_px + 12;
pub const dots_gap: f32 = 16;
pub const page_shift: f32 = 44;
pub const page_ms: f32 = 420;
pub const dot_dim: f32 = 0.35;

pub const page_w: f32 = card_w * per_page + card_gap * (per_page - 1);

pub const chevron_left_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M15 6l-6 6l6 6" /></svg>
;
pub const chevron_right_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M9 6l6 6l-6 6" /></svg>
;

/// Where the picker is: hidden until the backend is ready, shown while the intro waits, chosen once
/// a "Usar" button was pressed (the cards fade out and the flight to the input starts).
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

/// The look of one page while the carousel slides: `t` runs from 0 (first page) to 1 (second).
pub fn pagePose(page: usize, t: f32) ui.Motion {
    const shown = if (page == 0) 1 - t else t;
    const side: f32 = if (page == 0) -1 else 1;
    return .{ .opacity = shown, .x = side * (1 - shown) * page_shift, .move = true };
}

pub fn pageVisible(page: usize, t: f32) bool {
    return if (page == 0) t < 0.999 else t > 0.001;
}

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
    for (0..page_count) |p| {
        self.agent_page_motion[p].set(pagePose(p, t));
        self.agent_page_visible[p].set(pageVisible(p, t));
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

pub fn onUse(ctx: ?*anyopaque) void {
    const agent: *AgentContext = @ptrCast(@alignCast(ctx.?));
    const self = agent.state;
    if (agent.index / per_page != self.agents_page.load(.acquire)) return;
    if (self.agents_phase.cmpxchgStrong(@intFromEnum(Phase.shown), @intFromEnum(Phase.chosen), .acq_rel, .acquire) != null) return;
    self.chosen_agent.store(@intCast(agent.index), .release);
    motor.devtrace.mark("agente elegido: {s}.", .{agents[agent.index].name});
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
fn logoSource(a: std.mem.Allocator, stem: []const u8) ?[]u8 {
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
    const use_button = try ui.button(a, "Usar");
    _ = use_button.w(ui.px(124)).h(ui.px(34)).rounded(999)
        .bgColor(ui.rgba(control_bg)).border(1, control_border)
        .with(.{ .shadow = control_shadow })
        .colorHex(0xF4FAFF).fontSize(14).fontWeight(700)
        .hover_of(&.{ .{ .bg = ui.rgba(control_hover_bg) }, .{ .border = ui.border(1, control_hover_border) } })
        .on_click_fn(onUse, &state.agent_contexts[index]);

    const card = try ui.div(a);
    _ = card.w(ui.px(card_w)).h(ui.px(card_h)).flexShrink(0).flexCol().itemsCenter()
        .with(.{ .justify = .space_between }).padding(.{ .top = 22, .right = 18, .bottom = 20, .left = 18 })
        .rounded(20).bgColor(ui.rgba(0x7A071E38)).border(1, 0x4E3B72A6)
        .with(.{ .glass = .{ .blur = 18, .specular = 0.36 } })
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 8, .blur = 28, .spread = -8, .color = ui.rgba(0x30010914) } })
        .hover_of(&.{.{ .border = ui.border(1, 0x8A5094CC) }})
        .children(&.{ top, use_button });
    return card;
}

fn buildPage(a: std.mem.Allocator, state: *AppState, page: usize) !*ui.Element {
    var cards: [per_page]*ui.Element = undefined;
    var count: usize = 0;
    for (0..per_page) |slot| {
        const index = page * per_page + slot;
        if (index >= agent_count) break;
        cards[count] = try buildCard(a, state, index);
        count += 1;
    }
    const row = try ui.div(a);
    _ = row.absolute().left(0).top(0).w(ui.px(page_w)).h(ui.px(card_h)).flex().itemsCenter().justifyCenter()
        .gap(card_gap).children(cards[0..count]);
    try ui.motionStore(a, row, &state.agent_page_motion[page]);
    try ui.displayStore(a, row, &state.agent_page_visible[page], .flex, .none);
    return row;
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

/// The agent picker: a heading, two cards at a time, dots under them and an arrow near each screen edge.
/// The arrows, the dots and the mouse wheel move to the other two cards. A spacer under the dots
/// balances the heading, so the cards stay in the middle of the screen.
pub fn buildAgentPicker(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    var pages: [page_count]*ui.Element = undefined;
    for (&pages, 0..) |*page, p| page.* = try buildPage(a, state, p);
    const viewport = try ui.div(a);
    _ = viewport.relative().w(ui.px(page_w)).h(ui.px(card_h)).flexShrink(0).children(&pages);

    const left = try buildArrow(a, state, false);
    const right = try buildArrow(a, state, true);

    const dots = try buildDots(a, state);
    _ = dots.mt(dots_gap);

    const heading_text = try ui.textNode(a, "Elige tu agente");
    _ = heading_text.fontSize(24).fontWeight(900).colorHex(0xF0F9FF);
    const heading = try ui.div(a);
    _ = heading.wFull().h(ui.px(heading_h)).mb(heading_gap).flex().itemsCenter().justifyCenter()
        .with(.{ .pointer = false })
        .children(&.{heading_text});

    const spacer = try ui.div(a);
    _ = spacer.h(ui.px(heading_h + heading_gap - dots_gap - dots_h)).with(.{ .pointer = false });

    const column = try ui.div(a);
    _ = column.flexCol().itemsCenter().children(&.{ heading, viewport, dots, spacer });
    try ui.motionStore(a, column, &state.agents_motion);

    const layer = try ui.div(a);
    _ = layer.absolute().left(0).top(0).wFull().hFull().flex().itemsCenter().justifyCenter()
        .on_wheel_fn(onWheel, state)
        .children(&.{ left, right, column });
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

test "sliding the carousel swaps the two pages and hides the arrow with nothing behind it" {
    try std.testing.expectEqual(@as(f32, 1), pagePose(0, 0).opacity);
    try std.testing.expectEqual(@as(f32, 0), pagePose(1, 0).opacity);
    try std.testing.expect(pageVisible(0, 0) and !pageVisible(1, 0));
    try std.testing.expect(!pageVisible(0, 1) and pageVisible(1, 1));
    try std.testing.expectEqual(@as(f32, 0), pagePose(1, 1).x);
    try std.testing.expect(!arrowVisible(false, 0) and arrowVisible(true, 0));
    try std.testing.expect(arrowVisible(false, 1) and !arrowVisible(true, 1));
    try std.testing.expectEqual(@as(u8, 1), targetPage(0, .next));
    try std.testing.expectEqual(@as(u8, 1), targetPage(1, .next));
    try std.testing.expectEqual(@as(u8, 0), targetPage(1, .prev));
    try std.testing.expectEqual(@as(u8, 1), targetPage(0, .second));
}
