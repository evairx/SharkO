const std = @import("std");
const w = @import("../win32.zig");

pub const max_fps = 120;
const background_fps = 30;
const frame_period_ns: i64 = @divTrunc(std.time.ns_per_s, max_fps);
const background_frame_period_ns: i64 = @divTrunc(std.time.ns_per_s, background_fps);
pub const resize_present_timeout_ns: i64 = 50 * std.time.ns_per_ms;

pub fn framePeriod(hz: u32, size_move: bool) i64 {
    const fg = w.GetForegroundWindow() orelse return background_frame_period_ns;
    var pid: u32 = 0;
    _ = w.GetWindowThreadProcessId(fg, &pid);
    if (pid != w.GetCurrentProcessId()) return background_frame_period_ns;
    if (size_move) return @divTrunc(std.time.ns_per_s, @as(i64, @min(@max(hz, 30), max_fps)));
    return frame_period_ns;
}

pub const RefreshRate = struct {
    hz: u32 = 60,
    read_at: i64 = 0,

    pub fn get(self: *RefreshRate, hwnd: w.HWND) u32 {
        const now = w.clockNow();
        if (self.read_at == 0 or now - self.read_at >= std.time.ns_per_s) {
            self.hz = w.monitorRefreshHz(hwnd);
            self.read_at = now;
        }
        return self.hz;
    }
};

pub const FramePacer = struct {
    timer: ?w.HANDLE = null,
    next: i64 = 0,

    pub fn init() FramePacer {
        return .{
            .timer = w.CreateWaitableTimerExW(null, null, w.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, w.TIMER_ALL_ACCESS),
        };
    }

    pub fn deinit(self: *FramePacer) void {
        if (self.timer) |t| {
            _ = w.CloseHandle(t);
            self.timer = null;
        }
    }

    pub fn wait(self: *FramePacer, period_ns: i64) void {
        var now = w.clockNow();
        if (self.next == 0) {
            self.next = now + period_ns;
            return;
        }
        const d = self.next - now;
        if (d > 0) {
            self.sleepNs(d);
            now = w.clockNow();
        }
        if (now >= self.next + period_ns) {
            self.next = now + period_ns;
            return;
        }
        self.next += period_ns;
    }

    fn sleepNs(self: *const FramePacer, d: i64) void {
        if (self.timer) |t| {
            var due: i64 = -@divTrunc(d, 100);
            if (due == 0) due = -1;
            if (w.SetWaitableTimer(t, &due, 0, null, null, 0) != 0) {
                _ = w.WaitForSingleObject(t, w.INFINITE);
                return;
            }
        }
        std.time.sleep(@intCast(d));
    }
};
