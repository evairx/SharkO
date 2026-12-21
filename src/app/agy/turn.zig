const std = @import("std");
const codex = @import("../codex.zig");
const proc = @import("../cmdc/proc.zig");
const state = @import("../cmdc/state.zig");
const conversation_mod = @import("conversation.zig");
const cmdc_events = @import("../cmdc/events.zig");
const conn_mod = @import("conn.zig");
const events = @import("events.zig");
const granted_mod = @import("granted.zig");
const outcome = @import("outcome.zig");
const prompt = @import("prompt.zig");
const rpc = @import("rpc.zig");
const session = @import("session.zig");
const ToolsWait = @import("tools_wait.zig").ToolsWait;
const workspace = @import("workspace.zig");

const ModelName = @import("model_name.zig").ModelName;

const Conn = conn_mod.Conn;
const label_run = "[antigravity] ";

pub const Job = struct {
    a: std.mem.Allocator,
    engine: *codex.Codex,
    conn: *Conn,
    guard: *proc.Guard,
    conversation: *conversation_mod.Conversation,
    prompting: *std.atomic.Value(bool),
    granted: *granted_mod.Granted,
    signed_out: *std.atomic.Value(bool),
    model: *ModelName,
    running: *std.atomic.Value(bool),
    exe: []u8,
    dir: []u8,
    version: []const u8,
    text: []u8,
    refs: []codex.wire.FileRef,
    token: []u8,
    session: ?conversation_mod.Conversation.Open,
    port: u16,
    listed: *const std.atomic.Value(u64),
    with_slides: bool,

    pub fn deinit(self: *Job) void {
        self.a.free(self.exe);
        self.a.free(self.dir);
        self.a.free(self.text);
        codex.attach.freeRefs(self.a, self.refs);
        self.a.free(self.token);
        if (self.session) |open| self.a.free(open.id);
    }
};

pub fn run(job: Job) void {
    var owned = job;
    defer owned.running.store(false, .release);
    defer owned.deinit();
    const changed = workspace.prepare(owned.a, owned.dir, owned.port, owned.token, owned.with_slides) catch {
        finishEarly(owned.engine, outcome.msg_failed);
        return;
    };
    if (owned.conn.isAlive() and needsNewProcess(owned.session != null, changed, owned.conn.can_load)) {
        note(&owned, "", "cambió la pantalla o el chat: se reinicia el proceso");
        owned.conn.stop();
    }
    defer owned.guard.release();
    const id = connect(&owned) catch |err| {
        endOnError(&owned, err);
        return;
    };
    defer owned.a.free(id);
    const text = prompt.compose(owned.a, owned.text, owned.refs, owned.with_slides, owned.conversation.takeWithdrawn()) catch {
        finishEarly(owned.engine, outcome.msg_failed);
        return;
    };
    defer owned.a.free(text);
    const params = prompt.promptParams(owned.a, id, text, owned.refs) catch {
        finishEarly(owned.engine, outcome.msg_failed);
        return;
    };
    defer owned.a.free(params);
    const line = send(&owned, params) catch {
        concludeClosed(&owned);
        return;
    };
    defer owned.a.free(line);
    if (!missedTools(&owned, line)) {
        conclude(&owned, line);
        return;
    }
    retryWithTools(&owned, line);
}

/// One session/prompt, its events going to the chat while it runs.
fn send(job: *Job, params: []const u8) ![]u8 {
    var parsed_events = events.EventState.init(job.a);
    defer parsed_events.deinit();
    var sink_ctx = SinkCtx{ .events = &parsed_events, .engine = job.engine };
    job.conn.setSink(.{ .ctx = &sink_ctx, .message = SinkCtx.message, .idle = SinkCtx.idle });
    defer job.conn.setSink(null);
    job.prompting.store(true, .release);
    defer job.prompting.store(false, .release);
    return job.conn.request("session/prompt", params);
}

/// A running process keeps the rules and the MCP servers it started with:
/// a new chat, or rules or a config that changed since (another screen),
/// need a new one. The chat's session is loaded again in it, so an agent
/// that cannot load sessions keeps its process.
fn needsNewProcess(has_session: bool, files_changed: bool, can_load: bool) bool {
    if (!has_session) return true;
    return files_changed and can_load;
}

