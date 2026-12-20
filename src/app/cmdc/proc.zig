const std = @import("std");
const motor = @import("motor");

const w = motor.win32;
const HANDLE = w.HANDLE;

pub const SecurityAttributes = extern struct {
    length: u32,
    security_descriptor: ?*anyopaque,
    inherit_handle: i32,
};

const JobBasicLimit = extern struct {
    per_process_user_time_limit: i64,
    per_job_user_time_limit: i64,
    limit_flags: u32,
    minimum_working_set_size: usize,
    maximum_working_set_size: usize,
    active_process_limit: u32,
    affinity: usize,
    priority_class: u32,
    scheduling_class: u32,
};

const JobExtendedLimit = extern struct {
    basic: JobBasicLimit,
    io: [6]u64,
    process_memory_limit: usize,
    job_memory_limit: usize,
    peak_process_memory_used: usize,
    peak_job_memory_used: usize,
};

extern "kernel32" fn CreatePipe(read_end: *?HANDLE, write_end: *?HANDLE, attributes: ?*SecurityAttributes, size: u32) callconv(.winapi) i32;
extern "kernel32" fn SetHandleInformation(handle: HANDLE, mask: u32, flags: u32) callconv(.winapi) i32;
extern "kernel32" fn PeekNamedPipe(pipe: HANDLE, buffer: ?*anyopaque, size: u32, read: ?*u32, available: ?*u32, left: ?*u32) callconv(.winapi) i32;
extern "kernel32" fn CreateJobObjectW(attributes: ?*anyopaque, name: ?[*:0]const u16) callconv(.winapi) ?HANDLE;
extern "kernel32" fn SetInformationJobObject(job: HANDLE, class: i32, info: *anyopaque, length: u32) callconv(.winapi) i32;
extern "kernel32" fn AssignProcessToJobObject(job: HANDLE, process: HANDLE) callconv(.winapi) i32;
extern "kernel32" fn TerminateJobObject(job: HANDLE, code: u32) callconv(.winapi) i32;
extern "kernel32" fn ResumeThread(thread: HANDLE) callconv(.winapi) u32;
extern "kernel32" fn GetExitCodeProcess(process: HANDLE, code: *u32) callconv(.winapi) i32;
extern "kernel32" fn GetEnvironmentStringsW() callconv(.winapi) ?[*]u16;
extern "kernel32" fn FreeEnvironmentStringsW(block: [*]u16) callconv(.winapi) i32;

const handle_flag_inherit: u32 = 0x1;
const startf_use_std_handles: u32 = 0x100;
const create_suspended: u32 = 0x4;
const create_unicode_environment: u32 = 0x400;
const create_no_window: u32 = 0x08000000;
const job_object_extended_limit_information: i32 = 9;
const job_limit_kill_on_close: u32 = 0x2000;
const generic_read: u32 = 0x80000000;
const generic_write: u32 = 0x40000000;
const file_share_read: u32 = 0x1;
const file_share_write: u32 = 0x2;
const open_existing: u32 = 3;
const file_attribute_normal: u32 = 0x80;
const invalid_handle: isize = -1;
const suspend_failed: u32 = 0xFFFF_FFFF;
const kill_code: u32 = 1;
const exit_wait_ms: u32 = 3000;
const chunk: usize = 64 * 1024;
const max_pending: usize = 8 * 1024 * 1024;
const poll_ns: u64 = 5 * std.time.ns_per_ms;
const nul_path = [_:0]u16{ 'N', 'U', 'L' };

pub const Stdio = enum { nul, pipe };

pub const Env = struct {
    name: []const u8,
    value: []const u8,
};

pub const Options = struct {
    exe: []const u8,
    args: []const []const u8,
    cwd: []const u8,
    env: []const Env = &.{},
    stdin: Stdio = .nul,
    stdout: Stdio = .nul,
    stderr: Stdio = .nul,
    job: bool = false,
};

pub const Guard = struct {
    mutex: std.Thread.Mutex = .{},
    job: ?HANDLE = null,
    canceled: bool = false,

    pub fn reset(self: *Guard) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.canceled = false;
    }

    pub fn attach(self: *Guard, job: HANDLE) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.job = job;
        if (self.canceled) _ = TerminateJobObject(job, kill_code);
    }

    pub fn release(self: *Guard) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.job = null;
    }

    pub fn cancel(self: *Guard) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.canceled = true;
        if (self.job) |job| _ = TerminateJobObject(job, kill_code);
    }

    pub fn isCanceled(self: *Guard) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.canceled;
    }
};

