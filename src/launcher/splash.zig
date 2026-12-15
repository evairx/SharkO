//! The launcher's own window: the app's first frame, drawn on the CPU before the app DLL exists.
//! It has the app window's title, size and dark title bar, the app's still ocean
//! (src/ocean_backdrop.zig, the same code the app's CPU path draws) and the "Actualizando"
//! spinner and label in the bottom-right corner, where the app draws its own loader
//! (app-html/ui.zig, `buildLoader`). The spinner runs on the same clock as the app's, so when the
//! app's window opens behind this one at its place and size, this one fades out over a matching
//! picture and closes.
//!
//! It runs on its own thread with its own message loop, so it keeps spinning while the main
//! thread looks for, loads and starts the app.
const std = @import("std");
const w = @import("win32");
const opts = @import("launcher_options");
const ocean = @import("ocean_backdrop");
const console = @import("console.zig");

/// Posted by `handOff` once the app's window is on screen behind this one.
const WM_HAND_OFF = w.WM_APP + 1;
const frame_timer: usize = 1;
const frame_ms: u32 = 16;
/// How long this window takes to fade out over the app's.
const fade_ns: i64 = 220 * std.time.ns_per_ms;

// The loader, as app-html/ui.zig lays it out (logical px). Keep these in step with `buildLoader`.
const loader_right: f32 = 28;
const loader_bottom: f32 = 24;
const loader_gap: f32 = 10;
const spinner_size: f32 = 18;
const spinner_turn_ns: f64 = 0.9 * std.time.ns_per_s;
const label_rgb = [3]f32{ 0xDC, 0xEF, 0xFB };

/// "Actualizando" in Lato Bold 13 px, drawn at build time the way the app draws text
/// (src/tools/loadertext.zig; regenerate with `zig build loader-text`).
const label_file = @embedFile("loader_text.bin");

const Label = struct {
    width: f32,
    ascent: f32,
    line_h: f32,
    masks: [8]Mask = undefined,
    count: usize = 0,
};
const Mask = struct { pct: u16, w: i32, h: i32, left: i32, top: i32, px: []const u8 };

var label: Label = undefined;

// Window state. Only the splash thread touches these, apart from `hwnd`, `thread_id` and
// `handed_off`, which are set before the main thread reads them.
var hwnd: ?w.HWND = null;
var thread_id: u32 = 0;
var ready: ?w.HANDLE = null;
var handed_off = std.atomic.Value(bool).init(false);
/// The app's window, behind this one once the app hands off.
var app_window: ?w.HWND = null;

var mem_dc: ?w.HDC = null;
var dib: ?w.HBITMAP = null;
var old_bmp: ?w.HGDIOBJ = null;
/// What is on screen: the backdrop with the spinner drawn over it.
var frame: []u32 = &.{};
/// The backdrop and the label, without the spinner.
var backdrop: []u32 = &.{};
var width: i32 = 0;
var height: i32 = 0;
var scale: f32 = 1;
var spin_box: Box = .{};
var fade_start: i64 = 0;

const Box = struct { x0: i32 = 0, y0: i32 = 0, x1: i32 = 0, y1: i32 = 0 };

/// Opens the window on its own thread and waits until it is on screen. Null when it could not
/// open; the launcher then goes on without it and the app opens its window as usual.
pub fn start() ?w.HWND {
    parseLabel() catch {
        console.print("[launcher] ERROR: loader_text.bin está dañado; abro la ventana sin el texto.", .{});
        label = .{ .width = 0, .ascent = 0, .line_h = 0 };
    };
    ready = w.CreateEventW(null, 1, 0, null) orelse return null;
    const t = w.CreateThread(null, 0, threadMain, null, 0, &thread_id) orelse {
        console.print("[launcher] ERROR: no pude crear el hilo de la ventana (código {d}).", .{w.GetLastError()});
        return null;
    };
    _ = w.CloseHandle(t);
    if (w.WaitForSingleObject(ready.?, 10_000) != 0) {
        console.print("[launcher] ERROR: la ventana no respondió en 10 s.", .{});
        return null;
    }
    return hwnd;
}

