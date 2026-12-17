const std = @import("std");
const w = @import("../win32.zig");
const devtrace = @import("../devtrace.zig");

pub const WM_FRAME: u32 = 0x8000 + 0x104;
pub const WM_NCCALCSIZE: u32 = 0x0083;
pub const WM_NCHITTEST: u32 = 0x0084;

const HTCLIENT: w.LRESULT = 1;
pub const HTCAPTION: w.LRESULT = 2;

const GWL_STYLE: i32 = -16;
const WS_MAXIMIZE: u32 = 0x01000000;
const SWP_FRAMECHANGED: u32 = 0x0020;
const SWP_NOOWNERZORDER: u32 = 0x0200;
const SW_MINIMIZE: i32 = 6;

extern "user32" fn ScreenToClient(w.HWND, *w.POINT) callconv(.winapi) i32;
extern "user32" fn GetCursorPos(*w.POINT) callconv(.winapi) i32;

const NCCALCSIZE_PARAMS = extern struct {
    rgrc: [3]w.RECT,
    lppos: ?*anyopaque,
};

pub const Command = enum(usize) {
    close = 1,
    minimize = 2,
    toggle_fullscreen = 3,
    own_title_bar = 4,
};

var target = std.atomic.Value(usize).init(0);
var fullscreen_now = std.atomic.Value(bool).init(false);
var strip_dip = std.atomic.Value(u32).init(0);
var plain = std.atomic.Value(bool).init(false);
var own_bar = false;
var fullscreen = false;
var saved: w.WINDOWPLACEMENT = .{};

pub fn attach(hwnd: w.HWND) void {
    target.store(@intFromPtr(hwnd), .release);
}

pub fn detach() void {
    target.store(0, .release);
}

pub fn request(cmd: Command) void {
    const raw = target.load(.acquire);
    if (raw == 0) return;
    const hwnd: w.HWND = @ptrFromInt(raw);
    _ = w.PostMessageW(hwnd, WM_FRAME, @intFromEnum(cmd), 0);
}

pub fn setDragStrip(dip: u32) void {
    strip_dip.store(dip, .release);
}

pub fn setPlain(v: bool) void {
    plain.store(v, .release);
}

pub fn isFullscreen() bool {
    return fullscreen_now.load(.acquire);
}

pub fn command(wparam: w.WPARAM) ?Command {
    return std.meta.intToEnum(Command, wparam) catch null;
}

pub fn apply(hwnd: w.HWND, cmd: Command) void {
    switch (cmd) {
        .close => {},
        .minimize => _ = w.ShowWindow(hwnd, SW_MINIMIZE),
        .toggle_fullscreen => toggleFullscreen(hwnd),
        .own_title_bar => {
            if (own_bar) return;
            own_bar = true;
            devtrace.mark("la app dibuja su propia barra de título.", .{});
            refreshFrame(hwnd);
        },
    }
}

pub fn ncCalcSize(hwnd: w.HWND, wparam: w.WPARAM, lparam: w.LPARAM) ?w.LRESULT {
    if (!own_bar or wparam == 0) return null;
    if (fullscreen) return 0;
    const params: *NCCALCSIZE_PARAMS = @ptrFromInt(@as(usize, @bitCast(lparam)));
    if (w.IsZoomed(hwnd) != 0) {
        const mi = monitorOf(hwnd) orelse return null;
        params.rgrc[0] = mi.rcWork;
        return 0;
    }
    const top = params.rgrc[0].top;
    _ = w.DefWindowProcW(hwnd, WM_NCCALCSIZE, wparam, lparam);
    params.rgrc[0].top = top;
    return 0;
}

pub fn clientPoint(hwnd: w.HWND, lparam: w.LPARAM) ?w.POINT {
    const raw: usize = @bitCast(lparam);
    var pt = w.POINT{
        .x = @as(i16, @bitCast(@as(u16, @truncate(raw)))),
        .y = @as(i16, @bitCast(@as(u16, @truncate(raw >> 16)))),
    };
    if (ScreenToClient(hwnd, &pt) == 0) return null;
    return pt;
}

/// When the cursor moves from the client area onto our own drag strip, Windows
/// sends WM_MOUSELEAVE although the cursor is still over the window. Returns
/// the cursor's client point in that case so the app keeps tracking it.
pub fn cursorOnOwnBar(hwnd: w.HWND) ?w.POINT {
    if (!own_bar) return null;
    var pt: w.POINT = undefined;
    if (GetCursorPos(&pt) == 0) return null;
    if (ScreenToClient(hwnd, &pt) == 0) return null;
    var rc: w.RECT = undefined;
    if (w.GetClientRect(hwnd, &rc) == 0) return null;
    if (pt.x < rc.left or pt.x >= rc.right or pt.y < rc.top or pt.y >= rc.bottom) return null;
    return pt;
}

pub fn ncHitTest(hwnd: w.HWND, lparam: w.LPARAM) ?w.LRESULT {
    if (!own_bar) return null;
    const pt = clientPoint(hwnd, lparam) orelse return null;
    var rc: w.RECT = undefined;
    if (w.GetClientRect(hwnd, &rc) == 0) return null;
    if (pt.x < rc.left or pt.x >= rc.right or pt.y < rc.top or pt.y >= rc.bottom) return null;
    if (!fullscreen and plain.load(.acquire)) {
        const dpi = w.GetDpiForWindow(hwnd);
        const strip: i32 = @intCast((strip_dip.load(.acquire) * (if (dpi == 0) 96 else dpi)) / 96);
        if (pt.y < rc.top + strip) return HTCAPTION;
    }
    return HTCLIENT;
}

fn toggleFullscreen(hwnd: w.HWND) void {
    const style: u32 = @truncate(@as(usize, @bitCast(w.GetWindowLongPtrW(hwnd, GWL_STYLE))));
    if (!fullscreen) {
        saved = .{};
        if (w.GetWindowPlacement(hwnd, &saved) == 0) return;
        const mi = monitorOf(hwnd) orelse return;
        const rc = mi.rcMonitor;
        fullscreen = true;
        fullscreen_now.store(true, .release);
        _ = w.SetWindowLongPtrW(hwnd, GWL_STYLE, @bitCast(@as(usize, style & ~(w.WS_OVERLAPPEDWINDOW | WS_MAXIMIZE))));
        _ = w.SetWindowPos(hwnd, null, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
        devtrace.mark("pantalla completa: {d}x{d}.", .{ rc.right - rc.left, rc.bottom - rc.top });
    } else {
        fullscreen = false;
        fullscreen_now.store(false, .release);
        _ = w.SetWindowLongPtrW(hwnd, GWL_STYLE, @bitCast(@as(usize, style | w.WS_OVERLAPPEDWINDOW)));
        _ = w.SetWindowPlacement(hwnd, &saved);
        refreshFrame(hwnd);
        devtrace.mark("pantalla completa terminada: vuelve a la ventana maximizada.", .{});
    }
}

fn refreshFrame(hwnd: w.HWND) void {
    _ = w.SetWindowPos(hwnd, null, 0, 0, 0, 0, w.SWP_NOMOVE | w.SWP_NOSIZE | w.SWP_NOZORDER | w.SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
}

fn monitorOf(hwnd: w.HWND) ?w.MONITORINFO {
    const mon = w.MonitorFromWindow(hwnd, w.MONITOR_DEFAULTTONEAREST) orelse return null;
    var mi = w.MONITORINFO{};
    if (w.GetMonitorInfoW(mon, &mi) == 0) return null;
    return mi;
}
