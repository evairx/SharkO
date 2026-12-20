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

const w = motor.win32;
const HANDLE = w.HANDLE;

pub const model = "deepseek/deepseek-v4.1-flash";
const max_turns = "100";
const base_args = [_][]const u8{ "-p", "--output-format", "json", "-m", model, "--yolo", "--trust", "--skip-onboarding", "--no-auto-update", "--max-turns", max_turns };
const stderr_chunk = 4096;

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
    if (owned.guard.isCanceled()) {
        finishEarly(owned.engine, "");
        return;
    }
    const input = prompt.compose(owned.a, owned.text, owned.refs, owned.with_slides) catch {
        finishEarly(owned.engine, outcome.msg_failed);
        return;
    };
    const args = argv(owned.a, owned.install.entry, owned.session) catch {
        owned.a.free(input);
        finishEarly(owned.engine, outcome.msg_open);
        return;
    };
    defer owned.a.free(args);
    var child = launch(&owned, args) catch {
        owned.a.free(input);
        finishEarly(owned.engine, outcome.msg_open);
        return;
    };
    supervise(&owned, &child, input);
}

pub fn argv(a: std.mem.Allocator, entry: []const u8, session: ?[]const u8) ![]const []const u8 {
    var args: std.ArrayListUnmanaged([]const u8) = .{};
    errdefer args.deinit(a);
    try args.append(a, entry);
    try args.appendSlice(a, &base_args);
    if (session) |id| {
        try args.append(a, "--resume");
        try args.append(a, id);
        try args.append(a, "--fork-session");
    }
    return args.toOwnedSlice(a);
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

fn supervise(job: *Job, child: *proc.Child, input: []u8) void {
    if (child.job) |handle| job.guard.attach(handle);
    if (!child.start()) {
        job.a.free(input);
        abandon(job, child, outcome.msg_open);
        return;
    }
    const stdin_handle = takeSlot(&child.stdin);
    const feeder = std.Thread.spawn(.{}, feedStdin, .{ job.a, stdin_handle, input }) catch {
        if (stdin_handle) |handle| _ = w.CloseHandle(handle);
        job.a.free(input);
        abandon(job, child, outcome.msg_failed);
        return;
    };
    const stderr_handle = takeSlot(&child.stderr);
    const drain = std.Thread.spawn(.{}, drainStderr, .{ stderr_handle, job.tail }) catch {
        if (stderr_handle) |handle| _ = w.CloseHandle(handle);
        child.killTree();
        feeder.join();
        abandon(job, child, outcome.msg_failed);
        return;
    };
    var parsed = events.EventState.init(job.a);
    defer parsed.deinit();
    var lines = proc.Lines.init(child.stdout, child.process);
    defer lines.deinit(job.a);
    while (lines.next(job.a)) |line| events.apply(&parsed, job.engine, line);
    const code = child.exitCode();
    child.killTree();
    feeder.join();
    drain.join();
    const canceled = job.guard.isCanceled();
    job.guard.release();
    child.close();
    var stderr_buf: [state.tail_size]u8 = undefined;
    const stderr = job.tail.snapshot(&stderr_buf);
    conclude(job, &parsed.result, code, canceled, stderr);
}

fn conclude(job: *Job, result: *const events.Result, code: u32, canceled: bool, stderr: []const u8) void {
    const engine = job.engine;
    switch (outcome.verdict(result.subtype, code, canceled)) {
        .success => {
            if (!events.hasOpenReply(engine)) {
                if (result.final_text) |text| engine.appendReply(text);
            }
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

fn drainStderr(handle: ?HANDLE, tail: *state.Tail) void {
    const h = handle orelse return;
    var buf: [stderr_chunk]u8 = undefined;
    while (true) {
        var got: u32 = 0;
        if (w.ReadFile(h, &buf, stderr_chunk, &got, null) == 0 or got == 0) break;
        tail.append(buf[0..got]);
    }
    _ = w.CloseHandle(h);
}

test "the headless turn asks for one JSON stream in the workspace model" {
    const a = std.testing.allocator;
    const args = try argv(a, "C:\\cc\\index.mjs", "s-1");
    defer a.free(args);
    try std.testing.expectEqual(@as(usize, 15), args.len);
    try std.testing.expectEqualStrings("C:\\cc\\index.mjs", args[0]);
    try std.testing.expectEqualStrings("-p", args[1]);
    try std.testing.expectEqualStrings(model, args[5]);
    try std.testing.expectEqualStrings("--max-turns", args[10]);
    try std.testing.expectEqualStrings("--resume", args[12]);
    try std.testing.expectEqualStrings("s-1", args[13]);
    try std.testing.expectEqualStrings("--fork-session", args[14]);
}

test "a new conversation starts without resuming" {
    const a = std.testing.allocator;
    const args = try argv(a, "index.mjs", null);
    defer a.free(args);
    try std.testing.expectEqual(@as(usize, 12), args.len);
    try std.testing.expectEqualStrings("100", args[11]);
}
