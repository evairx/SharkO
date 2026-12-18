const std = @import("std");
const w = @import("win32");
const opts = @import("launcher_options");
const ocean = @import("ocean_backdrop");
const console = @import("console.zig");
const sea = @import("sea.zig");
const sharks = @import("sharks.zig");
const abi = @import("abi.zig");
const shark_outline = @import("shark_outline");
const splash_label = @import("splash_label.zig");
const splash_window = @import("splash_window.zig");
const splash_draw = @import("splash_draw.zig");
const splash_bar = @import("splash_bar.zig");

pub const WM_START = w.WM_APP + 1;
pub const WM_RESTART = w.WM_APP + 2;

pub const Mode = enum(u8) {
    updating,
    loading,
    offline,
    restart,
};
const max_fps: u32 = 120;
const cost_report_after: u32 = 180;
const drawFrame = splash_draw.drawFrame;
const layoutLoader = splash_draw.layoutLoader;
const blobs = @import("launcher_blobs");
const blob = @import("blob.zig");
const Label = splash_label.Label;
const Mask = splash_label.Mask;
const Placed = splash_label.Placed;
const Box = splash_label.Box;
const unpackLabel = splash_label.unpackLabel;

pub var label: Label = undefined;
pub var offline_label: Label = .{ .width = 0, .ascent = 0, .line_h = 0 };
pub var restart_label: Label = .{ .width = 0, .ascent = 0, .line_h = 0 };
pub var button_label: Label = .{ .width = 0, .ascent = 0, .line_h = 0 };
var mode = std.atomic.Value(u8).init(@intFromEnum(Mode.updating));

pub var text2: Placed = .{};
pub var button_text: Placed = .{};
pub var button_box: Box = .{};

var hwnd: ?w.HWND = null;
var lock: std.Thread.Mutex = .{};
var spinning = std.atomic.Value(bool).init(false);
var spin_thread: ?w.HANDLE = null;
var mem_dc: ?w.HDC = null;
var dib: ?w.HBITMAP = null;
var old_bmp: ?w.HGDIOBJ = null;

pub var frame: []u32 = &.{};
pub var backdrop: []u32 = &.{};
pub var width: i32 = 0;
pub var height: i32 = 0;
pub var scale: f32 = 1;
pub var spin_box: Box = .{};
pub var spin_left: f32 = 0;
pub var spin_top: f32 = 0;
pub var label_mask: ?*const Mask = null;
pub var label_x: i32 = 0;
pub var label_y: i32 = 0;
var opened_at: i64 = 0;
pub const label_fade_ns: i64 = 280 * std.time.ns_per_ms;
pub var label_on = std.atomic.Value(bool).init(true);
pub var label_since = std.atomic.Value(i64).init(0);

pub fn open() ?w.HWND {
    label = unpackLabel(blobs.loader_text);
    offline_label = unpackLabel(blobs.offline_text);
    restart_label = unpackLabel(blobs.restart_text);
    button_label = unpackLabel(blobs.button_text);
    const t0 = w.clockNow();
    opened_at = t0;
    if (!create()) return null;
    console.print("[launcher] Ventana \"{s}\" abierta: primer cuadro dibujado por CPU en {d} ms ({d}x{d} px, escala {d}%).", .{ opts.window_title, @divTrunc(w.clockNow() - t0, std.time.ns_per_ms), width, height, @as(i32, @intFromFloat(@round(scale * 100))) });
    spinning.store(true, .release);
    spin_thread = w.CreateThread(null, 0, spinMain, null, 0, null);
    if (spin_thread == null) {
        spinning.store(false, .release);
        console.print("[launcher] ERROR: no pude crear el hilo de la animación (código {d}); queda quieta.", .{w.GetLastError()});
    }
    return hwnd;
}

pub fn release() callconv(.c) void {
    spinning.store(false, .release);
    if (spin_thread) |t| {
        _ = w.WaitForSingleObject(t, w.INFINITE);
        _ = w.CloseHandle(t);
        spin_thread = null;
    }
    lock.lock();
    freeBuffers();
    lock.unlock();
    console.print("[launcher] La app dibuja ahora en la misma ventana.", .{});
}

