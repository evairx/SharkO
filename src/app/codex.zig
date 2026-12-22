const std = @import("std");
pub const oauth = @import("codex/oauth.zig");
pub const http = @import("codex/http.zig");
pub const wire = @import("codex/wire.zig");
pub const compact = @import("codex/compact.zig");
pub const attach = @import("codex/attach.zig");
pub const vault = @import("codex/vault.zig");
pub const tools = @import("codex/tools.zig");
pub const plan = @import("codex/plan.zig");
pub const bridge = @import("codex/bridge.zig");
pub const shot = @import("codex/shot.zig");
pub const prompt = @import("codex/prompt.zig");
pub const ask = @import("ask.zig");
const login = @import("codex/login.zig");
const turn = @import("codex/turn.zig");

pub const model_free = "gpt-6-luna";
pub const model_paid = "gpt-6.1-terra";
pub const context_window: u64 = 272_000;
pub const max_output_tokens: u64 = 128_000;
/// SharkO's system prompt, adapted from the Codex CLI's (see
/// `codex/prompt.zig`): without the slide tools, and with them.
pub const instructions = prompt.chat;
pub const instructions_deck = prompt.deck;

pub fn modelForPlan(account: ?[]const u8) []const u8 {
    const name = account orelse return model_free;
    if (name.len == 0 or std.mem.eql(u8, name, "free") or std.mem.eql(u8, name, "go")) return model_free;
    return model_paid;
}

/// The model's name as the user reads it.
pub fn modelLabel(model: []const u8) []const u8 {
    if (std.mem.eql(u8, model, model_free)) return "GPT-6 Luna";
    if (std.mem.eql(u8, model, model_paid)) return "GPT-6.1 Terra";
    return model;
}

test "every model Codex uses has a name to show" {
    try std.testing.expectEqualStrings("GPT-6 Luna", modelLabel(modelForPlan(null)));
    try std.testing.expectEqualStrings("GPT-6.1 Terra", modelLabel(modelForPlan("plus")));
}

pub const send_failed = "Codex no pudo responder. Vuelve a intentarlo.";

pub const LoginResult = enum(u8) { none, ok, canceled, failed };

/// `thinking`: the model reasons (shown as "Pensando"); `working`: it is
/// busy without reasoning ("Trabajando"); `composing`: it writes its next
/// tool calls, which arrive all at once when done ("Preparando los cambios").
pub const Phase = enum(u8) { idle, thinking, compacting, streaming, done, failed, editing, asking, working, composing };

/// What the agent did during the turn, in order, as the chat shows it: a
/// note it wrote before or between its tool calls, a tool call it made, or
/// its plan. The chat copies these (see `ui/codex_live.zig`).
pub const StepKind = enum(u8) { note, action, plan };
pub const StepState = enum(u8) { running, ok, failed };

pub const Step = struct {
    kind: StepKind,
    state: StepState = .ok,
    /// note: its text; action: the tool's name; plan: update_plan's arguments.
    text: []u8,
    /// action: the tool's arguments (JSON).
    args: []u8 = &.{},
    /// plan: it came through update_plan, so the agent's own list of tasks
    /// no longer changes it.
    given: bool = false,
    /// Raised whenever the step changes.
    rev: u32 = 1,

    fn deinit(self: Step, a: std.mem.Allocator) void {
        a.free(self.text);
        a.free(self.args);
    }
};

pub const max_heading = 72;

