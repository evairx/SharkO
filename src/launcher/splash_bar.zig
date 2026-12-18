const std = @import("std");
const w = @import("win32");
const splash = @import("splash.zig");
const splash_draw = @import("splash_draw.zig");

const WM_NCCALCSIZE: u32 = 0x0083;
const HTCLIENT: w.LRESULT = 1;
const HTCAPTION: w.LRESULT = 2;
const SW_MINIMIZE: i32 = 6;
const SW_RESTORE: i32 = 9;

const strip_h: f32 = 56;
const bar_top: f32 = 12;
const bar_right: f32 = 8;
const pad: f32 = 3;
const gap: f32 = 2;
const button: f32 = 32;
const icon: f32 = 17;
const count = 3;
const pill_w: f32 = pad * 2 + button * count + gap * (count - 1);
const pill_h: f32 = pad * 2 + button;
const shadow_reach: f32 = 12;

const pill_rgb = [3]f32{ 0x03, 0x0C, 0x16 };
const icon_rgb = [3]f32{ 0xB9, 0xDC, 0xF3 };
const icon_hover_rgb = [3]f32{ 0xF2, 0xFA, 0xFF };
const hover_rgb = [3]f32{ 0x12, 0x42, 0x66 };
const close_hover_rgb = [3]f32{ 0xC2, 0x41, 0x4B };
const hover_a: f32 = 240.0 / 255.0;

pub const Button = enum(u8) { minimize, maximize, close };

var hovered = std.atomic.Value(i8).init(-1);
var tracking = false;

extern "user32" fn ScreenToClient(w.HWND, *w.POINT) callconv(.winapi) i32;

const NCCALCSIZE_PARAMS = extern struct {
    rgrc: [3]w.RECT,
    lppos: ?*anyopaque,
};

const Rect = struct { x0: f32, y0: f32, x1: f32, y1: f32 };

fn pillRect() Rect {
    const s = splash.scale;
    const right = @as(f32, @floatFromInt(splash.width)) - bar_right * s;
    return .{ .x0 = right - pill_w * s, .y0 = bar_top * s, .x1 = right, .y1 = (bar_top + pill_h) * s };
}

fn buttonRect(i: usize) Rect {
    const s = splash.scale;
    const p = pillRect();
    const x0 = p.x0 + (pad + @as(f32, @floatFromInt(i)) * (button + gap)) * s;
    const y0 = p.y0 + pad * s;
    return .{ .x0 = x0, .y0 = y0, .x1 = x0 + button * s, .y1 = y0 + button * s };
}

fn inside(r: Rect, x: f32, y: f32) bool {
    return x >= r.x0 and x < r.x1 and y >= r.y0 and y < r.y1;
}

fn buttonAt(x: i32, y: i32) ?Button {
    const fx: f32 = @floatFromInt(x);
    const fy: f32 = @floatFromInt(y);
    for (0..count) |i| {
        if (inside(buttonRect(i), fx, fy)) return @enumFromInt(i);
    }
    return null;
}

/// Same rule as the app's own frame: maximized fills the work area so the
/// taskbar stays, and there is never a system title bar.
pub fn ncCalcSize(h: w.HWND, wparam: w.WPARAM, lparam: w.LPARAM) ?w.LRESULT {
    if (wparam == 0) return null;
    const params: *NCCALCSIZE_PARAMS = @ptrFromInt(@as(usize, @bitCast(lparam)));
    if (w.IsZoomed(h) != 0) {
        const mon = w.MonitorFromWindow(h, w.MONITOR_DEFAULTTONEAREST) orelse return null;
        var mi = w.MONITORINFO{};
        if (w.GetMonitorInfoW(mon, &mi) == 0) return null;
        params.rgrc[0] = mi.rcWork;
        return 0;
    }
    const top = params.rgrc[0].top;
    _ = w.DefWindowProcW(h, WM_NCCALCSIZE, wparam, lparam);
    params.rgrc[0].top = top;
    return 0;
}

/// The empty top strip drags the window; the pill stays clickable.
pub fn ncHitTest(h: w.HWND, lparam: w.LPARAM) ?w.LRESULT {
    const raw: usize = @bitCast(lparam);
    var pt = w.POINT{
        .x = @as(i16, @bitCast(@as(u16, @truncate(raw)))),
        .y = @as(i16, @bitCast(@as(u16, @truncate(raw >> 16)))),
    };
    if (ScreenToClient(h, &pt) == 0) return null;
    var rc: w.RECT = undefined;
    if (w.GetClientRect(h, &rc) == 0) return null;
    if (pt.x < rc.left or pt.x >= rc.right or pt.y < rc.top or pt.y >= rc.bottom) return null;
    const fx: f32 = @floatFromInt(pt.x);
    const fy: f32 = @floatFromInt(pt.y);
    if (inside(pillRect(), fx, fy)) return HTCLIENT;
    if (fy < strip_h * splash.scale) return HTCAPTION;
    return HTCLIENT;
}

pub fn mouseMove(h: w.HWND, x: i32, y: i32) void {
    const b = buttonAt(x, y);
    hovered.store(if (b) |v| @intCast(@intFromEnum(v)) else -1, .release);
    if (!tracking) {
        var tme = w.TRACKMOUSEEVENT{ .cbSize = @sizeOf(w.TRACKMOUSEEVENT), .dwFlags = w.TME_LEAVE, .hwndTrack = h, .dwHoverTime = 0 };
        if (w.TrackMouseEvent(&tme) != 0) tracking = true;
    }
}

