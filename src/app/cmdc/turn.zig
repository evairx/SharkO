const std = @import("std");
const motor = @import("motor");
const codex = @import("../codex.zig");
const proc = @import("proc.zig");
const locate = @import("locate.zig");
const events = @import("events.zig");
const outcome = @import("outcome.zig");
const prompt = @import("prompt.zig");
const workspace = @import("workspace.zig");
const state = @import("state.zig");
const auth = @import("auth.zig");
const lock = @import("lock.zig");

const w = motor.win32;
const HANDLE = w.HANDLE;

/// Always DeepSeek V4.1 Flash 1214 (commandcode.ai/models/deepseek-v4.1-flash-1214),
/// the developer's pick; it is never changed.
pub const model = "deepseek/deepseek-v4.1-flash-1214";
/// The CLI's own name for DeepSeek V4.1 Flash (latest), used only when the
/// installed CLI does not list the 1214 snapshot yet.
pub const model_fallback = "deepseek/deepseek-v4.1-flash";
/// Low reasoning effort: the first words come quickly, as with Codex.
pub const effort = "low";
const max_turns = "100";
/// Headless and locked: no --yolo (print mode then refuses writes, edits
/// and shell on its own), "dont-ask" denies whatever the settings do not
/// allow, and no skills or installed plugins are loaded. The guard mod is
/// added in argv(). See workspace.zig for the rules.
const base_args = [_][]const u8{ "-p", "--output-format", "json", "--permission-mode", "dont-ask", "--no-skills", "--no-plugins", "--trust", "--skip-onboarding", "--no-auto-update", "--max-turns", max_turns };
const stderr_chunk = 4096;
/// Quiet this long after text means the model is writing a tool call.
const idle_ns: u64 = 1200 * std.time.ns_per_ms;
/// Tries after the first one: the model, then the effort, if the CLI
/// refuses them.
const max_retries = 2;
const label_out = "[commandcode] salida: ";
const label_err = "[commandcode] stderr: ";
const label_run = "[commandcode] ";

/// What a run asks of the CLI.
pub const Launch = struct {
    model: []const u8 = model,
    effort: ?[]const u8 = effort,
};

pub const Job = struct {
    a: std.mem.Allocator,
    engine: *codex.Codex,
    spawner: *proc.Spawner,
    guard: *proc.Guard,
    tail: *state.Tail,
    sessions: *state.Sessions,
    probe: *std.atomic.Value(auth.Probe),
    running: *std.atomic.Value(bool),
    install: locate.Install,
    dir: []u8,
    text: []u8,
    refs: []codex.wire.FileRef,
    token: []u8,
    session: ?[]u8,
    port: u16,
    with_slides: bool,
    /// The dev console's copy of everything the CLI writes (null when the
    /// build has no dev tools).
    capture: ?*state.Capture,
    /// The installed CLI refused the pinned model once: later turns of this
    /// run start with the fallback instead of failing first.
    model_missing: *std.atomic.Value(bool),

    pub fn deinit(self: *Job) void {
        self.install.deinit(self.a);
        self.a.free(self.dir);
        self.a.free(self.text);
        codex.attach.freeRefs(self.a, self.refs);
        self.a.free(self.token);
        if (self.session) |id| self.a.free(id);
    }
};

pub fn run(job: Job) void {
    var owned = job;
    defer owned.running.store(false, .release);
    defer owned.deinit();
    workspace.prepare(owned.a, owned.dir, owned.port) catch {
        finishEarly(owned.engine, outcome.msg_failed);
        return;
    };
    var launch_with = Launch{ .model = if (owned.model_missing.load(.acquire)) model_fallback else model };
    var attempt: usize = 0;
    while (true) : (attempt += 1) {
        if (owned.guard.isCanceled()) {
            finishEarly(owned.engine, "");
            return;
        }
        const input = prompt.compose(owned.a, owned.text, owned.refs, owned.with_slides) catch {
            finishEarly(owned.engine, outcome.msg_failed);
            return;
        };
        const guard_path = workspace.guardPath(owned.a, owned.dir) catch {
            owned.a.free(input);
            finishEarly(owned.engine, outcome.msg_failed);
            return;
        };
        defer owned.a.free(guard_path);
        const args = argv(owned.a, owned.install.entry, guard_path, owned.session, launch_with) catch {
            owned.a.free(input);
            finishEarly(owned.engine, outcome.msg_open);
            return;
        };
        defer owned.a.free(args);
        note(&owned, "comando:", args);
        if (attempt == 0) capture(&owned, label_run ++ "mensaje: ", input);
        var child = launch(&owned, args) catch {
            owned.a.free(input);
            finishEarly(owned.engine, outcome.msg_open);
            return;
        };
        // The OS half of the lock: no program the CLI starts may live.
        // Fails closed: without it the CLI never starts.
        var killed = std.atomic.Value(u32).init(0);
        const job_handle = child.job orelse {
            owned.a.free(input);
            abandon(&owned, &child, outcome.msg_failed);
            return;
        };
        var console = Console{ .a = owned.a, .capture = owned.capture };
        const report: lock.Report = if (owned.capture != null) .{ .context = &console, .stopped = reportStopped } else .{};
        var sentry = lock.Sentry.watch(job_handle, child.process, &killed, report) catch {
            owned.a.free(input);
            abandon(&owned, &child, outcome.msg_failed);
            return;
        };
        const retry = supervise(&owned, &child, input, launch_with, attempt < max_retries);
        sentry.stop();
        launch_with = retry orelse return;
    }
}

