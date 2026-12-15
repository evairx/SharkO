//! Launcher exe. The app lives in a DLL (`<app>.dll`) that sits next to this exe:
//!   - if that DLL is there and is at least as new as the one this exe carries, it is loaded;
//!     so dropping a newer DLL from a release next to an older exe updates the app;
//!   - if it is missing, older, or does not load, the exe writes the DLL it carries next to
//!     itself (or to %TEMP% when that folder can't be written) and loads that one.
//! Local builds (version 0) always run the DLL they carry.
//! Dev builds open the dev console first and report every step there; the app keeps writing
//! to the same console.
//!
//! Files are handled with Win32 calls on UTF-16 paths: std.fs on Windows returns 64 KB path
//! buffers by value, which put ~200 KB of zeros into the exe.
const std = @import("std");
const builtin = @import("builtin");
const w = @import("win32");
const opts = @import("launcher_options");
const payload = @import("payload");
const abi = @import("abi.zig");

pub const panic = if (builtin.mode == .ReleaseSmall) std.debug.no_panic else std.debug.FullPanic(std.debug.defaultPanic);

const dll_name = opts.app_name ++ ".dll";
const max_path = 32768;

/// A UTF-16 path with room to append to it.
const Path = struct {
    buf: [max_path:0]u16 = undefined,
    len: usize = 0,

    fn z(self: *const Path) [*:0]const u16 {
        return @ptrCast(&self.buf);
    }

    fn append(self: *Path, comptime ascii: []const u8) !void {
        try self.appendUtf16(std.unicode.utf8ToUtf16LeStringLiteral(ascii));
    }

    fn appendUtf16(self: *Path, s: []const u16) !void {
        if (self.len + s.len >= max_path) return error.PathTooLong;
        @memcpy(self.buf[self.len..][0..s.len], s);
        self.len += s.len;
        self.buf[self.len] = 0;
    }

    /// The path as UTF-8, for the console.
    fn show(self: *const Path, out: []u8) []const u8 {
        var n: usize = 0;
        var it = std.unicode.Wtf16LeIterator.init(self.buf[0..self.len]);
        while (it.nextCodepoint()) |cp| {
            const len = std.unicode.utf8CodepointSequenceLength(cp) catch break;
            if (n + len > out.len) break;
            _ = std.unicode.wtf8Encode(cp, out[n..]) catch break;
            n += len;
        }
        return out[0..n];
    }
};

// Globals, so the 64 KB path buffers live in .bss and not on the stack or in the file.
var exe_dir: Path = .{};
var beside: Path = .{};
var temp_path: Path = .{};
var tmp_path: Path = .{};
var show_buf: [4096]u8 = undefined;

pub fn main() void {
    console.open();
    const code = run() catch |err| fail(err);
    w.ExitProcess(@bitCast(code));
}

const Loaded = struct {
    module: w.HINSTANCE,
    version: u32,
    run: abi.RunFn,
};