pub const Child = struct {
    process: HANDLE,
    thread: ?HANDLE = null,
    job: ?HANDLE = null,
    stdin: ?HANDLE = null,
    stdout: ?HANDLE = null,
    stderr: ?HANDLE = null,

    pub fn start(self: *Child) bool {
        const thread = self.thread orelse return true;
        const resumed = ResumeThread(thread);
        _ = w.CloseHandle(thread);
        self.thread = null;
        return resumed != suspend_failed;
    }

    pub fn exited(self: *Child) bool {
        return w.WaitForSingleObject(self.process, 0) == 0;
    }

    pub fn exitCode(self: *Child) u32 {
        _ = w.WaitForSingleObject(self.process, exit_wait_ms);
        var code: u32 = 1;
        if (GetExitCodeProcess(self.process, &code) == 0) return 1;
        return code;
    }

    pub fn killTree(self: *Child) void {
        if (self.job) |job| {
            _ = TerminateJobObject(job, kill_code);
        } else {
            _ = w.TerminateProcess(self.process, kill_code);
        }
    }

    pub fn close(self: *Child) void {
        closeSlot(&self.thread);
        closeSlot(&self.stdin);
        closeSlot(&self.stdout);
        closeSlot(&self.stderr);
        closeSlot(&self.job);
        _ = w.CloseHandle(self.process);
    }
};

pub const Spawner = struct {
    mutex: std.Thread.Mutex = .{},

    pub fn spawn(self: *Spawner, a: std.mem.Allocator, opts: Options) !Child {
        const command = try commandLine(a, opts.exe, opts.args);
        defer a.free(command);
        const command_w = try std.unicode.utf8ToUtf16LeAllocZ(a, command);
        defer a.free(command_w);
        const exe_w = try std.unicode.utf8ToUtf16LeAllocZ(a, opts.exe);
        defer a.free(exe_w);
        const cwd_w = try std.unicode.utf8ToUtf16LeAllocZ(a, opts.cwd);
        defer a.free(cwd_w);
        const block = try environmentBlock(a, opts.env);
        defer a.free(block);

        self.mutex.lock();
        defer self.mutex.unlock();
        var sa = SecurityAttributes{
            .length = @sizeOf(SecurityAttributes),
            .security_descriptor = null,
            .inherit_handle = 1,
        };
        var ends = Ends{};
        errdefer ends.closeAll();
        if (opts.stdin == .pipe) {
            try makePipe(&sa, &ends.in_read, &ends.in_write);
            try keepPrivate(ends.in_write);
        }
        if (opts.stdout == .pipe) {
            try makePipe(&sa, &ends.out_read, &ends.out_write);
            try keepPrivate(ends.out_read);
        }
        if (opts.stderr == .pipe) {
            try makePipe(&sa, &ends.err_read, &ends.err_write);
            try keepPrivate(ends.err_read);
        }
        if (opts.stdin == .nul or opts.stdout == .nul or opts.stderr == .nul) {
            ends.nul = openNul(&sa) orelse return error.SpawnFailed;
        }
        var si = std.mem.zeroes(w.STARTUPINFOW);
        si.cb = @sizeOf(w.STARTUPINFOW);
        si.dwFlags = startf_use_std_handles;
        si.hStdInput = if (opts.stdin == .pipe) ends.in_read else ends.nul;
        si.hStdOutput = if (opts.stdout == .pipe) ends.out_write else ends.nul;
        si.hStdError = if (opts.stderr == .pipe) ends.err_write else ends.nul;
        var info = std.mem.zeroes(w.PROCESS_INFORMATION);
        const flags = create_suspended | create_unicode_environment | create_no_window;
        const created = w.CreateProcessW(exe_w.ptr, command_w.ptr, null, null, 1, flags, @ptrCast(block.ptr), cwd_w.ptr, &si, &info);
        if (created == 0) return error.SpawnFailed;
        const process = info.hProcess orelse return error.SpawnFailed;
        closeSlot(&ends.in_read);
        closeSlot(&ends.out_write);
        closeSlot(&ends.err_write);
        closeSlot(&ends.nul);
        var child = Child{
            .process = process,
            .thread = info.hThread,
            .stdin = ends.in_write,
            .stdout = ends.out_read,
            .stderr = ends.err_read,
        };
        ends.in_write = null;
        ends.out_read = null;
        ends.err_read = null;
        if (opts.job) try attachJob(&child);
        return child;
    }
};

