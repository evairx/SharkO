const std = @import("std");
const codex = @import("../codex.zig");
const oauth = @import("oauth.zig");
const http = @import("http.zig");
const wire = @import("wire.zig");
const compact = @import("compact.zig");
const attach = @import("attach.zig");
const vault = @import("vault.zig");
const tools = @import("tools.zig");
const bridge = @import("bridge.zig");
const ask = @import("../ask.zig");

const host = "chatgpt.com";
const path = "/backend-api/codex/responses";
const stream_idle_ms: i32 = 120_000;

pub const msg_signed_out = "Tu sesión de Codex se cerró. Envía tu mensaje otra vez para iniciar sesión en el navegador.";
pub const msg_network = "No hay conexión con Codex. Revisa tu internet y vuelve a intentarlo.";
pub const msg_rate_limit = "Codex llegó a su límite de uso por ahora. Inténtalo más tarde.";
pub const msg_too_long = "La conversación es demasiado larga para Codex. Empieza un chat nuevo.";
pub const msg_failed = "Codex no pudo responder. Vuelve a intentarlo.";
pub const msg_round_limit = "Llegué al límite de ediciones para este mensaje. Escríbeme «continúa» para seguir.";
pub const msg_edited = "Listo, hice los cambios.";

const Failure = error{ SignedOut, Network, RateLimited, TooLong, Rejected, Canceled, OutOfMemory };

fn message(err: Failure) ?[]const u8 {
    return switch (err) {
        error.Canceled => null,
        error.SignedOut => msg_signed_out,
        error.Network => msg_network,
        error.RateLimited => msg_rate_limit,
        error.TooLong => msg_too_long,
        error.Rejected, error.OutOfMemory => msg_failed,
    };
}

fn noteDetail(self: *codex.Codex, status: ?u32, detail: []const u8) void {
    const out = &self.error_detail;
    const short = detail[0..@min(detail.len, 300)];
    const written = if (status) |code|
        std.fmt.bufPrint(out, "HTTP {d}{s}{s}", .{ code, if (short.len > 0) ": " else "", short }) catch out[0..]
    else
        std.fmt.bufPrint(out, "{s}", .{short}) catch out[0..];
    self.error_detail_len = written.len;
}

fn failureText(self: *codex.Codex, err: Failure, buf: []u8) []const u8 {
    const base = message(err) orelse return "";
    if (err != error.Rejected or self.error_detail_len == 0) return base;
    return std.fmt.bufPrint(buf, "{s} ({s})", .{ base, self.error_detail[0..self.error_detail_len] }) catch base;
}

pub fn run(self: *codex.Codex, text: []u8, files: []wire.FileRef) void {
    const a = self.a;
    self.error_detail_len = 0;
    const base = self.history.items.len;
    const user_message = wire.Message{ .role = .user, .text = text, .parts = attach.prepare(a, files) };
    attach.freeRefs(a, files);
    self.history.append(a, user_message) catch {
        user_message.deinit(a);
        self.finishTurn(msg_failed);
        return;
    };
    const chars = user_message.estimateChars();
    self.chars_since_usage += chars;
    converse(self) catch |err| {
        if (self.history.items.len == base + 1) {
            if (self.history.pop()) |m| m.deinit(a);
            self.chars_since_usage -|= chars;
            self.turn_dropped_user = true;
        }
        var buf: [600]u8 = undefined;
        self.finishTurn(failureText(self, err, &buf));
        return;
    };
    self.tracker.recordTurn();
    self.finishTurn(null);
}

fn converse(self: *codex.Codex) Failure!void {
    try compactIfNeeded(self, false);
    var refreshed = false;
    var compacted = false;
    var rounds: usize = 0;
    while (true) {
        var collector = Collector{ .codex = self, .forward = true };
        defer collector.deinit();
        stream(self, null, &collector) catch |err| switch (err) {
            error.SignedOut => {
                if (refreshed or collector.produced) return err;
                refreshed = true;
                try refreshTokens(self, true);
                continue;
            },
            error.TooLong => {
                if (compacted or collector.produced) return err;
                compacted = true;
                try compactIfNeeded(self, true);
                continue;
            },
            error.Rejected => {
                // A backend that does not take reasoning summaries: ask
                // again without them for the rest of the session.
                if (self.reasoning_off or collector.produced or !mentionsReasoning(self)) return err;
                self.reasoning_off = true;
                continue;
            },
            else => return err,
        };
        collector.closeMessage();
        if (!collector.produced) {
            noteDetail(self, null, "la respuesta llegó vacía");
            return error.Rejected;
        }
        noteUsage(self, &collector);
        if (collector.calls.items.len == 0) return finishReply(self, &collector, rounds);
        if (rounds >= tools.max_rounds) {
            self.sealNote();
            try commitOutputs(self, &collector, &.{});
            self.appendReply(msg_round_limit);
            return commitText(self, msg_round_limit, .final_answer);
        }
        try runTools(self, &collector);
        rounds += 1;
    }
}

