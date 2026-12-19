const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const app_state = @import("app_state.zig");
const chat = @import("chat.zig");
const status_mod = @import("codex_status.zig");
const w = motor.win32;
const AppState = app_state.AppState;

/// Codex's reply while it is written: the status shown before the first
/// words ("Pensando", "Editando"...) and the text revealed at a steady pace.
/// The reply is always the last message of the chat log.
pub const Live = struct {
    a: std.mem.Allocator,
    status: status_mod.Status = .{},
    status_on: bool = false,
    started_ns: i64 = 0,
    turn_started_ns: i64 = 0,
    clock: motion.Clock = .{},
    received: std.ArrayListUnmanaged(u8) = .{},
    shown: f32 = 0,
    shown_bytes: usize = 0,
    stream_done: bool = false,
    active: bool = false,

    pub fn init(a: std.mem.Allocator) Live {
        return .{ .a = a };
    }

    pub fn deinit(self: *Live) void {
        self.received.deinit(self.a);
    }

    /// Seconds the status has been on (what the chat shows beside it).
    pub fn statusSeconds(self: *const Live, now_ns: i64) f32 {
        if (!self.status_on) return 0;
        return @floatCast(@as(f64, @floatFromInt(now_ns - self.started_ns)) / std.time.ns_per_s);
    }
};

fn live(state: *AppState) *Live {
    return &state.codex_ui.live;
}

fn setLive(state: *AppState, on: bool) void {
    if (state.chat_log.last()) |m| {
        if (m.agent) m.live = on;
    }
}

pub fn start(state: *AppState) void {
    const l = live(state);
    l.received.clearRetainingCapacity();
    l.shown = 0;
    l.shown_bytes = 0;
    l.stream_done = false;
    l.active = true;
    l.clock.reset();
    l.turn_started_ns = w.clockNow();
    chat.replaceLastChat(state, "");
    setLive(state, true);
    setStatus(state, status_mod.label_thinking);
}

pub fn setStatus(state: *AppState, label: []const u8) void {
    const l = live(state);
    if (l.received.items.len > 0) return;
    if (!l.status_on) l.started_ns = w.clockNow();
    l.status.setLabel(label);
    l.status_on = true;
}

pub fn showText(state: *AppState, text: []const u8) void {
    const l = live(state);
    l.status_on = false;
    chat.replaceLastChat(state, text);
}

pub fn finish(state: *AppState, text: ?[]const u8) void {
    const l = live(state);
    const was_active = l.active;
    l.status_on = false;
    if (text) |t| chat.replaceLastChat(state, t);
    if (was_active) {
        if (state.chat_log.last()) |m| {
            if (m.agent and m.live) {
                const ns = w.clockNow() - l.turn_started_ns;
                m.worked_s = @divFloor(ns, std.time.ns_per_s);
            }
        }
    }
    setLive(state, false);
    l.active = false;
}

/// Ends the reply without a word (undo and regenerate cut it away).
pub fn drop(state: *AppState) void {
    const l = live(state);
    l.status_on = false;
    l.active = false;
    l.received.clearRetainingCapacity();
    setLive(state, false);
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
    if (l.status_on and l.received.items.len > 0) l.status_on = false;
    if (l.status_on) return;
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
