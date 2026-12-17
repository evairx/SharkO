const w = @import("win32");
const opts = @import("launcher_options");

pub fn windowDpi(h: w.HWND) u32 {
    const d = w.GetDpiForWindow(h);
    return if (d != 0) d else 96;
}

pub const OuterSize = struct { w: i32, h: i32 };

pub fn outerSize(dpi: u32) OuterSize {
    const d: i32 = @intCast(dpi);
    var rc = w.RECT{ .left = 0, .top = 0, .right = @divTrunc(opts.window_width * d, 96), .bottom = @divTrunc(opts.window_height * d, 96) };
    _ = w.AdjustWindowRectEx(&rc, w.WS_OVERLAPPEDWINDOW, 0, 0);
    return .{ .w = rc.right - rc.left, .h = rc.bottom - rc.top };
}

pub fn fitToWorkArea(h: w.HWND, os: OuterSize) void {
    const mon = w.MonitorFromWindow(h, w.MONITOR_DEFAULTTONEAREST) orelse return;
    var mi = w.MONITORINFO{};
    if (w.GetMonitorInfoW(mon, &mi) == 0) return;
    const wa = mi.rcWork;
    const aw = wa.right - wa.left;
    const ah = wa.bottom - wa.top;
    if (os.w <= aw and os.h <= ah) return;
    const nw = @min(os.w, aw);
    const nh = @min(os.h, ah);
    _ = w.SetWindowPos(h, null, wa.left + @divTrunc(aw - nw, 2), wa.top + @divTrunc(ah - nh, 2), nw, nh, w.SWP_NOZORDER | w.SWP_NOACTIVATE);
}

pub fn applyTheme(h: w.HWND) void {
    const key = w.utf16z("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize");
    const val = w.utf16z("AppsUseLightTheme");
    var data: u32 = 1;
    var size: u32 = 4;
    const rr = w.RegGetValueW(0x80000001, key, val, w.RRF_RT_REG_DWORD, null, &data, &size);
    const dark: u32 = if (rr == 0 and data == 0) 1 else 0;
    if (w.DwmSetWindowAttribute(h, 20, &dark, 4) != 0) {
        _ = w.DwmSetWindowAttribute(h, 19, &dark, 4);
    }
}