pub const Codex = struct {
    a: std.mem.Allocator,
    mutex: std.Thread.Mutex = .{},
    tokens: ?oauth.Tokens = null,
    vault_checked: bool = false,

    login_thread: ?std.Thread = null,
    login_canceled: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    login_http: http.Cancel = .{},
    login_result: std.atomic.Value(LoginResult) = std.atomic.Value(LoginResult).init(.none),
    login_message: []const u8 = "",

    turn_thread: ?std.Thread = null,
    turn_http: http.Cancel = .{},
    busy: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    tools_on: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    bridge: bridge.Bridge = .{},
    /// A question waiting for the user (request_user_input).
    questions: ask.Ask = .{},
    phase: std.atomic.Value(Phase) = std.atomic.Value(Phase).init(.idle),
    /// The message being written now (the next note or the answer).
    reply: std.ArrayListUnmanaged(u8) = .{},
    /// Raised each time the message being written became a note, so the
    /// chat starts the next one from empty.
    reply_gen: u32 = 0,
    reply_seq: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    steps: std.ArrayListUnmanaged(Step) = .{},
    /// The heading of the model's latest reasoning summary ("Planning the
    /// slides"), shown while it thinks.
    heading: [max_heading]u8 = undefined,
    heading_len: usize = 0,
    /// The backend refused reasoning summaries once: ask without them.
    reasoning_off: bool = false,
    failure_buf: [600]u8 = undefined,
    failure_len: usize = 0,
    error_detail: [400]u8 = undefined,
    error_detail_len: usize = 0,
    session_id: [36]u8 = undefined,

    history: std.ArrayListUnmanaged(wire.Message) = .{},
    /// History length when the running turn started.
    turn_base: usize = 0,
    /// The last turn failed before any reply and took its user message out.
    turn_dropped_user: bool = false,
    tracker: compact.Tracker = .{},
    usage_tokens: u64 = 0,
    chars_since_usage: usize = 0,

    pub fn init(a: std.mem.Allocator) Codex {
        var self = Codex{ .a = a };
        newSession(&self.session_id);
        return self;
    }

    pub fn deinit(self: *Codex) void {
        self.cancelLogin();
        self.joinLogin();
        self.stopTurn();
        self.clearHistory();
        self.history.deinit(self.a);
        self.reply.deinit(self.a);
        self.clearSteps();
        self.steps.deinit(self.a);
        if (self.tokens) |*t| t.deinit(self.a);
        self.tokens = null;
    }

    pub fn hasCredentials(self: *Codex) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.tokens == null and !self.vault_checked) {
            self.vault_checked = true;
            self.tokens = vault.load(self.a) catch null;
        }
        return self.tokens != null;
    }

    pub fn setTokens(self: *Codex, tokens: oauth.Tokens) void {
        self.mutex.lock();
        var old = self.tokens;
        self.tokens = tokens;
        self.vault_checked = true;
        self.mutex.unlock();
        if (old) |*t| t.deinit(self.a);
    }

    pub fn dropTokens(self: *Codex) void {
        self.mutex.lock();
        var old = self.tokens;
        self.tokens = null;
        self.mutex.unlock();
        if (old) |*t| t.deinit(self.a);
        vault.forget(self.a);
    }

    pub fn loginBusy(self: *Codex) bool {
        return self.login_thread != null and self.login_result.load(.acquire) == .none;
    }

    pub fn startLogin(self: *Codex) bool {
        if (self.login_thread != null) return false;
        self.stopTurn();
        self.login_canceled.store(false, .release);
        self.login_http.arm();
        self.login_result.store(.none, .release);
        self.login_message = "";
        self.login_thread = std.Thread.spawn(.{}, login.run, .{self}) catch return false;
        return true;
    }

    pub fn cancelLogin(self: *Codex) void {
        if (self.login_thread == null) return;
        self.login_canceled.store(true, .release);
        self.login_http.cancel();
    }

    pub fn takeLoginResult(self: *Codex) LoginResult {
        if (self.login_thread == null) return .none;
        const result = self.login_result.load(.acquire);
        if (result == .none) return .none;
        self.joinLogin();
        return result;
    }

    fn joinLogin(self: *Codex) void {
        const thread = self.login_thread orelse return;
        thread.join();
        self.login_thread = null;
    }

    pub fn planName(self: *Codex, a: std.mem.Allocator) ?[]u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        const tokens = self.tokens orelse return null;
        return oauth.planType(a, tokens.id_token) orelse oauth.planType(a, tokens.access_token);
    }

    pub fn currentModel(self: *Codex) []const u8 {
        const account = self.planName(self.a);
        defer if (account) |p| self.a.free(p);
        return modelForPlan(account);
    }

    pub fn isBusy(self: *Codex) bool {
        return self.busy.load(.acquire);
    }

    pub fn send(self: *Codex, text: []const u8, files: []const wire.FileRef) bool {
        if (self.isBusy()) return false;
        if (self.turn_thread) |thread| {
            thread.join();
            self.turn_thread = null;
        }
        const owned = self.a.dupe(u8, text) catch return false;
        const refs = attach.dupeRefs(self.a, files) catch {
            self.a.free(owned);
            return false;
        };
        self.beginTurn();
        self.turn_thread = std.Thread.spawn(.{}, turn.run, .{ self, owned, refs }) catch {
            self.busy.store(false, .release);
            self.phase.store(.idle, .release);
            self.a.free(owned);
            attach.freeRefs(self.a, refs);
            return false;
        };
        return true;
    }

    pub fn beginTurn(self: *Codex) void {
        self.mutex.lock();
        self.reply.clearRetainingCapacity();
        self.reply_gen +%= 1;
        self.clearStepsLocked();
        self.heading_len = 0;
        self.failure_len = 0;
        self.mutex.unlock();
        self.phase.store(.thinking, .release);
        _ = self.reply_seq.fetchAdd(1, .acq_rel);
        self.turn_base = self.history.items.len;
        self.turn_dropped_user = false;
        self.turn_http.arm();
        self.bridge.reset();
        self.questions.reset();
        self.busy.store(true, .release);
    }

    pub fn setTools(self: *Codex, on: bool) void {
        self.tools_on.store(on, .release);
    }

    pub fn stopTurn(self: *Codex) void {
        self.turn_http.cancel();
        self.bridge.abort();
        self.questions.abort();
        if (self.turn_thread) |thread| {
            thread.join();
            self.turn_thread = null;
        }
    }

    pub fn reset(self: *Codex) void {
        self.stopTurn();
        self.clearHistory();
        self.tracker = .{};
        newSession(&self.session_id);
        self.usage_tokens = 0;
        self.chars_since_usage = 0;
        self.phase.store(.idle, .release);
    }

    /// Forgets the last `turns` user messages and everything after them
    /// (undo and regenerate in the chat). Stops a turn that is running.
    pub fn dropLastUserTurns(self: *Codex, turns: usize) void {
        if (turns == 0) return;
        const was_busy = self.isBusy();
        self.stopTurn();
        var left = turns;
        if (was_busy) {
            // The turn that was running counts as one: whatever it left in
            // the history goes with it.
            while (self.history.items.len > self.turn_base) {
                if (self.history.pop()) |m| m.deinit(self.a);
            }
            left -= 1;
        }
        if (left == 0) {
            self.phase.store(.idle, .release);
            return;
        }
        const turns_left = left;
        var seen: usize = 0;
        var cut: ?usize = null;
        var i = self.history.items.len;
        while (i > 0) {
            i -= 1;
            if (self.history.items[i].role != .user) continue;
            seen += 1;
            cut = i;
            if (seen == turns_left) break;
        }
        const from = cut orelse return;
        while (self.history.items.len > from) {
            if (self.history.pop()) |m| m.deinit(self.a);
        }
        self.phase.store(.idle, .release);
    }

    fn clearHistory(self: *Codex) void {
        for (self.history.items) |m| m.deinit(self.a);
        self.history.clearRetainingCapacity();
    }

    pub fn copyReply(self: *Codex, a: std.mem.Allocator) ?[]u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return a.dupe(u8, self.reply.items) catch null;
    }

    pub fn syncReply(self: *Codex, out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.reply.items.len > out.items.len) out.appendSlice(a, self.reply.items[out.items.len..]) catch {};
    }

    pub fn copyFailure(self: *Codex, a: std.mem.Allocator) ?[]u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.failure_len == 0) return null;
        return a.dupe(u8, self.failure_buf[0..self.failure_len]) catch null;
    }

    /// Text the agent writes. The blank lines a model opens its text with
    /// (Antigravity starts the answer after its tools with "\n\n") are
    /// dropped, so no empty space shows above the words.
    pub fn appendReply(self: *Codex, bytes: []const u8) void {
        self.mutex.lock();
        const text = if (self.reply.items.len == 0) std.mem.trimLeft(u8, bytes, " \t\r\n") else bytes;
        self.reply.appendSlice(self.a, text) catch {};
        self.mutex.unlock();
        self.phase.store(.streaming, .release);
        _ = self.reply_seq.fetchAdd(1, .acq_rel);
    }

    pub fn setPhase(self: *Codex, phase: Phase) void {
        self.phase.store(phase, .release);
        _ = self.reply_seq.fetchAdd(1, .acq_rel);
    }

    fn clearStepsLocked(self: *Codex) void {
        for (self.steps.items) |st| st.deinit(self.a);
        self.steps.clearRetainingCapacity();
    }

    fn clearSteps(self: *Codex) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.clearStepsLocked();
    }

    fn bump(self: *Codex) void {
        _ = self.reply_seq.fetchAdd(1, .acq_rel);
    }

    /// The message being written was a note (a preamble before tool calls):
    /// it becomes a step and the next message starts empty.
    pub fn sealNote(self: *Codex) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const text = std.mem.trim(u8, self.reply.items, " \t\r\n");
        if (text.len > 0) {
            if (self.a.dupe(u8, text)) |copy| {
                self.steps.append(self.a, .{ .kind = .note, .text = copy }) catch self.a.free(copy);
            } else |_| {}
        }
        self.reply.clearRetainingCapacity();
        self.reply_gen +%= 1;
        self.bump();
    }

    /// A tool call starts. Returns its step's index.
    pub fn addAction(self: *Codex, name: []const u8, args: []const u8) ?usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        const n = self.a.dupe(u8, name) catch return null;
        const g = self.a.dupe(u8, args) catch {
            self.a.free(n);
            return null;
        };
        self.steps.append(self.a, .{ .kind = .action, .state = .running, .text = n, .args = g }) catch {
            self.a.free(n);
            self.a.free(g);
            return null;
        };
        self.bump();
        return self.steps.items.len - 1;
    }

    pub fn finishAction(self: *Codex, index: usize, ok: bool) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (index >= self.steps.items.len) return;
        const st = &self.steps.items[index];
        st.state = if (ok) .ok else .failed;
        st.rev +%= 1;
        self.bump();
    }

    /// A step's arguments changed (a question got its answer): the chat
    /// rewrites its row.
    pub fn setActionArgs(self: *Codex, index: usize, args: []const u8) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (index >= self.steps.items.len) return;
        const copy = self.a.dupe(u8, args) catch return;
        const st = &self.steps.items[index];
        self.a.free(st.args);
        st.args = copy;
        st.rev +%= 1;
        self.bump();
    }

    /// update_plan: the turn keeps one plan, brought up to date by each call
    /// (see `codex/plan.zig`). A call it cannot read changes nothing.
    pub fn setPlan(self: *Codex, args: []const u8) plan.Result {
        return self.putPlan(args, true);
    }

    /// The agent's own list of tasks (ACP plan entries, todo_write): the
    /// turn's plan only until update_plan gives one, and only as a list.
    pub fn offerPlan(self: *Codex, args: []const u8) void {
        if ((plan.count(self.a, args) catch 0) < 2) return;
        _ = self.putPlan(args, false);
    }

    fn putPlan(self: *Codex, args: []const u8, given: bool) plan.Result {
        self.mutex.lock();
        defer self.mutex.unlock();
        const at = self.planStep();
        if (at) |st| {
            if (st.given and !given) return .partial;
        }
        const text = switch (plan.next(self.a, if (at) |st| st.text else null, args) catch return .empty) {
            .plan => |text| text,
            .empty => return .empty,
            .partial => return .partial,
        };
        if (at) |st| {
            self.a.free(st.text);
            st.text = text;
            st.given = given;
            st.rev +%= 1;
        } else self.steps.append(self.a, .{ .kind = .plan, .text = text, .given = given }) catch {
            self.a.free(text);
            return .empty;
        };
        self.bump();
        return if ((plan.count(self.a, text) catch 0) == 1) .single else .ok;
    }

    fn planStep(self: *Codex) ?*Step {
        var i = self.steps.items.len;
        while (i > 0) {
            i -= 1;
            if (self.steps.items[i].kind == .plan) return &self.steps.items[i];
        }
        return null;
    }

    /// A copy of the newest plan's JSON, or null when the turn has none.
    pub fn copyPlan(self: *Codex, a: std.mem.Allocator) ?[]u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        const st = self.planStep() orelse return null;
        return a.dupe(u8, st.text) catch null;
    }

    pub fn setHeading(self: *Codex, text: []const u8) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var n = @min(text.len, max_heading);
        while (n > 0 and n < text.len and (text[n] & 0xC0) == 0x80) n -= 1;
        if (n == self.heading_len and std.mem.eql(u8, self.heading[0..n], text[0..n])) return;
        @memcpy(self.heading[0..n], text[0..n]);
        self.heading_len = n;
        self.bump();
    }

    pub fn finishTurn(self: *Codex, failure: ?[]const u8) void {
        self.mutex.lock();
        const text = failure orelse "";
        self.failure_len = @min(text.len, self.failure_buf.len);
        @memcpy(self.failure_buf[0..self.failure_len], text[0..self.failure_len]);
        self.mutex.unlock();
        self.phase.store(if (failure == null) .done else .failed, .release);
        _ = self.reply_seq.fetchAdd(1, .acq_rel);
        self.busy.store(false, .release);
    }
};

