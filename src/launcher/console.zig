const std = @import("std");
const w = @import("win32");
const opts = @import("launcher_options");
const files = @import("files");

/// The exe's side of the dev console: the window thread and every other
/// thread only queue text; one writer thread talks to the console, so a
/// paused console never stops the app (see src/console_out.zig).
const queue = @import("console_out").Console(w);
var out: ?w.HANDLE = null;

/// Copy of the dev console in %LOCALAPPDATA%\<app>\logs\console.log, so the
/// developer can send the whole run. The exe empties it on every start (after
/// the single-instance check, so a second launch never wipes the running
/// app's log) and keeps it on close. Every line is one WriteFile with append
/// access: it is in the file the moment it is printed, so a crash keeps it.
/// core.dll appends to the same file; it finds the path in the process
/// environment variable below (see src/devtrace.zig).
pub const log_env = "SHARKO_CONSOLE_LOG";
pub const log_folder = "logs";
pub const log_name = "console.log";
var log_file: ?w.HANDLE = null;
var log_path: files.Path = .{};
/// Lines printed before the AppData folder is known (single instance, folder
/// move), written to the file as soon as it opens.
var early: [16 * 1024]u8 = undefined;
var early_len: usize = 0;
var log_lock: std.Thread.Mutex = .{};

pub fn open() void {
    if (!opts.devtools) return;
    const allocated = w.AllocConsole() != 0;
    const raw = w.CreateFileW(w.utf16z("CONOUT$"), w.GENERIC_READ | w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, 0, null);
    if (raw != w.INVALID_HANDLE_VALUE) out = @ptrFromInt(@as(usize, @bitCast(raw)));
    if (out) |h| {
        var info: w.CONSOLE_SCREEN_BUFFER_INFO = undefined;
        if (w.GetConsoleScreenBufferInfo(h, &info) != 0 and info.dwSize.Y < 3000)
            _ = w.SetConsoleScreenBufferSize(h, .{ .X = info.dwSize.X, .Y = 3000 });
    }
    _ = w.SetConsoleCtrlHandler(onCtrl, 1);
    if (!allocated) return;
    _ = w.SetConsoleTitleW(w.utf16z(opts.app_name ++ " · consola dev"));
    const hwnd = w.GetConsoleWindow() orelse return;
    if (w.GetSystemMenu(hwnd, 0)) |menu| _ = w.DeleteMenu(menu, w.SC_CLOSE, w.MF_BYCOMMAND);
    _ = w.SetWindowPos(hwnd, w.HWND_BOTTOM, 0, 0, 0, 0, w.SWP_NOMOVE | w.SWP_NOSIZE | w.SWP_NOACTIVATE);
}

pub fn print(comptime fmt: []const u8, args: anytype) void {
    if (!opts.devtools) return;
    var buf: [2048]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "[+{d} ms] " ++ fmt ++ "\n", .{sinceStartMs()} ++ args) catch return;
    line(text);
}

pub fn sinceStartMs() i64 {
    return @divTrunc(w.clockNow() - w.processStartClockNs(), std.time.ns_per_ms);
}

pub fn engineLog(text: [*]const u8, len: usize) callconv(.c) void {
    if (!opts.devtools) return;
    var buf: [2048]u8 = undefined;
    const prefix = std.fmt.bufPrint(&buf, "[+{d} ms] ", .{sinceStartMs()}) catch return;
    const n = @min(len, buf.len - 1 - prefix.len);
    @memcpy(buf[prefix.len..][0..n], text[0..n]);
    buf[prefix.len + n] = '\n';
    line(buf[0 .. prefix.len + n + 1]);
}

/// Empties (or creates) logs\console.log under `root` and starts copying the
/// console into it. Called once per start, as soon as the data folder exists.
pub fn startLog(root: []const u16) void {
    if (!opts.devtools) return;
    log_path.set(root) catch return;
    log_path.append("\\" ++ log_folder) catch return;
    _ = files.makeDir(log_path.z());
    log_path.append("\\" ++ log_name) catch return;
    const raw = w.CreateFileW(log_path.z(), w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.CREATE_ALWAYS, w.FILE_ATTRIBUTE_NORMAL, null);
    if (raw == w.INVALID_HANDLE_VALUE) return;
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    _ = w.CloseHandle(h);
    // Reopened with append access only, so every WriteFile (this exe's and
    // core.dll's, each with its own handle) lands whole at the end, in order.
    const app = w.CreateFileW(log_path.z(), w.FILE_APPEND_DATA, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_ALWAYS, w.FILE_ATTRIBUTE_NORMAL, null);
    if (app == w.INVALID_HANDLE_VALUE) return;
    log_lock.lock();
    log_file = @ptrFromInt(@as(usize, @bitCast(app)));
    writeLog(early[0..early_len]);
    early_len = 0;
    log_lock.unlock();
    _ = w.SetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral(log_env), log_path.z());
}

pub fn showLogPath(buf: []u8) ?[]const u8 {
    if (log_file == null) return null;
    return log_path.show(buf);
}

fn writeLog(text: []const u8) void {
    const h = log_file orelse return;
    if (text.len == 0) return;
    var wrote: u32 = 0;
    _ = w.WriteFile(h, text.ptr, @intCast(text.len), &wrote, null);
}

fn toLog(text: []const u8) void {
    log_lock.lock();
    defer log_lock.unlock();
    if (log_file != null) return writeLog(text);
    const n = @min(text.len, early.len - early_len);
    @memcpy(early[early_len..][0..n], text[0..n]);
    early_len += n;
}

fn line(text: []const u8) void {
    toLog(text);
    if (out == null) return;
    queue.write(text);
}

pub fn waitForEnter() void {
    if (!opts.devtools) return;
    print("Presiona Enter para cerrar esta ventana.", .{});
    queue.flush(2000);
    const raw = w.CreateFileW(w.utf16z("CONIN$"), w.GENERIC_READ | w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, 0, null);
    if (raw == w.INVALID_HANDLE_VALUE) return;
    const in: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    defer _ = w.CloseHandle(in);
    var buf: [64]u16 = undefined;
    var got: u32 = 0;
    _ = w.ReadConsoleW(in, &buf, buf.len, &got, null);
}

var ending = std.atomic.Value(bool).init(false);

fn onCtrl(kind: u32) callconv(.winapi) i32 {
    if (kind == w.CTRL_C_EVENT) return 1;
    exitNow(0, switch (kind) {
        1 => "Ctrl+Break en la consola",
        2 => "cerraste la consola",
        5 => "Windows cierra la sesión",
        6 => "Windows se apaga",
        else => "aviso de la consola",
    });
}

pub fn exitNow(code: u32, why: []const u8) noreturn {
    if (ending.swap(true, .acq_rel)) {
        while (true) w.Sleep(1000);
    }
    print("[launcher] Salgo ({s}): termino el proceso y suelto la consola.", .{why});
    if (opts.devtools) {
        queue.flush(150);
        if (w.CreateThread(null, 64 * 1024, detach, null, 0, null)) |t| {
            _ = w.WaitForSingleObject(t, 300);
            _ = w.CloseHandle(t);
        }
    }
    _ = w.TerminateProcess(w.GetCurrentProcess(), code);
    w.ExitProcess(code);
}

fn detach(_: ?*anyopaque) callconv(.winapi) u32 {
    _ = w.FreeConsole();
    return 0;
}
