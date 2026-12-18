const std = @import("std");
const w = @import("../win32.zig");
const devtrace = @import("../devtrace.zig");

pub const WM_FRAME: u32 = 0x8000 + 0x104;
pub const WM_NCCALCSIZE: u32 = 0x0083;
pub const WM_NCHITTEST: u32 = 0x0084;

const HTCLIENT: w.LRESULT = 1;
pub const HTCAPTION: w.LRESULT = 2;

const SWP_FRAMECHANGED: u32 = 0x0020;
const SWP_NOOWNERZORDER: u32 = 0x0200;
const SW_MINIMIZE: i32 = 6;
const SW_RESTORE: i32 = 9;

extern "user32" fn ScreenToClient(w.HWND, *w.POINT) callconv(.winapi) i32;
extern "user32" fn GetCursorPos(*w.POINT) callconv(.winapi) i32;

const NCCALCSIZE_PARAMS = extern struct {
    rgrc: [3]w.RECT,
    lppos: ?*anyopaque,
};

pub const Command = enum(usize) {
    close = 1,
    minimize = 2,
    toggle_maximize = 3,
};

var target = std.atomic.Value(usize).init(0);
var strip_dip = std.atomic.Value(u32).init(0);
var plain = std.atomic.Value(bool).init(false);
var own_bar = false;

/// Runs on the window thread. From here on the app draws its own title bar,
/// so the window shows no system title bar at any point.
pub fn attach(hwnd: w.HWND) void {
    target.store(@intFromPtr(hwnd), .release);
    if (own_bar) return;
    own_bar = true;
    refreshFrame(hwnd);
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

pub fn command(wparam: w.WPARAM) ?Command {
    return std.meta.intToEnum(Command, wparam) catch null;
}

pub fn apply(hwnd: w.HWND, cmd: Command) void {
    switch (cmd) {
        .close => {},
        .minimize => _ = w.ShowWindow(hwnd, SW_MINIMIZE),
        .toggle_maximize => toggleMaximize(hwnd),
    }
}

pub fn ncCalcSize(hwnd: w.HWND, wparam: w.WPARAM, lparam: w.LPARAM) ?w.LRESULT {
    if (!own_bar or wparam == 0) return null;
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
    if (plain.load(.acquire)) {
        const dpi = w.GetDpiForWindow(hwnd);
        const strip: i32 = @intCast((strip_dip.load(.acquire) * (if (dpi == 0) 96 else dpi)) / 96);
        if (pt.y < rc.top + strip) return HTCAPTION;
    }
    return HTCLIENT;
}

/// Like Windows' own maximize button: maximized fills the work area, so the
/// taskbar stays; restored is the smaller normal window.
fn toggleMaximize(hwnd: w.HWND) void {
    if (w.IsZoomed(hwnd) != 0) {
        _ = w.ShowWindow(hwnd, SW_RESTORE);
        devtrace.mark("ventana restaurada a su tamaño normal.", .{});
    } else {
        _ = w.ShowWindow(hwnd, w.SW_MAXIMIZE);
        devtrace.mark("ventana maximizada: la barra de tareas sigue a la vista.", .{});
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