fn mentionsReasoning(self: *codex.Codex) bool {
    const detail = self.error_detail[0..self.error_detail_len];
    return std.mem.indexOf(u8, detail, "reasoning") != null or std.mem.indexOf(u8, detail, "include") != null;
}

fn noteUsage(self: *codex.Codex, collector: *Collector) void {
    if (collector.usage.total() > 0) {
        self.usage_tokens = collector.usage.total();
        self.chars_since_usage = 0;
        return;
    }
    self.chars_since_usage += collector.text.items.len;
    for (collector.calls.items) |c| self.chars_since_usage += c.arguments.len + c.name.len;
}

fn commitText(self: *codex.Codex, text: []const u8, phase: wire.Phase) Failure!void {
    if (text.len == 0) return;
    const copy = self.a.dupe(u8, text) catch return error.OutOfMemory;
    self.history.append(self.a, .{ .role = .assistant, .text = copy, .phase = phase }) catch {
        self.a.free(copy);
        return error.OutOfMemory;
    };
}

fn commitReasoning(self: *codex.Codex, json: []const u8) Failure!void {
    const copy = self.a.dupe(u8, json) catch return error.OutOfMemory;
    self.history.append(self.a, .{ .role = .reasoning, .text = copy }) catch {
        self.a.free(copy);
        return error.OutOfMemory;
    };
}

/// Puts what the response produced into the history in its order: the
/// reasoning items, the messages (notes before tool calls, the answer last)
/// and each tool call with its result.
fn commitOutputs(self: *codex.Codex, collector: *Collector, results: []const []const u8) Failure!void {
    const outs = collector.outputs.items;
    var last_message: ?usize = null;
    for (outs, 0..) |o, i| if (o.kind == .message) {
        last_message = i;
    };
    const has_calls = collector.calls.items.len > 0;
    for (outs, 0..) |o, i| switch (o.kind) {
        .reasoning => try commitReasoning(self, o.text),
        .message => {
            const phase: wire.Phase = if (o.phase != .none) o.phase else if (!has_calls and last_message == i) .final_answer else .commentary;
            try commitText(self, o.text, phase);
        },
        .call => {
            const c = collector.calls.items[o.call];
            try appendTool(self, .tool_call, c.arguments, c.call_id, c.name);
            const r: []const u8 = if (o.call < results.len) results[o.call] else "{\"ok\":false,\"error\":\"not run\"}";
            try appendOutput(self, r, c.call_id);
        },
    };
}

fn finishReply(self: *codex.Codex, collector: *Collector, rounds: usize) Failure!void {
    try commitOutputs(self, collector, &.{});
    self.mutex.lock();
    const answered = std.mem.trim(u8, self.reply.items, " \t\r\n").len > 0;
    self.mutex.unlock();
    if (!answered and rounds > 0) {
        self.appendReply(msg_edited);
        try commitText(self, msg_edited, .final_answer);
    }
}

fn truncateHistory(self: *codex.Codex, len: usize) void {
    while (self.history.items.len > len) {
        if (self.history.pop()) |m| m.deinit(self.a);
    }
}

fn appendTool(self: *codex.Codex, role: wire.Role, text: []const u8, call_id: []const u8, name: []const u8) Failure!void {
    const a = self.a;
    const text_copy = a.dupe(u8, text) catch return error.OutOfMemory;
    errdefer a.free(text_copy);
    const id_copy = a.dupe(u8, call_id) catch return error.OutOfMemory;
    errdefer a.free(id_copy);
    const name_copy = a.dupe(u8, name) catch return error.OutOfMemory;
    errdefer a.free(name_copy);
    self.history.append(a, .{ .role = role, .text = text_copy, .call_id = id_copy, .name = name_copy }) catch return error.OutOfMemory;
    self.chars_since_usage += text.len + name.len;
}