pub fn mouseLeave() void {
    tracking = false;
    hovered.store(-1, .release);
}

/// Returns true when the click landed on one of the window buttons.
pub fn click(h: w.HWND, x: i32, y: i32) bool {
    const b = buttonAt(x, y) orelse return false;
    switch (b) {
        .minimize => _ = w.ShowWindow(h, SW_MINIMIZE),
        .maximize => _ = w.ShowWindow(h, if (w.IsZoomed(h) != 0) SW_RESTORE else w.SW_MAXIMIZE),
        .close => _ = w.PostMessageW(h, w.WM_CLOSE, 0, 0),
    }
    return true;
}

fn roundBox(px: f32, py: f32, r: Rect, radius: f32) f32 {
    const cx = (r.x0 + r.x1) * 0.5;
    const cy = (r.y0 + r.y1) * 0.5;
    const hx = (r.x1 - r.x0) * 0.5 - radius;
    const hy = (r.y1 - r.y0) * 0.5 - radius;
    const qx = @abs(px - cx) - hx;
    const qy = @abs(py - cy) - hy;
    const ox = @max(qx, 0);
    const oy = @max(qy, 0);
    return @sqrt(ox * ox + oy * oy) + @min(@max(qx, qy), 0) - radius;
}

fn segment(px: f32, py: f32, ax: f32, ay: f32, bx: f32, by: f32) f32 {
    const pax = px - ax;
    const pay = py - ay;
    const bax = bx - ax;
    const bay = by - ay;
    const t = std.math.clamp((pax * bax + pay * bay) / (bax * bax + bay * bay), 0, 1);
    const dx = pax - bax * t;
    const dy = pay - bay * t;
    return @sqrt(dx * dx + dy * dy);
}

/// Distance from the icon's stroke centre line, in icon units (24 per icon).
fn iconDistance(b: Button, ix: f32, iy: f32) f32 {
    return switch (b) {
        .minimize => segment(ix, iy, 5, 12, 19, 12),
        .maximize => @abs(roundBox(ix, iy, .{ .x0 = 4, .y0 = 8, .x1 = 20, .y1 = 16 }, 2)),
        .close => @min(segment(ix, iy, 18, 6, 6, 18), segment(ix, iy, 6, 6, 18, 18)),
    };
}

/// Draws the window pill into the launcher's frame, where the app draws its own.
pub fn draw() void {
    const s = splash.scale;
    const p = pillRect();
    const reach = shadow_reach * s;
    const x0: i32 = @max(0, @as(i32, @intFromFloat(@floor(p.x0 - reach))));
    const x1: i32 = @min(splash.width, @as(i32, @intFromFloat(@ceil(p.x1 + reach))));
    const y0: i32 = @max(0, @as(i32, @intFromFloat(@floor(p.y0 - reach))));
    const y1: i32 = @min(splash.height, @as(i32, @intFromFloat(@ceil(p.y1 + reach))));
    if (x1 <= x0 or y1 <= y0) return;
    const hot = hovered.load(.acquire);
    const unit = icon * s / 24.0;
    const radius = (p.y1 - p.y0) * 0.5;
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            const px = @as(f32, @floatFromInt(x)) + 0.5;
            const py = @as(f32, @floatFromInt(y)) + 0.5;
            const i: usize = @intCast(y * splash.width + x);
            const d = roundBox(px, py, p, radius);
            const sd = roundBox(px, py - 2 * s, p, radius) + 2 * s;
            if (d > -1) {
                const k = splash_draw.clamp01(1 - sd / (10 * s));
                const sa = 0.3 * k * k * (3 - 2 * k);
                if (sa > 0) splash.frame[i] = splash_draw.blend(splash.frame[i], .{ 0, 5, 13 }, sa);
            }
            const cov = splash_draw.clamp01(0.5 - d);
            if (cov <= 0) continue;
            splash.frame[i] = splash_draw.blend(splash.frame[i], pill_rgb, cov);
            for (0..count) |bi| {
                const r = buttonRect(bi);
                if (!inside(r, px, py)) continue;
                const b: Button = @enumFromInt(bi);
                const is_hot = hot == @as(i8, @intCast(bi));
                if (is_hot) {
                    const cx = (r.x0 + r.x1) * 0.5;
                    const cy = (r.y0 + r.y1) * 0.5;
                    const dd = @sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy)) - button * s * 0.5;
                    const hc = splash_draw.clamp01(0.5 - dd);
                    if (hc > 0) splash.frame[i] = splash_draw.blend(splash.frame[i], if (b == .close) close_hover_rgb else hover_rgb, hover_a * hc);
                }
                const ox = r.x0 + (button - icon) * 0.5 * s;
                const oy = r.y0 + (button - icon) * 0.5 * s;
                const id = iconDistance(b, (px - ox) / unit, (py - oy) / unit);
                const ic = splash_draw.clamp01(0.5 - (id - 1) * unit);
                if (ic > 0) splash.frame[i] = splash_draw.blend(splash.frame[i], if (is_hot) icon_hover_rgb else icon_rgb, ic);
            }
        }
    }
}
