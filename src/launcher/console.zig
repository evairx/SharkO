//! Dev builds: the console the launcher reports every step to. The app finds it open and keeps
//! writing its own dev console there. Release builds compile it out.
const std = @import("std");
const w = @import("win32");
const opts = @import("launcher_options");

var out: ?w.HANDLE = null;
/// Dev builds: `<app folder>\launcher.log`, the same lines as the console (the update tests read
/// it).
var log_file: ?w.HANDLE = null;
var log_lock: std.Thread.Mutex = .{};

pub fn openLog(path: [*:0]const u16) void {
    if (!opts.devtools) return;
    const raw = w.CreateFileW(path, 0x0004, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, 4, w.FILE_ATTRIBUTE_NORMAL, null); // FILE_APPEND_DATA, OPEN_ALWAYS
    if (raw != w.INVALID_HANDLE_VALUE) log_file = @ptrFromInt(@as(usize, @bitCast(raw)));
}

pub fn open() void {
    if (!opts.devtools) return;
    const allocated = w.AllocConsole() != 0;
    const raw = w.CreateFileW(w.utf16z("CONOUT$"), w.GENERIC_READ | w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, 0, null);
    if (raw != w.INVALID_HANDLE_VALUE) out = @ptrFromInt(@as(usize, @bitCast(raw)));
    if (!allocated) return;
    _ = w.SetConsoleTitleW(w.utf16z(opts.app_name ++ " · consola dev"));
    // Ctrl+C or the close button of a console end its process, and this console is the app's.
    _ = w.SetConsoleCtrlHandler(null, 1);
    const hwnd = w.GetConsoleWindow() orelse return;
    if (w.GetSystemMenu(hwnd, 0)) |menu| _ = w.DeleteMenu(menu, w.SC_CLOSE, w.MF_BYCOMMAND);
    // Behind every other window, without taking the focus: the app opens in front of it.
    _ = w.SetWindowPos(hwnd, w.HWND_BOTTOM, 0, 0, 0, 0, w.SWP_NOMOVE | w.SWP_NOSIZE | w.SWP_NOACTIVATE);
}

/// One line on the console. Safe from any thread (one WriteConsoleW call per line).
pub fn print(comptime fmt: []const u8, args: anytype) void {
    if (!opts.devtools) return;
    var buf: [2048]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
    line(text);
}

/// engine.dll's messages (src/engine/api.zig, `LogFn`).
pub fn engineLog(text: [*]const u8, len: usize) callconv(.c) void {
    if (!opts.devtools) return;
    var buf: [2048]u8 = undefined;
    const n = @min(len, buf.len - 1);
    @memcpy(buf[0..n], text[0..n]);
    buf[n] = '\n';
    line(buf[0 .. n + 1]);
}

fn line(text: []const u8) void {
    if (log_file) |f| {
        log_lock.lock();
        var off: usize = 0;
        while (off < text.len) {
            var n: u32 = 0;
            if (w.WriteFile(f, text.ptr + off, @intCast(text.len - off), &n, null) == 0 or n == 0) break;
            off += n;
        }
        log_lock.unlock();
    }
    const h = out orelse return;
    var wbuf: [2048]u16 = undefined;
    const n = std.unicode.wtf8ToWtf16Le(&wbuf, text) catch return;
    _ = w.WriteConsoleW(h, &wbuf, @intCast(n), null, null);
}

pub fn waitForEnter() void {
    if (!opts.devtools) return;
    print("Presiona Enter para cerrar esta ventana.", .{});
    const raw = w.CreateFileW(w.utf16z("CONIN$"), w.GENERIC_READ | w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, 0, null);
    if (raw == w.INVALID_HANDLE_VALUE) return;
    const in: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    defer _ = w.CloseHandle(in);
    var buf: [64]u16 = undefined;
    var got: u32 = 0;
    _ = w.ReadConsoleW(in, &buf, buf.len, &got, null);
}
