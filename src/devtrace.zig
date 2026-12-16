//! Dev builds: when each startup step happened, written to the dev console the launcher opened as
//! "[+1234 ms] what", counted from the moment the process started (the same clock the launcher's
//! own lines use). Release builds compile it out; without a console nothing is written.
const std = @import("std");
const build_options = @import("build_options");
const w = @import("win32.zig");

var start_ns = std.atomic.Value(i64).init(0);

/// Milliseconds since the process started.
pub fn sinceStartMs() i64 {
    var start = start_ns.load(.monotonic);
    if (start == 0) {
        start = w.processStartClockNs();
        start_ns.store(start, .monotonic);
    }
    return @divTrunc(w.clockNow() - start, std.time.ns_per_ms);
}

/// One line on the dev console, with the time since the process started. Safe from any thread.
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

/// Milliseconds from `since_ns` (a `w.clockNow()` reading) to now.
pub fn msSince(since_ns: i64) i64 {
    return @divTrunc(w.clockNow() - since_ns, std.time.ns_per_ms);
}
