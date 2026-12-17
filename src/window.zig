const std = @import("std");
const w = @import("win32.zig");
const r = @import("renderer.zig");
const devtrace = @import("devtrace.zig");
const cpubackend = @import("cpubackend.zig");
const d3d11 = @import("d3d11_backend.zig");
const shark_outline = @import("shark_outline.zig");
const wndproc = @import("window/wndproc.zig");
const pacing = @import("window/pacing.zig");
const render_loop = @import("window/render_loop.zig");
const gpu_prewarm = @import("window/gpu_prewarm.zig");

pub const prewarmGpu = gpu_prewarm.start;
pub const takePrewarmedGpu = gpu_prewarm.take;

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
    ends_process: bool = false,
    maximized: bool = false,
};

pub const Launcher = struct {
    hwnd: ?w.HWND = null,
    release: ?*const fn () callconv(.c) void = null,
    sea_sharks: ?*const fn (out: [*]shark_outline.Snapshot, max: u32) callconv(.c) u32 = null,
};
pub var launcher: Launcher = .{};
pub var from_launcher = false;
pub var app_version: ?[]const u8 = null;

pub fn launchedFromSplash() bool {
    return from_launcher;
}

const wndProc = wndproc.wndProc;
const resize_present_timeout_ns = pacing.resize_present_timeout_ns;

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
    maximized: bool = false,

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

    adopted: bool = false,
    cloaked: bool = false,
    release_launcher: ?*const fn () callconv(.c) void = null,

    render_thread: ?std.Thread = null,
    render_done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    err: ?anyerror = null,

    window_color: r.Color = r.window_background,

    pub fn signal(self: *Window) void {
        self.wake_mutex.lock();
        self.wake_pending = true;
        self.wake_cond.signal();
        self.wake_mutex.unlock();
    }

    pub fn waitWake(self: *Window) void {
        self.wake_mutex.lock();
        while (!self.wake_pending and !self.quit.load(.monotonic)) {
            self.wake_cond.wait(&self.wake_mutex);
        }
        self.wake_pending = false;
        self.wake_mutex.unlock();
    }

    pub fn notePresented(self: *Window, width: i32, height: i32) void {
        self.presented_w.store(width, .release);
        self.presented_h.store(height, .release);
        if (self.present_event) |ev| _ = w.SetEvent(ev);
    }

    pub fn presentedMatches(self: *const Window, width: i32, height: i32) bool {
        return self.presented_w.load(.acquire) == width and self.presented_h.load(.acquire) == height;
    }

    pub fn waitPresented(self: *Window, width: i32, height: i32) void {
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

    pub fn setMouse(self: *Window, x: f32, y: f32, inside: bool) void {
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

const renderLoop = render_loop.renderLoop;
var class_mutex: std.Thread.Mutex = .{};
var class_users: usize = 0;

fn releaseWindowClass(class_name: [*:0]const u16, hinst: ?w.HINSTANCE) void {
    class_mutex.lock();
    defer class_mutex.unlock();
    class_users -= 1;
    if (class_users == 0) _ = w.UnregisterClassW(class_name, hinst);
}

pub fn windowDPI(hwnd: w.HWND) u32 {
    const d = w.GetDpiForWindow(hwnd);
    return if (d != 0) d else 96;
}

const OuterSize = struct { w: i32, h: i32 };

fn outerSize(cw: i32, ch: i32, dpi: u32) OuterSize {
    var rc = w.RECT{ .left = 0, .top = 0, .right = @intCast(@divTrunc(cw * @as(i32, @intCast(dpi)), 96)), .bottom = @intCast(@divTrunc(ch * @as(i32, @intCast(dpi)), 96)) };
    _ = w.AdjustWindowRectEx(&rc, w.WS_OVERLAPPEDWINDOW, 0, 0);
    return .{ .w = rc.right - rc.left, .h = rc.bottom - rc.top };
}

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

const exit_grace_ms = 3000;

pub fn armExitWatchdog() void {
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
        .maximized = opts.maximized,
    };
    wndproc.cur_win = &win;
    win.present_event = w.CreateEventW(null, 0, 0, null);
    defer {
        if (win.present_event) |ev| _ = w.CloseHandle(ev);
        win.keys.deinit(a);
        win.inputs.deinit(a);
        wndproc.cur_win = null;
    }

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
        win.hwnd = hwnd;
        win.adopted = true;
        win.release_launcher = launcher.release;
        launcher.release = null;
        win.has_hwnd.store(true, .release);
        _ = w.SetWindowLongPtrW(hwnd, w.GWLP_WNDPROC, @bitCast(@intFromPtr(&wndProc)));
        _ = w.SetWindowTextW(hwnd, title_z);
        applyTheme(hwnd);
        if (opts.maximized and w.IsZoomed(hwnd) == 0) _ = w.ShowWindow(hwnd, w.SW_MAXIMIZE);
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
        const style = w.WS_OVERLAPPEDWINDOW | (if (opts.maximized) w.WS_MAXIMIZE else 0);
        const hwnd = w.CreateWindowExW(0, class_name, title_z, style, w.CW_USEDEFAULT, w.CW_USEDEFAULT, os.w, os.h, null, null, hinst, null) orelse return error.CreateWindow;
        win.hwnd = hwnd;
        win.has_hwnd.store(true, .release);
        applyTheme(hwnd);
        if (win.on_created) |f| f(hwnd, win.created_ctx);

        if (!opts.maximized) {
            if (windowDPI(hwnd) != dpi) {
                const os2 = outerSize(opts.width, opts.height, windowDPI(hwnd));
                _ = w.SetWindowPos(hwnd, null, 0, 0, os2.w, os2.h, w.SWP_NOMOVE | w.SWP_NOZORDER | w.SWP_NOACTIVATE);
            }
            fitToWorkArea(hwnd, outerSize(opts.width, opts.height, windowDPI(hwnd)));
        }
        w.cloakWindow(hwnd, true);
        win.cloaked = true;
        _ = w.ShowWindow(hwnd, if (opts.maximized) w.SW_SHOWMAXIMIZED else w.SW_SHOW);
        if (opts.maximized and w.IsZoomed(hwnd) == 0) _ = w.ShowWindow(hwnd, w.SW_MAXIMIZE);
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

pub fn setLiveResize(hwnd: w.HWND, active: bool) void {
    const disable: i32 = if (active) 1 else 0;
    _ = w.DwmSetWindowAttribute(hwnd, 3, &disable, @sizeOf(i32));
}

pub fn clientSize(win: *const Window) struct { w: i32, h: i32 } {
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
