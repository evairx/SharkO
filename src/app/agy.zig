//! Antigravity in SharkO: the official Antigravity CLI (`agy`), unmodified,
//! run as `agy acp` and spoken to over its documented Agent Client Protocol,
//! with the user's own Antigravity account and settings. SharkO adds only
//! what the CLI documents as customization: the rules of its own folder
//! (AGENTS.md) and its MCP server (.agents\mcp_config.json).

const std = @import("std");
const build_options = @import("build_options");
const motor = @import("motor");
const codex = @import("codex.zig");
const proc = @import("cmdc/proc.zig");
const locate = @import("agy/locate.zig");
const auth = @import("agy/auth.zig");
const conn_mod = @import("agy/conn.zig");
const conversation_mod = @import("agy/conversation.zig");
const granted_mod = @import("agy/granted.zig");
const session = @import("agy/session.zig");
const model_name = @import("agy/model_name.zig");
const turn = @import("agy/turn.zig");
const workspace = @import("agy/workspace.zig");

pub const install_url = "https://antigravity.google/docs/cli/acp";
pub const model_label = session.model_label;
pub const effort_label = session.effort_label;
pub const Check = auth.Check;
pub const model_name_len = model_name.max_len;

/// How long the stop button waits for the agent to end a cancelled prompt
/// before it ends the process instead.
const cancel_wait_ms: i64 = 3000;
const cancel_tick_ns: u64 = 10 * std.time.ns_per_ms;

pub const Mcp = struct {
    port: u16,
    token: []const u8,
    /// Counts the tools/list calls SharkO's server answered: how a turn
    /// knows the CLI has the slide tools (agy/tools_wait.zig).
    listed: *const std.atomic.Value(u64),
};

