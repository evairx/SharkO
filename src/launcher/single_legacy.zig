const std = @import("std");
const w = @import("win32");
const api = @import("engine_api");
const win = @import("single_window.zig");

const error_already_exists: u32 = 183;
const error_bad_length: u32 = 24;
const snap_module: u32 = 0x08;
const cstr_equal: i32 = 2;
const step_ms: u32 = 50;
const window_wait_ms: u32 = 5000;

const Ctx = struct {
    self: u32,
    dir: []const u16,
};

pub fn find(comptime app: []const u8) ?w.HWND {
    const update_mutex = std.unicode.utf8ToUtf16LeStringLiteral(api.mutexName(app));
    const latest_tail = std.unicode.utf8ToUtf16LeStringLiteral("\\" ++ app ++ "\\latest\\");
    if (!updateMutexHeld(update_mutex)) return null;
    var buf: [600]u16 = undefined;
    const dir = latestDir(&buf, latest_tail) orelse return null;
    var ctx: Ctx = .{ .self = w.GetCurrentProcessId(), .dir = dir };
    var waited: u32 = 0;
    while (waited < window_wait_ms) : (waited += step_ms) {
        if (win.first(Ctx, &ctx, accept)) |h| return h;
        if (!updateMutexHeld(update_mutex)) return null;
        w.Sleep(step_ms);
    }
    return null;
}

fn updateMutexHeld(update_mutex: [:0]const u16) bool {
    const h = w.CreateMutexW(null, 0, update_mutex) orelse return false;
    const existed = w.GetLastError() == error_already_exists;
    _ = w.CloseHandle(h);
    return existed;
}

fn latestDir(buf: []u16, latest_tail: []const u16) ?[]const u16 {
    const n = w.GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("LOCALAPPDATA"), buf.ptr, @intCast(buf.len));
    if (n == 0 or n + latest_tail.len > buf.len) return null;
    @memcpy(buf[n..][0..latest_tail.len], latest_tail);
    return buf[0 .. n + latest_tail.len];
}

fn accept(ctx: *Ctx, h: w.HWND) bool {
    const pid = win.pidOf(h);
    return pid != 0 and pid != ctx.self and usesDir(pid, ctx.dir);
}

fn usesDir(pid: u32, dir: []const u16) bool {
    var raw = w.CreateToolhelp32Snapshot(snap_module, pid);
    if (raw == w.INVALID_HANDLE_VALUE and w.GetLastError() == error_bad_length) raw = w.CreateToolhelp32Snapshot(snap_module, pid);
    if (raw == w.INVALID_HANDLE_VALUE) return false;
    const snap: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    defer _ = w.CloseHandle(snap);
    var m: w.MODULEENTRY32W = .{};
    var ok = w.Module32FirstW(snap, &m) != 0;
    while (ok) : (ok = w.Module32NextW(snap, &m) != 0) {
        const path = std.mem.sliceTo(&m.szExePath, 0);
        if (path.len > dir.len and w.CompareStringOrdinal(path.ptr, @intCast(dir.len), dir.ptr, @intCast(dir.len), 1) == cstr_equal) return true;
    }
    return false;
}
