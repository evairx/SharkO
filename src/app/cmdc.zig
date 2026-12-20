const std = @import("std");
const build_options = @import("build_options");
const codex = @import("codex.zig");
const proc = @import("cmdc/proc.zig");
const locate = @import("cmdc/locate.zig");
const auth = @import("cmdc/auth.zig");
const lock = @import("cmdc/lock.zig");
const turn = @import("cmdc/turn.zig");
const state = @import("cmdc/state.zig");
const workspace = @import("cmdc/workspace.zig");
const events = @import("cmdc/events.zig");
const outcome = @import("cmdc/outcome.zig");
const prompt = @import("cmdc/prompt.zig");

pub const model = turn.model;
pub const model_fallback = turn.model_fallback;
pub const effort = turn.effort;
pub const install_url = "https://commandcode.ai/docs/quickstart";
pub const Probe = auth.Probe;
pub const LoginResult = auth.LoginResult;

pub const Mcp = struct {
    port: u16,
    token: []const u8,
};

pub const Cmdc = struct {
    a: std.mem.Allocator,
    spawner: proc.Spawner = .{},
    probe_state: std.atomic.Value(Probe) = std.atomic.Value(Probe).init(.idle),
    probe_thread: ?std.Thread = null,
    probe_guard: proc.Guard = .{},
    login_busy: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    login_result: std.atomic.Value(LoginResult) = std.atomic.Value(LoginResult).init(.none),
    login_thread: ?std.Thread = null,
    login_guard: proc.Guard = .{},
    turn_thread: ?std.Thread = null,
    turn_guard: proc.Guard = .{},
    turn_running: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    sessions: state.Sessions,
    tail: state.Tail = .{},
    /// Every raw line of the CLI, for the dev console (dev builds only).
    capture: state.Capture = .{},
    /// The installed CLI does not know the pinned model (see turn.model).
    model_missing: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    pub fn init(a: std.mem.Allocator) Cmdc {
        return .{ .a = a, .sessions = state.Sessions.init(a) };
    }

    pub fn deinit(self: *Cmdc) void {
        self.turn_guard.cancel();
        self.joinTurn();
        self.cancelLogin();
        self.joinLogin();
        self.probe_guard.cancel();
        self.joinProbe();
        self.sessions.deinit();
        self.capture.deinit(self.a);
    }

    pub fn isBusy(self: *Cmdc) bool {
        return self.turn_running.load(.acquire);
    }

    pub fn loginBusy(self: *Cmdc) bool {
        return self.login_busy.load(.acquire);
    }

    pub fn probe(self: *Cmdc) Probe {
        return self.probe_state.load(.acquire);
    }

    /// The CLI's raw lines written since the last call (the caller frees
    /// them), for the dev console.
    pub fn takeCapture(self: *Cmdc, a: std.mem.Allocator) ?[]u8 {
        return self.capture.take(a);
    }

    pub fn stderrTail(self: *Cmdc, a: std.mem.Allocator) ?[]u8 {
        return self.tail.copy(a) catch null;
    }

    pub fn startProbe(self: *Cmdc) void {
        if (self.probe() == .checking) return;
        self.joinProbe();
        const dir = workspace.path(self.a) catch return;
        workspace.ensureDir(dir) catch {
            self.a.free(dir);
            return;
        };
        const previous = self.probe();
        self.probe_guard.reset();
        self.probe_state.store(.checking, .release);
        const job = auth.ProbeJob{
            .a = self.a,
            .spawner = &self.spawner,
            .guard = &self.probe_guard,
            .state = &self.probe_state,
            .dir = dir,
        };
        self.probe_thread = std.Thread.spawn(.{}, auth.runProbe, .{job}) catch {
            self.probe_state.store(previous, .release);
            self.a.free(dir);
            return;
        };
    }

    pub fn startLogin(self: *Cmdc) bool {
        if (self.loginBusy()) return false;
        self.joinLogin();
        var job = self.loginJob() catch return false;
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

    pub fn cancelLogin(self: *Cmdc) void {
        self.login_guard.cancel();
    }

    pub fn takeLoginResult(self: *Cmdc) LoginResult {
        if (self.loginBusy()) return .none;
        self.joinLogin();
        const result = self.login_result.swap(.none, .acq_rel);
        if (result == .ok) self.probe_state.store(.ready, .release);
        return result;
    }

    pub fn send(self: *Cmdc, engine: *codex.Codex, text: []const u8, files: []const codex.wire.FileRef, mcp: Mcp, with_slides: bool) bool {
        if (self.isBusy()) return false;
        self.joinTurn();
        var job = self.makeJob(engine, text, files, mcp, with_slides) catch return false;
        self.turn_guard.reset();
        self.tail.clear();
        self.capture.begin();
        engine.beginTurn();
        // Until the model reasons, the status says "Trabajando".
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

    pub fn stopTurn(self: *Cmdc, engine: *codex.Codex) void {
        self.turn_guard.cancel();
        engine.bridge.abort();
        engine.questions.abort();
        self.joinTurn();
    }

    pub fn reset(self: *Cmdc, engine: *codex.Codex) void {
        self.stopTurn(engine);
        self.sessions.clear();
        engine.reset();
    }

    pub fn dropLastUserTurns(self: *Cmdc, engine: *codex.Codex, turns: usize) void {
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

    fn makeJob(self: *Cmdc, engine: *codex.Codex, text: []const u8, files: []const codex.wire.FileRef, mcp: Mcp, with_slides: bool) !turn.Job {
        var install = locate.find(self.a) orelse return error.NotInstalled;
        errdefer install.deinit(self.a);
        const dir = try workspace.path(self.a);
        errdefer self.a.free(dir);
        const owned_text = try self.a.dupe(u8, text);
        errdefer self.a.free(owned_text);
        const refs = try codex.attach.dupeRefs(self.a, files);
        errdefer codex.attach.freeRefs(self.a, refs);
        const token = try self.a.dupe(u8, mcp.token);
        errdefer self.a.free(token);
        const session = try self.sessions.copyTop();
        return .{
            .a = self.a,
            .engine = engine,
            .spawner = &self.spawner,
            .guard = &self.turn_guard,
            .tail = &self.tail,
            .sessions = &self.sessions,
            .probe = &self.probe_state,
            .running = &self.turn_running,
            .install = install,
            .dir = dir,
            .text = owned_text,
            .refs = refs,
            .token = token,
            .session = session,
            .port = mcp.port,
            .with_slides = with_slides,
            .capture = if (build_options.devtools) &self.capture else null,
            .model_missing = &self.model_missing,
        };
    }

    fn loginJob(self: *Cmdc) !auth.LoginJob {
        var install = locate.find(self.a) orelse return error.NotInstalled;
        errdefer install.deinit(self.a);
        const dir = try workspace.path(self.a);
        errdefer self.a.free(dir);
        try workspace.ensureDir(dir);
        return .{
            .a = self.a,
            .spawner = &self.spawner,
            .guard = &self.login_guard,
            .result = &self.login_result,
            .busy = &self.login_busy,
            .install = install,
            .dir = dir,
        };
    }

    fn joinTurn(self: *Cmdc) void {
        const thread = self.turn_thread orelse return;
        thread.join();
        self.turn_thread = null;
    }

    fn joinLogin(self: *Cmdc) void {
        const thread = self.login_thread orelse return;
        thread.join();
        self.login_thread = null;
    }

    fn joinProbe(self: *Cmdc) void {
        const thread = self.probe_thread orelse return;
        thread.join();
        self.probe_thread = null;
    }
};

test "a fresh facade is idle and remembers no sessions" {
    var c = Cmdc.init(std.testing.allocator);
    defer c.deinit();
    try std.testing.expectEqual(Probe.idle, c.probe());
    try std.testing.expect(!c.isBusy());
    try std.testing.expect(!c.loginBusy());
    try std.testing.expectEqual(@as(usize, 0), c.sessions.count());
}

test "dropping a turn forgets the session record it left" {
    const a = std.testing.allocator;
    var c = Cmdc.init(a);
    defer c.deinit();
    var engine = codex.Codex.init(a);
    defer engine.deinit();
    try c.sessions.push("s-1");
    try c.sessions.push("s-2");
    c.dropLastUserTurns(&engine, 1);
    try std.testing.expectEqual(@as(usize, 1), c.sessions.count());
    const top = (try c.sessions.copyTop()).?;
    defer a.free(top);
    try std.testing.expectEqualStrings("s-1", top);
}

test {
    _ = proc;
    _ = locate;
    _ = state;
    _ = events;
    _ = outcome;
    _ = prompt;
    _ = workspace;
    _ = auth;
    _ = turn;
    _ = lock;
}
