const std = @import("std");
const proc = @import("proc.zig");
const locate = @import("locate.zig");
const outcome = @import("outcome.zig");

pub const Probe = enum(u8) { idle, checking, missing, signed_out, ready };
pub const LoginResult = enum(u8) { none, ok, failed };

const poll_interval_ms: i64 = 2000;
const login_timeout_ms: i64 = 5 * 60 * 1000;
const login_tick_ns: u64 = 100 * std.time.ns_per_ms;

const quiet_env = [_]proc.Env{
    .{ .name = "NO_COLOR", .value = "1" },
    .{ .name = "FORCE_COLOR", .value = "0" },
    .{ .name = "CI", .value = "1" },
};

const login_env = [_]proc.Env{
    .{ .name = "NO_COLOR", .value = "1" },
    .{ .name = "FORCE_COLOR", .value = "0" },
};

pub const ProbeJob = struct {
    a: std.mem.Allocator,
    spawner: *proc.Spawner,
    guard: *proc.Guard,
    state: *std.atomic.Value(Probe),
    dir: []u8,
};

pub const LoginJob = struct {
    a: std.mem.Allocator,
    spawner: *proc.Spawner,
    guard: *proc.Guard,
    result: *std.atomic.Value(LoginResult),
    busy: *std.atomic.Value(bool),
    install: locate.Install,
    dir: []u8,

    pub fn deinit(self: *LoginJob) void {
        self.install.deinit(self.a);
        self.a.free(self.dir);
    }
};

pub fn runProbe(job: ProbeJob) void {
    defer job.a.free(job.dir);
    var install = locate.find(job.a) orelse {
        job.state.store(.missing, .release);
        return;
    };
    defer install.deinit(job.a);
    const result = statusOnce(job.a, job.spawner, install, job.dir, job.guard);
    job.state.store(result, .release);
    if (result == .ready or result == .signed_out) startUpdate(job.a, job.spawner, install, job.dir);
}

pub fn runLogin(job: LoginJob) void {
    var owned = job;
    const result = loginLoop(&owned);
    owned.result.store(result, .release);
    owned.busy.store(false, .release);
    owned.deinit();
}

fn loginLoop(job: *LoginJob) LoginResult {
    const args = [_][]const u8{ job.install.entry, "login", "--no-auto-update" };
    var child = job.spawner.spawn(job.a, .{
        .exe = job.install.node,
        .args = &args,
        .cwd = job.dir,
        .env = &login_env,
        .job = true,
    }) catch return .failed;
    if (child.job) |handle| job.guard.attach(handle);
    if (!child.start()) {
        child.killTree();
        job.guard.release();
        child.close();
        return .failed;
    }
    const started = std.time.milliTimestamp();
    var last_poll = started;
    var result: LoginResult = .failed;
    while (true) {
        if (job.guard.isCanceled()) {
            result = .none;
            break;
        }
        if (child.exited()) {
            result = if (statusOnce(job.a, job.spawner, job.install, job.dir, null) == .ready) .ok else .failed;
            break;
        }
        const now = std.time.milliTimestamp();
        if (now - last_poll >= poll_interval_ms) {
            last_poll = now;
            if (statusOnce(job.a, job.spawner, job.install, job.dir, null) == .ready) {
                result = .ok;
                break;
            }
        }
        if (now - started >= login_timeout_ms) break;
        std.time.sleep(login_tick_ns);
    }
    child.killTree();
    job.guard.release();
    child.close();
    return result;
}

fn statusOnce(a: std.mem.Allocator, spawner: *proc.Spawner, install: locate.Install, dir: []const u8, guard: ?*proc.Guard) Probe {
    const args = [_][]const u8{ install.entry, "status", "--json", "--no-auto-update" };
    var child = spawner.spawn(a, .{
        .exe = install.node,
        .args = &args,
        .cwd = dir,
        .env = &quiet_env,
        .stdout = .pipe,
        .job = guard != null,
    }) catch return .missing;
    if (guard) |g| {
        if (child.job) |handle| g.attach(handle);
    }
    if (!child.start()) {
        child.killTree();
        child.close();
        return .missing;
    }
    var answer: ?bool = null;
    var lines = proc.Lines.init(child.stdout, child.process);
    while (lines.next(a)) |line| {
        if (parseAuthenticated(a, line)) |value| answer = value;
    }
    lines.deinit(a);
    const code = child.exitCode();
    child.killTree();
    if (guard) |g| g.release();
    child.close();
    if (answer) |signed_in| return if (signed_in) .ready else .signed_out;
    if (code == outcome.exit_signed_out) return .signed_out;
    return .missing;
}

fn startUpdate(a: std.mem.Allocator, spawner: *proc.Spawner, install: locate.Install, dir: []const u8) void {
    const args = [_][]const u8{ install.entry, "update" };
    var child = spawner.spawn(a, .{
        .exe = install.node,
        .args = &args,
        .cwd = dir,
        .env = &quiet_env,
    }) catch return;
    if (!child.start()) child.killTree();
    child.close();
}

pub fn parseAuthenticated(a: std.mem.Allocator, line: []const u8) ?bool {
    const parsed = std.json.parseFromSlice(std.json.Value, a, line, .{}) catch return null;
    defer parsed.deinit();
    const map = switch (parsed.value) {
        .object => |object| object,
        else => return null,
    };
    const value = map.get("authenticated") orelse return null;
    return switch (value) {
        .bool => |flag| flag,
        else => null,
    };
}

test "the status line tells whether the account is signed in" {
    const a = std.testing.allocator;
    try std.testing.expectEqual(@as(?bool, true), parseAuthenticated(a, "{\"authenticated\":true,\"user\":\"x\"}"));
    try std.testing.expectEqual(@as(?bool, false), parseAuthenticated(a, "{\"authenticated\":false}"));
    try std.testing.expectEqual(@as(?bool, null), parseAuthenticated(a, "Cargando..."));
    try std.testing.expectEqual(@as(?bool, null), parseAuthenticated(a, "{\"other\":1}"));
}