/// `Host.splash_done`: the app's window is on screen behind this one. Runs on the app's UI thread.
/// That thread shares input with this window's thread, so when this window closes Windows hands
/// the focus to the app's window right behind it.
pub fn handOff(app: ?*anyopaque) callconv(.c) void {
    const h = hwnd orelse return;
    if (handed_off.load(.acquire)) return;
    app_window = @ptrCast(app);
    handed_off.store(true, .release);
    _ = w.AttachThreadInput(w.GetCurrentThreadId(), thread_id, 1);
    _ = w.PostMessageW(h, WM_HAND_OFF, 0, 0);
}

fn parseLabel() !void {
    const f = label_file;
    if (f.len < 24 or !std.mem.eql(u8, f[0..4], "LTXT") or rd(u32, f, 4) != 1) return error.BadLabel;
    label = .{
        .width = @bitCast(rd(u32, f, 8)),
        .ascent = @bitCast(rd(u32, f, 12)),
        .line_h = @bitCast(rd(u32, f, 16)),
    };
    const count = rd(u32, f, 20);
    var at: usize = 24;
    var i: usize = 0;
    while (i < count and i < label.masks.len) : (i += 1) {
        if (at + 12 > f.len) return error.BadLabel;
        const mw: i32 = rd(u16, f, at + 2);
        const mh: i32 = rd(u16, f, at + 4);
        const len: usize = @intCast(mw * mh);
        if (at + 12 + len > f.len) return error.BadLabel;
        label.masks[i] = .{
            .pct = rd(u16, f, at),
            .w = mw,
            .h = mh,
            .left = @as(i16, @bitCast(rd(u16, f, at + 6))),
            .top = @as(i16, @bitCast(rd(u16, f, at + 8))),
            .px = f[at + 12 ..][0..len],
        };
        at += 12 + len;
    }
    label.count = i;
}

fn rd(comptime T: type, f: []const u8, at: usize) T {
    return std.mem.readInt(T, f[at..][0..@sizeOf(T)], .little);
}

fn threadMain(_: ?*anyopaque) callconv(.winapi) u32 {
    const t0 = w.clockNow();
    const ok = create();
    if (ok) {
        console.print("[launcher] Ventana \"{s}\" abierta: primer cuadro dibujado por CPU en {d} ms ({d}x{d} px, escala {d}%).", .{ opts.window_title, @divTrunc(w.clockNow() - t0, std.time.ns_per_ms), width, height, @as(i32, @intFromFloat(@round(scale * 100))) });
    }
    _ = w.SetEvent(ready.?);
    if (!ok) return 1;

    var msg: w.MSG = undefined;
    while (w.GetMessageW(&msg, null, 0, 0) > 0) {
        _ = w.TranslateMessage(&msg);
        _ = w.DispatchMessageW(&msg);
    }
    freeBuffers();
    return 0;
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
    if (!rebuild(h)) {
        console.print("[launcher] ERROR: no pude crear la imagen de la ventana.", .{});
        _ = w.DestroyWindow(h);
        hwnd = null;
        return false;
    }
    _ = w.ShowWindow(h, w.SW_SHOW);
    _ = w.UpdateWindow(h);
    _ = w.SetTimer(h, frame_timer, frame_ms, null);
    return true;
}