/// How many slide screenshots keep their picture in the history Codex gets.
const screenshots_kept = 2;

/// A tool's result in the history; a slide screenshot's PNG goes as an
/// image of the output, and older screenshots drop theirs.
fn appendOutput(self: *codex.Codex, result: []const u8, call_id: []const u8) Failure!void {
    const got = (codex.shot.output(self.a, result) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => null,
    }) orelse return appendTool(self, .tool_output, result, call_id, "");
    var parts_owned = true;
    defer if (parts_owned) {
        for (got.parts) |part| self.a.free(part.data);
        self.a.free(got.parts);
    };
    errdefer self.a.free(got.text);
    const id_copy = self.a.dupe(u8, call_id) catch return error.OutOfMemory;
    errdefer self.a.free(id_copy);
    const name_copy = self.a.dupe(u8, "") catch return error.OutOfMemory;
    self.history.append(self.a, .{ .role = .tool_output, .text = got.text, .parts = got.parts, .call_id = id_copy, .name = name_copy }) catch {
        self.a.free(name_copy);
        return error.OutOfMemory;
    };
    parts_owned = false;
    self.chars_since_usage += got.text.len + compact.image_chars;
    codex.shot.dropOld(self.a, self.history.items, screenshots_kept);
}

fn resultOk(result: []const u8) bool {
    return std.mem.indexOf(u8, result, "\"ok\":false") == null;
}

/// Runs the response's tool calls: update_plan here (the chat shows the
/// plan), the slide tools in the editor through the bridge. Each call is a
/// step in the chat, running until its result is back.
fn runTools(self: *codex.Codex, collector: *Collector) Failure!void {
    const a = self.a;
    const calls = collector.calls.items;
    self.sealNote();
    const results = a.alloc([]u8, calls.len) catch return error.OutOfMemory;
    var filled: usize = 0;
    defer {
        for (results[0..filled]) |r| a.free(r);
        a.free(results);
    }
    for (results) |*r| r.* = &.{};
    var deck = std.ArrayListUnmanaged(wire.Call){};
    defer deck.deinit(a);
    var deck_at = std.ArrayListUnmanaged(usize){};
    defer deck_at.deinit(a);
    var steps = std.ArrayListUnmanaged(?usize){};
    defer steps.deinit(a);
    var asks = std.ArrayListUnmanaged(usize){};
    defer asks.deinit(a);
    for (calls, 0..) |c, i| {
        if (std.mem.eql(u8, c.name, tools.plan_tool)) {
            self.setPlan(c.arguments);
            results[i] = a.dupe(u8, tools.plan_reply) catch return error.OutOfMemory;
            continue;
        }
        if (std.mem.eql(u8, c.name, tools.ask_tool)) {
            asks.append(a, i) catch return error.OutOfMemory;
            continue;
        }
        if (std.mem.eql(u8, c.name, tools.guide_tool)) {
            results[i] = try tools.guideReply(a, c.arguments);
            continue;
        }
        deck.append(a, c) catch return error.OutOfMemory;
        deck_at.append(a, i) catch return error.OutOfMemory;
        steps.append(a, self.addAction(c.name, c.arguments)) catch return error.OutOfMemory;
    }
    filled = calls.len;
    if (deck.items.len > 0) {
        self.setPhase(.editing);
        const got = self.bridge.submit(deck.items) catch return error.Canceled;
        defer a.free(got);
        if (got.len != deck.items.len) {
            for (got) |r| a.free(r);
            return error.Rejected;
        }
        for (got, deck_at.items, steps.items) |r, at, step| {
            results[at] = r;
            if (step) |si| self.finishAction(si, resultOk(r));
        }
    }
    for (asks.items) |at| results[at] = try askUser(self, calls[at].arguments);
    self.setPhase(.thinking);
    for (results) |r| if (r.len == 0) return error.Rejected;
    const base = self.history.items.len;
    errdefer truncateHistory(self, base);
    try commitOutputs(self, collector, results);
}

pub const ask_refused_selected = "{\"ok\":false,\"error\":\"The user already selected the elements to edit with this message (the <selected_elements> block). Do not ask the user anything: edit only those elements.\"}";