pub fn argv(a: std.mem.Allocator, entry: []const u8, guard: []const u8, session: ?[]const u8, with: Launch) ![]const []const u8 {
    var args: std.ArrayListUnmanaged([]const u8) = .{};
    errdefer args.deinit(a);
    try args.append(a, entry);
    try args.appendSlice(a, &base_args);
    try args.append(a, "--mod");
    try args.append(a, guard);
    try args.append(a, "-m");
    try args.append(a, with.model);
    if (with.effort) |level| {
        try args.append(a, "--effort");
        try args.append(a, level);
    }
    if (session) |id| {
        try args.append(a, "--resume");
        try args.append(a, id);
        try args.append(a, "--fork-session");
    }
    return args.toOwnedSlice(a);
}

/// What to try next when the CLI refused the run before doing anything:
/// a model it does not list yet, or an effort the model does not take.
pub fn retryWith(with: Launch, said: []const []const u8) ?Launch {
    for (said) |text| {
        if (std.ascii.indexOfIgnoreCase(text, "unknown model") != null and !std.mem.eql(u8, with.model, model_fallback)) {
            return .{ .model = model_fallback, .effort = with.effort };
        }
    }
    for (said) |text| {
        const about_effort = std.ascii.indexOfIgnoreCase(text, "unknown effort") != null or
            std.ascii.indexOfIgnoreCase(text, "reasoning effort") != null;
        if (about_effort and with.effort != null) return .{ .model = with.model, .effort = null };
    }
    return null;
}

/// Where the lock reports a program it stopped: the dev console.
const Console = struct {
    a: std.mem.Allocator,
    capture: ?*state.Capture,
};

fn reportStopped(context: ?*anyopaque, image: []const u8) void {
    const console: *Console = @ptrCast(@alignCast(context orelse return));
    const c = console.capture orelse return;
    c.line(console.a, label_run ++ "programa bloqueado: ", image);
}

fn capture(job: *Job, label: []const u8, text: []const u8) void {
    const c = job.capture orelse return;
    c.line(job.a, label, text);
}

fn note(job: *Job, label: []const u8, args: []const []const u8) void {
    const c = job.capture orelse return;
    const line = proc.commandLine(job.a, "cmdc", args[1..]) catch return;
    defer job.a.free(line);
    var buf: [64]u8 = undefined;
    const head = std.fmt.bufPrint(&buf, "{s}{s} ", .{ label_run, label }) catch return;
    c.line(job.a, head, line);
}

fn launch(job: *Job, args: []const []const u8) !proc.Child {
    const env = [_]proc.Env{
        .{ .name = "SHARKO_MCP_TOKEN", .value = job.token },
        .{ .name = "MCP_TOOL_TIMEOUT", .value = "3600000" },
        .{ .name = "NO_COLOR", .value = "1" },
        .{ .name = "FORCE_COLOR", .value = "0" },
        .{ .name = "CI", .value = "1" },
    };
    return job.spawner.spawn(job.a, .{
        .exe = job.install.node,
        .args = args,
        .cwd = job.dir,
        .env = &env,
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
        .job = true,
    });
}

