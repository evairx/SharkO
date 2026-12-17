const std = @import("std");
const types = @import("types.zig");
const kernel32 = @import("kernel32.zig");
const FILETIME = types.FILETIME;
const PROCESS_MEMORY_COUNTERS_EX2 = types.PROCESS_MEMORY_COUNTERS_EX2;
const GetCurrentProcess = kernel32.GetCurrentProcess;
const GetProcessTimes = kernel32.GetProcessTimes;
const GetSystemTimePreciseAsFileTime = kernel32.GetSystemTimePreciseAsFileTime;
const K32GetProcessMemoryInfo = kernel32.K32GetProcessMemoryInfo;
const QueryPerformanceCounter = kernel32.QueryPerformanceCounter;
const QueryPerformanceFrequency = kernel32.QueryPerformanceFrequency;

pub fn processCpuTimeNs() i64 {
    const proc = GetCurrentProcess();
    var create: FILETIME = undefined;
    var exit: FILETIME = undefined;
    var kernel: FILETIME = undefined;
    var user: FILETIME = undefined;
    if (GetProcessTimes(proc, &create, &exit, &kernel, &user) == 0) return 0;
    const kt: u64 = (@as(u64, kernel.dwHighDateTime) << 32) | @as(u64, kernel.dwLowDateTime);
    const ut: u64 = (@as(u64, user.dwHighDateTime) << 32) | @as(u64, user.dwLowDateTime);
    return @intCast((kt + ut) * 100);
}

fn fileTimeTicks(ft: FILETIME) i64 {
    return @intCast((@as(u64, ft.dwHighDateTime) << 32) | @as(u64, ft.dwLowDateTime));
}

pub fn processStartClockNs() i64 {
    var create: FILETIME = undefined;
    var exit: FILETIME = undefined;
    var kernel: FILETIME = undefined;
    var user: FILETIME = undefined;
    const now_clock = clockNow();
    if (GetProcessTimes(GetCurrentProcess(), &create, &exit, &kernel, &user) == 0) return now_clock;
    var now: FILETIME = undefined;
    GetSystemTimePreciseAsFileTime(&now);
    return now_clock - @max(fileTimeTicks(now) - fileTimeTicks(create), 0) * 100;
}

pub fn privateWorkingSetBytes() ?u64 {
    var counters = PROCESS_MEMORY_COUNTERS_EX2{ .cb = @sizeOf(PROCESS_MEMORY_COUNTERS_EX2) };
    if (K32GetProcessMemoryInfo(GetCurrentProcess(), &counters, counters.cb) == 0) return null;
    return counters.PrivateWorkingSetSize;
}

var qpc_freq = std.atomic.Value(i64).init(0);

pub fn clockNow() i64 {
    var freq = qpc_freq.load(.monotonic);
    if (freq == 0) {
        var f: i64 = 0;
        _ = QueryPerformanceFrequency(&f);
        if (f != 0) {
            qpc_freq.store(f, .monotonic);
            freq = f;
        }
    }
    var t: i64 = 0;
    _ = QueryPerformanceCounter(&t);
    if (freq == 0) return 0;
    return @divTrunc(t, freq) * 1_000_000_000 + @divTrunc(@mod(t, freq) * 1_000_000_000, freq);
}
