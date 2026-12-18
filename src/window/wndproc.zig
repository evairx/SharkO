const std = @import("std");
const w = @import("../win32.zig");
const r = @import("../renderer.zig");
const window = @import("../window.zig");
const Key = window.Key;
const Window = window.Window;
const exit = window.exit;
const frame = window.frame;
const setLiveResize = window.setLiveResize;

const wm_ncmouseleave: u32 = 0x02A2;
const tme_nonclient: u32 = 0x00000010;

pub const WM_APP: u32 = 0x8000;
pub const WM_CURSOR = WM_APP + 0x102;
pub const WM_RENDER_DONE = WM_APP + 0x101;
pub const WM_SHOW_WINDOW = WM_APP + 0x103;
pub threadlocal var cur_win: ?*Window = null;

pub fn loword(lparam: w.LPARAM) i32 {
    return @as(i32, @as(i16, @truncate(@as(isize, lparam))));
}

pub fn hiword(lparam: w.LPARAM) i32 {
    return @as(i32, @as(i16, @truncate(@as(isize, lparam) >> 16)));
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
        .default, .arrow => win.arrow,
        .pointer, .grab => win.pointer,
        .grabbing => win.grabbing,
        .ibeam => win.ibeam,
    };
    _ = w.SetCursor(h);
}

pub fn wndProc(hwnd: w.HWND, msg: u32, wparam: w.WPARAM, lparam: w.LPARAM) callconv(.winapi) w.LRESULT {
    const win = cur_win orelse {
        return w.DefWindowProcW(hwnd, msg, wparam, lparam);
    };
    if (!win.has_hwnd.load(.acquire) and msg != w.WM_DESTROY) {
        return w.DefWindowProcW(hwnd, msg, wparam, lparam);
    }
    switch (msg) {
        WM_SHOW_WINDOW => {
            win.visible.store(true, .release);
            if (win.cloaked) {
                win.cloaked = false;
                w.cloakWindow(hwnd, false);
            } else if (!win.adopted) {
                _ = w.ShowWindow(hwnd, if (win.maximized) w.SW_SHOWMAXIMIZED else w.SW_SHOW);
                if (win.maximized and w.IsZoomed(hwnd) == 0) _ = w.ShowWindow(hwnd, w.SW_MAXIMIZE);
            }
            _ = w.InvalidateRect(hwnd, null, 0);
            return 0;
        },
        frame.WM_FRAME => {
            const cmd = frame.command(wparam) orelse return 0;
            if (cmd == .close) {
                win.close_source = "botón cerrar de la barra de la app";
                _ = w.PostMessageW(hwnd, w.WM_CLOSE, 0, 0);
            } else frame.apply(hwnd, cmd);
            return 0;
        },
        frame.WM_NCCALCSIZE => {
            if (frame.ncCalcSize(hwnd, wparam, lparam)) |res| return res;
        },
        frame.WM_NCHITTEST => {
            if (frame.ncHitTest(hwnd, lparam)) |res| {
                if (res == frame.HTCAPTION) {
                    if (frame.clientPoint(hwnd, lparam)) |pt| win.setMouse(@floatFromInt(pt.x), @floatFromInt(pt.y), true);
                    var tme = w.TRACKMOUSEEVENT{ .cbSize = @sizeOf(w.TRACKMOUSEEVENT), .dwFlags = w.TME_LEAVE | tme_nonclient, .hwndTrack = hwnd, .dwHoverTime = 0 };
                    _ = w.TrackMouseEvent(&tme);
                    win.tracking = false;
                }
                return res;
            }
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
            const pos: *w.WINDOWPOS = @ptrFromInt(@as(usize, @bitCast(@as(isize, lparam))));
            if (pos.flags & w.SWP_NOSIZE == 0) pos.flags |= w.SWP_NOCOPYBITS;
            return w.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w.WM_SIZE => {
            _ = win.resizes.fetchAdd(1, .monotonic);
            win.signal();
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
                    w.VK_BACK, w.VK_DELETE, w.VK_RETURN, w.VK_ESCAPE, w.VK_LEFT, w.VK_RIGHT, w.VK_UP, w.VK_DOWN, w.VK_HOME, w.VK_END, w.VK_TAB, 0x21, 0x22, 0x72 => true,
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
        wm_ncmouseleave => {
            if (frame.cursorOnOwnBar(hwnd) != null) return 0;
            win.mutex.lock();
            win.mouse.inside = false;
            win.mutex.unlock();
            win.signal();
            return 0;
        },
        w.WM_MOUSELEAVE => {
            win.tracking = false;
            if (frame.cursorOnOwnBar(hwnd)) |pt| {
                win.setMouse(@floatFromInt(pt.x), @floatFromInt(pt.y), true);
                return 0;
            }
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
        w.WM_SYSCOMMAND => {
            if ((wparam & 0xFFF0) == w.SC_CLOSE) win.close_source = closeSource(hwnd, lparam);
        },
        w.WM_CLOSE => {
            if (win.ends_process) {
                exit.begin(win.close_source orelse "mensaje WM_CLOSE de otro programa");
                _ = w.ShowWindow(hwnd, w.SW_HIDE);
            }
            win.quit.store(true, .monotonic);
            win.signal();
            return 0;
        },
        w.WM_ENDSESSION => {
            if (wparam != 0 and win.ends_process) {
                exit.begin("Windows cierra la sesión o se apaga");
                exit.now(0, "fin de sesión de Windows");
            }
            return 0;
        },
        WM_RENDER_DONE => {
            if (win.cloaked) {
                win.cloaked = false;
                w.cloakWindow(hwnd, false);
            }
            if (win.render_done.load(.acquire)) _ = w.DestroyWindow(hwnd);
            return 0;
        },
        w.WM_DESTROY => {
            if (win.ends_process) exit.begin(win.close_source orelse "la ventana se destruyó");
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

fn closeSource(hwnd: w.HWND, lparam: w.LPARAM) []const u8 {
    if (lparam == 0) return "Alt+F4, teclado o barra de tareas";
    if (w.DefWindowProcW(hwnd, w.WM_NCHITTEST, 0, lparam) == w.HTCLOSE) return "botón X";
    return "barra de tareas o menú de la ventana";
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

pub fn addExpose(win: *Window, rc: w.RECT) void {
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

pub fn takeExpose(win: *Window) ?w.RECT {
    win.mutex.lock();
    defer win.mutex.unlock();
    if (!win.has_expose) return null;
    const rc = win.expose;
    win.has_expose = false;
    win.expose = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    return rc;
}