/// The process running, the chat's session open in it and, for a message
/// about slides, the CLI connected to SharkO's tools. Returns the session.
fn connect(job: *Job) ![]u8 {
    const listed = job.listed.load(.acquire);
    const generation = job.conn.generation;
    job.conn.ensure(job.exe, job.dir, job.version) catch {
        if (job.conn.generation != generation) job.conn.tools.started(listed);
        return error.NotOpened;
    };
    if (job.conn.generation != generation) job.conn.tools.started(listed);
    if (job.conn.job()) |handle| job.guard.attach(handle);
    const id = try openSession(job);
    errdefer job.a.free(id);
    job.conversation.set(id, job.conn.generation) catch {};
    grant(job, id);
    if (!job.with_slides) return id;
    switch (job.conn.tools.wait(job.listed, ToolsWait.limit_ns, ToolsWait.settle_ns, Waiter{ .job = job })) {
        .ready => {},
        .late => note(job, "", "la CLI todavía no pide las herramientas de SharkO"),
        .stopped => return error.Closed,
    }
    return id;
}

const Waiter = struct {
    job: *Job,

    pub fn stopped(self: Waiter) bool {
        return self.job.guard.isCanceled() or !self.job.conn.isAlive();
    }
};

/// A message about slides that ended without the CLI ever asking for
/// SharkO's tools: the model answered with no hands.
fn missedTools(job: *Job, line: []const u8) bool {
    if (!job.with_slides or job.guard.isCanceled()) return false;
    if (job.conn.tools.connected(job.listed)) return false;
    const parsed = std.json.parseFromSlice(std.json.Value, job.a, line, .{}) catch return false;
    defer parsed.deinit();
    const root = rpc.objectOf(parsed.value) orelse return false;
    const result = rpc.childObject(root, "result") orelse return false;
    return outcome.stopOf(rpc.textOf(result, "stopReason") orelse "end_turn") == .done;
}

/// Starts the CLI again, loads the same session and, once it has the tools,
/// asks for the same message, one time. Without them the chat says so and
/// the next message starts the CLI again.
fn retryWithTools(job: *Job, first: []const u8) void {
    if (!job.conn.can_load) {
        conclude(job, first);
        return;
    }
    note(job, "", "el turno terminó sin herramientas: se reinicia el proceso y se retoma la sesión");
    if (job.session) |open| job.a.free(open.id);
    job.session = job.conversation.copy() catch null;
    job.guard.release();
    job.conn.stop();
    const id = connect(job) catch {
        job.engine.finishTurn(if (job.guard.isCanceled()) "" else outcome.msg_failed);
        return;
    };
    defer job.a.free(id);
    job.engine.sealNote();
    if (!job.conn.tools.connected(job.listed)) {
        job.guard.release();
        job.conn.stop();
        job.engine.appendReply(outcome.msg_no_tools);
        job.engine.finishTurn(null);
        return;
    }
    const params = prompt.promptParams(job.a, id, prompt.retry_tools, &.{}) catch {
        job.engine.finishTurn(outcome.msg_failed);
        return;
    };
    defer job.a.free(params);
    const line = send(job, params) catch {
        concludeClosed(job);
        return;
    };
    defer job.a.free(line);
    conclude(job, line);
}

const SinkCtx = struct {
    events: *events.EventState,
    engine: *codex.Codex,

    fn message(ctx: *anyopaque, root: std.json.ObjectMap) void {
        const self: *SinkCtx = @ptrCast(@alignCast(ctx));
        events.apply(self.events, self.engine, root);
    }

    fn idle(ctx: *anyopaque) void {
        const self: *SinkCtx = @ptrCast(@alignCast(ctx));
        events.idle(self.events, self.engine);
    }
};

/// The session this turn talks in: always the chat's one session
/// (developer, 2026-12-21: no fork, no new session per message). The process
/// that opened it goes on with it as it is; a restarted process loads it
/// again. Only a new chat, or an agent that cannot load it, gets a new one.
/// Gemini Helium with its deepest effort is set on a session it opens.
fn openSession(job: *Job) ![]u8 {
    const cwd_part = try cwdParams(job.a, job.dir);
    defer job.a.free(cwd_part);
    if (job.session) |open| {
        if (open.generation == job.conn.generation) return job.a.dupe(u8, open.id);
        if (job.conn.can_load) {
            if (try tryLoad(job, open.id, cwd_part)) |id| return id;
        }
        note(job, "", "no se pudo retomar la sesión; se abre una nueva");
    }
    const params = try std.fmt.allocPrint(job.a, "{{{s}}}", .{cwd_part});
    defer job.a.free(params);
    const line = try job.conn.request("session/new", params);
    defer job.a.free(line);
    return (try sessionFrom(job, line, null)) orelse return error.BadReply;
}