const Ends = struct {
    in_read: ?HANDLE = null,
    in_write: ?HANDLE = null,
    out_read: ?HANDLE = null,
    out_write: ?HANDLE = null,
    err_read: ?HANDLE = null,
    err_write: ?HANDLE = null,
    nul: ?HANDLE = null,

    fn closeAll(self: *Ends) void {
        closeSlot(&self.in_read);
        closeSlot(&self.in_write);
        closeSlot(&self.out_read);
        closeSlot(&self.out_write);
        closeSlot(&self.err_read);
        closeSlot(&self.err_write);
        closeSlot(&self.nul);
    }
};

fn closeSlot(slot: *?HANDLE) void {
    if (slot.*) |handle| _ = w.CloseHandle(handle);
    slot.* = null;
}

fn makePipe(sa: *SecurityAttributes, read_end: *?HANDLE, write_end: *?HANDLE) !void {
    if (CreatePipe(read_end, write_end, sa, 0) == 0) return error.PipeFailed;
}

fn keepPrivate(handle: ?HANDLE) !void {
    const h = handle orelse return error.PipeFailed;
    if (SetHandleInformation(h, handle_flag_inherit, 0) == 0) return error.PipeFailed;
}

fn openNul(sa: *SecurityAttributes) ?HANDLE {
    const raw = w.CreateFileW(&nul_path, generic_read | generic_write, file_share_read | file_share_write, sa, open_existing, file_attribute_normal, null);
    if (raw == invalid_handle) return null;
    return @ptrFromInt(@as(usize, @bitCast(raw)));
}

fn attachJob(child: *Child) !void {
    const job = CreateJobObjectW(null, null) orelse {
        child.killTree();
        child.close();
        return error.JobFailed;
    };
    var limit = std.mem.zeroes(JobExtendedLimit);
    limit.basic.limit_flags = job_limit_kill_on_close;
    const configured = SetInformationJobObject(job, job_object_extended_limit_information, &limit, @sizeOf(JobExtendedLimit));
    const assigned = AssignProcessToJobObject(job, child.process);
    if (configured == 0 or assigned == 0) {
        _ = w.CloseHandle(job);
        child.killTree();
        child.close();
        return error.JobFailed;
    }
    child.job = job;
}

pub fn commandLine(a: std.mem.Allocator, exe: []const u8, args: []const []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try appendArg(&out, a, exe);
    for (args) |arg| {
        try out.append(a, ' ');
        try appendArg(&out, a, arg);
    }
    return out.toOwnedSlice(a);
}

fn appendArg(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, arg: []const u8) !void {
    if (arg.len > 0 and std.mem.indexOfAny(u8, arg, " \t\"") == null) {
        try out.appendSlice(a, arg);
        return;
    }
    try out.append(a, '"');
    var backslashes: usize = 0;
    for (arg) |c| {
        if (c == '\\') {
            backslashes += 1;
            continue;
        }
        if (c == '"') {
            try out.appendNTimes(a, '\\', backslashes * 2 + 1);
        } else {
            try out.appendNTimes(a, '\\', backslashes);
        }
        try out.append(a, c);
        backslashes = 0;
    }
    try out.appendNTimes(a, '\\', backslashes * 2);
    try out.append(a, '"');
}

fn environmentBlock(a: std.mem.Allocator, overrides: []const Env) ![]u16 {
    const source = GetEnvironmentStringsW() orelse return error.SpawnFailed;
    defer _ = FreeEnvironmentStringsW(source);
    var out: std.ArrayListUnmanaged(u16) = .{};
    errdefer out.deinit(a);
    var start: usize = 0;
    while (source[start] != 0) {
        var end = start;
        while (source[end] != 0) end += 1;
        const entry = source[start..end];
        if (!overridden(entry, overrides)) {
            try out.appendSlice(a, entry);
            try out.append(a, 0);
        }
        start = end + 1;
    }
    for (overrides) |item| {
        const line = try std.fmt.allocPrint(a, "{s}={s}", .{ item.name, item.value });
        defer a.free(line);
        const wide = try std.unicode.utf8ToUtf16LeAlloc(a, line);
        defer a.free(wide);
        try out.appendSlice(a, wide);
        try out.append(a, 0);
    }
    try out.append(a, 0);
    return out.toOwnedSlice(a);
}

fn overridden(entry: []const u16, overrides: []const Env) bool {
    for (overrides) |item| {
        if (sameName(entry, item.name)) return true;
    }
    return false;
}

fn sameName(entry: []const u16, name: []const u8) bool {
    const eq = std.mem.indexOfScalarPos(u16, entry, 1, '=') orelse return false;
    if (eq != name.len) return false;
    for (name, 0..) |c, i| {
        if (entry[i] > 127) return false;
        if (std.ascii.toUpper(@intCast(entry[i])) != std.ascii.toUpper(c)) return false;
    }
    return true;
}

