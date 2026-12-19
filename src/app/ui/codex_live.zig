const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const app_state = @import("app_state.zig");
const chat = @import("chat.zig");
const status_mod = @import("codex_status.zig");
const ui_file = @import("../ui.zig");
const ui = motor.ui;
const w = motor.win32;
const AppState = app_state.AppState;
const chat_slots = ui_file.chat_slots;

pub const Live = struct {
    a: std.mem.Allocator,
    status: status_mod.Status,
    thinking: [chat_slots]ui.Store(bool) = undefined,
    thinking_row: ?usize = null,
    status_on: bool = false,
    started_ns: i64 = 0,
    clock: motion.Clock = .{},
    received: std.ArrayListUnmanaged(u8) = .{},
    shown: f32 = 0,
    shown_bytes: usize = 0,
    stream_done: bool = false,
    active: bool = false,

    pub fn init(a: std.mem.Allocator) Live {
        var self = Live{ .a = a, .status = status_mod.Status.init(a) };
        for (&self.thinking) |*t| t.* = ui.stores(bool, a, false);
        return self;
    }

    pub fn deinit(self: *Live) void {
        self.status.deinit();
        for (&self.thinking) |*t| t.deinit();
        self.received.deinit(self.a);
    }
};

fn live(state: *AppState) *Live {
    return &state.codex_ui.live;
}

fn placeStatus(state: *AppState, on: bool) void {
    const l = live(state);
    const want: ?usize = if (on and state.chat_count > 0) state.chat_count - 1 else null;
    if (std.meta.eql(l.thinking_row, want)) return;
    if (l.thinking_row) |row| l.thinking[row].set(false);
    if (want) |row| l.thinking[row].set(true);
    l.thinking_row = want;
}

pub fn start(state: *AppState) void {
    const l = live(state);
    l.received.clearRetainingCapacity();
    l.shown = 0;
    l.shown_bytes = 0;
    l.stream_done = false;
    l.active = true;
    l.clock.reset();
    chat.replaceLastChat(state, "");
    setStatus(state, status_mod.label_thinking);
}

pub fn setStatus(state: *AppState, label: []const u8) void {
    const l = live(state);
    if (l.received.items.len > 0) return;
    if (!l.status_on) {
        l.started_ns = w.clockNow();
        l.status.resetElapsed();
    }
    l.status.setLabel(label);
    l.status_on = true;
    placeStatus(state, true);
}

pub fn showText(state: *AppState, text: []const u8) void {
    const l = live(state);
    l.status_on = false;
    placeStatus(state, false);
    chat.replaceLastChat(state, text);
}

pub fn finish(state: *AppState, text: ?[]const u8) void {
    const l = live(state);
    l.status_on = false;
    placeStatus(state, false);
    if (text) |t| chat.replaceLastChat(state, t);
    l.active = false;
}

pub fn sync(state: *AppState) void {
    const l = live(state);
    state.codex_ui.engine.syncReply(&l.received, l.a);
}

pub fn frame(state: *AppState) void {
    const l = live(state);
    if (!l.active) return;
    const now = w.clockNow();
    const dt = l.clock.tick(now);
    if (l.status_on and l.received.items.len > 0) {
        l.status_on = false;
        placeStatus(state, false);
    }
    if (l.status_on) {
        placeStatus(state, true);
        const elapsed_s: f32 = @floatCast(@as(f64, @floatFromInt(now - l.started_ns)) / std.time.ns_per_s);
        l.status.animate(elapsed_s);
        l.status.setElapsed(@intFromFloat(@floor(elapsed_s)));
        return;
    }
    const total = l.received.items.len;
    if (l.shown_bytes < total) {
        l.shown = status_mod.revealStep(l.shown, @floatFromInt(total), dt);
        const end = status_mod.utf8Floor(l.received.items, @intFromFloat(l.shown));
        if (end != l.shown_bytes) {
            l.shown_bytes = end;
            chat.replaceLastChat(state, l.received.items[0..end]);
        }
    }
    if (l.stream_done and l.shown_bytes == total) finish(state, null);
}
