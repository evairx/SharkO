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
    if (raw == w.INVALID_HANDLE_VALUE) return;
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    defer _ = w.CloseHandle(h);
    _ = w.WriteConsoleW(h, &wbuf, @intCast(n), null, null);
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