pub fn newSession(out: *[36]u8) void {
    var raw: [16]u8 = undefined;
    std.crypto.random.bytes(&raw);
    raw[6] = (raw[6] & 0x0F) | 0x40;
    raw[8] = (raw[8] & 0x3F) | 0x80;
    const hex = "0123456789abcdef";
    var at: usize = 0;
    for (raw, 0..) |byte, i| {
        if (i == 4 or i == 6 or i == 8 or i == 10) {
            out[at] = '-';
            at += 1;
        }
        out[at] = hex[byte >> 4];
        out[at + 1] = hex[byte & 0xF];
        at += 2;
    }
}

test "free accounts use luna and plus or higher use terra" {
    try std.testing.expectEqualStrings(model_free, modelForPlan(null));
    try std.testing.expectEqualStrings(model_free, modelForPlan("free"));
    try std.testing.expectEqualStrings(model_free, modelForPlan("go"));
    try std.testing.expectEqualStrings(model_paid, modelForPlan("plus"));
    try std.testing.expectEqualStrings(model_paid, modelForPlan("pro"));
    try std.testing.expectEqualStrings(model_paid, modelForPlan("team"));
}

test "a note seals the text being written and the next one starts empty" {
    var c = Codex.init(std.testing.allocator);
    defer c.deinit();
    c.appendReply("  Voy a cambiar el título.\n");
    const gen = c.reply_gen;
    c.sealNote();
    try std.testing.expectEqual(@as(usize, 0), c.reply.items.len);
    try std.testing.expect(c.reply_gen != gen);
    try std.testing.expectEqual(StepKind.note, c.steps.items[0].kind);
    try std.testing.expectEqualStrings("Voy a cambiar el título.", c.steps.items[0].text);
    c.sealNote();
    try std.testing.expectEqual(@as(usize, 1), c.steps.items.len);
    const at = c.addAction("add_text", "{\"text\":\"Hola\"}").?;
    try std.testing.expectEqual(StepState.running, c.steps.items[at].state);
    c.finishAction(at, false);
    try std.testing.expectEqual(StepState.failed, c.steps.items[at].state);
    try std.testing.expectEqual(plan.Result.empty, c.setPlan("{\"plan\":[]}"));
    try std.testing.expectEqual(@as(usize, 2), c.steps.items.len);
    try std.testing.expectEqual(plan.Result.single, c.setPlan("{\"plan\":[{\"step\":\"a\",\"status\":\"pending\"}]}"));
    try std.testing.expectEqual(@as(usize, 3), c.steps.items.len);
    try std.testing.expect(std.mem.indexOf(u8, c.steps.items[2].text, "in_progress") != null);
    c.setHeading("Planning the slides");
    try std.testing.expectEqualStrings("Planning the slides", c.heading[0..c.heading_len]);
}

