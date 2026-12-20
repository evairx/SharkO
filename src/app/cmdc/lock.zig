const std = @import("std");
const motor = @import("motor");

const w = motor.win32;
const HANDLE = w.HANDLE;

/// The operating system's half of the headless agent lock. Every process
/// that appears inside the agent's job (the CLI's own children and their
/// children) is checked the moment Windows creates it, and anything that is
/// not the harness itself or one of the few system helpers it reads the
/// machine with is terminated. So git, curl, PowerShell, cmd, a second node
/// or any downloaded program cannot keep running, whatever the model asks
/// and whatever the harness allows. The harness process itself still talks
/// to its own model service, so its built-in web and file tools are closed
/// by the harness configuration (see workspace.zig), not here.
const JobCompletionPort = extern struct {
    key: ?*anyopaque,
    port: ?HANDLE,
};

extern "kernel32" fn CreateIoCompletionPort(file: HANDLE, existing: ?HANDLE, key: usize, threads: u32) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GetQueuedCompletionStatus(port: HANDLE, bytes: *u32, key: *usize, overlapped: *?*anyopaque, ms: u32) callconv(.winapi) i32;
extern "kernel32" fn PostQueuedCompletionStatus(port: HANDLE, bytes: u32, key: usize, overlapped: ?*anyopaque) callconv(.winapi) i32;
extern "kernel32" fn SetInformationJobObject(job: HANDLE, class: i32, info: *anyopaque, length: u32) callconv(.winapi) i32;
extern "kernel32" fn OpenProcess(access: u32, inherit: i32, pid: u32) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GetProcessId(process: HANDLE) callconv(.winapi) u32;
extern "kernel32" fn QueryFullProcessImageNameW(process: HANDLE, flags: u32, name: [*]u16, size: *u32) callconv(.winapi) i32;
extern "kernel32" fn GetSystemDirectoryW(buffer: [*]u16, size: u32) callconv(.winapi) u32;

const job_associate_completion_port: i32 = 7;
const msg_new_process: u32 = 6;
const key_job: usize = 1;
const key_quit: usize = 2;
const infinite: u32 = 0xFFFF_FFFF;
const process_terminate: u32 = 0x0001;
const process_query_limited: u32 = 0x1000;
const kill_code: u32 = 1;
const max_path: usize = 1024;

/// System programs the harness may start to read the machine (the CLI reads
/// the machine id with reg.exe; Windows starts conhost.exe for console
/// children). Only from the Windows system folder, never a copy elsewhere.
pub const system_helpers = [_][]const u8{ "reg.exe", "conhost.exe" };

/// What to report when a process is stopped (the dev console in dev builds).
pub const Report = struct {
    context: ?*anyopaque = null,
    stopped: ?*const fn (context: ?*anyopaque, image: []const u8) void = null,
};

pub const Sentry = struct {
    port: HANDLE,
    thread: std.Thread,
    killed: *std.atomic.Value(u32),

    /// Starts watching a job whose only process is still suspended, so not
    /// one of its children can be missed. Fails closed: the caller must not
    /// start the process when this fails.
    pub fn watch(job: HANDLE, root: HANDLE, killed: *std.atomic.Value(u32), report: Report) !Sentry {
        const port = CreateIoCompletionPort(invalidHandle(), null, 0, 1) orelse return error.LockFailed;
        errdefer _ = w.CloseHandle(port);
        var link = JobCompletionPort{ .key = @ptrFromInt(key_job), .port = port };
        if (SetInformationJobObject(job, job_associate_completion_port, &link, @sizeOf(JobCompletionPort)) == 0) return error.LockFailed;
        const root_pid = GetProcessId(root);
        if (root_pid == 0) return error.LockFailed;
        const thread = std.Thread.spawn(.{}, loop, .{ port, root_pid, killed, report }) catch return error.LockFailed;
        return .{ .port = port, .thread = thread, .killed = killed };
    }

    /// Stops watching once the job is gone (the turn ended).
    pub fn stop(self: *Sentry) void {
        _ = PostQueuedCompletionStatus(self.port, 0, key_quit, null);
        self.thread.join();
        _ = w.CloseHandle(self.port);
    }
};

fn invalidHandle() HANDLE {
    return @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));
}

fn loop(port: HANDLE, root_pid: u32, killed: *std.atomic.Value(u32), report: Report) void {
    var system_buf: [max_path]u16 = undefined;
    const system_len = GetSystemDirectoryW(&system_buf, max_path);
    const system_dir: []const u16 = if (system_len > 0 and system_len < max_path) system_buf[0..system_len] else &.{};
    while (true) {
        var message: u32 = 0;
        var key: usize = 0;
        var overlapped: ?*anyopaque = null;
        if (GetQueuedCompletionStatus(port, &message, &key, &overlapped, infinite) == 0 and overlapped == null) return;
        if (key == key_quit) return;
        if (key != key_job or message != msg_new_process) continue;
        const pid: u32 = @truncate(@intFromPtr(overlapped));
        if (pid == root_pid) continue;
        checkProcess(pid, system_dir, killed, report);
    }
}

