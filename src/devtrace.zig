const std = @import("std");
const build_options = @import("build_options");
const w = @import("win32.zig");

var start_ns = std.atomic.Value(i64).init(0);

pub fn sinceStartMs() i64 {
    var start = start_ns.load(.monotonic);
    if (start == 0) {
        start = w.processStartClockNs();
        start_ns.store(start, .monotonic);
    }
    return @divTrunc(w.clockNow() - start, std.time.ns_per_ms);
}

pub fn mark(comptime fmt: []const u8, args: anytype) void {
    if (!build_options.devtools) return;
    var buf: [512]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "[+{d} ms] [core] " ++ fmt ++ "\n", .{sinceStartMs()} ++ args) catch return;
    var wbuf: [512]u16 = undefined;
    const n = std.unicode.wtf8ToWtf16Le(&wbuf, text) catch return;
    const raw = w.CreateFileW(w.utf16z("CONOUT$"), w.GENERIC_READ | w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, 0, null);
    if (raw != w.INVALID_HANDLE_VALUE) {
        const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
        defer _ = w.CloseHandle(h);
        _ = w.WriteConsoleW(h, &wbuf, @intCast(n), null, null);
    }
    log(text);
}

/// Name of the process environment variable where the exe leaves the full
/// path of %LOCALAPPDATA%\<app>\logs\console.log (src/launcher/console.zig,
/// `log_env`). The exe empties that file on every start; core.dll only
/// appends to it.
const log_env = "SHARKO_CONSOLE_LOG";

var log_once = std.once(openLog);
var log_file: ?w.HANDLE = null;
var log_lock: std.Thread.Mutex = .{};
/// Static, not on the stack: the first line can come from a thread with a
/// small stack.
var log_path: [32768]u16 = undefined;

fn openLog() void {
    const path = &log_path;
    const env = std.unicode.utf8ToUtf16LeStringLiteral(log_env);
    const n = w.GetEnvironmentVariableW(env, path, path.len);
    if (n != 0 and n < path.len) {
        path[n] = 0;
        log_file = openAppend(@ptrCast(path));
        return;
    }
    // An exe from before 0.1.0-canary.54 does not create the file. Then this
    // core creates it (empty) in <app>\logs beside latest\, once per process:
    // it leaves the path in the variable, so a hot-updated core appends.
    const len = ownLogPath(path) orelse return;
    path[len] = 0;
    const raw = w.CreateFileW(@ptrCast(path), w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.CREATE_ALWAYS, w.FILE_ATTRIBUTE_NORMAL, null);
    if (raw == w.INVALID_HANDLE_VALUE) return;
    _ = w.CloseHandle(@ptrFromInt(@as(usize, @bitCast(raw))));
    log_file = openAppend(@ptrCast(path));
    if (log_file != null) _ = w.SetEnvironmentVariableW(env, @ptrCast(path));
}

fn openAppend(path: [*:0]const u16) ?w.HANDLE {
    const raw = w.CreateFileW(path, w.FILE_APPEND_DATA, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_ALWAYS, w.FILE_ATTRIBUTE_NORMAL, null);
    if (raw == w.INVALID_HANDLE_VALUE) return null;
    return @ptrFromInt(@as(usize, @bitCast(raw)));
}

/// <app>\logs\console.log from where this DLL lives (<app>\latest\core.dll),
/// with the logs folder created. Returns the length written into `out`.
fn ownLogPath(out: *[32768]u16) ?usize {
    var module: ?w.HINSTANCE = null;
    _ = w.GetModuleHandleExW(0x4 | 0x2, @ptrCast(&openLog), &module);
    const n = w.GetModuleFileNameW(module, out, 4096);
    if (n == 0 or n >= 4096) return null;
    var end = std.mem.lastIndexOfScalar(u16, out[0..n], '\\') orelse return null;
    const dir_start = (std.mem.lastIndexOfScalar(u16, out[0..end], '\\') orelse return null) + 1;
    for ([_][]const u8{ "latest", "old", "update" }) |name| {
        if (asciiEql(out[dir_start..end], name)) {
            end = dir_start - 1;
            break;
        }
    }
    const tail = std.unicode.utf8ToUtf16LeStringLiteral("\\logs");
    @memcpy(out[end..][0..tail.len], tail);
    end += tail.len;
    out[end] = 0;
    _ = w.CreateDirectoryW(@ptrCast(out), null);
    const file = std.unicode.utf8ToUtf16LeStringLiteral("\\console.log");
    @memcpy(out[end..][0..file.len], file);
    return end + file.len;
}

fn asciiEql(a: []const u16, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (x > 127 or std.ascii.toLower(@intCast(x)) != y) return false;
    }
    return true;
}

/// Appends UTF-8 text, as it went to the dev console, to the console log
/// file. One WriteFile per call with append access: the text is in the file
/// at once (a crash keeps it) and lands after whatever the exe wrote before.
pub fn log(text: []const u8) void {
    if (!build_options.devtools or text.len == 0) return;
    log_once.call();
    const h = log_file orelse return;
    log_lock.lock();
    defer log_lock.unlock();
    var wrote: u32 = 0;
    _ = w.WriteFile(h, text.ptr, @intCast(text.len), &wrote, null);
}

/// Dev console line with the app's RAM as Task Manager shows it (private
/// working set), so each startup stage's cost can be read off.
pub fn ram(comptime stage: []const u8) void {
    if (!build_options.devtools) return;
    const bytes = w.privateWorkingSetBytes() orelse return;
    const tenths: u64 = (bytes * 10 + 512 * 1024) / (1024 * 1024);
    mark("RAM " ++ stage ++ ": {d},{d} MB", .{ tenths / 10, tenths % 10 });
}

pub fn msSince(since_ns: i64) i64 {
    return @divTrunc(w.clockNow() - since_ns, std.time.ns_per_ms);
}