fn run() !i32 {
    console.print("[launcher] {s} versión {d} (trae su DLL adentro, {d} KB)", .{ opts.app_name, opts.version, payload.data.len / 1024 });

    const n = w.GetModuleFileNameW(null, &exe_dir.buf, max_path);
    if (n == 0 or n >= max_path) return error.ExeFolderUnknown;
    exe_dir.len = std.mem.lastIndexOfScalar(u16, exe_dir.buf[0..n], '\\') orelse return error.ExeFolderUnknown;
    exe_dir.buf[exe_dir.len] = 0;
    try beside.appendUtf16(exe_dir.buf[0..exe_dir.len]);
    try beside.append("\\" ++ dll_name);
    console.print("[launcher] Buscando {s} en {s}", .{ dll_name, exe_dir.show(&show_buf) });

    var loaded: ?Loaded = null;
    if (w.GetFileAttributesW(beside.z()) != 0xFFFFFFFF) {
        console.print("[launcher] Encontré {s} junto al exe.", .{dll_name});
        if (opts.version == 0 and !sameAsEmbedded(&beside)) {
            console.print("[launcher] Build local: uso la DLL que trae este exe en vez de esa.", .{});
        } else if (load(&beside)) |l| {
            if (l.version < opts.version) {
                console.print("[launcher] Esa DLL es la versión {d}, más vieja que la que trae el exe ({d}): uso la del exe.", .{ l.version, opts.version });
                _ = w.FreeLibrary(l.module);
            } else {
                loaded = l;
            }
        } else |err| {
            console.print("[launcher] ERROR: no pude cargar {s}: {s}", .{ beside.show(&show_buf), describe(err) });
        }
    } else {
        console.print("[launcher] No hay {s} junto al exe.", .{dll_name});
    }

    var path: *const Path = &beside;
    if (loaded == null) {
        console.print("[launcher] Extraigo la DLL que trae el exe (versión {d}) a {s}", .{ opts.version, beside.show(&show_buf) });
        writeEmbedded(&beside) catch |err| {
            console.print("[launcher] ERROR: no pude escribir {s}: {s}", .{ beside.show(&show_buf), describe(err) });
            try tempDllPath(&temp_path);
            path = &temp_path;
            console.print("[launcher] La extraigo en su lugar a {s}", .{temp_path.show(&show_buf)});
            writeEmbedded(&temp_path) catch |err2| {
                console.print("[launcher] ERROR: tampoco pude escribir {s}: {s}", .{ temp_path.show(&show_buf), describe(err2) });
                return err2;
            };
        };
        loaded = load(path) catch |err| {
            console.print("[launcher] ERROR: no pude cargar la DLL que trae el exe: {s}", .{describe(err)});
            return err;
        };
    }

    const app = loaded.?;
    console.print("[launcher] Cargué la versión {d} desde {s}. Abriendo la app...", .{ app.version, path.show(&show_buf) });
    const host: abi.Host = .{ .app_version = app.version, .launcher_version = opts.version };
    const code = app.run(&host);
    console.print("[launcher] La app se cerró (código {d}).", .{code});
    return code;
}

fn load(path: *const Path) !Loaded {
    // A file that isn't a valid DLL makes Windows show a "Bad Image" box and block until someone
    // closes it. Turn those boxes off while loading so the failure comes back as an error we log.
    var old_mode: u32 = 0;
    _ = w.SetThreadErrorMode(0x0001 | 0x8000, &old_mode); // SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX
    defer _ = w.SetThreadErrorMode(old_mode, null);
    // LOAD_WITH_ALTERED_SEARCH_PATH: the DLL's own dependencies resolve from its folder, then System32.
    const module = w.LoadLibraryExW(path.z(), null, 0x00000008) orelse return lastError();
    errdefer _ = w.FreeLibrary(module);
    const abi_fn: abi.AbiFn = @ptrCast(w.GetProcAddress(module, abi.abi_symbol) orelse return error.NotAnApp);
    const dll_abi = abi_fn();
    if (dll_abi != abi.version) {
        console.print("[launcher] Esa DLL usa el contrato {d} y este exe el {d}: hace falta el exe de la misma release.", .{ dll_abi, abi.version });
        return error.WrongAbi;
    }
    const version_fn: abi.VersionFn = @ptrCast(w.GetProcAddress(module, abi.version_symbol) orelse return error.NotAnApp);
    const run_fn: abi.RunFn = @ptrCast(w.GetProcAddress(module, abi.run_symbol) orelse return error.NotAnApp);
    return .{ .module = module, .version = version_fn(), .run = run_fn };
}

/// Writes the DLL this exe carries to `path`, through `<path>.tmp`, so a failed write never
/// leaves half a DLL behind.
fn writeEmbedded(path: *const Path) !void {
    tmp_path = path.*;
    try tmp_path.append(".tmp");
    const raw = w.CreateFileW(tmp_path.z(), w.GENERIC_WRITE, 0, null, w.CREATE_ALWAYS, 0, null);
    if (raw == w.INVALID_HANDLE_VALUE) return lastError();
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    var off: usize = 0;
    while (off < payload.data.len) {
        const chunk: u32 = @intCast(@min(payload.data.len - off, 1 << 20));
        var written: u32 = 0;
        if (w.WriteFile(h, payload.data.ptr + off, chunk, &written, null) == 0 or written == 0) {
            const err = lastError();
            _ = w.CloseHandle(h);
            _ = w.DeleteFileW(tmp_path.z());
            return err;
        }
        off += written;
    }
    _ = w.CloseHandle(h);
    // MOVEFILE_REPLACE_EXISTING
    if (w.MoveFileExW(tmp_path.z(), path.z(), 0x1) == 0) {
        const err = lastError();
        _ = w.DeleteFileW(tmp_path.z());
        return err;
    }
}