pub fn setMode(m: Mode) void {
    lock.lock();
    const changed = mode.swap(@intFromEnum(m), .acq_rel) != @intFromEnum(m);
    const on = m == .updating;
    if (label_on.swap(on, .acq_rel) != on) {
        const now = w.clockNow();
        const faded = now - label_since.load(.acquire) >= label_fade_ns;
        label_since.store(if (frame.len == 0) now - label_fade_ns else if (faded) now else now - (label_fade_ns - (now - label_since.load(.acquire))), .release);
    }
    if (changed and frame.len != 0) {
        layoutLoader();
        drawFrame();
    }
    lock.unlock();
    if (!changed) return;
    const h = hwnd orelse return;
    _ = w.InvalidateRect(h, null, 0);
}

pub fn currentMode() Mode {
    return @enumFromInt(mode.load(.acquire));
}

fn create() bool {
    const hinst = w.GetModuleHandleW(null);
    const class_name = w.utf16z("appLauncherWindow");
    const wc = w.WNDCLASSEXW{
        .cbSize = @sizeOf(w.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = wndProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinst,
        .hIcon = null,
        .hCursor = w.LoadCursorW(null, w.IDC_ARROW),
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = class_name,
        .hIconSm = null,
    };
    if (w.RegisterClassExW(&wc) == 0) {
        console.print("[launcher] ERROR: no pude registrar la clase de la ventana (código {d}).", .{w.GetLastError()});
        return false;
    }
    const title = comptime std.unicode.utf8ToUtf16LeStringLiteral(opts.window_title);
    const dpi = w.GetDpiForSystem();
    const os = outerSize(dpi);
    const h = w.CreateWindowExW(0, class_name, title, w.WS_OVERLAPPEDWINDOW, w.CW_USEDEFAULT, w.CW_USEDEFAULT, os.w, os.h, null, null, hinst, null) orelse {
        console.print("[launcher] ERROR: no pude crear la ventana (código {d}).", .{w.GetLastError()});
        return false;
    };
    hwnd = h;
    applyTheme(h);
    const wdpi = windowDpi(h);
    if (wdpi != dpi) {
        const os2 = outerSize(wdpi);
        _ = w.SetWindowPos(h, null, 0, 0, os2.w, os2.h, w.SWP_NOMOVE | w.SWP_NOZORDER | w.SWP_NOACTIVATE);
    }
    fitToWorkArea(h, outerSize(wdpi));
    w.cloakWindow(h, true);
    _ = w.ShowWindow(h, w.SW_SHOWMAXIMIZED);
    if (w.IsZoomed(h) == 0) _ = w.ShowWindow(h, w.SW_MAXIMIZE);
    lock.lock();
    const built = mem_dc != null or rebuild(h);
    lock.unlock();
    if (!built) {
        console.print("[launcher] ERROR: no pude crear la imagen de la ventana.", .{});
        _ = w.DestroyWindow(h);
        hwnd = null;
        return false;
    }
    _ = w.UpdateWindow(h);
    w.cloakWindow(h, false);
    return true;
}

fn wndProc(h: w.HWND, msg: u32, wparam: w.WPARAM, lparam: w.LPARAM) callconv(.winapi) w.LRESULT {
    switch (msg) {
        w.WM_ERASEBKGND => return 1,
        0x0083 => if (splash_bar.ncCalcSize(h, wparam, lparam)) |res| return res,
        w.WM_NCHITTEST => if (splash_bar.ncHitTest(h, lparam)) |res| return res,
        w.WM_MOUSEMOVE => {
            splash_bar.mouseMove(h, w.loword(lparam), w.hiword(lparam));
            return 0;
        },
        w.WM_MOUSELEAVE => {
            splash_bar.mouseLeave();
            return 0;
        },
        w.WM_PAINT => {
            var ps: w.PAINTSTRUCT = undefined;
            const dc = w.BeginPaint(h, &ps) orelse return 0;
            lock.lock();
            if (mem_dc) |src| {
                const rc = ps.rcPaint;
                _ = w.BitBlt(dc, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, src, rc.left, rc.top, w.SRCCOPY);
            }
            lock.unlock();
            _ = w.EndPaint(h, &ps);
            return 0;
        },
        w.WM_SIZE => {
            if (wparam != 1 and w.loword(lparam) > 0 and w.hiword(lparam) > 0) {
                lock.lock();
                const ok = rebuild(h);
                lock.unlock();
                if (ok) _ = w.InvalidateRect(h, null, 0);
            }
            return 0;
        },
        w.WM_DPICHANGED => {
            const rc: *const w.RECT = @ptrFromInt(@as(usize, @bitCast(@as(isize, lparam))));
            console.print("[launcher] La ventana pasó a {d} ppp.", .{w.hiword(@bitCast(wparam))});
            _ = w.SetWindowPos(h, null, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, w.SWP_NOZORDER | w.SWP_NOACTIVATE);
            return 0;
        },
        WM_START => return 0,
        w.WM_LBUTTONUP => {
            if (splash_bar.click(h, w.loword(lparam), w.hiword(lparam))) return 0;
            if (currentMode() == .restart) {
                const x = w.loword(lparam);
                const y = w.hiword(lparam);
                const b = button_box;
                if (x >= b.x0 and x < b.x1 and y >= b.y0 and y < b.y1) _ = w.PostMessageW(h, WM_RESTART, 0, 0);
            }
            return 0;
        },
        w.WM_KEYDOWN => {
            if (wparam == 0x0D and currentMode() == .restart) _ = w.PostMessageW(h, WM_RESTART, 0, 0);
            return 0;
        },
        WM_RESTART => return 0,
        w.WM_CLOSE => {
            console.exitNow(0, "cerraste la ventana antes de que abriera la app");
        },
        else => {},
    }
    return w.DefWindowProcW(h, msg, wparam, lparam);
}

comptime {
    const A = abi.SeaShark;
    const B = shark_outline.Snapshot;
    if (@sizeOf(A) != @sizeOf(B)) @compileError("SeaShark and Snapshot differ in size");
    for (@typeInfo(A).@"struct".fields) |f| {
        if (@offsetOf(A, f.name) != @offsetOf(B, f.name)) @compileError("SeaShark and Snapshot differ at " ++ f.name);
    }
}

pub fn secondsAt(now: i64) f32 {
    return @floatCast(@as(f64, @floatFromInt(now - opened_at)) / std.time.ns_per_s);
}

pub fn seaSharks(out: [*]abi.SeaShark, max: u32) callconv(.c) u32 {
    const dst: [*]shark_outline.Snapshot = @ptrCast(out);
    return sharks.snapshot(secondsAt(w.clockNow()), @floatFromInt(@atomicLoad(i32, &width, .monotonic)), @floatFromInt(@atomicLoad(i32, &height, .monotonic)), dst[0..max]);
}

fn spinMain(_: ?*anyopaque) callconv(.winapi) u32 {
    const h = hwnd orelse return 1;
    const timer = w.CreateWaitableTimerExW(null, null, w.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, w.TIMER_ALL_ACCESS);
    defer if (timer) |t| {
        _ = w.CloseHandle(t);
    };
    var hz = @min(w.monitorRefreshHz(h), max_fps);
    var hz_read_at = w.clockNow();
    var frame_ns: i64 = @divTrunc(std.time.ns_per_s, @as(i64, hz));
    var frames: u32 = 0;
    var cost_ns: i64 = 0;
    var next = w.clockNow();
    while (spinning.load(.acquire)) {
        if (w.IsIconic(h) == 0) {
            lock.lock();
            if (frame.len != 0) {
                const t0 = w.clockNow();
                drawFrame();
                if (w.GetDC(h)) |dc| {
                    _ = w.BitBlt(dc, 0, 0, width, height, mem_dc.?, 0, 0, w.SRCCOPY);
                    _ = w.ReleaseDC(h, dc);
                }
                if (frames < cost_report_after) {
                    cost_ns += w.clockNow() - t0;
                    frames += 1;
                    if (frames == cost_report_after) {
                        const us: u64 = @intCast(@max(0, @divTrunc(cost_ns, cost_report_after * std.time.ns_per_us)));
                        console.print("[launcher] Primer cuadro animado por CPU: {d}.{d:0>2} ms por cuadro ({d}x{d} px), a {d} Hz.", .{ us / 1000, (us % 1000) / 10, width, height, hz });
                    }
                }
            }
            lock.unlock();
        }
        const now0 = w.clockNow();
        if (now0 - hz_read_at >= std.time.ns_per_s) {
            hz_read_at = now0;
            const hz2 = @min(w.monitorRefreshHz(h), max_fps);
            if (hz2 != hz) {
                hz = hz2;
                frame_ns = @divTrunc(std.time.ns_per_s, @as(i64, hz));
                console.print("[launcher] La ventana está ahora en una pantalla de {d} Hz.", .{hz});
            }
        }
        next += frame_ns;
        const now = w.clockNow();
        if (next <= now) next = now + frame_ns;
        sleepNs(timer, next - now);
    }
    return 0;
}

fn sleepNs(timer: ?w.HANDLE, d: i64) void {
    if (timer) |t| {
        var due: i64 = -@divTrunc(d, 100);
        if (due == 0) due = -1;
        if (w.SetWaitableTimer(t, &due, 0, null, null, 0) != 0) {
            _ = w.WaitForSingleObject(t, w.INFINITE);
            return;
        }
    }
    w.Sleep(@intCast(@max(1, @divTrunc(d, std.time.ns_per_ms))));
}

fn rebuild(h: w.HWND) bool {
    var rc: w.RECT = undefined;
    if (w.GetClientRect(h, &rc) == 0) return false;
    const cw = rc.right - rc.left;
    const ch = rc.bottom - rc.top;
    if (cw <= 0 or ch <= 0) return false;
    scale = @as(f32, @floatFromInt(windowDpi(h))) / 96.0;

    if (cw != width or ch != height or mem_dc == null) {
        freeBuffers();
        const bmi = w.BITMAPINFO{
            .bmiHeader = .{
                .biSize = @sizeOf(w.BITMAPINFOHEADER),
                .biWidth = cw,
                .biHeight = -ch,
                .biPlanes = 1,
                .biBitCount = 32,
                .biCompression = 0,
                .biSizeImage = 0,
                .biXPelsPerMeter = 0,
                .biYPelsPerMeter = 0,
                .biClrUsed = 0,
                .biClrImportant = 0,
            },
            .bmiColors = .{0},
        };
        const dc = w.CreateCompatibleDC(null) orelse return false;
        var bits: ?*anyopaque = null;
        const bmp = w.CreateDIBSection(dc, &bmi, w.DIB_RGB_COLORS, &bits, null, 0) orelse {
            _ = w.DeleteDC(dc);
            return false;
        };
        const n: usize = @intCast(cw * ch);
        backdrop = w.heap_allocator.alloc(u32, n) catch {
            _ = w.DeleteObject(bmp);
            _ = w.DeleteDC(dc);
            return false;
        };
        mem_dc = dc;
        dib = bmp;
        old_bmp = w.SelectObject(dc, bmp);
        frame = @as([*]u32, @ptrCast(@alignCast(bits.?)))[0..n];
        width = cw;
        height = ch;
    }

    ocean.paint(backdrop, width, 0, 0, @floatFromInt(width), @floatFromInt(height), 0, 0, width, height);
    layoutLoader();
    drawFrame();
    return true;
}

fn freeBuffers() void {
    if (mem_dc) |dc| {
        if (old_bmp) |o| _ = w.SelectObject(dc, o);
        if (dib) |b| _ = w.DeleteObject(b);
        _ = w.DeleteDC(dc);
    }
    if (backdrop.len != 0) w.heap_allocator.free(backdrop);
    mem_dc = null;
    dib = null;
    old_bmp = null;
    frame = &.{};
    backdrop = &.{};
    width = 0;
    height = 0;
}

const windowDpi = splash_window.windowDpi;
const outerSize = splash_window.outerSize;
const fitToWorkArea = splash_window.fitToWorkArea;
const applyTheme = splash_window.applyTheme;
