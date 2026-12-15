//! Launcher exe: the app's first frame and nothing else. It opens the app's window, draws the
//! still ocean and "Actualizando" on the CPU (splash.zig), and starts the app from the two files
//! that sit next to it:
//!   - `<app>.dll`: Direct3D 11 and the whole app;
//!   - `<app>.pak`: the app's 3D models and their textures, which the DLL loads.
//! All three carry a semantic version and work together only with the same major (abi.zig).
//! While either file is missing, of another major or does not load, the exe stays on
//! "Actualizando" and looks again every 2 s, trying again as soon as one of the files changes.
//! Dev builds open the dev console first and report every step and every error there; the app
//! keeps writing to the same console.
//!
//! Files are handled with Win32 calls on UTF-16 paths: std.fs on Windows returns 64 KB path
//! buffers by value, which put ~200 KB of zeros into the exe.
const std = @import("std");
const builtin = @import("builtin");
const w = @import("win32");
const opts = @import("launcher_options");
const abi = @import("abi.zig");
const pak = @import("pak.zig");
const console = @import("console.zig");
const splash = @import("splash.zig");

pub const panic = if (builtin.mode == .ReleaseSmall) std.debug.no_panic else std.debug.FullPanic(std.debug.defaultPanic);

const dll_name = opts.app_name ++ ".dll";
const pak_name = opts.app_name ++ ".pak";
const max_path = 32768;
const poll_ms: u32 = 2000;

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
var dll_path: Path = .{};
var pak_path: Path = .{};
var show_buf: [4096]u8 = undefined;

const v = abi.launcher_version;

pub fn main() void {
    console.open();
    console.print("[launcher] {s} {d}.{d}.{d}: abro la ventana con el primer cuadro dibujado por CPU.", .{ opts.app_name, v.major, v.minor, v.patch });
    // Per-monitor v2 DPI awareness, as the app's window uses.
    _ = w.SetProcessDpiAwarenessContext(@as(isize, -4));
    const window = splash.start();
    if (window == null) console.print("[launcher] Sigo sin mi ventana: la app abrirá la suya al cargar.", .{});
    const code = run(window) catch |err| fail(err);
    w.ExitProcess(@bitCast(code));
}

/// Size and write time of a file, to notice when it changes. All zero when it is missing.
const Stamp = struct {
    exists: bool = false,
    size: u64 = 0,
    time: u64 = 0,

    fn of(path: *const Path) Stamp {
        var data: w.WIN32_FILE_ATTRIBUTE_DATA = undefined;
        if (w.GetFileAttributesExW(path.z(), 0, &data) == 0) return .{};
        return .{
            .exists = true,
            .size = (@as(u64, data.nFileSizeHigh) << 32) | data.nFileSizeLow,
            .time = (@as(u64, data.ftLastWriteTime.dwHighDateTime) << 32) | data.ftLastWriteTime.dwLowDateTime,
        };
    }
};

fn run(window: ?w.HWND) !i32 {
    const n = w.GetModuleFileNameW(null, &exe_dir.buf, max_path);
    if (n == 0 or n >= max_path) return error.ExeFolderUnknown;
    exe_dir.len = std.mem.lastIndexOfScalar(u16, exe_dir.buf[0..n], '\\') orelse return error.ExeFolderUnknown;
    exe_dir.buf[exe_dir.len] = 0;
    try dll_path.appendUtf16(exe_dir.buf[0..exe_dir.len]);
    try dll_path.append("\\" ++ dll_name);
    try pak_path.appendUtf16(exe_dir.buf[0..exe_dir.len]);
    try pak_path.append("\\" ++ pak_name);
    console.print("[launcher] Busco {s} y {s} en {s}", .{ dll_name, pak_name, exe_dir.show(&show_buf) });

    var last: ?[2]Stamp = null;
    while (true) {
        const now = [2]Stamp{ Stamp.of(&dll_path), Stamp.of(&pak_path) };
        if (last) |l| {
            if (std.meta.eql(l, now)) {
                w.Sleep(poll_ms);
                continue;
            }
            console.print("[launcher] Cambiaron los archivos de la app: pruebo de nuevo.", .{});
        }
        last = now;
        if (tryStart(window, now)) |code| return code;
        console.print("[launcher] Sigo en \"Actualizando\". Reviso cada {d} s si cambian {s} o {s}.", .{ poll_ms / 1000, dll_name, pak_name });
        w.Sleep(poll_ms);
    }
}