/// Runs one CLI process to its end. Returns what to launch instead when the
/// CLI refused the model or the effort before doing anything (and a retry is
/// allowed); otherwise ends the turn and returns null.
fn supervise(job: *Job, child: *proc.Child, input: []u8, with: Launch, may_retry: bool) ?Launch {
    if (child.job) |handle| job.guard.attach(handle);
    if (!child.start()) {
        job.a.free(input);
        abandon(job, child, outcome.msg_open);
        return null;
    }
    const stdin_handle = takeSlot(&child.stdin);
    const feeder = std.Thread.spawn(.{}, feedStdin, .{ job.a, stdin_handle, input }) catch {
        if (stdin_handle) |handle| _ = w.CloseHandle(handle);
        job.a.free(input);
        abandon(job, child, outcome.msg_failed);
        return null;
    };
    const stderr_handle = takeSlot(&child.stderr);
    const drain = std.Thread.spawn(.{}, drainStderr, .{ job.a, stderr_handle, job.tail, job.capture }) catch {
        if (stderr_handle) |handle| _ = w.CloseHandle(handle);
        child.killTree();
        feeder.join();
        abandon(job, child, outcome.msg_failed);
        return null;
    };
    var parsed = events.EventState.init(job.a);
    defer parsed.deinit();
    var lines = proc.Lines.init(child.stdout, child.process);
    defer lines.deinit(job.a);
    while (true) {
        switch (lines.poll(job.a, idle_ns)) {
            .line => |line| {
                capture(job, label_out, line);
                events.apply(&parsed, job.engine, line);
            },
            .idle => events.idle(&parsed, job.engine),
            .end => break,
        }
    }
    const code = child.exitCode();
    child.killTree();
    feeder.join();
    drain.join();
    const canceled = job.guard.isCanceled();
    job.guard.release();
    child.close();
    var stderr_buf: [state.tail_size]u8 = undefined;
    const stderr = job.tail.snapshot(&stderr_buf);
    var code_buf: [48]u8 = undefined;
    capture(job, label_run, std.fmt.bufPrint(&code_buf, "terminó con código {d}", .{code}) catch "terminó");
    const failed = outcome.verdict(parsed.result.subtype, code, canceled) == .failed;
    if (may_retry and failed and !events.hasOutput(job.engine)) {
        const said = [_][]const u8{ parsed.result.error_text orelse "", parsed.result.run_error orelse "", stderr };
        if (retryWith(with, &said)) |next| {
            const model_changed = !std.mem.eql(u8, next.model, with.model);
            if (model_changed) job.model_missing.store(true, .release);
            capture(job, label_run, if (model_changed) "el CLI no conoce el modelo 1214; uso DeepSeek V4.1 Flash (latest) en lo que queda de esta sesión" else "el modelo no acepta el esfuerzo de razonamiento; lo dejo por defecto");
            job.tail.clear();
            return next;
        }
    }
    conclude(job, &parsed.result, code, canceled, stderr);
    return null;
}

fn conclude(job: *Job, result: *const events.Result, code: u32, canceled: bool, stderr: []const u8) void {
    const engine = job.engine;
    switch (outcome.verdict(result.subtype, code, canceled)) {
        .success => {
            if (!events.hasOpenReply(engine)) {
                if (result.final_text) |text| engine.appendReply(text);
            }
            completePlan(job);
            recordSession(job, result.session_id);
            engine.finishTurn(null);
        },
        .max_turns => {
            if (events.hasOpenReply(engine)) engine.appendReply("\n\n");
            engine.appendReply(outcome.msg_max_turns);
            recordSession(job, result.session_id);
            engine.finishTurn(null);
        },
        .stopped => {
            keepOrDrop(job);
            engine.finishTurn("");
        },
        .failed => {
            if (code == outcome.exit_signed_out) job.probe.store(.signed_out, .release);
            keepOrDrop(job);
            var detail_buf: [outcome.max_detail]u8 = undefined;
            var message_buf: [outcome.max_message]u8 = undefined;
            const detail = outcome.detailOf(&detail_buf, result.error_text, result.run_error, stderr);
            engine.finishTurn(outcome.failureText(&message_buf, code, detail));
        },
    }
}

/// The turn ended well: its plan shows every step done, even when the model
/// forgot to tick the last ones.
fn completePlan(job: *Job) void {
    const json = job.engine.copyPlan(job.a) orelse return;
    defer job.a.free(json);
    const done = events.completedPlan(job.a, json) orelse return;
    defer job.a.free(done);
    job.engine.setPlan(done);
}

fn recordSession(job: *Job, session_id: ?[]const u8) void {
    if (session_id) |id| {
        job.sessions.push(id) catch {};
        return;
    }
    job.sessions.pushPrevious() catch {};
}

