//! The app's window, opened by the launcher exe before the app DLL exists, with the app's first
//! frame drawn on the CPU. It has the app window's title, size and dark title bar, the app's still
//! ocean (src/ocean_backdrop.zig, the same code the app's CPU path draws) brought to life with
//! light 2D motion (sea.zig: the surface's light rippling, kelp swaying; sharks.zig: the app's own
//! far sharks swimming by, which the app carries on with), and the loader in the bottom-right
//! corner: the spinner where the app draws its own (app-html/ui.zig, `buildLoader`), with
//! "Actualizando" beside it only while an update is under way.
//!
//! It is the only window: when the app starts, it takes this window over (src/window.zig,
//! `Launcher`) and draws into it, so the user never sees a window close and another open.
//!
//! The window belongs to the main thread, which also starts the app. The frames are drawn by a
//! thread of their own, paced by a high-resolution timer at the monitor's refresh rate (capped at
//! 120 Hz), straight into the window: they keep flowing while the main thread is held in Windows'
//! own loops (dragging or resizing the window by its title bar or edges, its system menu) or busy
//! starting the app. The spinner runs on the same clock as the app's spinner, so the app's first
//! frame picks the turn up where this one left it.
const std = @import("std");
const w = @import("win32");
const opts = @import("launcher_options");
const ocean = @import("ocean_backdrop");
const console = @import("console.zig");
const sea = @import("sea.zig");
const sharks = @import("sharks.zig");
const abi = @import("abi.zig");
const shark_outline = @import("shark_outline");

/// Posted to the window to wake the main thread's message loop (src/launcher/main.zig): the app's
/// files are ready to start. The window does nothing with it.
pub const WM_START = w.WM_APP + 1;
/// Posted by the window when the "Reiniciar" button is pressed (or Enter, while it shows): the
/// main loop relaunches the exe.
pub const WM_RESTART = w.WM_APP + 2;

/// What the bottom-right corner says.
pub const Mode = enum(u8) {
    /// Spinner and "Actualizando": checking for or bringing in a new version.
    updating,
    /// Only the spinner, in the corner, as the app's loader: nothing to update, the app opens.
    loading,
    /// "Sin conexión para actualizar": the app can't open until the update downloads.
    offline,
    /// "Reinicia para terminar de actualizar" and the "Reiniciar" button.
    restart,
};
/// Highest frame rate, as the app's (src/window.zig, `max_fps`).
const max_fps: u32 = 120;
/// Frames after which the console reports what a frame costs.
const cost_report_after: u32 = 180;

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
/// The other labels, which only show when an update needs the user: embedded deflated
/// (build.zig, `launcher_blobs`) and unpacked when the window opens.
const blobs = @import("launcher_blobs");
const blob = @import("blob.zig");
const button_rgb = [3]f32{ 0x0B, 0x2A, 0x3D };
const button_pad_x: f32 = 14;
const button_pad_y: f32 = 7;
const button_gap: f32 = 14;
const button_radius: f32 = 7;

const Label = struct {
    width: f32,
    ascent: f32,
    line_h: f32,
    masks: [8]Mask = undefined,
    count: usize = 0,
};
const Mask = struct { pct: u16, w: i32, h: i32, left: i32, top: i32, px: []const u8 };

var label: Label = undefined;
var offline_label: Label = .{ .width = 0, .ascent = 0, .line_h = 0 };
var restart_label: Label = .{ .width = 0, .ascent = 0, .line_h = 0 };
var button_label: Label = .{ .width = 0, .ascent = 0, .line_h = 0 };
var mode = std.atomic.Value(u8).init(@intFromEnum(Mode.updating));

/// A label's mask for this window's scale and where it goes in the frame.
const Placed = struct { mask: ?*const Mask = null, x: i32 = 0, y: i32 = 0 };
var text2: Placed = .{};
var button_text: Placed = .{};
/// The button in device px, for drawing and for clicks.
var button_box: Box = .{};

var hwnd: ?w.HWND = null;
/// Guards the pictures below: the main thread rebuilds and paints them, the frame thread draws
/// each frame into them and onto the window.
var lock: std.Thread.Mutex = .{};
var spinning = std.atomic.Value(bool).init(false);
var spin_thread: ?w.HANDLE = null;

