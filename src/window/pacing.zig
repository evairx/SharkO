const std = @import("std");
const w = @import("../win32.zig");

pub const max_fps = 120;
const background_fps = 30;
const background_frame_period_ns: i64 = @divTrunc(std.time.ns_per_s, background_fps);
pub const frame_wait_timeout_ms: u32 = 100;
pub const resize_present_timeout_ns: i64 = 50 * std.time.ns_per_ms;

pub fn isForeground() bool {
    const fg = w.GetForegroundWindow() orelse return false;
    var pid: u32 = 0;
    _ = w.GetWindowThreadProcessId(fg, &pid);
    return pid == w.GetCurrentProcessId();
}

pub fn targetHz(hz: u32) u32 {
    return std.math.clamp(hz, 30, max_fps);
}

pub fn framePeriod(hz: u32, foreground: bool) i64 {
    if (!foreground) return background_frame_period_ns;
    return @divTrunc(std.time.ns_per_s, @as(i64, targetHz(hz)));
}

pub fn monitorFasterThanCap(hz: u32) bool {
    return hz > max_fps;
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

test "frames follow the monitor up to 120 FPS" {
    try std.testing.expectEqual(@as(u32, 60), targetHz(60));
    try std.testing.expectEqual(@as(u32, 75), targetHz(75));
    try std.testing.expectEqual(@as(u32, 100), targetHz(100));
    try std.testing.expectEqual(@as(u32, 120), targetHz(120));
    try std.testing.expectEqual(@as(u32, 120), targetHz(144));
    try std.testing.expectEqual(@as(u32, 120), targetHz(165));
    try std.testing.expectEqual(@as(u32, 120), targetHz(200));
    try std.testing.expectEqual(@as(u32, 120), targetHz(240));
    try std.testing.expectEqual(@as(u32, 30), targetHz(0));
    try std.testing.expect(!monitorFasterThanCap(120));
    try std.testing.expect(monitorFasterThanCap(144));
    try std.testing.expectEqual(@divTrunc(std.time.ns_per_s, @as(i64, 120)), framePeriod(144, true));
    try std.testing.expectEqual(@divTrunc(std.time.ns_per_s, @as(i64, 75)), framePeriod(75, true));
    try std.testing.expectEqual(@divTrunc(std.time.ns_per_s, @as(i64, 30)), framePeriod(144, false));
}