test "the plan given with update_plan stays whole over the agent's own task list" {
    const a = std.testing.allocator;
    var c = Codex.init(a);
    defer c.deinit();
    c.offerPlan("{\"plan\":[{\"step\":\"Genero la luz\",\"status\":\"completed\"}]}");
    try std.testing.expectEqual(@as(usize, 0), c.steps.items.len);
    c.offerPlan("{\"plan\":[{\"step\":\"Leer\",\"status\":\"in_progress\"},{\"step\":\"Hacer\",\"status\":\"pending\"}]}");
    try std.testing.expectEqual(@as(usize, 1), c.steps.items.len);
    try std.testing.expectEqual(plan.Result.ok, c.setPlan(plan.example));
    c.offerPlan("{\"plan\":[{\"step\":\"Leer\",\"status\":\"completed\"},{\"step\":\"Hacer\",\"status\":\"completed\"}]}");
    try std.testing.expectEqual(plan.Result.empty, c.setPlan("{\"plan\":[]}"));
    const kept = c.copyPlan(a).?;
    defer a.free(kept);
    try std.testing.expectEqualStrings(plan.example, kept);
}

test "the blank lines that open an answer are dropped and the rest is kept" {
    var c = Codex.init(std.testing.allocator);
    defer c.deinit();
    c.appendReply("\n\n");
    c.appendReply("\n  Listo, ya quité la etiqueta.");
    c.appendReply("\n\nTodo quedó igual.");
    try std.testing.expectEqualStrings("Listo, ya quité la etiqueta.\n\nTodo quedó igual.", c.reply.items);
}

