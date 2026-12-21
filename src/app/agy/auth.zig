const std = @import("std");
const proc = @import("../cmdc/proc.zig");

pub const LoginResult = enum(u8) { none, ok, failed };

const login_timeout_ms: i64 = 5 * 60 * 1000;
const tick_ns: u64 = 100 * std.time.ns_per_ms;

pub const LoginJob = struct {
    a: std.mem.Allocator,
    spawner: *proc.Spawner,
    guard: *proc.Guard,
    result: *std.atomic.Value(LoginResult),
    busy: *std.atomic.Value(bool),
    exe: []u8,
    dir: []u8,

    pub fn deinit(self: *LoginJob) void {
        self.a.free(self.exe);
        self.a.free(self.dir);
    }
};

/// `agy acp --login`: the Antigravity CLI's own sign-in with the user's
/// Google account in the browser; it exits when done. `agy acp` then uses
/// the same saved sign-in.
pub fn runLogin(job: LoginJob) void {
    var owned = job;
    const result = login(&owned);
    owned.result.store(result, .release);
    owned.busy.store(false, .release);
    owned.deinit();
}

fn login(job: *LoginJob) LoginResult {
    const args = [_][]const u8{ "acp", "--login" };
    var child = job.spawner.spawn(job.a, .{
        .exe = job.exe,
        .args = &args,
        .cwd = job.dir,
        .job = true,
    }) catch return .failed;
    if (child.job) |handle| job.guard.attach(handle);
    defer {
        child.killTree();
        job.guard.release();
        child.close();
    }
    if (!child.start()) return .failed;
    const started = std.time.milliTimestamp();
    while (true) {
        if (job.guard.isCanceled()) return .none;
        if (child.exited()) return if (child.exitCode() == 0) .ok else .failed;
        if (std.time.milliTimestamp() - started >= login_timeout_ms) return .failed;
        std.time.sleep(tick_ns);
    }
}