pub const Next = union(enum) {
    line: []const u8,
    idle,
    end,
};

pub const Lines = struct {
    handle: ?HANDLE,
    process: HANDLE,
    pending: std.ArrayListUnmanaged(u8) = .{},
    start: usize = 0,
    eof: bool = false,

    pub fn init(handle: ?HANDLE, process: HANDLE) Lines {
        return .{ .handle = handle, .process = process };
    }

    pub fn deinit(self: *Lines, a: std.mem.Allocator) void {
        self.pending.deinit(a);
    }

    pub fn next(self: *Lines, a: std.mem.Allocator) ?[]const u8 {
        while (true) {
            switch (self.poll(a, null)) {
                .line => |line| return line,
                .end => return null,
                .idle => {},
            }
        }
    }

    /// The next whole line, the end of the output, or `.idle` once nothing
    /// came for `idle_ns` (a line started but not ended stays pending).
    pub fn poll(self: *Lines, a: std.mem.Allocator, idle_ns: ?u64) Next {
        while (true) {
            if (std.mem.indexOfScalarPos(u8, self.pending.items, self.start, '\n')) |end| {
                const line = self.pending.items[self.start..end];
                self.start = end + 1;
                return .{ .line = trimCarriage(line) };
            }
            if (self.eof) {
                if (self.start >= self.pending.items.len) return .end;
                const line = self.pending.items[self.start..];
                self.start = self.pending.items.len;
                return .{ .line = trimCarriage(line) };
            }
            if (!self.fill(a, idle_ns)) return .idle;
        }
    }

    /// Reads what the pipe has, waiting for it. False when `idle_ns` passed
    /// with nothing to read.
    fn fill(self: *Lines, a: std.mem.Allocator, idle_ns: ?u64) bool {
        if (self.start > 0) {
            const rest = self.pending.items.len - self.start;
            std.mem.copyForwards(u8, self.pending.items[0..rest], self.pending.items[self.start..]);
            self.pending.shrinkRetainingCapacity(rest);
            self.start = 0;
        }
        if (self.pending.items.len >= max_pending) self.pending.clearRetainingCapacity();
        const handle = self.handle orelse {
            self.eof = true;
            return true;
        };
        var waited: u64 = 0;
        while (true) {
            const exited = w.WaitForSingleObject(self.process, 0) == 0;
            var available: u32 = 0;
            if (PeekNamedPipe(handle, null, 0, null, &available, null) == 0) {
                self.eof = true;
                return true;
            }
            if (available > 0) {
                self.read(a, handle, @min(@as(usize, available), chunk));
                return true;
            }
            if (exited) {
                self.eof = true;
                return true;
            }
            if (idle_ns) |limit| {
                if (waited >= limit) return false;
            }
            std.time.sleep(poll_ns);
            waited += poll_ns;
        }
    }

    fn read(self: *Lines, a: std.mem.Allocator, handle: HANDLE, want: usize) void {
        const old = self.pending.items.len;
        self.pending.resize(a, old + want) catch {
            self.eof = true;
            return;
        };
        var got: u32 = 0;
        const ok = w.ReadFile(handle, self.pending.items[old..].ptr, @intCast(want), &got, null);
        self.pending.shrinkRetainingCapacity(old + @as(usize, got));
        if (ok == 0 or got == 0) self.eof = true;
    }
};

fn trimCarriage(line: []const u8) []const u8 {
    if (line.len > 0 and line[line.len - 1] == '\r') return line[0 .. line.len - 1];
    return line;
}

test "command lines quote the arguments the way the C runtime reads them" {
    const a = std.testing.allocator;
    const line = try commandLine(a, "C:\\Program Files\\node.exe", &.{ "a b", "say \"hi\"", "C:\\dir\\", "" });
    defer a.free(line);
    try std.testing.expectEqualStrings("\"C:\\Program Files\\node.exe\" \"a b\" \"say \\\"hi\\\"\" C:\\dir\\ \"\"", line);
}

test "an override hides the inherited variable of the same name in any case" {
    const entry = [_]u16{ 'c', 'i', '=', '0' };
    try std.testing.expect(sameName(&entry, "CI"));
    try std.testing.expect(!sameName(&entry, "CIA"));
    const drive = [_]u16{ '=', 'C', ':', '=', 'x' };
    try std.testing.expect(!sameName(&drive, "C"));
}