/// The message that started this turn handed over slide elements: the
/// user already said which, so the agent does not ask.
fn turnHasSelection(self: *codex.Codex) bool {
    const items = self.history.items;
    if (items.len == 0) return false;
    const m = items[lastUser(items)];
    return m.role == .user and std.mem.indexOf(u8, m.text, ask.selected_open_tag) != null;
}

/// request_user_input: shows the questions above the chat's message box
/// (a step in the chat while it waits) and returns the answers as the
/// tool's result. Stopping the turn while it waits cancels the turn.
fn askUser(self: *codex.Codex, arguments: []const u8) Failure![]u8 {
    const a = self.a;
    if (turnHasSelection(self)) return a.dupe(u8, ask_refused_selected) catch error.OutOfMemory;
    var req = ask.parse(a, arguments) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Invalid => return a.dupe(u8, "{\"ok\":false,\"error\":\"request_user_input requires one to three questions, each with a question and non-empty options\"}") catch error.OutOfMemory,
    };
    defer req.deinit();
    const step = self.addAction(tools.ask_tool, arguments);
    self.setPhase(.asking);
    const reply = self.questions.submit(&req) catch {
        if (step) |si| self.finishAction(si, false);
        return error.Canceled;
    };
    defer a.free(reply.summary);
    if (step) |si| {
        self.setActionArgs(si, reply.summary);
        self.finishAction(si, true);
    }
    return reply.result;
}

fn currentTokens(self: *codex.Codex) u64 {
    return self.usage_tokens + compact.estimateTokens(self.chars_since_usage);
}

fn nowMs() u64 {
    return @intCast(@max(std.time.milliTimestamp(), 0));
}

fn lastUser(items: []const wire.Message) usize {
    var i = items.len;
    while (i > 0) {
        i -= 1;
        if (items[i].role == .user) return i;
    }
    return 0;
}

fn hasToolItems(items: []const wire.Message) bool {
    for (items) |m| if (m.role == .tool_call or m.role == .tool_output) return true;
    return false;
}

fn compactIfNeeded(self: *codex.Codex, forced: bool) Failure!void {
    const limit = compact.threshold(codex.context_window, codex.max_output_tokens);
    const tail_start = lastUser(self.history.items);
    const due = tail_start >= 1 and self.tracker.shouldCompact(currentTokens(self), limit, nowMs(), forced);
    if (!due) {
        if (forced) return error.TooLong;
        return;
    }
    self.phase.store(.compacting, .release);
    _ = self.reply_seq.fetchAdd(1, .acq_rel);
    defer {
        self.phase.store(.thinking, .release);
        _ = self.reply_seq.fetchAdd(1, .acq_rel);
    }
    const tail = self.a.dupe(wire.Message, self.history.items[tail_start..]) catch {
        if (forced) return error.TooLong;
        return;
    };
    self.history.shrinkRetainingCapacity(tail_start);
    defer {
        for (tail) |m| self.history.append(self.a, m) catch m.deinit(self.a);
        self.a.free(tail);
    }
    summarize(self) catch |err| {
        self.tracker.recordFailure(nowMs());
        if (err == error.Canceled) return error.Canceled;
        if (forced) return error.TooLong;
        return;
    };
    self.tracker.recordSuccess();
}

fn summarize(self: *codex.Codex) Failure!void {
    const a = self.a;
    var collector = Collector{ .codex = self, .forward = false };
    defer collector.deinit();
    stream(self, compact.compact_prompt, &collector) catch |err| switch (err) {
        error.SignedOut => {
            try refreshTokens(self, true);
            collector.text.clearRetainingCapacity();
            try stream(self, compact.compact_prompt, &collector);
        },
        else => return err,
    };
    if (std.mem.trim(u8, collector.text.items, " \t\r\n").len == 0) return error.Rejected;
    const summary = compact.summaryMessage(a, collector.text.items) catch return error.OutOfMemory;
    for (self.history.items) |m| m.deinit(a);
    self.history.clearRetainingCapacity();
    self.history.append(a, .{ .role = .user, .text = summary }) catch {
        a.free(summary);
        return error.OutOfMemory;
    };
    self.usage_tokens = 0;
    self.chars_since_usage = summary.len;
}

