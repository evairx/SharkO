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
    allocated: bool = false,

    const out = motor.devtrace.console;

    pub fn open(self: *DevConsole) void {
        if (!dev_console) return;
        self.allocated = w.AllocConsole() != 0;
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
        if (!dev_console) return;
        self.write("Presiona Enter para cerrar esta ventana.\n");
        out.flush(2000);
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
        if (self.allocated) _ = w.FreeConsole();
        self.allocated = false;
    }

    fn hex(self: *const DevConsole, v: usize) void {
        var buf: [2 + 16]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "0x{X}", .{v}) catch return;
        self.write(text);
    }

    /// The live "> ..." line, redrawn on every key, stays out of the log
    /// file; the sent message is logged by `message`.
    pub fn typing(self: *DevConsole, text: []const u8) void {
        _ = self;
        if (!dev_console) return;
        out.live(text);
    }

    pub fn attachment(self: *DevConsole, name: []const u8, path: []const u8) void {
        if (!dev_console) return;
        out.live("");
        self.write("[");
        self.write(name);
        self.write("](");
        self.write(path);
        self.write(")\n");
    }

    pub fn message(self: *DevConsole, text: []const u8) void {
        if (!dev_console) return;
        out.live("");
        if (text.len > 0) {
            self.write(text);
            self.write("\n");
        }
        self.write("\n");
    }

    /// Writes to the dev console and appends the same text to
    /// logs\console.log (motor.devtrace.log). Never waits for the console.
    pub fn write(self: *const DevConsole, text: []const u8) void {
        _ = self;
        if (!dev_console) return;
        motor.devtrace.log(text);
        out.write(text);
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