/// session/load of the chat's session in a new process; null when the
/// agent refused it.
fn tryLoad(job: *Job, id: []const u8, cwd_part: []const u8) !?[]u8 {
    var params: std.ArrayListUnmanaged(u8) = .{};
    defer params.deinit(job.a);
    try params.appendSlice(job.a, "{\"sessionId\":");
    try codex.wire.writeJsonString(&params, job.a, id);
    try params.append(job.a, ',');
    try params.appendSlice(job.a, cwd_part);
    try params.append(job.a, '}');
    const line = try job.conn.request("session/load", params.items);
    defer job.a.free(line);
    return sessionFrom(job, line, id) catch |err| switch (err) {
        error.SignedOut => return err,
        else => null,
    };
}

fn cwdParams(a: std.mem.Allocator, dir: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, "\"cwd\":");
    try codex.wire.writeJsonString(&out, a, dir);
    try out.appendSlice(a, ",\"mcpServers\":[]");
    return out.toOwnedSlice(a);
}

/// The session id of a session/new or load answer (`fallback` when the
/// answer names none, as a load does), after setting the model on it.
fn sessionFrom(job: *Job, line: []const u8, fallback: ?[]const u8) !?[]u8 {
    const parsed = try std.json.parseFromSlice(std.json.Value, job.a, line, .{});
    defer parsed.deinit();
    const root = rpc.objectOf(parsed.value) orelse return error.BadReply;
    if (rpc.failureOf(root)) |failure| {
        if (rpc.isAuthFailure(failure)) return error.SignedOut;
        note(job, "no se pudo abrir la sesión: ", failure.message);
        return error.BadReply;
    }
    const result = rpc.childObject(root, "result") orelse return error.BadReply;
    const id_text = rpc.textOf(result, "sessionId") orelse fallback orelse return error.BadReply;
    const id = try job.a.dupe(u8, id_text);
    errdefer job.a.free(id);
    configure(job, id, result);
    return id;
}

/// Gemini Helium with its deepest effort, set through the session options
/// the agent offers; whatever the agent lacks stays at its default.
fn configure(job: *Job, id: []const u8, result: std.json.ObjectMap) void {
    var name = session.currentName(result);
    if (session.pickModel(result)) |choice| {
        if (setOption(job, id, choice)) |line| {
            defer job.a.free(line);
            const parsed = std.json.parseFromSlice(std.json.Value, job.a, line, .{}) catch return;
            defer parsed.deinit();
            const root = rpc.objectOf(parsed.value) orelse return;
            const after = rpc.childObject(root, "result") orelse {
                if (name) |text| job.model.set(text);
                return;
            };
            job.model.set(session.currentName(after) orelse choice.name);
            if (session.pickEffort(after)) |effort| freeLine(job, setOption(job, id, effort));
            return;
        }
    } else if (session.pickLegacyModel(result)) |choice| {
        const params = session.setModelParams(job.a, id, choice) catch return;
        defer job.a.free(params);
        note(job, "modelo: ", choice.name);
        if (job.conn.request("session/set_model", params) catch null) |line| {
            defer job.a.free(line);
            if (accepted(job.a, line)) name = choice.name;
        }
    }
    if (name) |text| job.model.set(text);
    if (session.pickEffort(result)) |effort| freeLine(job, setOption(job, id, effort));
}

fn accepted(a: std.mem.Allocator, line: []const u8) bool {
    const parsed = std.json.parseFromSlice(std.json.Value, a, line, .{}) catch return false;
    defer parsed.deinit();
    const root = rpc.objectOf(parsed.value) orelse return false;
    return rpc.failureOf(root) == null;
}

fn setOption(job: *Job, id: []const u8, choice: session.Choice) ?[]u8 {
    const params = session.setOptionParams(job.a, id, choice) catch return null;
    defer job.a.free(params);
    note(job, if (std.mem.eql(u8, choice.config_id, "model")) "modelo: " else "esfuerzo de razonamiento: ", choice.name);
    return job.conn.request("session/set_config_option", params) catch null;
}

fn freeLine(job: *Job, line: ?[]u8) void {
    if (line) |bytes| job.a.free(bytes);
}