fn refreshTokens(self: *codex.Codex, force: bool) Failure!void {
    self.mutex.lock();
    const current = self.tokens;
    self.mutex.unlock();
    const tokens = current orelse return error.SignedOut;
    if (!force and !oauth.needsRefresh(&tokens, std.time.timestamp())) return;
    const fresh = oauth.refresh(self.a, &self.turn_http, &tokens) catch |err| return switch (err) {
        error.Canceled => error.Canceled,
        error.Network, error.HttpUnavailable => error.Network,
        error.OutOfMemory => error.OutOfMemory,
        else => {
            self.dropTokens();
            return error.SignedOut;
        },
    };
    vault.save(self.a, &fresh) catch {};
    self.setTokens(fresh);
}

const OutputKind = enum { message, call, reasoning };

/// One output item of a response, in the order it came.
const Output = struct {
    kind: OutputKind,
    /// message: its text; reasoning: the item to send back.
    text: []u8 = &.{},
    phase: wire.Phase = .none,
    call: usize = 0,
};

const Collector = struct {
    codex: *codex.Codex,
    /// Show what arrives in the chat (false while summarizing).
    forward: bool,
    parser: wire.SseParser = .{},
    /// Every word of every message (usage estimate, compaction summary).
    text: std.ArrayListUnmanaged(u8) = .{},
    /// The message being written.
    current: std.ArrayListUnmanaged(u8) = .{},
    in_message: bool = false,
    outputs: std.ArrayListUnmanaged(Output) = .{},
    reasoning: std.ArrayListUnmanaged(u8) = .{},
    usage: wire.Usage = .{},
    failed: bool = false,
    overflow: bool = false,
    produced: bool = false,
    oom: bool = false,
    calls: std.ArrayListUnmanaged(wire.Call) = .{},

    fn deinit(self: *Collector) void {
        const a = self.codex.a;
        self.parser.deinit(a);
        self.text.deinit(a);
        self.current.deinit(a);
        self.reasoning.deinit(a);
        for (self.outputs.items) |o| a.free(o.text);
        self.outputs.deinit(a);
        for (self.calls.items) |c| {
            a.free(c.call_id);
            a.free(c.name);
            a.free(c.arguments);
        }
        self.calls.deinit(a);
    }

    fn push(self: *Collector, o: Output) void {
        self.outputs.append(self.codex.a, o) catch {
            self.codex.a.free(o.text);
            self.oom = true;
        };
    }

    /// The message being written is complete (its item ended, a new one
    /// started or the response ended). A note before tool calls leaves the
    /// chat's open text for a step of its own.
    fn closeMessage(self: *Collector) void {
        self.closeMessageAs(.none);
    }

    fn closeMessageAs(self: *Collector, phase: wire.Phase) void {
        const had = self.in_message or self.current.items.len > 0;
        self.in_message = false;
        if (!had) return;
        const text = self.codex.a.dupe(u8, std.mem.trim(u8, self.current.items, " \t\r\n")) catch {
            self.oom = true;
            return;
        };
        self.current.clearRetainingCapacity();
        if (text.len == 0) {
            self.codex.a.free(text);
            return;
        }
        self.push(.{ .kind = .message, .text = text, .phase = phase });
        if (self.forward and phase == .commentary) self.codex.sealNote();
    }

    fn addCall(self: *Collector, c: wire.Call) void {
        const a = self.codex.a;
        const id = a.dupe(u8, c.call_id) catch {
            self.oom = true;
            return;
        };
        const name = a.dupe(u8, c.name) catch {
            a.free(id);
            self.oom = true;
            return;
        };
        const args = a.dupe(u8, c.arguments) catch {
            a.free(id);
            a.free(name);
            self.oom = true;
            return;
        };
        self.calls.append(a, .{ .call_id = id, .name = name, .arguments = args }) catch {
            a.free(id);
            a.free(name);
            a.free(args);
            self.oom = true;
            return;
        };
        self.push(.{ .kind = .call, .call = self.calls.items.len - 1 });
        self.produced = true;
    }

    fn onReasoning(self: *Collector, delta: []const u8) void {
        self.reasoning.appendSlice(self.codex.a, delta) catch return;
        if (!self.forward) return;
        if (wire.firstBold(self.reasoning.items)) |heading| self.codex.setHeading(heading);
    }

    fn onEvent(raw: *anyopaque, event: wire.Event) void {
        const self: *Collector = @ptrCast(@alignCast(raw));
        const a = self.codex.a;
        switch (event) {
            .delta => |d| {
                self.produced = true;
                self.in_message = true;
                self.text.appendSlice(a, d) catch {
                    self.oom = true;
                };
                self.current.appendSlice(a, d) catch {
                    self.oom = true;
                };
                if (self.forward) self.codex.appendReply(d);
            },
            .message_added => {
                // A second message in the same response: the first one was
                // a note.
                if (self.current.items.len > 0) {
                    self.closeMessageAs(.commentary);
                }
                self.in_message = true;
            },
            .message_done => |phase| self.closeMessageAs(phase),
            .call => |c| {
                if (self.current.items.len > 0) self.closeMessageAs(.commentary);
                self.addCall(c);
            },
            .reasoning_part => self.reasoning.clearRetainingCapacity(),
            .reasoning_delta => |d| self.onReasoning(d),
            .reasoning_item => |json| {
                const copy = a.dupe(u8, json) catch {
                    self.oom = true;
                    return;
                };
                self.push(.{ .kind = .reasoning, .text = copy });
            },
            .completed => |u| self.usage = u,
            .failed => |m| {
                if (std.mem.eql(u8, m, "context_length_exceeded")) self.overflow = true;
                self.failed = true;
                noteDetail(self.codex, null, m);
            },
        }
    }

    fn onChunk(raw: *anyopaque, chunk: []const u8) bool {
        const self: *Collector = @ptrCast(@alignCast(raw));
        self.parser.feed(self.codex.a, chunk, .{ .ctx = self, .on_event = onEvent }) catch {
            self.oom = true;
            return false;
        };
        return true;
    }
};

