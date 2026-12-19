const std = @import("std");
pub const oauth = @import("codex/oauth.zig");
pub const http = @import("codex/http.zig");
pub const wire = @import("codex/wire.zig");
pub const compact = @import("codex/compact.zig");
pub const attach = @import("codex/attach.zig");
pub const vault = @import("codex/vault.zig");
pub const tools = @import("codex/tools.zig");
pub const bridge = @import("codex/bridge.zig");
const login = @import("codex/login.zig");
const turn = @import("codex/turn.zig");

pub const model_free = "gpt-6-luna";
pub const model_paid = "gpt-6.1-terra";
pub const context_window: u64 = 272_000;
pub const max_output_tokens: u64 = 128_000;
pub const instructions =
    \\You are Codex, a helpful assistant with a warm, friendly and direct character. Be concise, reply in plain text and in the user's language.
;
pub const instructions_deck = instructions ++ "\n\n" ++ tools.deck_prompt;

pub fn modelForPlan(plan: ?[]const u8) []const u8 {
    const name = plan orelse return model_free;
    if (name.len == 0 or std.mem.eql(u8, name, "free") or std.mem.eql(u8, name, "go")) return model_free;
    return model_paid;
}

pub const send_failed = "Codex no pudo responder. Vuelve a intentarlo.";

pub const LoginResult = enum(u8) { none, ok, canceled, failed };

pub const Phase = enum(u8) { idle, thinking, compacting, streaming, done, failed, editing };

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
    phase: std.atomic.Value(Phase) = std.atomic.Value(Phase).init(.idle),
    reply: std.ArrayListUnmanaged(u8) = .{},
    reply_seq: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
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
        const plan = self.planName(self.a);
        defer if (plan) |p| self.a.free(p);
        return modelForPlan(plan);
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
        self.mutex.lock();
        self.reply.clearRetainingCapacity();
        self.failure_len = 0;
        self.mutex.unlock();
        self.phase.store(.thinking, .release);
        _ = self.reply_seq.fetchAdd(1, .acq_rel);
        self.turn_base = self.history.items.len;
        self.turn_dropped_user = false;
        self.turn_http.arm();
        self.bridge.reset();
        self.busy.store(true, .release);
        self.turn_thread = std.Thread.spawn(.{}, turn.run, .{ self, owned, refs }) catch {
            self.busy.store(false, .release);
            self.phase.store(.idle, .release);
            self.a.free(owned);
            attach.freeRefs(self.a, refs);
            return false;
        };
        return true;
    }

    pub fn setTools(self: *Codex, on: bool) void {
        self.tools_on.store(on, .release);
    }

    pub fn stopTurn(self: *Codex) void {
        self.turn_http.cancel();
        self.bridge.abort();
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

    pub fn appendReply(self: *Codex, bytes: []const u8) void {
        self.mutex.lock();
        self.reply.appendSlice(self.a, bytes) catch {};
        self.mutex.unlock();
        self.phase.store(.streaming, .release);
        _ = self.reply_seq.fetchAdd(1, .acq_rel);
    }

    pub fn setPhase(self: *Codex, phase: Phase) void {
        self.phase.store(phase, .release);
        _ = self.reply_seq.fetchAdd(1, .acq_rel);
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

test "session ids are version 4 uuids" {
    var id: [36]u8 = undefined;
    newSession(&id);
    try std.testing.expectEqual(@as(u8, '-'), id[8]);
    try std.testing.expectEqual(@as(u8, '-'), id[23]);
    try std.testing.expectEqual(@as(u8, '4'), id[14]);
}

test {
    _ = oauth;
    _ = wire;
    _ = compact;
    _ = attach;
    _ = vault;
    _ = tools;
    _ = bridge;
    _ = @import("codex/loopback.zig");
    _ = turn;
}