var mem_dc: ?w.HDC = null;
var dib: ?w.HBITMAP = null;
var old_bmp: ?w.HGDIOBJ = null;
/// What is on screen: the backdrop with the sea's motion, the label and the spinner drawn over it.
var frame: []u32 = &.{};
/// The still ocean, painted once per size.
var backdrop: []u32 = &.{};
var width: i32 = 0;
var height: i32 = 0;
var scale: f32 = 1;
var spin_box: Box = .{};
/// Top-left corner of the spinner, logical px.
var spin_left: f32 = 0;
var spin_top: f32 = 0;
/// Where the label's mask goes in the frame (null: no label).
var label_mask: ?*const Mask = null;
var label_x: i32 = 0;
var label_y: i32 = 0;
/// When the window opened: the sea's clock.
var opened_at: i64 = 0;

const Box = struct { x0: i32 = 0, y0: i32 = 0, x1: i32 = 0, y1: i32 = 0 };

/// Opens the window on the calling thread (its messages are that thread's to pump) and starts
/// the spinner. Null when it could not open; the app then opens its own window when it starts.
pub fn open() ?w.HWND {
    label = parseLabel(label_file) catch blk: {
        console.print("[launcher] ERROR: loader_text.bin está dañado; abro la ventana sin el texto.", .{});
        break :blk .{ .width = 0, .ascent = 0, .line_h = 0 };
    };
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

/// `Host.release_window`: the app's first frame is about to go on screen in this window. Stops the
/// spinner and frees the pictures; from here on the window is the app's. Runs on the app's render
/// thread.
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

/// Unpacks one of the deflated labels; an empty label when it fails (the window still shows).
fn unpackLabel(comptime b: anytype) Label {
    const bytes = blob.unpack(b) catch {
        console.print("[launcher] ERROR: no pude desempacar un texto de la ventana.", .{});
        return .{ .width = 0, .ascent = 0, .line_h = 0 };
    };
    return parseLabel(bytes) catch .{ .width = 0, .ascent = 0, .line_h = 0 };
}

/// Switches what the corner says. Any thread; before the window opens it sets what the first
/// frame shows. The mode changes under the pictures' lock, so no frame draws the new mode at the
/// old mode's place.
pub fn setMode(m: Mode) void {
    lock.lock();
    const changed = mode.swap(@intFromEnum(m), .acq_rel) != @intFromEnum(m);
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

fn parseLabel(f: []const u8) !Label {
    if (f.len < 24 or !std.mem.eql(u8, f[0..4], "LTXT") or rd(u32, f, 4) != 1) return error.BadLabel;
    var label_out: Label = .{
        .width = @bitCast(rd(u32, f, 8)),
        .ascent = @bitCast(rd(u32, f, 12)),
        .line_h = @bitCast(rd(u32, f, 16)),
    };
    const count = rd(u32, f, 20);
    var at: usize = 24;
    var i: usize = 0;
    while (i < count and i < label_out.masks.len) : (i += 1) {
        if (at + 12 > f.len) return error.BadLabel;
        const mw: i32 = rd(u16, f, at + 2);
        const mh: i32 = rd(u16, f, at + 4);
        const len: usize = @intCast(mw * mh);
        if (at + 12 + len > f.len) return error.BadLabel;
        label_out.masks[i] = .{
            .pct = rd(u16, f, at),
            .w = mw,
            .h = mh,
            .left = @as(i16, @bitCast(rd(u16, f, at + 6))),
            .top = @as(i16, @bitCast(rd(u16, f, at + 8))),
            .px = f[at + 12 ..][0..len],
        };
        at += 12 + len;
    }
    label_out.count = i;
    return label_out;
}

fn rd(comptime T: type, f: []const u8, at: usize) T {
    return std.mem.readInt(T, f[at..][0..@sizeOf(T)], .little);
}

fn create() bool {
    const hinst = w.GetModuleHandleW(null);
    const class_name = w.utf16z("appLauncherWindow");
    // Like the app's own window class (src/window.zig), which takes this window over.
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
    lock.lock();
    const built = rebuild(h);
    lock.unlock();
    if (!built) {
        console.print("[launcher] ERROR: no pude crear la imagen de la ventana.", .{});
        _ = w.DestroyWindow(h);
        hwnd = null;
        return false;
    }
    _ = w.ShowWindow(h, w.SW_SHOW);
    _ = w.UpdateWindow(h);
    return true;
}

/// The launcher's handling of the window, until the app takes it over with its own.
fn wndProc(h: w.HWND, msg: u32, wparam: w.WPARAM, lparam: w.LPARAM) callconv(.winapi) w.LRESULT {
    switch (msg) {
        w.WM_ERASEBKGND => return 1,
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
            // SIZE_MINIMIZED: keep the picture for when it comes back.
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
        // Only a loop of Windows' own (a drag, the system menu) hands the start message here; the
        // main loop takes it itself. Dropped: the watcher posts it again.
        WM_START => return 0,
        w.WM_LBUTTONUP => {
            if (currentMode() == .restart) {
                const x = w.loword(lparam);
                const y = w.hiword(lparam);
                const b = button_box;
                if (x >= b.x0 and x < b.x1 and y >= b.y0 and y < b.y1) _ = w.PostMessageW(h, WM_RESTART, 0, 0);
            }
            return 0;
        },
        w.WM_KEYDOWN => {
            if (wparam == 0x0D and currentMode() == .restart) _ = w.PostMessageW(h, WM_RESTART, 0, 0); // VK_RETURN
            return 0;
        },
        WM_RESTART => return 0,
        w.WM_CLOSE => {
            console.print("[launcher] Cerraste la ventana antes de que abriera la app: salgo.", .{});
            w.ExitProcess(0);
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

/// Seconds the window had been open at clock time `now`: the clock of the sea's motion.
fn secondsAt(now: i64) f32 {
    return @floatCast(@as(f64, @floatFromInt(now - opened_at)) / std.time.ns_per_s);
}

/// `Host.sea_sharks`: where the sharks of this frame are right now. Runs on the app's thread;
/// the sharks are a pure function of time once laid out, so it needs no lock.
pub fn seaSharks(out: [*]abi.SeaShark, max: u32) callconv(.c) u32 {
    const dst: [*]shark_outline.Snapshot = @ptrCast(out);
    // The size is two words the frame thread writes on a resize; a torn read only misplaces a
    // shark by one frame's resize.
    return sharks.snapshot(secondsAt(w.clockNow()), @floatFromInt(@atomicLoad(i32, &width, .monotonic)), @floatFromInt(@atomicLoad(i32, &height, .monotonic)), dst[0..max]);
}

/// The frame thread: one frame per refresh of the window's monitor (at most `max_fps`), drawn
/// into the picture and copied onto the window, whatever the main thread is doing.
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
        // The window may have moved to another monitor: look again once a second.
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
        // Next frame on the grid; after a stall, start the grid again from now.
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

/// Makes the pictures for the window's current size and DPI: the still ocean, the label's place,
/// and a first frame. Runs when the window opens and on every resize, never per frame.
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

/// One frame: the still ocean, the sea's motion over it, the label and the spinner. Allocates
/// nothing.
fn drawFrame() void {
    @memcpy(frame, backdrop);
    const now = w.clockNow();
    if (!sharks.isReady()) sharks.init(@bitCast(now), @floatFromInt(width), @floatFromInt(height));
    const t = secondsAt(now);
    sea.draw(.{ .px = frame, .width = width, .height = height, .scale = scale }, t);
    sharks.draw(.{ .px = frame, .width = width, .height = height }, t);
    switch (currentMode()) {
        .updating => {
            drawLabel();
            drawSpinner();
        },
        .loading => drawSpinner(),
        .offline => drawMask(text2, label_rgb),
        .restart => {
            drawMask(text2, label_rgb);
            drawButton();
            drawMask(button_text, button_rgb);
        },
    }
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

/// Places the loader as the app's layout does (a row at the bottom-right corner: spinner, then the
/// gap and the label while updating, centred on one line), or the message and button of the other
/// modes in the same corner.
fn layoutLoader() void {
    const lw = @as(f32, @floatFromInt(width)) / scale;
    const lh = @as(f32, @floatFromInt(height)) / scale;
    switch (currentMode()) {
        .updating, .loading => {},
        .offline => {
            const l = &offline_label;
            const row_h = l.line_h;
            text2 = place(l, lw - loader_right - l.width, lh - loader_bottom - row_h);
            return;
        },
        .restart => {
            const t = &restart_label;
            const bl = &button_label;
            const bw = bl.width + button_pad_x * 2;
            const bh = bl.line_h + button_pad_y * 2;
            const bx = lw - loader_right - bw;
            const by = lh - loader_bottom - bh;
            button_box = .{
                .x0 = @intFromFloat(@round(bx * scale)),
                .y0 = @intFromFloat(@round(by * scale)),
                .x1 = @intFromFloat(@round((bx + bw) * scale)),
                .y1 = @intFromFloat(@round((by + bh) * scale)),
            };
            clampBox(&button_box);
            button_text = place(bl, bx + button_pad_x, by + button_pad_y);
            text2 = place(t, bx - button_gap - t.width, by + (bh - t.line_h) * 0.5);
            return;
        },
    }
    const with_label = currentMode() == .updating;
    const row_h = if (with_label) @max(spinner_size, label.line_h) else spinner_size;
    const row_w = if (with_label) spinner_size + loader_gap + label.width else spinner_size;
    const left = lw - loader_right - row_w;
    const top = lh - loader_bottom - row_h;
    const sy = top + (row_h - spinner_size) * 0.5;
    spin_left = left;
    spin_top = sy;
    spin_box = .{
        .x0 = @intFromFloat(@floor(left * scale) - 1),
        .y0 = @intFromFloat(@floor(sy * scale) - 1),
        .x1 = @intFromFloat(@ceil((left + spinner_size) * scale) + 1),
        .y1 = @intFromFloat(@ceil((sy + spinner_size) * scale) + 1),
    };
    clampBox(&spin_box);

    label_mask = if (with_label) pickMask() else null;
    const m = label_mask orelse return;
    const k = @as(f32, @floatFromInt(m.pct)) / 100.0;
    const text_x = left + spinner_size + loader_gap;
    const text_y = top + (row_h - label.line_h) * 0.5;
    // The masks were drawn at their own scale; place them as the app places a line at that size.
    const pen: i32 = @intFromFloat(@round(text_x * scale));
    const baseline: i32 = @intFromFloat(@round(text_y * scale + label.ascent * k));
    label_x = pen + m.left;
    label_y = baseline + m.top;
}

/// Where `l`'s mask for this scale goes when its line box starts at (x, y), logical px.
fn place(l: *const Label, x: f32, y: f32) Placed {
    const m = pickMaskOf(l) orelse return .{};
    const k = @as(f32, @floatFromInt(m.pct)) / 100.0;
    const pen: i32 = @intFromFloat(@round(x * scale));
    const baseline: i32 = @intFromFloat(@round(y * scale + l.ascent * k));
    return .{ .mask = m, .x = pen + m.left, .y = baseline + m.top };
}

fn drawLabel() void {
    drawMask(.{ .mask = label_mask, .x = label_x, .y = label_y }, label_rgb);
}

fn drawMask(p: Placed, rgb: [3]f32) void {
    const m = p.mask orelse return;
    const ox = p.x;
    const oy = p.y;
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
            frame[i] = blend(frame[i], rgb, a);
        }
    }
}

/// The label mask drawn for the scale nearest to the window's.
fn pickMask() ?*const Mask {
    return pickMaskOf(&label);
}

fn pickMaskOf(l: *const Label) ?*const Mask {
    var best: ?*const Mask = null;
    var best_d: f32 = std.math.inf(f32);
    for (l.masks[0..l.count]) |*m| {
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

    const size = spinner_size * scale;
    const thick = 2.0 * scale;
    const radius = size * 0.5 - thick;
    if (!(radius > 0)) return;
    const cx = spin_left * scale + size * 0.5;
    const cy = spin_top * scale + size * 0.5;

    // The ring.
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

/// The "Reiniciar" button: a light pill with rounded corners, antialiased.
fn drawButton() void {
    const b = button_box;
    if (b.x1 <= b.x0 or b.y1 <= b.y0) return;
    const r = button_radius * scale;
    const x0: f32 = @floatFromInt(b.x0);
    const y0: f32 = @floatFromInt(b.y0);
    const x1: f32 = @floatFromInt(b.x1);
    const y1: f32 = @floatFromInt(b.y1);
    var y = b.y0;
    while (y < b.y1) : (y += 1) {
        var x = b.x0;
        while (x < b.x1) : (x += 1) {
            const px = @as(f32, @floatFromInt(x)) + 0.5;
            const py = @as(f32, @floatFromInt(y)) + 0.5;
            // Distance outside the rounded rectangle (negative inside).
            const qx = @max(@max(x0 + r - px, px - (x1 - r)), 0);
            const qy = @max(@max(y0 + r - py, py - (y1 - r)), 0);
            const d = @sqrt(qx * qx + qy * qy) - r;
            const cov = clamp01(0.5 - d);
            if (cov > 0) {
                const i: usize = @intCast(y * width + x);
                frame[i] = blend(frame[i], label_rgb, 0.94 * cov);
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