fn wndProc(h: w.HWND, msg: u32, wparam: w.WPARAM, lparam: w.LPARAM) callconv(.winapi) w.LRESULT {
    switch (msg) {
        w.WM_ERASEBKGND => return 1,
        w.WM_PAINT => {
            var ps: w.PAINTSTRUCT = undefined;
            const dc = w.BeginPaint(h, &ps) orelse return 0;
            if (mem_dc) |src| {
                const rc = ps.rcPaint;
                _ = w.BitBlt(dc, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, src, rc.left, rc.top, w.SRCCOPY);
            }
            _ = w.EndPaint(h, &ps);
            return 0;
        },
        w.WM_SIZE => {
            // SIZE_MINIMIZED: keep the picture for when it comes back.
            if (wparam != 1 and w.loword(lparam) > 0 and w.hiword(lparam) > 0) {
                if (rebuild(h)) _ = w.InvalidateRect(h, null, 0);
            }
            return 0;
        },
        w.WM_DPICHANGED => {
            const rc: *const w.RECT = @ptrFromInt(@as(usize, @bitCast(@as(isize, lparam))));
            console.print("[launcher] La ventana pasó a {d} ppp.", .{w.hiword(@bitCast(wparam))});
            _ = w.SetWindowPos(h, null, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, w.SWP_NOZORDER | w.SWP_NOACTIVATE);
            return 0;
        },
        w.WM_TIMER => {
            if (wparam == frame_timer) tick(h);
            return 0;
        },
        WM_HAND_OFF => {
            console.print("[launcher] La ventana de la app ya está detrás: desvanezco la mía y la cierro.", .{});
            const ex = w.GetWindowLongPtrW(h, w.GWL_EXSTYLE);
            _ = w.SetWindowLongPtrW(h, w.GWL_EXSTYLE, ex | @as(isize, w.WS_EX_LAYERED));
            _ = w.SetLayeredWindowAttributes(h, 0, 255, w.LWA_ALPHA);
            fade_start = w.clockNow();
            return 0;
        },
        w.WM_CLOSE => {
            if (!handed_off.load(.acquire)) {
                console.print("[launcher] Cerraste la ventana antes de que abriera la app: salgo.", .{});
                w.ExitProcess(0);
            }
            return 0;
        },
        w.WM_DESTROY => {
            _ = w.KillTimer(h, frame_timer);
            w.PostQuitMessage(0);
            return 0;
        },
        else => {},
    }
    return w.DefWindowProcW(h, msg, wparam, lparam);
}

fn tick(h: w.HWND) void {
    if (fade_start != 0) {
        const t = @as(f32, @floatFromInt(w.clockNow() - fade_start)) / @as(f32, @floatFromInt(fade_ns));
        if (t >= 1) {
            // When this window has the focus, it goes to the app's window, which is right behind
            // it, so the app comes up in front and the user can type into it straight away.
            if (app_window) |app| {
                if (w.GetForegroundWindow() == h) _ = w.SetWindowPos(app, null, 0, 0, 0, 0, w.SWP_NOMOVE | w.SWP_NOSIZE);
            }
            console.print("[launcher] Ventana del launcher cerrada.", .{});
            _ = w.DestroyWindow(h);
            return;
        }
        const a = 1 - t;
        _ = w.SetLayeredWindowAttributes(h, 0, @intFromFloat(@round(255 * a * a)), w.LWA_ALPHA);
    }
    if (w.IsIconic(h) != 0 or frame.len == 0) return;
    drawSpinner();
    const rc = w.RECT{ .left = spin_box.x0, .top = spin_box.y0, .right = spin_box.x1, .bottom = spin_box.y1 };
    _ = w.InvalidateRect(h, &rc, 0);
}

/// Makes the pictures for the window's current size and DPI: the backdrop with the label, and the
/// frame with the spinner over it. Runs when the window opens and on every resize, never per frame.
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
    layoutAndDrawLabel();
    @memcpy(frame, backdrop);
    drawSpinner();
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