/// Starts the app when its files are there and match this exe. Returns its exit code once its
/// window closes, or null when the exe should stay on "Actualizando".
fn tryStart(window: ?w.HWND, stamps: [2]Stamp) ?i32 {
    if (!stamps[0].exists) console.print("[launcher] No encuentro {s} junto al exe.", .{dll_name});
    if (!stamps[1].exists) console.print("[launcher] No encuentro {s} junto al exe.", .{pak_name});
    if (!stamps[0].exists or !stamps[1].exists) return null;

    const pak_version = readPakVersion() catch |err| {
        console.print("[launcher] ERROR: no pude leer {s}: {s}", .{ pak_name, describe(err) });
        return null;
    };
    console.print("[launcher] {s} es la versión {d}.{d}.{d} ({d} KB).", .{ pak_name, pak_version.major, pak_version.minor, pak_version.patch, stamps[1].size / 1024 });
    if (pak_version.major != abi.major) {
        console.print("[launcher] Ese pak es de la versión mayor {d} y este exe de la {d}: hace falta el exe de esa versión.", .{ pak_version.major, abi.major });
        return null;
    }

    console.print("[launcher] Cargo {s} ({d} KB)...", .{ dll_name, stamps[0].size / 1024 });
    const module = load() catch |err| {
        console.print("[launcher] ERROR: no pude cargar {s}: {s}", .{ dll_path.show(&show_buf), describe(err) });
        return null;
    };
    const version_fn: abi.VersionFn = @ptrCast(w.GetProcAddress(module, abi.version_symbol) orelse return unload(module, error.NotAnApp));
    const run_fn: abi.RunFn = @ptrCast(w.GetProcAddress(module, abi.run_symbol) orelse return unload(module, error.NotAnApp));
    var app_version: abi.SemVer = .{ .major = 0, .minor = 0, .patch = 0 };
    version_fn(&app_version);
    console.print("[launcher] {s} es la versión {d}.{d}.{d}.", .{ dll_name, app_version.major, app_version.minor, app_version.patch });
    if (app_version.major != abi.major) {
        console.print("[launcher] Esa DLL es de la versión mayor {d} y este exe de la {d}: hace falta el exe de esa versión.", .{ app_version.major, abi.major });
        _ = w.FreeLibrary(module);
        return null;
    }

    console.print("[launcher] Abro la app: su ventana toma el lugar de la mía cuando tenga su primer cuadro.", .{});
    const host: abi.Host = .{
        .app_version = app_version,
        .pak_version = .{ .major = pak_version.major, .minor = pak_version.minor, .patch = pak_version.patch },
        .pak_path = pak_path.z(),
        .splash = window,
        .splash_done = if (window != null) splash.handOff else null,
    };
    const code = run_fn(&host);
    switch (code) {
        abi.exit_bad_pak => {
            console.print("[launcher] ERROR: la app no pudo leer {s} (dañado o de otra versión).", .{pak_name});
            _ = w.FreeLibrary(module);
            return null;
        },
        abi.exit_bad_host => {
            console.print("[launcher] ERROR: la DLL no acepta este exe (contrato distinto): hace falta el exe de su versión.", .{});
            _ = w.FreeLibrary(module);
            return null;
        },
        else => {},
    }
    console.print("[launcher] La app se cerró (código {d}).", .{code});
    return code;
}

fn unload(module: w.HINSTANCE, err: anyerror) ?i32 {
    console.print("[launcher] ERROR: {s}: {s}", .{ dll_name, describe(err) });
    _ = w.FreeLibrary(module);
    return null;
}

fn readPakVersion() !pak.Version {
    const raw = w.CreateFileW(pak_path.z(), w.GENERIC_READ, w.FILE_SHARE_READ, null, w.OPEN_EXISTING, 0, null);
    if (raw == w.INVALID_HANDLE_VALUE) return lastError();
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    defer _ = w.CloseHandle(h);
    var head: [pak.header_len]u8 = undefined;
    var got: u32 = 0;
    if (w.ReadFile(h, &head, head.len, &got, null) == 0) return lastError();
    const header = try pak.readHeader(head[0..got]);
    return header.version;
}

fn load() !w.HINSTANCE {
    // A file that isn't a valid DLL makes Windows show a "Bad Image" box and block until someone
    // closes it. Turn those boxes off while loading so the failure comes back as an error we log.
    var old_mode: u32 = 0;
    _ = w.SetThreadErrorMode(0x0001 | 0x8000, &old_mode); // SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX
    defer _ = w.SetThreadErrorMode(old_mode, null);
    // LOAD_WITH_ALTERED_SEARCH_PATH: the DLL's own dependencies resolve from its folder, then System32.
    return w.LoadLibraryExW(dll_path.z(), null, 0x00000008) orelse lastError();
}

fn lastError() anyerror {
    return switch (w.GetLastError()) {
        2, 3 => error.FileNotFound,
        5 => error.AccessDenied,
        32, 33 => error.FileBusy,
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
        error.NotAPak => "no es un pak de esta app",
        error.WrongFormat => "es un pak de un formato que este exe no conoce",
        error.Truncated => "está incompleto (¿descarga a medias?)",
        error.AccessDenied => "acceso denegado",
        error.FileBusy => "el archivo está en uso (¿se está copiando?)",
        error.FileNotFound => "no existe",
        error.ExeFolderUnknown => "no sé en qué carpeta está el exe",
        error.PathTooLong => "la ruta de la carpeta es demasiado larga",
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
