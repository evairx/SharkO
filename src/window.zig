//! Win32 window, message pump and dedicated render thread.
//!
//! Two threads: the window thread (message pump, wndProc) and the render
//! thread. Mouse and key events are snapshotted under a mutex; the render
//! thread sleeps on a wake channel and draws only when something changed.
//! Zero CPU and zero GPU at rest.
//!
//! Live resize (corner/edge drag) must present the new client size before
//! WM_SIZE returns. Otherwise DWM stretches the previous frame and the
//! corner drag leaves a smeared trail.
const std = @import("std");
const w = @import("win32.zig");
const r = @import("renderer.zig");
const devtrace = @import("devtrace.zig");
const cpubackend = @import("cpubackend.zig");
const d3d11 = @import("d3d11_backend.zig");
const shark_outline = @import("shark_outline.zig");

pub const Key = enum(u32) {
    f1 = 0x70,
    f2 = 0x71,
    _,
};

pub const KeyEvent = struct {
    vk: u32,
    ctrl: bool = false,
    shift: bool = false,
    repeat: bool = false,
};

pub const InputEvent = union(enum) {
    key: KeyEvent,
    char: u21,
    blur,
};

pub const Mouse = struct {
    x: f32 = 0,
    y: f32 = 0,
    inside: bool = false,
    down: bool = false,
    shift: bool = false,
    wheel: f32 = 0,
};

pub const Options = struct {
    title: []const u8,
    width: i32 = 800,
    height: i32 = 600,
    on_created: ?*const fn (w.HWND, ?*anyopaque) void = null,
    created_ctx: ?*anyopaque = null,
    on_key: ?*const fn (Key, ?*anyopaque) void = null,
    key_ctx: ?*anyopaque = null,
    on_input: ?*const fn (InputEvent, ?*anyopaque) void = null,
    input_ctx: ?*anyopaque = null,
    /// The app's main window: once it is gone the whole process must end (see `exitWatchdog`).
    ends_process: bool = false,
};

/// The launcher exe's window, when the app runs from its DLL (src/launcher/app_dll.zig sets this
/// before the app starts). The first `run` takes that window over instead of opening one, so the
/// user sees one window from the launcher's first frame to the app: same place, size, title and
/// taskbar button. `release` stops the launcher drawing into it, right before the app's first
/// frame goes on screen. Windows opened later (DevTools) are the app's own.
pub const Launcher = struct {
    hwnd: ?w.HWND = null,
    release: ?*const fn () callconv(.c) void = null,
    /// Where the sharks of the launcher's first frame are right now (see `abi.Host.sea_sharks`);
    /// the app's ocean carries on with them. Null from an exe too old to say.
    sea_sharks: ?*const fn (out: [*]shark_outline.Snapshot, max: u32) callconv(.c) u32 = null,
};
pub var launcher: Launcher = .{};
/// Set with `launcher` and kept after `run` has taken its window.
pub var from_launcher = false;

/// The app's version as the launcher's DLL was built ("v0.0.4"), for the app to show; null in a
/// plain exe.
pub var app_version: ?[]const u8 = null;

/// True when the app was opened by the launcher exe, whose window already shows the loader.
pub fn launchedFromSplash() bool {
    return from_launcher;
}

const WM_APP: u32 = 0x8000;
// Far from WM_APP + 1, the launcher exe's start message (src/launcher/splash.zig): the window may
// be the launcher's, and one of its messages may still be queued when the app takes it over.
const WM_CURSOR = WM_APP + 0x102;
const WM_RENDER_DONE = WM_APP + 0x101;
const WM_SHOW_WINDOW = WM_APP + 0x103;

/// Vsync is always on: each frame waits for the monitor, so a 60 Hz screen gets 60 FPS and a
/// 75 Hz one 75. This cap only matters on faster screens: 144 Hz or 240 Hz still get 120 FPS.
/// While Windows moves or resizes the window, frames go out without vsync (see `present` in
/// d3d11_backend.zig and cpubackend.zig), so then the cap is the monitor's own rate.
const max_fps = 120;
/// Frame cap while another program has the foreground: the app keeps animating with a quarter of
/// the frames.
const background_fps = 30;
const frame_period_ns: i64 = @divTrunc(std.time.ns_per_s, max_fps);
const background_frame_period_ns: i64 = @divTrunc(std.time.ns_per_s, background_fps);
const resize_present_timeout_ns: i64 = 50 * std.time.ns_per_ms;

/// Time between frames: the full rate while the user works in this program (its windows, file
/// dialogs and message boxes included), the background rate otherwise. During a move or resize of
/// the window, when frames go out without vsync, the monitor's own rate (`hz`), up to 120.
fn framePeriod(hz: u32, size_move: bool) i64 {
    const fg = w.GetForegroundWindow() orelse return background_frame_period_ns;
    var pid: u32 = 0;
    _ = w.GetWindowThreadProcessId(fg, &pid);
    if (pid != w.GetCurrentProcessId()) return background_frame_period_ns;
    if (size_move) return @divTrunc(std.time.ns_per_s, @as(i64, @min(@max(hz, 30), max_fps)));
    return frame_period_ns;
}

/// The monitor's refresh rate, read again once a second: the window may move to another monitor.
const RefreshRate = struct {
    hz: u32 = 60,
    read_at: i64 = 0,

    fn get(self: *RefreshRate, hwnd: w.HWND) u32 {
        const now = w.clockNow();
        if (self.read_at == 0 or now - self.read_at >= std.time.ns_per_s) {
            self.hz = w.monitorRefreshHz(hwnd);
            self.read_at = now;
        }
        return self.hz;
    }
};