/// Places the loader as the app's layout does (a row at the bottom-right corner: spinner, gap,
/// label, centred on one line) and draws the label into the backdrop.
fn layoutAndDrawLabel() void {
    const lw = @as(f32, @floatFromInt(width)) / scale;
    const lh = @as(f32, @floatFromInt(height)) / scale;
    const row_h = @max(spinner_size, label.line_h);
    const row_w = spinner_size + loader_gap + label.width;
    const left = lw - loader_right - row_w;
    const top = lh - loader_bottom - row_h;
    const sy = top + (row_h - spinner_size) * 0.5;
    spin_box = .{
        .x0 = @intFromFloat(@floor(left * scale) - 1),
        .y0 = @intFromFloat(@floor(sy * scale) - 1),
        .x1 = @intFromFloat(@ceil((left + spinner_size) * scale) + 1),
        .y1 = @intFromFloat(@ceil((sy + spinner_size) * scale) + 1),
    };
    clampBox(&spin_box);

    const m = pickMask() orelse return;
    const k = @as(f32, @floatFromInt(m.pct)) / 100.0;
    const text_x = left + spinner_size + loader_gap;
    const text_y = top + (row_h - label.line_h) * 0.5;
    // The masks were drawn at their own scale; place them as the app places a line at that size.
    const pen: i32 = @intFromFloat(@round(text_x * scale));
    const baseline: i32 = @intFromFloat(@round(text_y * scale + label.ascent * k));
    const ox = pen + m.left;
    const oy = baseline + m.top;
    var row: i32 = 0;
    while (row < m.h) : (row += 1) {
        const y = oy + row;
        if (y < 0 or y >= height) continue;
        var col: i32 = 0;
        while (col < m.w) : (col += 1) {
            const x = ox + col;
            if (x < 0 or x >= width) continue;
            const cov = m.px[@intCast(row * m.w + col)];
            if (cov == 0) continue;
            const i: usize = @intCast(y * width + x);
            const a = @as(f32, @floatFromInt(cov)) / 255.0;
            backdrop[i] = blend(backdrop[i], label_rgb, a);
        }
    }
}

/// The label mask drawn for the scale nearest to the window's.
fn pickMask() ?*const Mask {
    var best: ?*const Mask = null;
    var best_d: f32 = std.math.inf(f32);
    for (label.masks[0..label.count]) |*m| {
        const d = @abs(@as(f32, @floatFromInt(m.pct)) / 100.0 - scale);
        if (d < best_d) {
            best_d = d;
            best = m;
        }
    }
    return best;
}

fn clampBox(b: *Box) void {
    b.x0 = std.math.clamp(b.x0, 0, width);
    b.x1 = std.math.clamp(b.x1, 0, width);
    b.y0 = std.math.clamp(b.y0, 0, height);
    b.y1 = std.math.clamp(b.y1, 0, height);
}

