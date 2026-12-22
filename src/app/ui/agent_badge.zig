//! The chosen agent's logo and its model, at the bottom right of both
//! message boxes, the first screen's and the chat's (developer, 2026-12-21):
//! the model only, never its effort, the same for every agent.

const std = @import("std");
const motor = @import("motor");
const agy = @import("../agy.zig");
const cmdc = @import("../cmdc.zig");
const codex = @import("../codex.zig");
const app_state = @import("app_state.zig");
const agents = @import("agents.zig");
const agy_chat = @import("agy_chat.zig");
const cmdc_chat = @import("cmdc_chat.zig");
const codex_chat = @import("codex_chat.zig");
const ui = motor.ui;
const AppState = app_state.AppState;

const logo_h: f32 = 16;
/// Decoded this big: sharp up to 200 % scaling, and light.
const logo_side: u32 = 48;
const text_color: u32 = 0xFFFFFF;

pub const Badge = struct {
    shown: ui.Store(bool),
    name: ui.Store([]const u8),
    /// One per agent: true for the chosen one's logo.
    logos: [agents.agents.len]ui.Store(bool),
    /// The store compares text by content, so a new name goes into the
    /// buffer it is not reading.
    bufs: [2][agy.model_name_len]u8 = undefined,
    at: u1 = 0,
    agent: ?usize = null,
    codex_busy: bool = false,

    pub fn init(a: std.mem.Allocator) Badge {
        var badge: Badge = .{ .shown = ui.stores(bool, a, false), .name = ui.stores([]const u8, a, ""), .logos = undefined };
        for (&badge.logos) |*logo| logo.* = ui.stores(bool, a, false);
        return badge;
    }

    pub fn deinit(self: *Badge) void {
        for (&self.logos) |*logo| logo.deinit();
        self.shown.deinit();
        self.name.deinit();
    }
};

/// An agent's logo, decoded right here: assets.pak leaves RAM as soon as the
/// interface is built, long before an agent is chosen.
fn buildLogo(a: std.mem.Allocator, agent: agents.Agent) !*ui.Element {
    const logo = try ui.image(a, "");
    _ = logo.w(ui.px(logo_h * agent.logo_w / agent.logo_h)).h(ui.px(logo_h)).flexShrink(0).with(.{ .pointer = false });
    const source = agents.logoSource(a, agent.logo) orelse return logo;
    defer a.free(source);
    var prepared = try ui.PreparedImage.load(logo.a, source, false, logo_side, .whole);
    defer prepared.deinit();
    try logo.setImagePrepared(&prepared);
    return logo;
}

/// The logo and the model, for one of the message boxes.
pub fn build(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const badge = &state.agent_badge;
    const row = try ui.div(a);
    _ = row.flexShrink(0).flex().itemsCenter().gap(6).with(.{ .pointer = false });
    for (agents.agents, &badge.logos) |agent, *chosen| {
        const logo = try buildLogo(a, agent);
        try ui.displayStore(a, logo, chosen, .block, .none);
        _ = row.children(&.{logo});
    }
    const name = try ui.textStore([]const u8, a, &badge.name, "", "");
    _ = name.fontSize(13).fontWeight(700).colorHex(text_color).with(.{ .pointer = false });
    _ = row.children(&.{name});
    try ui.displayStore(a, row, &badge.shown, .flex, .none);
    return row;
}

/// Follows the chosen agent and the model it uses, once per frame on the
/// render thread; it works only when one of them changes.
pub fn pump(state: *AppState) void {
    if (state.agents_phase.load(.acquire) != @intFromEnum(agents.Phase.chosen)) return;
    const badge = &state.agent_badge;
    const index: usize = state.chosen_agent.load(.acquire);
    const changed = badge.agent != index;
    if (changed) {
        badge.agent = index;
        for (&badge.logos, 0..) |*logo, i| logo.set(i == index);
    }
    if (index == agy_chat.agy_index) {
        var buf: [agy.model_name_len]u8 = undefined;
        setName(badge, state.agy_ui.engine.model.copy(&buf) orelse agy.model_label);
    } else if (index == codex_chat.codex_index) {
        // The model follows the account's plan, read again around each turn.
        const busy = state.codex_ui.engine.isBusy();
        if (changed or busy != badge.codex_busy) setName(badge, codex.modelLabel(state.codex_ui.engine.currentModel()));
        badge.codex_busy = busy;
    } else if (index == cmdc_chat.cmdc_index) {
        setName(badge, cmdc.model_label);
    } else if (changed) {
        setName(badge, agents.agents[index].name);
    }
    badge.shown.set(true);
}

fn setName(badge: *Badge, name: []const u8) void {
    if (std.mem.eql(u8, badge.name.get(), name)) return;
    badge.at ^= 1;
    const buf = &badge.bufs[badge.at];
    const len = @min(name.len, buf.len);
    @memcpy(buf[0..len], name[0..len]);
    badge.name.set(buf[0..len]);
}

test "a new model name replaces the one shown" {
    var badge = Badge.init(std.testing.allocator);
    defer badge.deinit();
    setName(&badge, "Gemini Helium");
    try std.testing.expectEqualStrings("Gemini Helium", badge.name.get());
    setName(&badge, "Gemini Flash");
    try std.testing.expectEqualStrings("Gemini Flash", badge.name.get());
    setName(&badge, cmdc.model_label);
    try std.testing.expectEqualStrings("DeepSeek V4.1 Flash", badge.name.get());
}

test "every agent's logo is decoded when the box is built" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for (agents.agents) |agent| {
        const logo = try buildLogo(arena.allocator(), agent);
        const media = logo.media_state orelse return error.TestUnexpectedResult;
        try std.testing.expect(media.nat_w > 0 and media.nat_h > 0);
    }
}