test "session ids are version 4 uuids" {
    var id: [36]u8 = undefined;
    newSession(&id);
    try std.testing.expectEqual(@as(u8, '-'), id[8]);
    try std.testing.expectEqual(@as(u8, '-'), id[23]);
    try std.testing.expectEqual(@as(u8, '4'), id[14]);
}

test "beginTurn clears the last turn and marks the engine busy" {
    var c = Codex.init(std.testing.allocator);
    defer c.deinit();
    c.appendReply("Respuesta anterior");
    c.setHeading("Planning");
    c.finishTurn("boom");
    const gen = c.reply_gen;
    const seq = c.reply_seq.load(.acquire);
    c.beginTurn();
    try std.testing.expect(c.isBusy());
    try std.testing.expectEqual(Phase.thinking, c.phase.load(.acquire));
    try std.testing.expectEqual(@as(usize, 0), c.reply.items.len);
    try std.testing.expectEqual(@as(usize, 0), c.steps.items.len);
    try std.testing.expectEqual(@as(usize, 0), c.heading_len);
    try std.testing.expectEqual(@as(usize, 0), c.failure_len);
    try std.testing.expect(!c.turn_dropped_user);
    try std.testing.expect(c.reply_gen != gen);
    try std.testing.expect(c.reply_seq.load(.acquire) != seq);
    try std.testing.expectEqual(c.history.items.len, c.turn_base);
    c.finishTurn(null);
}

test {
    _ = oauth;
    _ = wire;
    _ = compact;
    _ = attach;
    _ = vault;
    _ = tools;
    _ = bridge;
    _ = shot;
    _ = prompt;
    _ = ask;
    _ = @import("codex/loopback.zig");
    _ = turn;
}