fn grant(job: *Job, id: []const u8) void {
    const home = granted_mod.userHome(job.a) orelse return;
    defer job.a.free(home);
    const dir = (granted_mod.brainDir(job.a, home, id) catch return) orelse return;
    defer job.a.free(dir);
    job.granted.add(dir) catch {};
}

fn conclude(job: *Job, line: []const u8) void {
    const engine = job.engine;
    const parsed = std.json.parseFromSlice(std.json.Value, job.a, line, .{}) catch {
        concludeClosed(job);
        return;
    };
    defer parsed.deinit();
    const root = rpc.objectOf(parsed.value) orelse return concludeClosed(job);
    if (rpc.failureOf(root)) |failure| {
        dropIfSilent(job);
        if (rpc.isAuthFailure(failure)) {
            job.signed_out.store(true, .release);
            engine.finishTurn(outcome.msg_signed_out);
            return;
        }
        var buf: [outcome.max_message]u8 = undefined;
        engine.finishTurn(outcome.failureText(&buf, failure.message));
        return;
    }
    const result = rpc.childObject(root, "result") orelse return concludeClosed(job);
    const reason = rpc.textOf(result, "stopReason") orelse "end_turn";
    switch (outcome.stopOf(reason)) {
        .done => {
            completePlan(job);
            engine.finishTurn(null);
        },
        .limit => {
            if (cmdc_events.hasOpenReply(engine)) engine.appendReply("\n\n");
            engine.appendReply(outcome.msg_max_turns);
            engine.finishTurn(null);
        },
        .stopped => {
            dropIfSilent(job);
            engine.finishTurn("");
        },
        .refused => {
            dropIfSilent(job);
            engine.finishTurn(outcome.msg_refused);
        },
    }
}

/// The process ended before answering: a stop that had to end it, or the
/// CLI closed. The session stays for the next message.
fn concludeClosed(job: *Job) void {
    dropIfSilent(job);
    if (job.guard.isCanceled()) {
        job.engine.finishTurn("");
        return;
    }
    var tail_buf: [state.tail_size]u8 = undefined;
    const stderr = job.conn.tail.snapshot(&tail_buf);
    var buf: [outcome.max_message]u8 = undefined;
    job.engine.finishTurn(outcome.failureText(&buf, outcome.lastLine(stderr)));
}

fn endOnError(job: *Job, err: anyerror) void {
    if (err == error.SignedOut) {
        job.signed_out.store(true, .release);
        finishEarly(job.engine, outcome.msg_signed_out);
        return;
    }
    if (job.guard.isCanceled()) {
        finishEarly(job.engine, "");
        return;
    }
    finishEarly(job.engine, if (err == error.NotOpened) outcome.msg_open else outcome.msg_failed);
}

/// The turn ended well: its plan shows every step done.
fn completePlan(job: *Job) void {
    const json = job.engine.copyPlan(job.a) orelse return;
    defer job.a.free(json);
    const done = cmdc_events.completedPlan(job.a, json) orelse return;
    defer job.a.free(done);
    _ = job.engine.setPlan(done);
}

/// A turn that showed nothing leaves the chat with its message; the agent
/// got that message, so the next one tells it the message was withdrawn.
fn dropIfSilent(job: *Job) void {
    if (cmdc_events.hasOutput(job.engine)) return;
    job.engine.turn_dropped_user = true;
    job.conversation.withdraw(1);
}

fn finishEarly(engine: *codex.Codex, message: []const u8) void {
    engine.turn_dropped_user = true;
    engine.finishTurn(message);
}

fn note(job: *Job, label: []const u8, text: []const u8) void {
    const c = job.conn.captureOf() orelse return;
    var buf: [64]u8 = undefined;
    const head = std.fmt.bufPrint(&buf, "{s}{s}", .{ label_run, label }) catch return;
    c.line(job.a, head, text);
}

test "a process is started again only when it would work with old files" {
    try std.testing.expect(needsNewProcess(false, false, true));
    try std.testing.expect(needsNewProcess(true, true, true));
    try std.testing.expect(!needsNewProcess(true, false, true));
    try std.testing.expect(!needsNewProcess(true, true, false));
}

test "the session params name the folder and no MCP servers of their own" {
    const a = std.testing.allocator;
    const part = try cwdParams(a, "C:\\Data\\antigravity");
    defer a.free(part);
    try std.testing.expectEqualStrings("\"cwd\":\"C:\\\\Data\\\\antigravity\",\"mcpServers\":[]", part);
}