fn checkProcess(pid: u32, system_dir: []const u16, killed: *std.atomic.Value(u32), report: Report) void {
    const process = OpenProcess(process_terminate | process_query_limited, 0, pid) orelse return;
    defer _ = w.CloseHandle(process);
    var name_buf: [max_path]u16 = undefined;
    var name_len: u32 = max_path;
    const named = QueryFullProcessImageNameW(process, 0, &name_buf, &name_len) != 0;
    const image: []const u16 = if (named) name_buf[0..name_len] else &.{};
    if (named and allowed(image, system_dir)) return;
    _ = w.TerminateProcess(process, kill_code);
    _ = killed.fetchAdd(1, .acq_rel);
    const stopped = report.stopped orelse return;
    var utf8_buf: [max_path * 3]u8 = undefined;
    const len = std.unicode.utf16LeToUtf8(&utf8_buf, image) catch 0;
    stopped(report.context, if (len > 0) utf8_buf[0..len] else "(sin nombre)");
}

/// True only for one of the system helpers, run from the Windows system
/// folder itself.
pub fn allowed(image: []const u16, system_dir: []const u16) bool {
    if (system_dir.len == 0 or image.len <= system_dir.len + 1) return false;
    if (!eqlIgnoreCase16(image[0..system_dir.len], system_dir)) return false;
    if (image[system_dir.len] != '\\') return false;
    const base = image[system_dir.len + 1 ..];
    for (system_helpers) |helper| {
        if (base.len != helper.len) continue;
        var same = true;
        for (base, helper) |c, h| {
            if (lower16(c) != std.ascii.toLower(h)) {
                same = false;
                break;
            }
        }
        if (same) return true;
    }
    return false;
}

fn lower16(c: u16) u16 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}

fn eqlIgnoreCase16(a: []const u16, b: []const u16) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (lower16(x) != lower16(y)) return false;
    }
    return true;
}

test "only the system helpers in the system folder pass" {
    const sys = std.unicode.utf8ToUtf16LeStringLiteral("C:\\Windows\\system32");
    try std.testing.expect(allowed(std.unicode.utf8ToUtf16LeStringLiteral("C:\\WINDOWS\\System32\\reg.exe"), sys));
    try std.testing.expect(allowed(std.unicode.utf8ToUtf16LeStringLiteral("C:\\Windows\\system32\\conhost.exe"), sys));
    try std.testing.expect(!allowed(std.unicode.utf8ToUtf16LeStringLiteral("C:\\Windows\\system32\\cmd.exe"), sys));
    try std.testing.expect(!allowed(std.unicode.utf8ToUtf16LeStringLiteral("C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"), sys));
    try std.testing.expect(!allowed(std.unicode.utf8ToUtf16LeStringLiteral("C:\\Program Files\\Git\\cmd\\git.exe"), sys));
    try std.testing.expect(!allowed(std.unicode.utf8ToUtf16LeStringLiteral("C:\\Users\\x\\Downloads\\reg.exe"), sys));
    try std.testing.expect(!allowed(std.unicode.utf8ToUtf16LeStringLiteral("C:\\Windows\\system32\\reg.exe.bad"), sys));
    try std.testing.expect(!allowed(std.unicode.utf8ToUtf16LeStringLiteral("C:\\Windows\\system32\\reg.exe"), &.{}));
}

test "a locked job stops any program its process starts" {
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    const proc = @import("proc.zig");
    const a = std.testing.allocator;
    var sys_buf: [max_path]u16 = undefined;
    const sys_len = GetSystemDirectoryW(&sys_buf, max_path);
    try std.testing.expect(sys_len > 0 and sys_len < max_path);
    const sys = try std.unicode.utf16LeToUtf8Alloc(a, sys_buf[0..sys_len]);
    defer a.free(sys);
    const cmd = try std.fs.path.join(a, &.{ sys, "cmd.exe" });
    defer a.free(cmd);
    var spawner = proc.Spawner{};
    // cmd.exe is the "harness" here; the ping it starts must not survive,
    // so cmd ends long before ping's 20 seconds.
    const args = [_][]const u8{ "/c", "ping -n 20 127.0.0.1 >nul" };
    var child = try spawner.spawn(a, .{ .exe = cmd, .args = &args, .cwd = sys, .job = true });
    defer child.close();
    var killed = std.atomic.Value(u32).init(0);
    var sentry = try Sentry.watch(child.job.?, child.process, &killed, .{});
    defer sentry.stop();
    try std.testing.expect(child.start());
    try std.testing.expectEqual(@as(u32, 0), w.WaitForSingleObject(child.process, 10_000));
    try std.testing.expect(killed.load(.acquire) >= 1);
}
