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
    const n = w.GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral(log_env), path, path.len);
    if (n == 0 or n >= path.len) return;
    path[n] = 0;
    const raw = w.CreateFileW(@ptrCast(path), w.FILE_APPEND_DATA, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_ALWAYS, w.FILE_ATTRIBUTE_NORMAL, null);
    if (raw == w.INVALID_HANDLE_VALUE) return;
    log_file = @ptrFromInt(@as(usize, @bitCast(raw)));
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
