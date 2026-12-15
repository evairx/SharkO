//! Launcher exe: the app's first frame and nothing else. It opens the app's window, draws the
//! still ocean and "Actualizando" on the CPU (splash.zig), and starts the app from the two files
//! that sit next to it, in that same window:
//!   - `<app>.dll`: Direct3D 11 and the whole app;
//!   - `<app>.pak`: the app's 3D models and their textures, which the DLL loads.
//! The three work together only when they carry the same contract (abi.zig). While either file is
//! missing, of another contract or does not load, the exe stays on "Actualizando": a watcher
//! thread looks again every 2 s and tries again as soon as one of the files changes.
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

const version = abi.parse(opts.version);

/// What the watcher thread hands to the main thread once the app's files are there and fit.
const Ready = struct {
    module: w.HINSTANCE,
    run_fn: abi.RunFn,
    app_version: abi.SemVer,
    pak_version: abi.SemVer,
};
var ready: Ready = undefined;
/// Set by the watcher with `ready`; the main thread takes it and starts the app.
var start_pending = std.atomic.Value(bool).init(false);
/// Wakes the main thread when it has no window whose messages it waits on.
var start_event: ?w.HANDLE = null;
/// Set by the main thread when the app refused to start: the watcher frees the DLL and keeps
/// looking.
var refused_event: ?w.HANDLE = null;
var window: ?w.HWND = null;

pub fn main() void {
    console.open();
    console.print("[launcher] {s} {d}.{d}.{d} (contrato {d}): abro la ventana con el primer cuadro dibujado por CPU.", .{ opts.app_name, version.major, version.minor, version.patch, abi.contract });
    // Per-monitor v2 DPI awareness, as the app's window uses.
    _ = w.SetProcessDpiAwarenessContext(@as(isize, -4));
    window = splash.open();
    if (window == null) console.print("[launcher] Sigo sin mi ventana: la app abrirá la suya al cargar.", .{});
    findFiles() catch |err| fail(err);
    start_event = w.CreateEventW(null, 0, 0, null) orelse fail(error.NoEvent);
    refused_event = w.CreateEventW(null, 0, 0, null) orelse fail(error.NoEvent);
    const t = w.CreateThread(null, 0, watchMain, null, 0, null) orelse fail(error.NoThread);
    _ = w.CloseHandle(t);

    // The main thread owns the window: it pumps its messages while the watcher looks for the
    // files, then starts the app here, which takes the window over and runs its own loop.
    if (window != null) {
        var msg: w.MSG = undefined;
        while (w.GetMessageW(&msg, null, 0, 0) > 0) {
            _ = w.TranslateMessage(&msg);
            _ = w.DispatchMessageW(&msg);
            // Checked here and not in the window procedure, so the app never starts inside one of
            // Windows' own loops (a drag of the window, its system menu); those return here first.
            if (start_pending.swap(false, .acq_rel)) startApp();
        }
        w.ExitProcess(0);
    }
    while (true) {
        _ = w.WaitForSingleObject(start_event.?, w.INFINITE);
        if (start_pending.swap(false, .acq_rel)) startApp();
    }
}

/// Runs the app from `ready`. Exits the process with the app's code once its window closes;
/// returns only when the app refused to start (it then never touched the window).
fn startApp() void {
    console.print("[launcher] Abro la app en esta misma ventana: dibuja ahí apenas tenga su primer cuadro.", .{});
    const host: abi.Host = .{
        .launcher_version = version,
        .app_version = ready.app_version,
        .pak_version = ready.pak_version,
        .pak_path = pak_path.z(),
        .window = window,
        .release_window = if (window != null) splash.release else null,
    };
    const code = ready.run_fn(&host);
    switch (code) {
        abi.exit_bad_pak => console.print("[launcher] ERROR: la app no pudo leer {s} (dañado o de otro contrato).", .{pak_name}),
        abi.exit_bad_host => console.print("[launcher] ERROR: la DLL no acepta este exe (contrato distinto): hace falta el exe que va con ella.", .{}),
        else => {
            console.print("[launcher] La app se cerró (código {d}).", .{code});
            w.ExitProcess(@bitCast(code));
        },
    }
    _ = w.SetEvent(refused_event.?);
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

fn findFiles() !void {
    const n = w.GetModuleFileNameW(null, &exe_dir.buf, max_path);
    if (n == 0 or n >= max_path) return error.ExeFolderUnknown;
    exe_dir.len = std.mem.lastIndexOfScalar(u16, exe_dir.buf[0..n], '\\') orelse return error.ExeFolderUnknown;
    exe_dir.buf[exe_dir.len] = 0;
    try dll_path.appendUtf16(exe_dir.buf[0..exe_dir.len]);
    try dll_path.append("\\" ++ dll_name);
    try pak_path.appendUtf16(exe_dir.buf[0..exe_dir.len]);
    try pak_path.append("\\" ++ pak_name);
    console.print("[launcher] Busco {s} y {s} en {s}", .{ dll_name, pak_name, exe_dir.show(&show_buf) });
}

/// The watcher thread: looks at the two files every 2 s and, when they changed, checks them and
/// loads the DLL; when they fit, hands them to the main thread and waits for its answer.
fn watchMain(_: ?*anyopaque) callconv(.winapi) u32 {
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
        if (prepare(now)) {
            start_pending.store(true, .release);
            if (window) |h| _ = w.PostMessageW(h, splash.WM_START, 0, 0) else _ = w.SetEvent(start_event.?);
            // The app runs on the main thread; this returns only if it refused to start.
            _ = w.WaitForSingleObject(refused_event.?, w.INFINITE);
            _ = w.FreeLibrary(ready.module);
        }
        console.print("[launcher] Sigo en \"Actualizando\". Reviso cada {d} s si cambian {s} o {s}.", .{ poll_ms / 1000, dll_name, pak_name });
        w.Sleep(poll_ms);
    }
}