/// The spinner of app-html/ui.zig (`paintLoaderSpinner`): a faint ring and a bright arc of 30 dots
/// running round it, its phase taken from the clock so it matches the app's spinner.
fn drawSpinner() void {
    const b = spin_box;
    if (b.x1 <= b.x0 or b.y1 <= b.y0) return;
    var y = b.y0;
    while (y < b.y1) : (y += 1) {
        const at: usize = @intCast(y * width);
        @memcpy(frame[at + @as(usize, @intCast(b.x0)) .. at + @as(usize, @intCast(b.x1))], backdrop[at + @as(usize, @intCast(b.x0)) .. at + @as(usize, @intCast(b.x1))]);
    }

    const size = spinner_size * scale;
    const thick = 2.0 * scale;
    const radius = size * 0.5 - thick;
    if (!(radius > 0)) return;
    const lw = @as(f32, @floatFromInt(width)) / scale;
    const lh = @as(f32, @floatFromInt(height)) / scale;
    const row_h = @max(spinner_size, label.line_h);
    const left = (lw - loader_right - (spinner_size + loader_gap + label.width)) * scale;
    const top = (lh - loader_bottom - row_h + (row_h - spinner_size) * 0.5) * scale;
    const cx = left + size * 0.5;
    const cy = top + size * 0.5;

    // The ring.
    y = b.y0;
    while (y < b.y1) : (y += 1) {
        var x = b.x0;
        while (x < b.x1) : (x += 1) {
            const dx = @as(f32, @floatFromInt(x)) + 0.5 - cx;
            const dy = @as(f32, @floatFromInt(y)) + 0.5 - cy;
            const d = @sqrt(dx * dx + dy * dy);
            const cov = clamp01(0.5 - (@abs(d - radius) - thick * 0.5));
            if (cov > 0) put(x, y, 0.16 * cov);
        }
    }

    // The arc.
    const tau: f32 = 6.28318530718;
    const ns = @as(f64, @floatFromInt(@mod(w.clockNow(), 3600 * std.time.ns_per_s)));
    const turns: f32 = @floatCast(@mod(ns / spinner_turn_ns, 1.0));
    const head = turns * tau;
    const sweep = tau * 0.72;
    const dots = 30;
    const dot = thick * 0.5;
    var i: usize = 0;
    while (i < dots) : (i += 1) {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(dots - 1));
        const angle = head - sweep * (1.0 - t) - tau * 0.25;
        const px = cx + @cos(angle) * radius;
        const py = cy + @sin(angle) * radius;
        const alpha = 0.06 + 0.94 * t * t;
        const x0: i32 = @max(b.x0, @as(i32, @intFromFloat(@floor(px - dot - 1))));
        const x1: i32 = @min(b.x1, @as(i32, @intFromFloat(@ceil(px + dot + 1))));
        const y0: i32 = @max(b.y0, @as(i32, @intFromFloat(@floor(py - dot - 1))));
        const y1: i32 = @min(b.y1, @as(i32, @intFromFloat(@ceil(py + dot + 1))));
        var yy = y0;
        while (yy < y1) : (yy += 1) {
            var xx = x0;
            while (xx < x1) : (xx += 1) {
                const ddx = @as(f32, @floatFromInt(xx)) + 0.5 - px;
                const ddy = @as(f32, @floatFromInt(yy)) + 0.5 - py;
                const cov = clamp01(dot + 0.5 - @sqrt(ddx * ddx + ddy * ddy));
                if (cov > 0) put(xx, yy, alpha * cov);
            }
        }
    }
}

/// Source-over of the loader colour (0.80, 0.93, 1.0) at `a` onto a frame pixel.
fn put(x: i32, y: i32, a: f32) void {
    const i: usize = @intCast(y * width + x);
    frame[i] = blend(frame[i], .{ 0.80 * 255, 0.93 * 255, 255 }, a);
}

fn blend(dst: u32, rgb: [3]f32, a: f32) u32 {
    const r: f32 = @floatFromInt((dst >> 16) & 0xFF);
    const g: f32 = @floatFromInt((dst >> 8) & 0xFF);
    const bl: f32 = @floatFromInt(dst & 0xFF);
    const nr: u32 = @intFromFloat(@round(rgb[0] * a + r * (1 - a)));
    const ng: u32 = @intFromFloat(@round(rgb[1] * a + g * (1 - a)));
    const nb: u32 = @intFromFloat(@round(rgb[2] * a + bl * (1 - a)));
    return (nr << 16) | (ng << 8) | nb;
}

fn clamp01(v: f32) f32 {
    return std.math.clamp(v, 0, 1);
}

fn windowDpi(h: w.HWND) u32 {
    const d = w.GetDpiForWindow(h);
    return if (d != 0) d else 96;
}

const OuterSize = struct { w: i32, h: i32 };

/// The window size that gives the app's client size at `dpi`, as src/window.zig computes it.
fn outerSize(dpi: u32) OuterSize {
    const d: i32 = @intCast(dpi);
    var rc = w.RECT{ .left = 0, .top = 0, .right = @divTrunc(opts.window_width * d, 96), .bottom = @divTrunc(opts.window_height * d, 96) };
    _ = w.AdjustWindowRectEx(&rc, w.WS_OVERLAPPEDWINDOW, 0, 0);
    return .{ .w = rc.right - rc.left, .h = rc.bottom - rc.top };
}

/// Shrinks and centres the window when it is larger than the monitor's work area, as the app does.
fn fitToWorkArea(h: w.HWND, os: OuterSize) void {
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

/// Dark title bar when Windows apps use the dark theme, as the app's window does.
fn applyTheme(h: w.HWND) void {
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