pub const Agy = struct {
    a: std.mem.Allocator,
    conn: conn_mod.Conn,
    check_busy: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    check_result: std.atomic.Value(Check) = std.atomic.Value(Check).init(.none),
    check_thread: ?std.Thread = null,
    check_guard: proc.Guard = .{},
    turn_thread: ?std.Thread = null,
    turn_guard: proc.Guard = .{},
    turn_running: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// The turn's session/prompt is out: a stop cancels it over ACP.
    prompting: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// A turn found the account signed out: the chat says how to sign in.
    signed_out: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// The model the session runs on (agy/model_name.zig).
    model: model_name.ModelName = .{},
    /// The chat's one Antigravity session (agy/conversation.zig).
    conversation: conversation_mod.Conversation,
    /// Where generate_image saved this chat's pictures.
    granted: granted_mod.Granted,

    pub fn init(a: std.mem.Allocator) Agy {
        return .{
            .a = a,
            .conn = conn_mod.Conn.init(a, build_options.devtools),
            .conversation = conversation_mod.Conversation.init(a),
            .granted = granted_mod.Granted.init(a),
        };
    }

    pub fn deinit(self: *Agy) void {
        self.turn_guard.cancel();
        self.joinTurn();
        self.check_guard.cancel();
        self.joinCheck();
        self.conn.deinit();
        self.conversation.deinit();
        self.granted.deinit();
    }

    pub fn installed(self: *Agy) bool {
        const exe = locate.find(self.a) orelse return false;
        self.a.free(exe);
        return true;
    }

    pub fn isBusy(self: *Agy) bool {
        return self.turn_running.load(.acquire);
    }

    pub fn checking(self: *Agy) bool {
        return self.check_busy.load(.acquire);
    }

    /// True once after a turn found the account signed out.
    pub fn takeSignedOut(self: *Agy) bool {
        return self.signed_out.swap(false, .acq_rel);
    }

    pub fn takeCapture(self: *Agy, a: std.mem.Allocator) ?[]u8 {
        return self.conn.capture.take(a);
    }

    pub fn stderrTail(self: *Agy, a: std.mem.Allocator) ?[]u8 {
        return self.conn.tail.copy(a) catch null;
    }

    /// Asks the CLI whether it has a sign-in (agy/auth.zig); false when it is
    /// not installed or the check could not start.
    pub fn startCheck(self: *Agy) bool {
        if (self.checking()) return true;
        self.joinCheck();
        const exe = locate.find(self.a) orelse return false;
        const dir = workspace.path(self.a) catch {
            self.a.free(exe);
            return false;
        };
        workspace.ensureDir(dir) catch {};
        var job = auth.CheckJob{
            .a = self.a,
            .guard = &self.check_guard,
            .result = &self.check_result,
            .busy = &self.check_busy,
            .exe = exe,
            .dir = dir,
            .version = motor.window.app_version orelse "0.0.0",
        };
        self.check_guard.reset();
        self.check_result.store(.none, .release);
        self.check_busy.store(true, .release);
        self.check_thread = std.Thread.spawn(.{}, auth.runCheck, .{job}) catch {
            self.check_busy.store(false, .release);
            job.deinit();
            return false;
        };
        return true;
    }

    pub fn cancelCheck(self: *Agy) void {
        self.check_guard.cancel();
    }

    /// What the check found, once; `none` while it runs.
    pub fn takeCheck(self: *Agy) Check {
        if (self.checking()) return .none;
        self.joinCheck();
        return self.check_result.swap(.none, .acq_rel);
    }

    pub fn send(self: *Agy, engine: *codex.Codex, text: []const u8, files: []const codex.wire.FileRef, mcp: Mcp, with_slides: bool) bool {
        if (self.isBusy()) return false;
        self.joinTurn();
        var job = self.makeJob(engine, text, files, mcp, with_slides) catch return false;
        self.turn_guard.reset();
        self.conn.tail.clear();
        self.conn.capture.begin();
        engine.beginTurn();
        engine.setPhase(.working);
        self.turn_running.store(true, .release);
        self.turn_thread = std.Thread.spawn(.{}, turn.run, .{job}) catch {
            self.turn_running.store(false, .release);
            engine.busy.store(false, .release);
            engine.setPhase(.idle);
            job.deinit();
            return false;
        };
        return true;
    }

    /// The stop button: ACP's session/cancel ends the running prompt and the
    /// process and the session stay, so the next message goes on in the same
    /// conversation. A turn still opening its session, or an agent that does
    /// not end the prompt in time, has its process ended instead; the next
    /// message loads the same session again.
    pub fn stopTurn(self: *Agy, engine: *codex.Codex) void {
        if (self.isBusy()) {
            engine.bridge.abort();
            engine.questions.abort();
            if (!self.cancelPrompt() or !self.waitIdle()) self.turn_guard.cancel();
        }
        engine.bridge.abort();
        engine.questions.abort();
        self.joinTurn();
    }

    fn cancelPrompt(self: *Agy) bool {
        if (!self.prompting.load(.acquire)) return false;
        var buf: [128]u8 = undefined;
        const id = self.conversation.idInto(&buf) orelse return false;
        return self.conn.cancel(id);
    }

    fn waitIdle(self: *Agy) bool {
        const started = std.time.milliTimestamp();
        while (self.isBusy()) {
            if (std.time.milliTimestamp() - started >= cancel_wait_ms) return false;
            std.time.sleep(cancel_tick_ns);
        }
        return true;
    }

    /// A new chat: a new session on the next message.
    pub fn reset(self: *Agy, engine: *codex.Codex) void {
        self.stopTurn(engine);
        self.conversation.clear();
        self.granted.clear();
        engine.reset();
    }

    /// Undo, edit or regenerate took back the user's last messages: the
    /// session stays, and the next message tells the agent they are withdrawn.
    pub fn dropLastUserTurns(self: *Agy, engine: *codex.Codex, turns: usize) void {
        if (turns == 0) return;
        self.stopTurn(engine);
        self.conversation.withdraw(turns);
        engine.setPhase(.idle);
    }

    fn makeJob(self: *Agy, engine: *codex.Codex, text: []const u8, files: []const codex.wire.FileRef, mcp: Mcp, with_slides: bool) !turn.Job {
        const exe = locate.find(self.a) orelse return error.NotInstalled;
        errdefer self.a.free(exe);
        const dir = try workspace.path(self.a);
        errdefer self.a.free(dir);
        const owned_text = try self.a.dupe(u8, text);
        errdefer self.a.free(owned_text);
        const refs = try codex.attach.dupeRefs(self.a, files);
        errdefer codex.attach.freeRefs(self.a, refs);
        const token = try self.a.dupe(u8, mcp.token);
        errdefer self.a.free(token);
        const open = try self.conversation.copy();
        errdefer if (open) |o| self.a.free(o.id);
        return .{
            .a = self.a,
            .engine = engine,
            .conn = &self.conn,
            .guard = &self.turn_guard,
            .conversation = &self.conversation,
            .prompting = &self.prompting,
            .granted = &self.granted,
            .signed_out = &self.signed_out,
            .model = &self.model,
            .running = &self.turn_running,
            .exe = exe,
            .dir = dir,
            .version = motor.window.app_version orelse "0.0.0",
            .text = owned_text,
            .refs = refs,
            .token = token,
            .session = open,
            .port = mcp.port,
            .listed = mcp.listed,
            .with_slides = with_slides,
        };
    }

    fn joinTurn(self: *Agy) void {
        const thread = self.turn_thread orelse return;
        thread.join();
        self.turn_thread = null;
    }

    fn joinCheck(self: *Agy) void {
        const thread = self.check_thread orelse return;
        thread.join();
        self.check_thread = null;
    }
};

test "a fresh engine is idle and remembers no session or pictures" {
    var g = Agy.init(std.testing.allocator);
    defer g.deinit();
    try std.testing.expect(!g.isBusy());
    try std.testing.expect(!g.checking());
    try std.testing.expectEqual(Check.none, g.takeCheck());
    try std.testing.expect(!g.takeSignedOut());
    try std.testing.expect((try g.conversation.copy()) == null);
}

test "taking messages back keeps the session and is told once" {
    const a = std.testing.allocator;
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    var g = Agy.init(a);
    defer g.deinit();
    try g.conversation.set("s-1", 1);
    g.dropLastUserTurns(&engine, 2);
    const open = (try g.conversation.copy()).?;
    defer a.free(open.id);
    try std.testing.expectEqualStrings("s-1", open.id);
    try std.testing.expectEqual(@as(usize, 2), g.conversation.takeWithdrawn());
    g.reset(&engine);
    try std.testing.expect((try g.conversation.copy()) == null);
}

test {
    _ = locate;
    _ = model_name;
    _ = auth;
    _ = conn_mod;
    _ = conversation_mod;
    _ = granted_mod;
    _ = session;
    _ = turn;
    _ = workspace;
    _ = @import("agy/events.zig");
    _ = @import("agy/outcome.zig");
    _ = @import("agy/prompt.zig");
    _ = @import("agy/rpc.zig");
    _ = @import("agy/tools_wait.zig");
}