/// Checks the app's files and loads the DLL into `ready`. False when the exe should stay on
/// "Actualizando".
fn prepare(stamps: [2]Stamp) bool {
    if (!stamps[0].exists) console.print("[launcher] No encuentro {s} junto al exe.", .{dll_name});
    if (!stamps[1].exists) console.print("[launcher] No encuentro {s} junto al exe.", .{pak_name});
    if (!stamps[0].exists or !stamps[1].exists) return false;

    const header = readPakHeader() catch |err| {
        console.print("[launcher] ERROR: no pude leer {s}: {s}", .{ pak_name, describe(err) });
        return false;
    };
    const pv = header.version;
    console.print("[launcher] {s} es la versión {d}.{d}.{d}, contrato {d} ({d} KB).", .{ pak_name, pv.major, pv.minor, pv.patch, header.contract, stamps[1].size / 1024 });
    if (header.contract != abi.contract) {
        console.print("[launcher] Ese pak es del contrato {d} y este exe del {d}: hace falta el exe que va con él.", .{ header.contract, abi.contract });
        return false;
    }

    console.print("[launcher] Cargo {s} ({d} KB)...", .{ dll_name, stamps[0].size / 1024 });
    const module = load() catch |err| {
        console.print("[launcher] ERROR: no pude cargar {s}: {s}", .{ dll_path.show(&show_buf), describe(err) });
        return false;
    };
    const version_fn: abi.VersionFn = @ptrCast(w.GetProcAddress(module, abi.version_symbol) orelse return unload(module, error.NotAnApp));
    const contract_fn: abi.ContractFn = @ptrCast(w.GetProcAddress(module, abi.contract_symbol) orelse return unload(module, error.OldDll));
    const run_fn: abi.RunFn = @ptrCast(w.GetProcAddress(module, abi.run_symbol) orelse return unload(module, error.NotAnApp));
    var app_version: abi.SemVer = .{ .major = 0, .minor = 0, .patch = 0 };
    version_fn(&app_version);
    const dll_contract = contract_fn();
    console.print("[launcher] {s} es la versión {d}.{d}.{d}, contrato {d}.", .{ dll_name, app_version.major, app_version.minor, app_version.patch, dll_contract });
    if (dll_contract != abi.contract) {
        console.print("[launcher] Esa DLL es del contrato {d} y este exe del {d}: hace falta el exe que va con ella.", .{ dll_contract, abi.contract });
        _ = w.FreeLibrary(module);
        return false;
    }
    ready = .{
        .module = module,
        .run_fn = run_fn,
        .app_version = app_version,
        .pak_version = .{ .major = pv.major, .minor = pv.minor, .patch = pv.patch },
    };
    return true;
}

fn unload(module: w.HINSTANCE, err: anyerror) bool {
    console.print("[launcher] ERROR: {s}: {s}", .{ dll_name, describe(err) });
    _ = w.FreeLibrary(module);
    return false;
}

fn readPakHeader() !pak.Header {
    const raw = w.CreateFileW(pak_path.z(), w.GENERIC_READ, w.FILE_SHARE_READ, null, w.OPEN_EXISTING, 0, null);
    if (raw == w.INVALID_HANDLE_VALUE) return lastError();
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    defer _ = w.CloseHandle(h);
    var head: [pak.header_len]u8 = undefined;
    var got: u32 = 0;
    if (w.ReadFile(h, &head, head.len, &got, null) == 0) return lastError();
    return pak.readHeader(head[0..got]);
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
        error.OldDll => "es una DLL de antes de los contratos: hace falta una nueva",
        error.NotAPak => "no es un pak de esta app",
        error.WrongFormat => "es un pak de un formato que este exe no conoce",
        error.Truncated => "está incompleto (¿descarga a medias?)",
        error.AccessDenied => "acceso denegado",
        error.FileBusy => "el archivo está en uso (¿se está copiando?)",
        error.FileNotFound => "no existe",
        error.ExeFolderUnknown => "no sé en qué carpeta está el exe",
        error.PathTooLong => "la ruta de la carpeta es demasiado larga",
        error.NoThread, error.NoEvent => "Windows no dejó crear el hilo que busca los archivos",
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
