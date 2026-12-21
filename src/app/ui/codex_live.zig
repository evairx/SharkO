const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const app_state = @import("app_state.zig");
const chat = @import("chat.zig");
const status_mod = @import("codex_status.zig");
const chat_log = @import("chat_log.zig");
const chat_steps = @import("chat_steps.zig");
const agent_actions = @import("agent_actions.zig");
const codex = @import("../codex.zig");
const w = motor.win32;
const AppState = app_state.AppState;

/// Codex's turn while it runs, as the Codex CLI shows one: the steps of its
/// work (notes before its tool calls, each call, its plan), the status while
/// it thinks ("Pensando", "Editando" or its reasoning's heading, with the
/// seconds since the turn started) and the message being written, revealed
/// at a steady pace. The turn is always the last message of the chat log.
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
    /// The engine's message number the text above belongs to.
    gen: u32 = 0,
    /// The revision of each engine step already copied into the chat.
    revs: std.ArrayListUnmanaged(u32) = .{},
    heading: [codex.max_heading]u8 = undefined,
    heading_len: usize = 0,
    /// The status shows under text already written (the agent went quiet
    /// to work): how much text there was then. New text takes it away.
    pause_at: ?usize = null,
    /// When the text last grew: once it has been quiet a moment with the
    /// turn still running, the status comes back under it on its own (the
    /// agent may be writing its next edits, which arrive all at once).
    grew_ns: i64 = 0,

    pub fn init(a: std.mem.Allocator) Live {
        return .{ .a = a };
    }

    pub fn deinit(self: *Live) void {
        self.received.deinit(self.a);
        self.revs.deinit(self.a);
    }

    /// Seconds since the turn started (beside the status).
    pub fn workSeconds(self: *const Live, now_ns: i64) f32 {
        return @floatCast(@as(f64, @floatFromInt(@max(now_ns - self.turn_started_ns, 0))) / std.time.ns_per_s);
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

/// How long the text may stay still, typed out, before the status shows
/// under it while the turn runs.
const quiet_ns: i64 = 900 * std.time.ns_per_ms;

pub fn start(state: *AppState) void {
    const l = live(state);
    l.received.clearRetainingCapacity();
    l.shown = 0;
    l.shown_bytes = 0;
    l.stream_done = false;
    l.active = true;
    l.revs.clearRetainingCapacity();
    l.heading_len = 0;
    l.pause_at = null;
    l.gen = state.codex_ui.engine.reply_gen;
    l.clock.reset();
    l.turn_started_ns = w.clockNow();
    l.grew_ns = l.turn_started_ns;
    chat.replaceLastChat(state, "");
    setLive(state, true);
    setStatus(state, status_mod.label_thinking);
}

pub fn setStatus(state: *AppState, label: []const u8) void {
    const l = live(state);
    if (l.received.items.len > 0) return;
    const now = w.clockNow();
    l.status.setLabel(label, now);
    if (!l.status_on) {
        l.started_ns = now;
        l.status.settle();
    }
    l.status_on = true;
}

/// The agent went quiet after writing some text (it is preparing its next
/// step): the status shows under that text until more text arrives, and the
/// text keeps being typed in meanwhile.
pub fn pauseStatus(state: *AppState, label: []const u8) void {
    const l = live(state);
    if (l.received.items.len == 0) return setStatus(state, label);
    const now = w.clockNow();
    l.status.setLabel(label, now);
    if (!l.status_on) {
        l.started_ns = now;
        l.status.settle();
    }
    l.status_on = true;
    l.pause_at = l.received.items.len;
}

/// The label the status takes if it comes back on its own (the agent went
/// quiet while writing): says nothing new while the status shows.
pub fn quietLabel(state: *AppState, label: []const u8) void {
    const l = live(state);
    if (l.status_on) return;
    l.status.setLabel(label, w.clockNow());
    l.status.settle();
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
    l.pause_at = null;
    if (text) |t| chat.replaceLastChat(state, t);
    if (was_active) {
        if (state.chat_log.last()) |m| {
            if (m.agent and m.live) {
                const ns = w.clockNow() - l.turn_started_ns;
                m.worked_s = @divFloor(ns, std.time.ns_per_s);
                m.worked_in.to(1);
                // A call that never came back (the turn failed) stops
                // shimmering.
                for (m.steps.items) |*st| {
                    if (st.state == .running) st.state = .failed;
                }
            }
        }
    }
    setLive(state, false);
    l.active = false;
}

/// The user stopped the turn: what was already shown stays, the rest of
/// the text that came is not typed out, and the turn says it was stopped.
pub fn stopped(state: *AppState) void {
    const m = turnMessage(state);
    if (m) |msg| {
        msg.stopped = true;
        // A call cut short is not a failure the user should worry about.
        for (msg.steps.items) |*st| {
            if (st.state == .running) st.state = .ok;
        }
    }
    finish(state, null);
}

/// Ends the reply without a word (undo and regenerate cut it away).
pub fn drop(state: *AppState) void {
    const l = live(state);
    l.status_on = false;
    l.pause_at = null;
    l.active = false;
    l.received.clearRetainingCapacity();
    setLive(state, false);
}

/// The turn has done something in the app (an action): only then is the
/// agent "Trabajando"; before that it is thinking (developer, 2026-12-20).
pub fn hasActed(state: *AppState) bool {
    const m = turnMessage(state) orelse return false;
    for (m.steps.items) |st| {
        if (st.kind == .action and st.icon != .read) return true;
    }
    return false;
}

/// The agent has read something (the deck) without changing anything yet:
/// it is laying out its plan.
pub fn hasRead(state: *AppState) bool {
    const m = turnMessage(state) orelse return false;
    for (m.steps.items) |st| {
        if (st.kind == .action and st.icon == .read) return true;
    }
    return false;
}

/// The turn has its plan.
pub fn hasPlan(state: *AppState) bool {
    const m = turnMessage(state) orelse return false;
    for (m.steps.items) |st| {
        if (st.kind == .plan and st.items.items.len > 0) return true;
    }
    return false;
}

/// The name of the turn's plan step at work, if one is.
pub fn planStepNow(state: *AppState) ?[]const u8 {
    const m = turnMessage(state) orelse return null;
    const plan = chat_steps.planItemNow(m.steps.items) orelse return null;
    var i = m.steps.items.len;
    while (i > 0) {
        i -= 1;
        const st = &m.steps.items[i];
        if (st.kind != .plan or st.items.items.len <= plan) continue;
        const it = &st.items.items[plan];
        return if (it.status == .in_progress) it.para.str() else null;
    }
    return null;
}

/// The turn has shown nothing yet: no words and no step.
pub fn shownNothing(state: *AppState) bool {
    if (live(state).received.items.len > 0) return false;
    const m = turnMessage(state) orelse return true;
    return m.steps.items.len == 0;
}

fn turnMessage(state: *AppState) ?*chat_log.Message {
    const m = state.chat_log.last() orelse return null;
    return if (m.agent and m.live) m else null;
}

fn fillStep(state: *AppState, dst: *chat_log.Step, src: codex.Step) void {
    const a = state.a;
    switch (src.kind) {
        .note => dst.para.set(a, src.text),
        .action => {
            var buf: [200]u8 = undefined;
            const d = agent_actions.describe(a, &buf, src.text, src.args);
            dst.para.set(a, d.label);
            dst.icon = d.icon;
            dst.state = switch (src.state) {
                .running => .running,
                .ok => .ok,
                .failed => .failed,
            };
        },
        .plan => {
            var plan = agent_actions.parsePlan(a, src.text);
            defer plan.deinit();
            dst.setPlan(a, plan.items());
        },
    }
}

fn stepKind(k: codex.StepKind) chat_log.StepKind {
    return switch (k) {
        .note => .note,
        .action => .action,
        .plan => .plan,
    };
}

/// Copies what the engine has now into the turn's message: new and changed
/// steps, the message being written (from empty when a note took the last
/// one) and the reasoning heading.
pub fn sync(state: *AppState) void {
    const l = live(state);
    const e = &state.codex_ui.engine;
    const m = turnMessage(state) orelse {
        e.syncReply(&l.received, l.a);
        return;
    };
    e.mutex.lock();
    defer e.mutex.unlock();
    for (e.steps.items, 0..) |src, i| {
        if (i < l.revs.items.len) {
            if (l.revs.items[i] == src.rev or i >= m.steps.items.len) continue;
            l.revs.items[i] = src.rev;
            fillStep(state, &m.steps.items[i], src);
            continue;
        }
        const dst = m.addStep(state.a, stepKind(src.kind)) orelse break;
        l.revs.append(l.a, src.rev) catch {};
        fillStep(state, dst, src);
        if (dst.kind == .note) dst.plan_at = chat_steps.planItemNow(m.steps.items[0 .. m.steps.items.len - 1]);
    }
    if (e.reply_gen != l.gen) {
        l.gen = e.reply_gen;
        l.received.clearRetainingCapacity();
        l.shown = 0;
        l.shown_bytes = 0;
        l.pause_at = null;
        m.setText(state.a, "");
    }
    if (e.reply.items.len > l.received.items.len) {
        l.received.appendSlice(l.a, e.reply.items[l.received.items.len..]) catch {};
        l.grew_ns = w.clockNow();
    }
    l.heading_len = e.heading_len;
    @memcpy(l.heading[0..e.heading_len], e.heading[0..e.heading_len]);
}

/// The reasoning's heading, or null before one arrived.
pub fn heading(state: *AppState) ?[]const u8 {
    const l = live(state);
    if (l.heading_len == 0) return null;
    return l.heading[0..l.heading_len];
}

pub fn frame(state: *AppState) void {
    const l = live(state);
    if (!l.active) return;
    const now = w.clockNow();
    const dt = l.clock.tick(now);
    if (l.status_on and l.received.items.len > 0) {
        if (l.pause_at) |at| {
            if (l.received.items.len > at) {
                l.status_on = false;
                l.pause_at = null;
            }
        } else l.status_on = false;
    }
    if (l.status_on and l.pause_at == null) return;
    const total = l.received.items.len;
    // Nothing new for a moment and everything typed out, with the turn
    // still running: the status shows under the text, never a still chat.
    if (!l.status_on and !l.stream_done and total > 0 and l.shown_bytes == total and now - l.grew_ns > quiet_ns) {
        l.started_ns = now;
        l.status_on = true;
        l.pause_at = total;
    }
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
