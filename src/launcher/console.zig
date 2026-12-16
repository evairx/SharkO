//! Dev builds: the console the launcher reports every step to, each line with the time since the
//! process started ("[+1234 ms]"). The app finds it open and keeps writing there with the same
//! clock (src/devtrace.zig). Nothing is written to a file. Release builds compile it out.
const std = @import("std");
const w = @import("win32");
const opts = @import("launcher_options");

var out: ?w.HANDLE = null;

pub fn open() void {
    if (!opts.devtools) return;
    const allocated = w.AllocConsole() != 0;
    const raw = w.CreateFileW(w.utf16z("CONOUT$"), w.GENERIC_READ | w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, 0, null);
    if (raw != w.INVALID_HANDLE_VALUE) out = @ptrFromInt(@as(usize, @bitCast(raw)));
    if (!allocated) return;
    // Room for the whole startup: a new console may scroll after a screenful.
    if (out) |h| {
        var info: w.CONSOLE_SCREEN_BUFFER_INFO = undefined;
        if (w.GetConsoleScreenBufferInfo(h, &info) != 0 and info.dwSize.Y < 3000)
            _ = w.SetConsoleScreenBufferSize(h, .{ .X = info.dwSize.X, .Y = 3000 });
    }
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
    const text = std.fmt.bufPrint(&buf, "[+{d} ms] " ++ fmt ++ "\n", .{sinceStartMs()} ++ args) catch return;
    line(text);
}

/// Milliseconds since the process started, the clock of every console line.
pub fn sinceStartMs() i64 {
    return @divTrunc(w.clockNow() - w.processStartClockNs(), std.time.ns_per_ms);
}

/// engine.dll's messages (src/engine/api.zig, `LogFn`).
pub fn engineLog(text: [*]const u8, len: usize) callconv(.c) void {
    if (!opts.devtools) return;
    var buf: [2048]u8 = undefined;
    const prefix = std.fmt.bufPrint(&buf, "[+{d} ms] ", .{sinceStartMs()}) catch return;
    const n = @min(len, buf.len - 1 - prefix.len);
    @memcpy(buf[prefix.len..][0..n], text[0..n]);
    buf[prefix.len + n] = '\n';
    line(buf[0 .. prefix.len + n + 1]);
}

fn line(text: []const u8) void {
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