fn keepOrDrop(job: *Job) void {
    if (events.hasOutput(job.engine)) {
        job.sessions.pushPrevious() catch {};
        return;
    }
    job.engine.turn_dropped_user = true;
}

fn abandon(job: *Job, child: *proc.Child, message: []const u8) void {
    child.killTree();
    job.guard.release();
    child.close();
    finishEarly(job.engine, message);
}

fn finishEarly(engine: *codex.Codex, message: []const u8) void {
    engine.turn_dropped_user = true;
    engine.finishTurn(message);
}

fn takeSlot(slot: *?HANDLE) ?HANDLE {
    const handle = slot.*;
    slot.* = null;
    return handle;
}

fn feedStdin(a: std.mem.Allocator, handle: ?HANDLE, input: []u8) void {
    if (handle) |h| {
        w.writeAllHandle(h, input);
        _ = w.CloseHandle(h);
    }
    a.free(input);
}

fn drainStderr(a: std.mem.Allocator, handle: ?HANDLE, tail: *state.Tail, cap: ?*state.Capture) void {
    const h = handle orelse return;
    var buf: [stderr_chunk]u8 = undefined;
    while (true) {
        var got: u32 = 0;
        if (w.ReadFile(h, &buf, stderr_chunk, &got, null) == 0 or got == 0) break;
        tail.append(buf[0..got]);
        if (cap) |c| {
            const text = std.mem.trimRight(u8, buf[0..got], " \t\r\n");
            if (text.len > 0) c.line(a, label_err, text);
        }
    }
    _ = w.CloseHandle(h);
}

test "the headless turn asks for one JSON stream with the pinned model and a low effort" {
    const a = std.testing.allocator;
    const args = try argv(a, "C:\\cc\\index.mjs", "C:\\d\\guard.ts", "s-1", .{});
    defer a.free(args);
    try std.testing.expectEqual(@as(usize, 22), args.len);
    try std.testing.expectEqualStrings("C:\\cc\\index.mjs", args[0]);
    try std.testing.expectEqualStrings("-p", args[1]);
    try std.testing.expectEqualStrings("--permission-mode", args[4]);
    try std.testing.expectEqualStrings("dont-ask", args[5]);
    try std.testing.expectEqualStrings("--max-turns", args[11]);
    try std.testing.expectEqualStrings("--mod", args[13]);
    try std.testing.expectEqualStrings("C:\\d\\guard.ts", args[14]);
    try std.testing.expectEqualStrings("-m", args[15]);
    try std.testing.expectEqualStrings("deepseek/deepseek-v4.1-flash-1214", args[16]);
    try std.testing.expectEqualStrings("--effort", args[17]);
    try std.testing.expectEqualStrings("low", args[18]);
    try std.testing.expectEqualStrings("--resume", args[19]);
    try std.testing.expectEqualStrings("s-1", args[20]);
    try std.testing.expectEqualStrings("--fork-session", args[21]);
    for (args) |arg| {
        try std.testing.expect(!std.mem.eql(u8, arg, "--yolo"));
        try std.testing.expect(!std.mem.eql(u8, arg, "--dangerously-skip-permissions"));
    }
}

test "a new conversation starts without resuming" {
    const a = std.testing.allocator;
    const args = try argv(a, "index.mjs", "guard.ts", null, .{ .effort = null });
    defer a.free(args);
    try std.testing.expectEqual(@as(usize, 17), args.len);
    try std.testing.expectEqualStrings("100", args[12]);
    try std.testing.expectEqualStrings(model, args[16]);
}

test "a refused model falls back to the latest flash, and a refused effort is dropped" {
    const first = Launch{};
    const said_model = [_][]const u8{ "", "", "Error: Unknown model \"deepseek/deepseek-v4.1-flash-1214\". Known models include: ..." };
    const next = retryWith(first, &said_model).?;
    try std.testing.expectEqualStrings(model_fallback, next.model);
    try std.testing.expectEqualStrings("low", next.effort.?);
    try std.testing.expect(retryWith(next, &said_model) == null);
    const said_effort = [_][]const u8{ "Unknown effort \"low\". Supported: high", "", "" };
    const plain = retryWith(next, &said_effort).?;
    try std.testing.expect(plain.effort == null);
    try std.testing.expectEqualStrings(model_fallback, plain.model);
    const other = [_][]const u8{ "network down", "", "" };
    try std.testing.expect(retryWith(first, &other) == null);
}