fn sameAsEmbedded(path: *const Path) bool {
    const raw = w.CreateFileW(path.z(), w.GENERIC_READ, w.FILE_SHARE_READ, null, w.OPEN_EXISTING, 0, null);
    if (raw == w.INVALID_HANDLE_VALUE) return false;
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    defer _ = w.CloseHandle(h);
    var size: w.LARGE_INTEGER = undefined;
    if (w.GetFileSizeEx(h, &size) == 0 or size.QuadPart != payload.data.len) return false;
    var buf: [16 * 1024]u8 = undefined;
    var off: usize = 0;
    while (off < payload.data.len) {
        var got: u32 = 0;
        const want: u32 = @intCast(@min(buf.len, payload.data.len - off));
        if (w.ReadFile(h, &buf, want, &got, null) == 0 or got == 0) return false;
        if (!std.mem.eql(u8, buf[0..got], payload.data[off..][0..got])) return false;
        off += got;
    }
    return true;
}

fn tempDllPath(path: *Path) !void {
    const n = w.GetEnvironmentVariableW(w.utf16z("TEMP"), &path.buf, max_path);
    if (n == 0 or n >= max_path) return error.NoTempFolder;
    path.len = n;
    try path.append("\\" ++ opts.app_name ++ "-");
    var num: [16]u8 = undefined;
    const digits = std.fmt.bufPrint(&num, "{d}", .{opts.version}) catch unreachable;
    for (digits) |c| try path.appendUtf16(&.{c});
    try path.append(".dll");
}

fn lastError() anyerror {
    return switch (w.GetLastError()) {
        2, 3 => error.FileNotFound,
        5 => error.AccessDenied,
        32, 33 => error.FileBusy,
        112 => error.DiskFull,
        126 => error.MissingDependency,
        193 => error.NotADll,
        else => error.Unexpected,
    };
}

fn describe(err: anyerror) []const u8 {
    return switch (err) {
        error.NotADll => "no es una DLL de Windows de 64 bits válida (¿descarga incompleta?)",
        error.MissingDependency => "le falta un archivo que necesita para cargar",
        error.NotAnApp => "no es una DLL de esta app",
        error.WrongAbi => "es de un contrato distinto al de este exe",
        error.AccessDenied => "acceso denegado (¿la carpeta es de solo lectura?)",
        error.FileBusy => "el archivo está en uso por otra instancia de la app",
        error.DiskFull => "no queda espacio en el disco",
        error.FileNotFound => "no existe la carpeta",
        else => @errorName(err),
    };
}

fn fail(err: anyerror) noreturn {
    if (opts.devtools) {
        console.print("[launcher] No se pudo iniciar la aplicación: {s}", .{describe(err)});
        console.waitForEnter();
    } else {
        var buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "No se pudo iniciar la aplicación: {s}.", .{describe(err)}) catch "No se pudo iniciar la aplicación.";
        var wbuf: [256:0]u16 = undefined;
        const n = std.unicode.utf8ToUtf16Le(&wbuf, msg) catch 0;
        wbuf[n] = 0;
        _ = w.MessageBoxW(null, &wbuf, w.utf16z(opts.app_name), w.MB_OK | w.MB_ICONERROR);
    }
    w.ExitProcess(1);
}

/// Dev builds: the console the app's dev console then keeps using (the app finds it open and
/// writes to it). Release builds compile this out.
const console = struct {
    var out: ?w.HANDLE = null;

    fn open() void {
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

    fn print(comptime fmt: []const u8, args: anytype) void {
        if (!opts.devtools) return;
        const h = out orelse return;
        var buf: [2048]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
        var wbuf: [2048]u16 = undefined;
        const n = std.unicode.wtf8ToWtf16Le(&wbuf, text) catch return;
        _ = w.WriteConsoleW(h, &wbuf, @intCast(n), null, null);
    }

    fn waitForEnter() void {
        print("Presiona Enter para cerrar esta ventana.", .{});
        const raw = w.CreateFileW(w.utf16z("CONIN$"), w.GENERIC_READ | w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, 0, null);
        if (raw == w.INVALID_HANDLE_VALUE) return;
        const in: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
        defer _ = w.CloseHandle(in);
        var buf: [64]u16 = undefined;
        var got: u32 = 0;
        _ = w.ReadConsoleW(in, &buf, buf.len, &got, null);
    }
};