fn stream(self: *codex.Codex, extra_user: ?[]const u8, collector: *Collector) Failure!void {
    const a = self.a;
    try refreshTokens(self, false);
    self.mutex.lock();
    const tokens = self.tokens orelse {
        self.mutex.unlock();
        return error.SignedOut;
    };
    const headers = std.fmt.allocPrint(a, "Content-Type: application/json\r\nAccept: text/event-stream\r\nAuthorization: Bearer {s}\r\nchatgpt-account-id: {s}\r\noriginator: {s}\r\nOpenAI-Beta: responses=experimental\r\nsession_id: {s}", .{ tokens.access_token, tokens.account_id, oauth.originator, &self.session_id }) catch {
        self.mutex.unlock();
        return error.OutOfMemory;
    };
    self.mutex.unlock();
    defer {
        std.crypto.secureZero(u8, headers);
        a.free(headers);
    }
    const with_tools = self.tools_on.load(.acquire);
    const keep_tools = with_tools or hasToolItems(self.history.items);
    const settings = wire.Settings{
        .model = self.currentModel(),
        .instructions = if (with_tools) codex.instructions_deck else codex.instructions,
        // Without the editor only the question tool is offered (all of them
        // once the history holds calls, which the backend checks); slide
        // tools called from here are refused by the app.
        .tools = if (keep_tools) tools.tools_json else tools.chat_tools_json,
        .tool_choice = if (extra_user != null) "none" else "auto",
        .reasoning = !self.reasoning_off and extra_user == null,
    };
    const body = wire.buildRequest(a, settings, self.history.items, extra_user) catch return error.OutOfMemory;
    defer a.free(body);
    var error_body = std.ArrayListUnmanaged(u8){};
    defer error_body.deinit(a);
    const status = http.post(a, .{ .host = host, .path = path, .headers = headers, .body = body, .receive_timeout_ms = stream_idle_ms }, &self.turn_http, .{ .ctx = collector, .chunk = Collector.onChunk }, &error_body) catch |err| return switch (err) {
        error.Canceled => error.Canceled,
        error.OutOfMemory => error.OutOfMemory,
        else => error.Network,
    };
    if (collector.oom) return error.OutOfMemory;
    if (status == 401 or status == 403) return error.SignedOut;
    if (status == 429) return error.RateLimited;
    const overflow_body = std.mem.indexOf(u8, error_body.items, "context_length_exceeded") != null;
    if (status < 200 or status >= 300) {
        if (overflow_body) return error.TooLong;
        const detail = wire.errorDetail(a, error_body.items);
        defer if (detail) |d| a.free(d);
        noteDetail(self, status, detail orelse "");
        return error.Rejected;
    }
    if (collector.overflow) return error.TooLong;
    if (collector.failed) return error.Rejected;
}

