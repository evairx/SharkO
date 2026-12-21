const std = @import("std");
const build_options = @import("build_options");
const motor = @import("motor");
const w = motor.win32;
const dev_console = build_options.devtools;

pub fn devPanic(msg: []const u8, first_trace_addr: ?usize) noreturn {
    _ = first_trace_addr;
    crash_console.write("\nLa app se cerró por un error: ");
    crash_console.write(msg);
    crash_console.write("\n");
    if (motor.window.exit.closing()) motor.window.exit.now(0, "error mientras la app se cerraba");
    crash_console.waitForEnter();
    w.ExitProcess(3);
}

pub const DevConsole = struct {
    out: ?w.HANDLE = null,
    allocated: bool = false,
    live_at: ?w.COORD = null,

    pub fn open(self: *DevConsole) void {
        if (!dev_console) return;
        self.allocated = w.AllocConsole() != 0;
        const raw = w.CreateFileW(w.utf16z("CONOUT$"), w.GENERIC_READ | w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, 0, null);
        if (raw != w.INVALID_HANDLE_VALUE) self.out = @ptrFromInt(@as(usize, @bitCast(raw)));
        if (!self.allocated) return;
        _ = w.SetConsoleTitleW(w.utf16z("SharkO · consola dev"));
        _ = w.SetConsoleCtrlHandler(null, 1);
        const hwnd = w.GetConsoleWindow() orelse return;
        if (w.GetSystemMenu(hwnd, 0)) |menu| _ = w.DeleteMenu(menu, w.SC_CLOSE, w.MF_BYCOMMAND);
        _ = w.SetWindowPos(hwnd, w.HWND_BOTTOM, 0, 0, 0, 0, w.SWP_NOMOVE | w.SWP_NOSIZE | w.SWP_NOACTIVATE);
    }

    pub fn watchCrashes(self: *const DevConsole) void {
        if (!dev_console) return;
        crash_console = self.*;
        _ = w.SetUnhandledExceptionFilter(onCrash);
        self.write("Consola dev de SharkO: aquí se ve lo que escribes, lo que envías y cualquier error.\n\n");
    }

    pub fn waitForEnter(self: *const DevConsole) void {
        if (self.out == null) return;
        self.write("Presiona Enter para cerrar esta ventana.\n");
        const raw = w.CreateFileW(w.utf16z("CONIN$"), w.GENERIC_READ | w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, 0, null);
        if (raw == w.INVALID_HANDLE_VALUE) return;
        const in: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
        defer _ = w.CloseHandle(in);
        var buf: [64]u16 = undefined;
        var got: u32 = 0;
        _ = w.ReadConsoleW(in, &buf, buf.len, &got, null);
    }

    pub fn close(self: *DevConsole) void {
        if (!dev_console) return;
        if (self.out) |out| _ = w.CloseHandle(out);
        self.out = null;
        if (self.allocated) _ = w.FreeConsole();
        self.allocated = false;
    }

    fn hex(self: *const DevConsole, v: usize) void {
        var buf: [2 + 16]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "0x{X}", .{v}) catch return;
        self.write(text);
    }

    pub fn typing(self: *DevConsole, text: []const u8) void {
        const out = self.out orelse return;
        self.clearLive();
        if (text.len == 0) return;
        var info: w.CONSOLE_SCREEN_BUFFER_INFO = undefined;
        if (w.GetConsoleScreenBufferInfo(out, &info) == 0) return;
        self.live_at = info.dwCursorPosition;
        // The live "> ..." line is redrawn on every key, so it stays out of
        // the log file; the sent message is logged by `message`.
        self.show("> ");
        self.show(text);
    }

    fn clearLive(self: *DevConsole) void {
        const out = self.out orelse return;
        const at = self.live_at orelse return;
        self.live_at = null;
        var info: w.CONSOLE_SCREEN_BUFFER_INFO = undefined;
        if (w.GetConsoleScreenBufferInfo(out, &info) == 0) return;
        const width: i32 = info.dwSize.X;
        const cur = info.dwCursorPosition;
        const cells = (@as(i32, cur.Y) - at.Y) * width + (@as(i32, cur.X) - at.X);
        if (cells > 0) {
            var filled: u32 = 0;
            _ = w.FillConsoleOutputCharacterW(out, ' ', @intCast(cells), at, &filled);
        }
        _ = w.SetConsoleCursorPosition(out, at);
    }

    pub fn attachment(self: *DevConsole, name: []const u8, path: []const u8) void {
        self.clearLive();
        self.write("[");
        self.write(name);
        self.write("](");
        self.write(path);
        self.write(")\n");
    }

    pub fn message(self: *DevConsole, text: []const u8) void {
        self.clearLive();
        if (text.len > 0) {
            self.write(text);
            self.write("\n");
        }
        self.write("\n");
    }

    /// Writes to the dev console and appends the same text to
    /// logs\console.log (motor.devtrace.log).
    pub fn write(self: *const DevConsole, text: []const u8) void {
        if (!dev_console) return;
        motor.devtrace.log(text);
        self.show(text);
    }

    fn show(self: *const DevConsole, text: []const u8) void {
        const out = self.out orelse return;
        var buf: [256]u16 = undefined;
        var len: usize = 0;
        var it = (std.unicode.Utf8View.init(text) catch return).iterator();
        while (it.nextCodepoint()) |cp| {
            if (len + 2 > buf.len) {
                _ = w.WriteConsoleW(out, &buf, @intCast(len), null, null);
                len = 0;
            }
            if (cp < 0x10000) {
                buf[len] = @intCast(cp);
                len += 1;
            } else {
                const v: u32 = cp - 0x10000;
                buf[len] = @intCast(0xD800 + (v >> 10));
                buf[len + 1] = @intCast(0xDC00 + (v & 0x3FF));
                len += 2;
            }
        }
        if (len > 0) _ = w.WriteConsoleW(out, &buf, @intCast(len), null, null);
    }
};

var crash_console: DevConsole = .{};

pub fn onCrash(info: *w.EXCEPTION_POINTERS) callconv(.winapi) i32 {
    const rec = info.ExceptionRecord;
    const at = @intFromPtr(rec.ExceptionAddress);
    var module: ?w.HINSTANCE = null;
    _ = w.GetModuleHandleExW(0x4 | 0x2, @ptrCast(&onCrash), &module);
    const base = @intFromPtr(module orelse w.GetModuleHandleW(null));
    crash_console.write("\nLa app se cerró por un error: código ");
    crash_console.hex(rec.ExceptionCode);
    if (at >= base and at - base < 64 << 20) {
        crash_console.write(" en app+");
        crash_console.hex(at - base);
    } else {
        crash_console.write(" en ");
        crash_console.hex(at);
    }
    crash_console.write("\n");
    if (motor.window.exit.closing()) motor.window.exit.now(0, "error mientras la app se cerraba");
    crash_console.waitForEnter();
    return w.EXCEPTION_EXECUTE_HANDLER;
}