const FramePacer = struct {
    timer: ?w.HANDLE = null,
    next: i64 = 0,

    fn init() FramePacer {
        return .{
            .timer = w.CreateWaitableTimerExW(null, null, w.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, w.TIMER_ALL_ACCESS),
        };
    }

    fn deinit(self: *FramePacer) void {
        if (self.timer) |t| {
            _ = w.CloseHandle(t);
            self.timer = null;
        }
    }

    fn wait(self: *FramePacer, period_ns: i64) void {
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

pub const Window = struct {
    a: std.mem.Allocator,
    hwnd: w.HWND = undefined,
    has_hwnd: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    renderer: ?*r.Renderer = null,
    backend: ?cpubackend.Backend = null,
    gpu_backend: ?d3d11.Backend = null,
    gpu_active: bool = false,
    paint: *const fn (*r.Renderer, ?*anyopaque) void,
    ctx: ?*anyopaque,

    wake_mutex: std.Thread.Mutex = .{},
    wake_cond: std.Thread.Condition = .{},
    wake_pending: bool = false,
    mutex: std.Thread.Mutex = .{},
    mouse: Mouse = .{},
    keys: std.ArrayListUnmanaged(Key) = .{},
    inputs: std.ArrayListUnmanaged(InputEvent) = .{},
    high_surrogate: u16 = 0,
    on_key: ?*const fn (Key, ?*anyopaque) void = null,
    key_ctx: ?*anyopaque = null,
    on_created: ?*const fn (w.HWND, ?*anyopaque) void = null,
    created_ctx: ?*anyopaque = null,
    on_input: ?*const fn (InputEvent, ?*anyopaque) void = null,
    input_ctx: ?*anyopaque = null,
    ends_process: bool = false,

    quit: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    invalid: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    shown: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    visible: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    size_move: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    win_x: std.atomic.Value(i32) = std.atomic.Value(i32).init(0),
    win_y: std.atomic.Value(i32) = std.atomic.Value(i32).init(0),
    moves: std.atomic.Value(i32) = std.atomic.Value(i32).init(0),
    resizes: std.atomic.Value(i32) = std.atomic.Value(i32).init(0),
    last_move_wake: std.atomic.Value(i64) = std.atomic.Value(i64).init(0),
    present_event: ?w.HANDLE = null,
    presented_w: std.atomic.Value(i32) = std.atomic.Value(i32).init(-1),
    presented_h: std.atomic.Value(i32) = std.atomic.Value(i32).init(-1),

    cursor_kind: std.atomic.Value(u8) = std.atomic.Value(u8).init(0),
    arrow: ?w.HCURSOR = null,
    pointer: ?w.HCURSOR = null,
    grabbing: ?w.HCURSOR = null,
    ibeam: ?w.HCURSOR = null,
    tracking: bool = false,

    has_expose: bool = false,
    expose: w.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },

    /// The window is the launcher's (see `Launcher`), not one this `run` opened.
    adopted: bool = false,
    /// `Launcher.release`, until the first frame is presented.
    release_launcher: ?*const fn () callconv(.c) void = null,

    render_thread: ?std.Thread = null,
    render_done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    err: ?anyerror = null,

    window_color: r.Color = .{ .r = 1, .g = 1, .b = 1, .a = 1 },

    fn signal(self: *Window) void {
        self.wake_mutex.lock();
        self.wake_pending = true;
        self.wake_cond.signal();
        self.wake_mutex.unlock();
    }

    fn waitWake(self: *Window) void {
        self.wake_mutex.lock();
        while (!self.wake_pending and !self.quit.load(.monotonic)) {
            self.wake_cond.wait(&self.wake_mutex);
        }
        self.wake_pending = false;
        self.wake_mutex.unlock();
    }

    fn notePresented(self: *Window, width: i32, height: i32) void {
        self.presented_w.store(width, .release);
        self.presented_h.store(height, .release);
        if (self.present_event) |ev| _ = w.SetEvent(ev);
    }

    fn presentedMatches(self: *const Window, width: i32, height: i32) bool {
        return self.presented_w.load(.acquire) == width and self.presented_h.load(.acquire) == height;
    }

    /// Blocks the modal size loop until the render thread has presented this
    /// client size. A timeout keeps the drag alive if a frame runs long.
    fn waitPresented(self: *Window, width: i32, height: i32) void {
        const ev = self.present_event orelse return;
        if (width <= 0 or height <= 0) return;
        const deadline = w.clockNow() + resize_present_timeout_ns;
        while (!self.presentedMatches(width, height) and !self.quit.load(.monotonic)) {
            const left = deadline - w.clockNow();
            if (left <= 0) return;
            var ms: u32 = @intCast(@min(@divTrunc(left, std.time.ns_per_ms), 50));
            if (ms == 0) ms = 1;
            _ = w.WaitForSingleObject(ev, ms);
        }
    }

    fn setMouse(self: *Window, x: f32, y: f32, inside: bool) void {
        self.mutex.lock();
        const prev = self.mouse;
        self.mouse.x = x;
        self.mouse.y = y;
        self.mouse.inside = inside;
        const changed = self.mouse.x != prev.x or self.mouse.y != prev.y or self.mouse.inside != prev.inside or self.mouse.down != prev.down;
        self.mutex.unlock();
        if (changed) self.signal();
    }
};

/// Direct3D 11 comes up on its own thread in two steps: the device, shaders and pipeline start
/// with the render loop, while the CPU draws the first frames; the swapchain waits for `attach`,
/// set once the first CPU frame reached the visible window (a swapchain made earlier would cover
/// it). The render loop switches to the GPU when `ready` is set.
const GpuInitState = struct {
    a: std.mem.Allocator,
    win: *Window,
    backend: ?d3d11.Backend = null,
    failure: []const u8 = "",
    ready: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    attach: std.Thread.ResetEvent = .{},
    /// The window closes: the thread drops what it made instead of attaching it.
    cancel: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    fn run(self: *GpuInitState) void {
        defer {
            self.ready.store(true, .release);
            self.win.signal();
        }
        var backend = d3d11.Backend.initDevice(self.a) catch |err| {
            self.failure = @errorName(err);
            return;
        };
        self.attach.wait();
        if (self.cancel.load(.acquire)) {
            backend.deinit();
            self.failure = "Cancelled";
            return;
        }
        var client: w.RECT = undefined;
        const failure: ?[]const u8 = if (w.GetClientRect(self.win.hwnd, &client) == 0)
            "GetClientRectFailed"
        else if (client.right - client.left <= 0 or client.bottom - client.top <= 0)
            "InvalidInitialClientSize"
        else if (backend.attach(self.win.hwnd, client.right - client.left, client.bottom - client.top)) |_|
            null
        else |err|
            @errorName(err);
        if (failure) |f| {
            backend.deinit();
            self.failure = f;
            return;
        }
        self.backend = backend;
    }
};

threadlocal var cur_win: ?*Window = null;
var class_mutex: std.Thread.Mutex = .{};
var class_users: usize = 0;

fn releaseWindowClass(class_name: [*:0]const u16, hinst: ?w.HINSTANCE) void {
    class_mutex.lock();
    defer class_mutex.unlock();
    class_users -= 1;
    if (class_users == 0) _ = w.UnregisterClassW(class_name, hinst);
}

fn loword(lparam: w.LPARAM) i32 {
    return @as(i32, @as(i16, @truncate(@as(isize, lparam))));
}
fn hiword(lparam: w.LPARAM) i32 {
    return @as(i32, @as(i16, @truncate(@as(isize, lparam) >> 16)));
}

fn windowDPI(hwnd: w.HWND) u32 {
    const d = w.GetDpiForWindow(hwnd);
    return if (d != 0) d else 96;
}

const OuterSize = struct { w: i32, h: i32 };

fn outerSize(cw: i32, ch: i32, dpi: u32) OuterSize {
    var rc = w.RECT{ .left = 0, .top = 0, .right = @intCast(@divTrunc(cw * @as(i32, @intCast(dpi)), 96)), .bottom = @intCast(@divTrunc(ch * @as(i32, @intCast(dpi)), 96)) };
    _ = w.AdjustWindowRectEx(&rc, w.WS_OVERLAPPEDWINDOW, 0, 0);
    return .{ .w = rc.right - rc.left, .h = rc.bottom - rc.top };
}

/// Shrinks and centers the window when it is larger than the monitor's work
/// area (the screen minus the taskbar), so a 1366x768 laptop shows all of it.
fn fitToWorkArea(hwnd: w.HWND, os: OuterSize) void {
    const mon = w.MonitorFromWindow(hwnd, w.MONITOR_DEFAULTTONEAREST) orelse return;
    var mi = w.MONITORINFO{};
    if (w.GetMonitorInfoW(mon, &mi) == 0) return;
    const wa = mi.rcWork;
    const aw = wa.right - wa.left;
    const ah = wa.bottom - wa.top;
    if (os.w <= aw and os.h <= ah) return;
    const nw = @min(os.w, aw);
    const nh = @min(os.h, ah);
    const x = wa.left + @divTrunc(aw - nw, 2);
    const y = wa.top + @divTrunc(ah - nh, 2);
    _ = w.SetWindowPos(hwnd, null, x, y, nw, nh, w.SWP_NOZORDER | w.SWP_NOACTIVATE);
}

fn applyCursor(win: *Window) void {
    if (win.arrow == null) {
        win.arrow = w.LoadCursorW(null, w.IDC_ARROW);
        win.pointer = w.LoadCursorW(null, w.IDC_HAND);
        win.grabbing = w.LoadCursorW(null, w.IDC_SIZEALL);
        win.ibeam = w.LoadCursorW(null, w.IDC_IBEAM);
    }
    const kind: r.Cursor = @enumFromInt(win.cursor_kind.load(.monotonic));
    const h = switch (kind) {
        .default => win.arrow,
        .pointer, .grab => win.pointer,
        .grabbing => win.grabbing,
        .ibeam => win.ibeam,
    };
    _ = w.SetCursor(h);
}

fn wndProc(hwnd: w.HWND, msg: u32, wparam: w.WPARAM, lparam: w.LPARAM) callconv(.winapi) w.LRESULT {
    const win = cur_win orelse {
        return w.DefWindowProcW(hwnd, msg, wparam, lparam);
    };
    if (!win.has_hwnd.load(.acquire) and msg != w.WM_DESTROY) {
        return w.DefWindowProcW(hwnd, msg, wparam, lparam);
    }
    switch (msg) {
        WM_SHOW_WINDOW => {
            win.visible.store(true, .release);
            // The launcher's window is on screen already.
            if (!win.adopted) _ = w.ShowWindow(hwnd, w.SW_SHOW);
            _ = w.InvalidateRect(hwnd, null, 0);
            return 0;
        },
        w.WM_PAINT => {
            var ps: w.PAINTSTRUCT = undefined;
            _ = w.BeginPaint(hwnd, &ps);
            _ = w.EndPaint(hwnd, &ps);
            if (!win.shown.load(.monotonic)) {
                win.invalid.store(true, .monotonic);
                win.signal();
            } else if (win.visible.load(.acquire) and ps.rcPaint.right > ps.rcPaint.left and ps.rcPaint.bottom > ps.rcPaint.top) {
                addExpose(win, ps.rcPaint);
                win.signal();
            }
            return 0;
        },
        w.WM_SETCURSOR => {
            if (lparam & 0xFFFF == 1) {
                applyCursor(win);
                return 1;
            }
        },
        WM_CURSOR => {
            win.mutex.lock();
            const show = win.mouse.inside or win.mouse.down;
            win.mutex.unlock();
            if (show) applyCursor(win);
            return 0;
        },
        w.WM_ERASEBKGND => {
            if (!win.shown.load(.monotonic)) return w.DefWindowProcW(hwnd, msg, wparam, lparam);
            return 1;
        },
        w.WM_MOVE => {
            const x = loword(lparam);
            const y = hiword(lparam);
            win.win_x.store(x, .monotonic);
            win.win_y.store(y, .monotonic);
            _ = win.moves.fetchAdd(1, .monotonic);
            if (win.size_move.load(.monotonic)) {
                const now = w.clockNow();
                const prev = win.last_move_wake.load(.monotonic);
                if (now - prev >= 150 * std.time.ns_per_ms and win.last_move_wake.cmpxchgStrong(prev, now, .monotonic, .monotonic) == null) {
                    win.signal();
                }
            }
            return 0;
        },
        w.WM_WINDOWPOSCHANGING => {
            // Copying the old client into the new size is the smear seen when
            // the corner is dragged quickly. Real pixels arrive in WM_SIZE.
            const pos: *w.WINDOWPOS = @ptrFromInt(@as(usize, @bitCast(@as(isize, lparam))));
            if (pos.flags & w.SWP_NOSIZE == 0) pos.flags |= w.SWP_NOCOPYBITS;
            return w.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w.WM_SIZE => {
            _ = win.resizes.fetchAdd(1, .monotonic);
            win.signal();
            // SIZE_MINIMIZED == 1. The modal size loop stretches whatever is
            // on screen until this returns, so wait for a matching present.
            if (win.size_move.load(.monotonic) and wparam != 1) {
                win.waitPresented(loword(lparam), hiword(lparam));
            }
            return 0;
        },
        w.WM_DPICHANGED => {
            const rc: *const w.RECT = @ptrFromInt(@as(usize, @bitCast(@as(isize, lparam))));
            _ = w.SetWindowPos(hwnd, null, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, w.SWP_NOZORDER | w.SWP_NOACTIVATE);
            return 0;
        },
        w.WM_KEYDOWN => {
            const vk: u32 = @intCast(wparam);
            const repeat = (lparam & (1 << 30)) != 0;
            if (!repeat and (vk == @intFromEnum(Key.f1) or vk == @intFromEnum(Key.f2))) {
                const k: Key = @enumFromInt(vk);
                if (win.on_key != null) {
                    win.mutex.lock();
                    win.keys.append(win.a, k) catch {};
                    win.mutex.unlock();
                    win.signal();
                }
            }
            if (win.on_input != null) {
                const ctrl_down = (w.GetKeyState(w.VK_CONTROL) & @as(i16, @bitCast(@as(u16, 0x8000)))) != 0;
                const alt_down = (w.GetKeyState(w.VK_MENU) & @as(i16, @bitCast(@as(u16, 0x8000)))) != 0;
                const ctrl = ctrl_down and !alt_down;
                const shift = (w.GetKeyState(w.VK_SHIFT) & @as(i16, @bitCast(@as(u16, 0x8000)))) != 0;
                const is_input_key = (ctrl and vk != @as(u32, @intCast(w.VK_CONTROL))) or switch (vk) {
                    w.VK_BACK, w.VK_DELETE, w.VK_RETURN, w.VK_ESCAPE, w.VK_LEFT, w.VK_RIGHT, w.VK_UP, w.VK_DOWN, w.VK_HOME, w.VK_END => true,
                    else => false,
                };
                if (is_input_key) {
                    win.mutex.lock();
                    win.inputs.append(win.a, .{ .key = .{ .vk = vk, .ctrl = ctrl, .shift = shift, .repeat = repeat } }) catch {};
                    win.mutex.unlock();
                    win.signal();
                }
            }
            return 0;
        },
        w.WM_CHAR => {
            if (win.on_input != null) {
                const unit: u16 = @truncate(wparam);
                if (unit >= 0xD800 and unit <= 0xDBFF) {
                    win.high_surrogate = unit;
                } else if (unit >= 0xDC00 and unit <= 0xDFFF) {
                    if (win.high_surrogate != 0) {
                        const hi: u21 = win.high_surrogate - 0xD800;
                        const lo: u21 = unit - 0xDC00;
                        const cp: u21 = 0x10000 + ((hi << 10) | lo);
                        win.high_surrogate = 0;
                        win.mutex.lock();
                        win.inputs.append(win.a, .{ .char = cp }) catch {};
                        win.mutex.unlock();
                        win.signal();
                    }
                } else {
                    win.high_surrogate = 0;
                    // Control characters (Backspace, Enter, Escape, Ctrl+A/C/V/X) are handled via WM_KEYDOWN.
                    if (unit >= 0x20 and unit != 0x7F) {
                        win.mutex.lock();
                        win.inputs.append(win.a, .{ .char = @as(u21, unit) }) catch {};
                        win.mutex.unlock();
                        win.signal();
                    }
                }
            }
            return 0;
        },
        w.WM_KILLFOCUS => {
            win.high_surrogate = 0;
            if (win.on_input != null) {
                win.mutex.lock();
                win.inputs.append(win.a, .blur) catch {};
                win.mutex.unlock();
                win.signal();
            }
            return 0;
        },
        w.WM_MOUSEMOVE => {
            mouseMove(win, hwnd, lparam);
            return 0;
        },
        w.WM_LBUTTONDOWN, w.WM_LBUTTONDBLCLK => {
            _ = w.SetCapture(hwnd);
            const shift = (w.GetKeyState(w.VK_SHIFT) & @as(i16, @bitCast(@as(u16, 0x8000)))) != 0;
            mouseMove(win, hwnd, lparam);
            win.mutex.lock();
            win.mouse.down = true;
            win.mouse.shift = shift;
            win.mutex.unlock();
            win.signal();
            return 0;
        },
        w.WM_MOUSEWHEEL => {
            const raw: u16 = @truncate(wparam >> 16);
            const delta: i16 = @bitCast(raw);
            if (delta != 0) {
                win.mutex.lock();
                win.mouse.wheel += @as(f32, @floatFromInt(delta)) / 120.0;
                win.mutex.unlock();
                win.signal();
            }
            return 0;
        },
        w.WM_LBUTTONUP => {
            _ = w.ReleaseCapture();
            mouseMove(win, hwnd, lparam);
            win.mutex.lock();
            win.mouse.down = false;
            win.mutex.unlock();
            win.signal();
            return 0;
        },
        w.WM_CAPTURECHANGED => {
            win.mutex.lock();
            win.mouse.down = false;
            win.mutex.unlock();
            win.signal();
            return 0;
        },
        w.WM_MOUSELEAVE => {
            win.tracking = false;
            win.mutex.lock();
            win.mouse.inside = false;
            win.mutex.unlock();
            win.signal();
            return 0;
        },
        w.WM_ENTERSIZEMOVE => {
            win.size_move.store(true, .monotonic);
            win.last_move_wake.store(w.clockNow(), .monotonic);
            setLiveResize(hwnd, true);
            win.signal();
            return 0;
        },
        w.WM_EXITSIZEMOVE => {
            win.size_move.store(false, .monotonic);
            setLiveResize(hwnd, false);
            win.signal();
            return 0;
        },
        w.WM_CLOSE => {
            win.quit.store(true, .monotonic);
            win.signal();
            return 0;
        },
        WM_RENDER_DONE => {
            // Only once the render thread has really stopped.
            if (win.render_done.load(.acquire)) _ = w.DestroyWindow(hwnd);
            return 0;
        },
        w.WM_DESTROY => {
            if (win.ends_process) armExitWatchdog();
            win.quit.store(true, .monotonic);
            win.has_hwnd.store(false, .release);
            win.signal();
            w.PostQuitMessage(0);
            return 0;
        },
        else => {},
    }
    return w.DefWindowProcW(hwnd, msg, wparam, lparam);
}

fn mouseMove(win: *Window, hwnd: w.HWND, lparam: w.LPARAM) void {
    const x = loword(lparam);
    const y = hiword(lparam);
    var rc: w.RECT = undefined;
    _ = w.GetClientRect(hwnd, &rc);
    const inside = x >= 0 and y >= 0 and x < rc.right and y < rc.bottom;
    if (inside and !win.tracking) {
        var tme = w.TRACKMOUSEEVENT{ .cbSize = @sizeOf(w.TRACKMOUSEEVENT), .dwFlags = w.TME_LEAVE, .hwndTrack = hwnd, .dwHoverTime = 0 };
        if (w.TrackMouseEvent(&tme) != 0) win.tracking = true;
    }
    win.setMouse(@floatFromInt(x), @floatFromInt(y), inside);
}

fn addExpose(win: *Window, rc: w.RECT) void {
    if (rc.right <= rc.left or rc.bottom <= rc.top) return;
    win.mutex.lock();
    if (!win.has_expose) {
        win.expose = rc;
        win.has_expose = true;
    } else {
        win.expose.left = @min(win.expose.left, rc.left);
        win.expose.top = @min(win.expose.top, rc.top);
        win.expose.right = @max(win.expose.right, rc.right);
        win.expose.bottom = @max(win.expose.bottom, rc.bottom);
    }
    win.mutex.unlock();
}

fn takeExpose(win: *Window) ?w.RECT {
    win.mutex.lock();
    defer win.mutex.unlock();
    if (!win.has_expose) return null;
    const rc = win.expose;
    win.has_expose = false;
    win.expose = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    return rc;
}

/// Opens the window and blocks until it is closed. paint runs on the render
/// thread; it must redraw() to ask for the next frame.
/// Ms the process has, once the app's main window is gone, to end by itself.
const exit_grace_ms = 3000;

/// Ends the process if it is still alive `exit_grace_ms` after the main window closed: a thread
/// or a DLL that does not let go must never leave the process (and the dev console) behind.
fn armExitWatchdog() void {
    devtrace.mark("ventana cerrada: cierro la app.", .{});
    const t = w.CreateThread(null, 64 * 1024, exitWatchdog, null, 0, null) orelse return;
    _ = w.CloseHandle(t);
}

fn exitWatchdog(_: ?*anyopaque) callconv(.winapi) u32 {
    w.Sleep(exit_grace_ms);
    devtrace.mark("ERROR: la app sigue abierta {d} s después de cerrar la ventana; la termino.", .{exit_grace_ms / 1000});
    _ = w.TerminateProcess(w.GetCurrentProcess(), 0);
    return 0;
}

pub fn run(a: std.mem.Allocator, opts: Options, paint: *const fn (*r.Renderer, ?*anyopaque) void, ctx: ?*anyopaque) !void {
    var win = Window{
        .a = a,
        .paint = paint,
        .ctx = ctx,
        .on_key = opts.on_key,
        .key_ctx = opts.key_ctx,
        .on_created = opts.on_created,
        .created_ctx = opts.created_ctx,
        .on_input = opts.on_input,
        .input_ctx = opts.input_ctx,
        .ends_process = opts.ends_process,
    };
    cur_win = &win;
    win.present_event = w.CreateEventW(null, 0, 0, null);
    defer {
        if (win.present_event) |ev| _ = w.CloseHandle(ev);
        win.keys.deinit(a);
        win.inputs.deinit(a);
        cur_win = null;
    }

    // Per-monitor v2 DPI awareness (-4).
    _ = w.SetProcessDpiAwarenessContext(@as(isize, -4));

    const hinst = w.GetModuleHandleW(null);
    const class_name = w.utf16z("golayoutZigWindow");

    var title_buf: [512]u16 = undefined;
    const title_len = std.unicode.utf8ToUtf16Le(title_buf[0 .. title_buf.len - 1], opts.title) catch return error.BadTitle;
    title_buf[title_len] = 0;
    const title_z: [*:0]const u16 = @ptrCast(&title_buf[0]);

    const adopt = launcher.hwnd;
    launcher.hwnd = null;
    var registered = false;
    defer if (registered) releaseWindowClass(class_name, hinst);

    devtrace.mark("la app toma la ventana{s}.", .{if (adopt != null) " del exe" else " (nueva)"});
    if (adopt) |hwnd| {
        // The launcher's window, with its first frame on screen: take its messages from here on
        // (it belongs to this thread) and draw the app into it.
        win.hwnd = hwnd;
        win.adopted = true;
        win.release_launcher = launcher.release;
        launcher.release = null;
        win.has_hwnd.store(true, .release);
        _ = w.SetWindowLongPtrW(hwnd, w.GWLP_WNDPROC, @bitCast(@intFromPtr(&wndProc)));
        _ = w.SetWindowTextW(hwnd, title_z);
        applyTheme(hwnd);
        if (win.on_created) |f| f(hwnd, win.created_ctx);
    } else {
        const cursor = w.LoadCursorW(null, w.IDC_ARROW);
        const black = w.GetStockObject(w.BLACK_BRUSH);
        class_mutex.lock();
        if (class_users == 0) {
            const wc = w.WNDCLASSEXW{
                .cbSize = @sizeOf(w.WNDCLASSEXW),
                .style = 0,
                .lpfnWndProc = wndProc,
                .cbClsExtra = 0,
                .cbWndExtra = 0,
                .hInstance = hinst,
                .hIcon = null,
                .hCursor = cursor,
                .hbrBackground = @ptrCast(black),
                .lpszMenuName = null,
                .lpszClassName = class_name,
                .hIconSm = null,
            };
            if (w.RegisterClassExW(&wc) == 0) {
                class_mutex.unlock();
                return error.RegisterClass;
            }
        }
        class_users += 1;
        class_mutex.unlock();
        registered = true;

        const dpi = w.GetDpiForSystem();
        const os = outerSize(opts.width, opts.height, dpi);
        const hwnd = w.CreateWindowExW(0, class_name, title_z, w.WS_OVERLAPPEDWINDOW, w.CW_USEDEFAULT, w.CW_USEDEFAULT, os.w, os.h, null, null, hinst, null) orelse return error.CreateWindow;
        win.hwnd = hwnd;
        win.has_hwnd.store(true, .release);
        applyTheme(hwnd);
        if (win.on_created) |f| f(hwnd, win.created_ctx);

        if (windowDPI(hwnd) != dpi) {
            const os2 = outerSize(opts.width, opts.height, windowDPI(hwnd));
            _ = w.SetWindowPos(hwnd, null, 0, 0, os2.w, os2.h, w.SWP_NOMOVE | w.SWP_NOZORDER | w.SWP_NOACTIVATE);
        }
        fitToWorkArea(hwnd, outerSize(opts.width, opts.height, windowDPI(hwnd)));
    }

    win.render_thread = try std.Thread.spawn(.{}, renderLoop, .{&win});
    win.signal();

    var msg: w.MSG = undefined;
    while (true) {
        const ret = w.GetMessageW(&msg, null, 0, 0);
        if (ret <= 0) break;
        _ = w.TranslateMessage(&msg);
        _ = w.DispatchMessageW(&msg);
    }

    win.quit.store(true, .monotonic);
    win.signal();
    if (win.render_thread) |t| t.join();
    if (win.err) |e| return e;
}

fn setLiveResize(hwnd: w.HWND, active: bool) void {
    // DWMWA_TRANSITIONS_FORCEDISABLED. Stops the snap animation that trails
    // the window while the corner is dragged.
    const disable: i32 = if (active) 1 else 0;
    _ = w.DwmSetWindowAttribute(hwnd, 3, &disable, @sizeOf(i32));
}

fn clientSize(win: *const Window) struct { w: i32, h: i32 } {
    var rc: w.RECT = undefined;
    if (!win.has_hwnd.load(.acquire) or w.GetClientRect(win.hwnd, &rc) == 0) return .{ .w = 0, .h = 0 };
    return .{ .w = rc.right - rc.left, .h = rc.bottom - rc.top };
}

fn applyTheme(hwnd: w.HWND) void {
    const key = w.utf16z("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize");
    const val = w.utf16z("AppsUseLightTheme");
    var data: u32 = 1;
    var size: u32 = 4;
    const rr = w.RegGetValueW(0x80000001, key, val, w.RRF_RT_REG_DWORD, null, &data, &size);
    const dark: u32 = if (rr == 0 and data == 0) 1 else 0;
    if (w.DwmSetWindowAttribute(hwnd, 20, &dark, 4) != 0) {
        _ = w.DwmSetWindowAttribute(hwnd, 19, &dark, 4);
    }
}

fn onCursorThunk(cur: r.Cursor, ctx: ?*anyopaque) void {
    const win: *Window = @ptrCast(@alignCast(ctx.?));
    win.cursor_kind.store(@intFromEnum(cur), .monotonic);
    if (win.has_hwnd.load(.acquire)) {
        _ = w.PostMessageW(win.hwnd, WM_CURSOR, 0, 0);
    }
}

fn onWakeThunk(ctx: ?*anyopaque) void {
    const win: *Window = @ptrCast(@alignCast(ctx.?));
    win.signal();
}

fn canPartialThunk(ctx: ?*anyopaque) bool {
    const win: *const Window = @ptrCast(@alignCast(ctx.?));
    if (win.gpu_active) return false;
    if (win.backend) |*be| return be.canPartial();
    return false;
}

fn renderLoop(win: *Window) void {
    var gpu_init = GpuInitState{ .a = win.a, .win = win };
    var gpu_init_thread: ?std.Thread = null;
    var gpu_attach_sent = false;
    var cpu_backend_active = false;
    defer {
        if (gpu_init_thread) |thread| {
            gpu_init.cancel.store(true, .release);
            gpu_init.attach.set();
            thread.join();
        }
        if (gpu_init.backend) |*be| be.deinit();
        gpu_init.backend = null;
        if (win.gpu_backend) |*be| be.deinit();
        win.gpu_backend = null;
        if (cpu_backend_active) {
            if (win.backend) |*b| b.deinit();
        }
        win.backend = null;
        win.render_done.store(true, .release);
        if (win.has_hwnd.load(.acquire)) _ = w.PostMessageW(win.hwnd, WM_RENDER_DONE, 0, 0);
    }

    var renderer = r.Renderer.init(win.a);
    defer renderer.deinit();
    win.renderer = &renderer;

    win.backend = cpubackend.Backend.init(win.a, win.hwnd) catch |e| {
        win.err = e;
        return;
    };
    cpu_backend_active = true;
    const be = &win.backend.?;
    // The device and shaders get ready while the CPU draws the first frames.
    devtrace.mark("empiezo a preparar DX11 en otro hilo.", .{});
    gpu_init_thread = std.Thread.spawn(.{}, GpuInitState.run, .{&gpu_init}) catch |err| blk: {
        gpu_init.failure = @errorName(err);
        gpu_init.ready.store(true, .release);
        break :blk null;
    };
    const info = be.info();
    renderer.be_info = .{ .api = info.api, .device = info.device };
    renderer.vsync_on = be.vsync();
    renderer.on_cursor = onCursorThunk;
    renderer.cursor_ctx = win;
    renderer.on_wake = onWakeThunk;
    renderer.wake_ctx = win;
    renderer.can_partial_fn = canPartialThunk;
    renderer.can_partial_ctx = win;

    var pacer = FramePacer.init();
    defer pacer.deinit();
    var refresh = RefreshRate{};

    var tmp_keys = std.ArrayListUnmanaged(Key){};
    defer tmp_keys.deinit(win.a);
    var tmp_inputs = std.ArrayListUnmanaged(InputEvent){};
    defer tmp_inputs.deinit(win.a);

    var cpu_frame_shown = false;
    var visible_cpu_frame = false;
    var gpu_init_handled = false;
    while (!win.quit.load(.monotonic)) {
        // Cap the frame rate with high-resolution waitable timer (120 FPS, 30 FPS
        // while another program has the foreground; vsync holds it to the monitor's
        // refresh below that, and while the window is moved or resized the cap is the
        // monitor's rate itself), then drain key/text input
        // right before painting for minimum input latency. A live resize that has
        // not been presented yet skips the cap: WM_SIZE is blocked until this size
        // reaches the screen.
        const size_now = clientSize(win);
        const size_pending = win.size_move.load(.monotonic) and size_now.w > 0 and size_now.h > 0 and !win.presentedMatches(size_now.w, size_now.h);
        if (!size_pending) pacer.wait(framePeriod(refresh.get(win.hwnd), win.size_move.load(.monotonic)));

        if (win.quit.load(.monotonic)) break;

        // Swap key and text input queues without per-frame heap allocations.
        tmp_keys.clearRetainingCapacity();
        tmp_inputs.clearRetainingCapacity();
        win.mutex.lock();
        std.mem.swap(std.ArrayListUnmanaged(Key), &win.keys, &tmp_keys);
        std.mem.swap(std.ArrayListUnmanaged(InputEvent), &win.inputs, &tmp_inputs);
        win.mutex.unlock();
        for (tmp_keys.items) |k| {
            if (win.on_key) |f| f(k, win.key_ctx);
        }
        for (tmp_inputs.items) |ev| {
            if (win.on_input) |f| f(ev, win.input_ctx);
        }

        if (cpu_frame_shown and !gpu_init_handled and gpu_init.ready.load(.acquire)) {
            if (gpu_init_thread) |thread| {
                thread.join();
                gpu_init_thread = null;
            }
            gpu_init_handled = true;
            renderer.backend_settled = true;
            if (gpu_init.backend) |backend| {
                win.gpu_backend = backend;
                gpu_init.backend = null;
                win.gpu_active = true;
                renderer.gpu_since_ns = w.clockNow();
                devtrace.mark("la app pasa a dibujar con DX11.", .{});
                win.gpu_backend.?.setVSync(be.vsync());
                const gpu_info = win.gpu_backend.?.info();
                renderer.be_info = .{ .api = gpu_info.api, .device = gpu_info.device, .driver = gpu_info.driver };
                renderer.vsync_on = win.gpu_backend.?.isVSync();
                renderer.resetAtlas();
                be.deinit();
                cpu_backend_active = false;
            } else {
                const cpu_info = be.info();
                renderer.be_info = .{ .api = cpu_info.api, .device = cpu_info.device, .driver = gpu_init.failure };
                devtrace.mark("DX11 no arrancó ({s}): sigo con la CPU.", .{gpu_init.failure});
            }
        }

        const inv = win.invalid.swap(false, .monotonic);
        if (inv) be.invalidate();
        var exposed_visible = false;
        if (takeExpose(win)) |rc| {
            be.addExpose(rc.left, rc.top, rc.right, rc.bottom);
            exposed_visible = win.visible.load(.acquire);
        }

        const drawn = if (win.gpu_active) blk: {
            break :blk frame(win, &renderer, be, &win.gpu_backend.?, inv) catch |gpu_err| {
                win.gpu_backend.?.deinit();
                win.gpu_backend = null;
                win.gpu_active = false;
                if (!cpu_backend_active) {
                    be.* = cpubackend.Backend.init(win.a, win.hwnd) catch |cpu_init_err| {
                        win.err = cpu_init_err;
                        return;
                    };
                    cpu_backend_active = true;
                }
                be.setVSync(renderer.vsync_on);
                be.invalidate();
                renderer.resetAtlas();
                const cpu_info = be.info();
                renderer.be_info = .{ .api = cpu_info.api, .device = cpu_info.device, .driver = @errorName(gpu_err) };
                break :blk frame(win, &renderer, be, null, inv) catch |cpu_err| {
                    win.err = cpu_err;
                    return;
                };
            };
        } else frame(win, &renderer, be, null, inv) catch |e| {
            win.err = e;
            return;
        };
        if (drawn) {
            if (renderer.first_present_ns == 0) {
                renderer.first_present_ns = w.clockNow();
                devtrace.mark("primer cuadro de la app en pantalla ({s}).", .{if (win.gpu_active) "GPU" else "CPU"});
            }
            if (!win.shown.swap(true, .acq_rel) and w.PostMessageW(win.hwnd, WM_SHOW_WINDOW, 0, 0) == 0) {
                // The window is gone (it is closing): stop drawing. Otherwise the post failed for
                // a moment (a full message queue): try again with the next frame.
                if (w.IsWindow(win.hwnd) == 0) break;
                win.shown.store(false, .release);
            }
            if (!win.gpu_active) {
                cpu_frame_shown = true;
                if (exposed_visible) visible_cpu_frame = true;
                if (visible_cpu_frame and !gpu_attach_sent) {
                    // Let the first exposed CPU frame reach the visible HWND before the swapchain.
                    gpu_attach_sent = true;
                    devtrace.mark("primer cuadro visible: DX11 ya puede crear la swapchain.", .{});
                    gpu_init.attach.set();
                }
            }
        } else if (inv) {
            win.invalid.store(true, .monotonic);
        }
        const size_after = clientSize(win);
        const still_pending = win.size_move.load(.monotonic) and size_after.w > 0 and size_after.h > 0 and !win.presentedMatches(size_after.w, size_after.h);
        if (still_pending) continue;
        if (drawn and renderer.want_redraw and !win.quit.load(.monotonic)) continue;
        win.waitWake();
    }
}

fn frame(win: *Window, renderer: *r.Renderer, cpu: *cpubackend.Backend, gpu: ?*d3d11.Backend, inv: bool) !bool {
    _ = inv;
    var rc: w.RECT = undefined;
    _ = w.GetClientRect(win.hwnd, &rc);
    const cw = rc.right - rc.left;
    const ch = rc.bottom - rc.top;
    if (cw <= 0 or ch <= 0) return false;

    const start = w.clockNow();
    renderer.frame_start = start;
    const ok = if (gpu) |be| try be.prepare(cw, ch) else try cpu.prepare(cw, ch);
    const swapchain_ns = w.clockNow() - start;
    if (!ok) return false;
    renderer.begin(cw, ch, @as(f32, @floatFromInt(windowDPI(win.hwnd))) / 96);

    win.mutex.lock();
    const m = win.mouse;
    win.mouse.wheel = 0;
    win.mutex.unlock();
    renderer.mouse = .{ .x = m.x, .y = m.y, .inside = m.inside, .down = m.down, .shift = m.shift, .wheel = m.wheel };
    renderer.win = .{
        .size_move = win.size_move.load(.monotonic),
        .win_x = win.win_x.load(.monotonic),
        .win_y = win.win_y.load(.monotonic),
        .moves = win.moves.swap(0, .monotonic),
        .resizes = win.resizes.swap(0, .monotonic),
    };

    renderer.clearColor(win.window_color);
    renderer.gpu_active = win.gpu_active;
    win.paint(renderer, win.ctx);

    if (renderer.win.size_move) {
        const now_size = clientSize(win);
        if (now_size.w != cw or now_size.h != ch) return false;
    }

    const counts = renderer.getCounts();
    const submit_start = w.clockNow();
    renderer.wait_ns = 0;
    if (win.release_launcher) |release| {
        // The launcher draws its spinner into this window until now.
        win.release_launcher = null;
        release();
    }
    if (gpu) |be| {
        try be.present(renderer);
    } else {
        try cpu.present(renderer);
    }
    win.notePresented(cw, ch);
    const submit_ns = w.clockNow() - submit_start;
    renderer.stats = .{
        .start_ns = start,
        .quads = counts.quads,
        .uploads = counts.uploads,
        .damaged_px = renderer.damaged_px,
        .swapchain_ns = swapchain_ns,
        .submit_ns = submit_ns,
        .wait_ns = renderer.wait_ns,
        .surfaces = if (gpu) |be| be.surfaces() else cpu.surfaces(),
        .size_move = renderer.win.size_move,
    };
    return true;
}