test "a rejected turn shows the server's reason" {
    var c = codex.Codex.init(std.testing.allocator);
    defer c.deinit();
    noteDetail(&c, 400, "Instructions are not valid");
    var buf: [600]u8 = undefined;
    try std.testing.expectEqualStrings(msg_failed ++ " (HTTP 400: Instructions are not valid)", failureText(&c, error.Rejected, &buf));
    try std.testing.expectEqualStrings(msg_network, failureText(&c, error.Network, &buf));
    noteDetail(&c, null, "boom");
    try std.testing.expectEqualStrings(msg_failed ++ " (boom)", failureText(&c, error.Rejected, &buf));
}

test "turn failures map to spanish messages" {
    try std.testing.expect(message(error.Canceled) == null);
    try std.testing.expectEqualStrings(msg_signed_out, message(error.SignedOut).?);
    try std.testing.expectEqualStrings(msg_failed, message(error.Rejected).?);
}

test "a preamble before a tool call becomes a note and the history keeps the response's order" {
    const a = std.testing.allocator;
    var c = codex.Codex.init(a);
    defer c.deinit();
    var col = Collector{ .codex = &c, .forward = true };
    defer col.deinit();
    const sse =
        "data: {\"type\":\"response.output_item.done\",\"item\":{\"type\":\"reasoning\",\"summary\":[],\"encrypted_content\":\"e1\"}}\n\n" ++
        "data: {\"type\":\"response.output_item.added\",\"item\":{\"type\":\"message\",\"role\":\"assistant\"}}\n\n" ++
        "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Voy a poner el título.\"}\n\n" ++
        "data: {\"type\":\"response.output_item.done\",\"item\":{\"type\":\"message\",\"role\":\"assistant\"}}\n\n" ++
        "data: {\"type\":\"response.output_item.done\",\"item\":{\"type\":\"function_call\",\"call_id\":\"c1\",\"name\":\"add_text\",\"arguments\":\"{}\"}}\n\n";
    try std.testing.expect(Collector.onChunk(&col, sse));
    col.closeMessage();
    try std.testing.expectEqual(@as(usize, 3), col.outputs.items.len);
    try std.testing.expectEqual(OutputKind.reasoning, col.outputs.items[0].kind);
    try std.testing.expectEqual(OutputKind.message, col.outputs.items[1].kind);
    try std.testing.expectEqual(OutputKind.call, col.outputs.items[2].kind);
    try std.testing.expectEqualStrings("Voy a poner el título.", c.reply.items);
    c.sealNote();
    try std.testing.expectEqualStrings("Voy a poner el título.", c.steps.items[0].text);
    try commitOutputs(&c, &col, &.{"{\"ok\":true}"});
    const h = c.history.items;
    try std.testing.expectEqual(@as(usize, 4), h.len);
    try std.testing.expectEqual(wire.Role.reasoning, h[0].role);
    try std.testing.expectEqual(wire.Phase.commentary, h[1].phase);
    try std.testing.expectEqual(wire.Role.tool_call, h[2].role);
    try std.testing.expectEqualStrings("{\"ok\":true}", h[3].text);
}

test "the last message of a response without tool calls is the final answer; a marked note seals at once" {
    const a = std.testing.allocator;
    var c = codex.Codex.init(a);
    defer c.deinit();
    var col = Collector{ .codex = &c, .forward = true };
    defer col.deinit();
    const sse =
        "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Miro primero.\"}\n\n" ++
        "data: {\"type\":\"response.output_item.done\",\"item\":{\"type\":\"message\",\"role\":\"assistant\",\"phase\":\"commentary\"}}\n\n" ++
        "data: {\"type\":\"response.output_item.added\",\"item\":{\"type\":\"message\",\"role\":\"assistant\"}}\n\n" ++
        "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Listo.\"}\n\n";
    try std.testing.expect(Collector.onChunk(&col, sse));
    col.closeMessage();
    try std.testing.expectEqual(@as(usize, 1), c.steps.items.len);
    try std.testing.expectEqualStrings("Listo.", c.reply.items);
    try finishReply(&c, &col, 0);
    try std.testing.expectEqual(wire.Phase.commentary, c.history.items[0].phase);
    try std.testing.expectEqual(wire.Phase.final_answer, c.history.items[1].phase);
    try std.testing.expectEqualStrings("Listo.", c.history.items[1].text);
}
