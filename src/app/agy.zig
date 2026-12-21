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
const state = @import("cmdc/state.zig");
const locate = @import("agy/locate.zig");
const auth = @import("agy/auth.zig");
const conn_mod = @import("agy/conn.zig");
const granted_mod = @import("agy/granted.zig");
const session = @import("agy/session.zig");
const turn = @import("agy/turn.zig");
const workspace = @import("agy/workspace.zig");

pub const install_url = "https://antigravity.google/docs/cli/acp";
pub const model_label = session.model_label;
pub const effort_label = session.effort_label;
pub const LoginResult = auth.LoginResult;

pub const Mcp = struct {
    port: u16,
    token: []const u8,
};

pub const Agy = struct {
    a: std.mem.Allocator,
    conn: conn_mod.Conn,
    login_busy: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    login_result: std.atomic.Value(LoginResult) = std.atomic.Value(LoginResult).init(.none),
    login_thread: ?std.Thread = null,
    login_guard: proc.Guard = .{},
    turn_thread: ?std.Thread = null,
    turn_guard: proc.Guard = .{},
    turn_running: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// A turn found the account signed out: the chat starts the sign-in.
    signed_out: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    sessions: state.Sessions,
    /// Where generate_image saved this chat's pictures.
    granted: granted_mod.Granted,

    pub fn init(a: std.mem.Allocator) Agy {
        return .{
            .a = a,
            .conn = conn_mod.Conn.init(a, build_options.devtools),
            .sessions = state.Sessions.init(a),
            .granted = granted_mod.Granted.init(a),
        };
    }

    pub fn deinit(self: *Agy) void {
        self.turn_guard.cancel();
        self.joinTurn();
        self.login_guard.cancel();
        self.joinLogin();
        self.conn.deinit();
        self.sessions.deinit();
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

    pub fn loginBusy(self: *Agy) bool {
        return self.login_busy.load(.acquire);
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

    pub fn startLogin(self: *Agy) bool {
        if (self.loginBusy()) return false;
        self.joinLogin();
        const exe = locate.find(self.a) orelse return false;
        const dir = workspace.path(self.a) catch {
            self.a.free(exe);
            return false;
        };
        workspace.ensureDir(dir) catch {};
        var job = auth.LoginJob{
            .a = self.a,
            .spawner = &self.conn.spawner,
            .guard = &self.login_guard,
            .result = &self.login_result,
            .busy = &self.login_busy,
            .exe = exe,
            .dir = dir,
        };
        self.login_guard.reset();
        self.login_result.store(.none, .release);
        self.login_busy.store(true, .release);
        self.login_thread = std.Thread.spawn(.{}, auth.runLogin, .{job}) catch {
            self.login_busy.store(false, .release);
            job.deinit();
            return false;
        };
        return true;
    }

    pub fn cancelLogin(self: *Agy) void {
        self.login_guard.cancel();
    }

    pub fn takeLoginResult(self: *Agy) LoginResult {
        if (self.loginBusy()) return .none;
        self.joinLogin();
        return self.login_result.swap(.none, .acq_rel);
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

    /// The stop button: the turn's `agy acp` process is ended where it is
    /// (the next message starts it again and goes on from the last turn).
    pub fn stopTurn(self: *Agy, engine: *codex.Codex) void {
        self.turn_guard.cancel();
        engine.bridge.abort();
        engine.questions.abort();
        self.joinTurn();
    }

    pub fn reset(self: *Agy, engine: *codex.Codex) void {
        self.stopTurn(engine);
        self.sessions.clear();
        self.granted.clear();
        engine.reset();
    }

    pub fn dropLastUserTurns(self: *Agy, engine: *codex.Codex, turns: usize) void {
        if (turns == 0) return;
        const was_busy = self.isBusy();
        const before = self.sessions.count();
        self.stopTurn(engine);
        const pushed = self.sessions.count() > before;
        var left = turns;
        if (was_busy and !pushed and left > 0) left -= 1;
        self.sessions.pop(left);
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
        const top = try self.sessions.copyTop();
        return .{
            .a = self.a,
            .engine = engine,
            .conn = &self.conn,
            .guard = &self.turn_guard,
            .sessions = &self.sessions,
            .granted = &self.granted,
            .signed_out = &self.signed_out,
            .running = &self.turn_running,
            .exe = exe,
            .dir = dir,
            .version = motor.window.app_version orelse "0.0.0",
            .text = owned_text,
            .refs = refs,
            .token = token,
            .session = top,
            .port = mcp.port,
            .with_slides = with_slides,
        };
    }

    fn joinTurn(self: *Agy) void {
        const thread = self.turn_thread orelse return;
        thread.join();
        self.turn_thread = null;
    }

    fn joinLogin(self: *Agy) void {
        const thread = self.login_thread orelse return;
        thread.join();
        self.login_thread = null;
    }
};

test "a fresh engine is idle and remembers no sessions or pictures" {
    var g = Agy.init(std.testing.allocator);
    defer g.deinit();
    try std.testing.expect(!g.isBusy());
    try std.testing.expect(!g.loginBusy());
    try std.testing.expect(!g.takeSignedOut());
    try std.testing.expectEqual(@as(usize, 0), g.sessions.count());
}

test {
    _ = locate;
    _ = auth;
    _ = conn_mod;
    _ = granted_mod;
    _ = session;
    _ = turn;
    _ = workspace;
    _ = @import("agy/events.zig");
    _ = @import("agy/outcome.zig");
    _ = @import("agy/prompt.zig");
    _ = @import("agy/rpc.zig");
}
