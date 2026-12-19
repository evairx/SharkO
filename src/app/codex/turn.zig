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
            else => return err,
        };
        if (!collector.produced) {
            noteDetail(self, null, "la respuesta llegó vacía");
            return error.Rejected;
        }
        noteUsage(self, &collector);
        if (collector.calls.items.len == 0) return finishReply(self, &collector, rounds);
        if (rounds >= tools.max_rounds) {
            try commitReply(self, collector.text.items);
            self.appendReply(msg_round_limit);
            return commitReply(self, msg_round_limit);
        }
        try runTools(self, &collector);
        rounds += 1;
    }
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

fn commitReply(self: *codex.Codex, text: []const u8) Failure!void {
    if (text.len == 0) return;
    const copy = self.a.dupe(u8, text) catch return error.OutOfMemory;
    self.history.append(self.a, .{ .role = .assistant, .text = copy }) catch {
        self.a.free(copy);
        return error.OutOfMemory;
    };
}

fn finishReply(self: *codex.Codex, collector: *Collector, rounds: usize) Failure!void {
    if (collector.text.items.len == 0 and rounds > 0) {
        self.appendReply(msg_edited);
        return commitReply(self, msg_edited);
    }
    const copy = self.a.dupe(u8, collector.text.items) catch return error.OutOfMemory;
    self.history.append(self.a, .{ .role = .assistant, .text = copy }) catch {
        self.a.free(copy);
        return error.OutOfMemory;
    };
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

fn runTools(self: *codex.Codex, collector: *Collector) Failure!void {
    const calls = collector.calls.items;
    self.setPhase(.editing);
    const results = self.bridge.submit(calls) catch return error.Canceled;
    defer bridge.freeResults(self.a, results);
    self.setPhase(.thinking);
    if (results.len != calls.len) return error.Rejected;
    const base = self.history.items.len;
    errdefer truncateHistory(self, base);
    try commitReply(self, collector.text.items);
    for (calls, results) |c, r| {
        try appendTool(self, .tool_call, c.arguments, c.call_id, c.name);
        try appendTool(self, .tool_output, r, c.call_id, "");
    }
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

const Collector = struct {
    codex: *codex.Codex,
    forward: bool,
    parser: wire.SseParser = .{},
    text: std.ArrayListUnmanaged(u8) = .{},
    usage: wire.Usage = .{},
    failed: bool = false,
    overflow: bool = false,
    produced: bool = false,
    oom: bool = false,
    started: bool = false,
    calls: std.ArrayListUnmanaged(wire.Call) = .{},

    fn deinit(self: *Collector) void {
        const a = self.codex.a;
        self.parser.deinit(a);
        self.text.deinit(a);
        for (self.calls.items) |c| {
            a.free(c.call_id);
            a.free(c.name);
            a.free(c.arguments);
        }
        self.calls.deinit(a);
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
        self.produced = true;
    }

    fn onEvent(raw: *anyopaque, event: wire.Event) void {
        const self: *Collector = @ptrCast(@alignCast(raw));
        switch (event) {
            .delta => |d| {
                self.produced = true;
                self.text.appendSlice(self.codex.a, d) catch {
                    self.oom = true;
                };
                if (!self.forward) return;
                if (!self.started) {
                    self.started = true;
                    if (self.codex.reply.items.len > 0) self.codex.appendReply("\n\n");
                }
                self.codex.appendReply(d);
            },
            .call => |c| self.addCall(c),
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
        .tools = if (keep_tools) tools.tools_json else "[]",
        .tool_choice = if (keep_tools and (!with_tools or extra_user != null)) "none" else "auto",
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
