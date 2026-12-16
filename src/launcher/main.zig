//! Launcher exe: the app's first frame and nothing else. It opens the app's window, draws the
//! animated ocean and "Actualizando" on the CPU (splash.zig), and starts the app from its files in
//! %LOCALAPPDATA%\<app>\ (not next to the exe, which may sit on the Desktop), in that same window:
//!   - `core.dll`: Direct3D 11 and the whole app;
//!   - `assets.pak`: the app's 3D models and their textures, which the DLL loads.
//! A build's `<app>.dll` and `<app>.pak` next to the exe are copied there when that folder has none
//! (and, in local builds, which never update, whenever they change). The dev log goes there too.
//! The exe checks no versions: the DLL decides whether it runs on this exe and this pak (abi.zig),
//! since the exe stays the same for many releases. While either file is missing, the DLL does not
//! load or the app says no, the exe stays on "Actualizando": a watcher thread looks again every
//! 2 s and tries again as soon as one of the files changes.
//! Before loading them, the exe asks the Worker "versiones" for the latest version and downloads
//! the DLL and the pak when the ones it has aren't that version (update.zig).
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
const console = @import("console.zig");
const splash = @import("splash.zig");
const update = @import("update.zig");

pub const panic = if (builtin.mode == .ReleaseSmall) std.debug.no_panic else std.debug.FullPanic(std.debug.defaultPanic);

/// The app's files in its folder under %LOCALAPPDATA%, named as the Worker serves them.
const dll_name = "core.dll";
const pak_name = "assets.pak";
/// The same files as a build leaves them next to the exe.
const beside_dll_name = opts.app_name ++ ".dll";
const beside_pak_name = opts.app_name ++ ".pak";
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
var data_dir: Path = .{};
var beside_dll: Path = .{};
var beside_pak: Path = .{};
var copy_part: Path = .{};
var dll_path: Path = .{};
var pak_path: Path = .{};
var show_buf: [4096]u8 = undefined;

const version = abi.parse(opts.launcher_version);

/// What the watcher thread hands to the main thread once the app's files are there and fit.
const Ready = struct {
    module: w.HINSTANCE,
    run_fn: abi.RunFn,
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
    console.print("[launcher] {s} {d}.{d}.{d} (contrato de host {d}): abro la ventana con el primer cuadro dibujado por CPU.", .{ opts.app_name, version.major, version.minor, version.patch, abi.host_contract });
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
            // The app starts on the start message itself, taken by this loop: never inside one of
            // Windows' own loops (a drag of the window, its system menu), and with no start message
            // left in the queue for the app to find once the window is its own. One that such a
            // loop takes instead is dropped (splash.zig), and the watcher posts it again.
            if (msg.message == splash.WM_START) {
                if (start_pending.swap(false, .acq_rel)) startApp();
                continue;
            }
            _ = w.TranslateMessage(&msg);
            _ = w.DispatchMessageW(&msg);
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
        .pak_path = pak_path.z(),
        .window = window,
        .release_window = if (window != null) splash.release else null,
        .sea_sharks = if (window != null) splash.seaSharks else null,
    };
    const code = ready.run_fn(&host);
    switch (code) {
        abi.exit_bad_pak => console.print("[launcher] La DLL no acepta {s}: es de otra versión, está incompleto o dañado.", .{pak_name}),
        abi.exit_bad_host => console.print("[launcher] La DLL no corre en este exe (contrato de host {d}): hace falta un exe nuevo.", .{abi.host_contract}),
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
    try beside_dll.appendUtf16(exe_dir.buf[0..exe_dir.len]);
    try beside_dll.append("\\" ++ beside_dll_name);
    try beside_pak.appendUtf16(exe_dir.buf[0..exe_dir.len]);
    try beside_pak.append("\\" ++ beside_pak_name);

    // %LOCALAPPDATA%\<app>, created if missing. Without LOCALAPPDATA, the exe's own folder.
    const base = w.GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("LOCALAPPDATA"), &data_dir.buf, max_path);
    if (base != 0 and base < max_path) {
        data_dir.len = base;
        try data_dir.append("\\" ++ opts.app_name);
        if (w.CreateDirectoryW(data_dir.z(), null) == 0 and w.GetLastError() != 183) { // ERROR_ALREADY_EXISTS
            console.print("[launcher] No pude crear {s}: uso la carpeta del exe.", .{data_dir.show(&show_buf)});
            data_dir.len = 0;
        }
    }
    if (data_dir.len == 0) try data_dir.appendUtf16(exe_dir.buf[0..exe_dir.len]);
    try dll_path.appendUtf16(data_dir.buf[0..data_dir.len]);
    try dll_path.append("\\" ++ dll_name);
    try pak_path.appendUtf16(data_dir.buf[0..data_dir.len]);
    try pak_path.append("\\" ++ pak_name);
    console.print("[launcher] Los archivos de la app van en {s}", .{data_dir.show(&show_buf)});
    // The app's dev log (golayout.log) goes there too, not next to the exe.
    const log_var = std.unicode.utf8ToUtf16LeStringLiteral("GOLAYOUT_LOG");
    if (w.GetEnvironmentVariableW(log_var, null, 0) == 0) {
        copy_part.len = 0;
        copy_part.appendUtf16(data_dir.buf[0..data_dir.len]) catch return;
        copy_part.append("\\golayout.log") catch return;
        _ = w.SetEnvironmentVariableW(log_var, copy_part.z());
    }
}

/// Copies a build's `<app>.dll` and `<app>.pak` from next to the exe into the app's folder: when
/// the folder has none, and in local builds (which never update) whenever they differ. The copy
/// keeps the file's write time, so an unchanged file isn't copied again.
fn importBeside() void {
    importOne(&beside_dll, &dll_path, beside_dll_name, dll_name);
    importOne(&beside_pak, &pak_path, beside_pak_name, pak_name);
}

fn importOne(src: *const Path, dst: *const Path, comptime src_name: []const u8, comptime dst_name: []const u8) void {
    if (std.mem.eql(u16, src.buf[0..src.len], dst.buf[0..dst.len])) return;
    const from = Stamp.of(src);
    if (!from.exists) return;
    const to = Stamp.of(dst);
    if (to.exists and (update.enabled or std.meta.eql(from, to))) return;
    copy_part.len = 0;
    copy_part.appendUtf16(dst.buf[0..dst.len]) catch return;
    copy_part.append(".part") catch return;
    // Copied beside the target first, then put in place, so the folder never holds half a file.
    if (w.CopyFileW(src.z(), copy_part.z(), 0) == 0 or
        w.MoveFileExW(copy_part.z(), dst.z(), 0x1 | 0x8) == 0) // REPLACE_EXISTING | WRITE_THROUGH
    {
        _ = w.DeleteFileW(copy_part.z());
        console.print("[launcher] No pude copiar " ++ src_name ++ " a la carpeta de la app.", .{});
        return;
    }
    console.print("[launcher] Copié " ++ src_name ++ " de junto al exe como " ++ dst_name ++ ".", .{});
}

/// The watcher thread: looks at the two files every 2 s and, when they changed, checks them and
/// loads the DLL; when they fit, hands them to the main thread and waits for its answer.
fn watchMain(_: ?*anyopaque) callconv(.winapi) u32 {
    // The files as they were at the last try, and at the last look.
    var last: ?[2]Stamp = null;
    var seen: [2]Stamp = undefined;
    var blocked = false;
    importBeside();
    while (true) {
        if (!update.enabled) importBeside();
        // Before the DLL is loaded, and again every 30 s while the exe waits on "Actualizando":
        // bring the DLL and the pak up to the latest version the Worker publishes (update.zig).
        // A DLL or pak that the Worker says isn't the latest version is never loaded: the exe
        // waits on "Actualizando" until its download works.
        if (update.due()) blocked = update.check(dll_path.buf[0..dll_path.len], pak_path.buf[0..pak_path.len]) == .blocked;
        if (blocked) {
            w.Sleep(poll_ms);
            continue;
        }
        const now = [2]Stamp{ Stamp.of(&dll_path), Stamp.of(&pak_path) };
        if (last) |l| {
            if (std.meta.eql(l, now)) {
                w.Sleep(poll_ms);
                continue;
            }
            // A file that is still being copied changes between two looks: wait until it holds
            // still, so the app never starts from half a file.
            if (!std.meta.eql(seen, now)) {
                console.print("[launcher] Cambian los archivos de la app: espero a que terminen de copiarse.", .{});
                seen = now;
                w.Sleep(poll_ms);
                continue;
            }
            console.print("[launcher] Cambiaron los archivos de la app: pruebo de nuevo.", .{});
        }
        last = now;
        seen = now;
        if (prepare(now)) {
            start_pending.store(true, .release);
            if (window) |h| _ = w.PostMessageW(h, splash.WM_START, 0, 0) else _ = w.SetEvent(start_event.?);
            // The app runs on the main thread; this returns only if it refused to start. While
            // the start is still pending (a drag of the window took the start message), post it
            // again every 2 s.
            while (w.WaitForSingleObject(refused_event.?, poll_ms) != 0) {
                if (window) |h| {
                    if (start_pending.load(.acquire)) _ = w.PostMessageW(h, splash.WM_START, 0, 0);
                }
            }
            _ = w.FreeLibrary(ready.module);
        }
        console.print("[launcher] Sigo en \"Actualizando\". Reviso cada {d} s si cambian {s} o {s}.", .{ poll_ms / 1000, dll_name, pak_name });
        w.Sleep(poll_ms);
    }
}

/// Checks the app's files and loads the DLL into `ready`. False when the exe should stay on
/// "Actualizando".
fn prepare(stamps: [2]Stamp) bool {
    if (!stamps[0].exists) console.print("[launcher] No encuentro {s} en la carpeta de la app.", .{dll_name});
    if (!stamps[1].exists) console.print("[launcher] No encuentro {s} en la carpeta de la app.", .{pak_name});
    if (!stamps[0].exists or !stamps[1].exists) return false;

    console.print("[launcher] Cargo {s} ({d} KB)...", .{ dll_name, stamps[0].size / 1024 });
    const module = load() catch |err| {
        console.print("[launcher] ERROR: no pude cargar {s}: {s}", .{ dll_path.show(&show_buf), describe(err) });
        return false;
    };
    const run_fn: abi.RunFn = @ptrCast(w.GetProcAddress(module, abi.run_symbol) orelse return unload(module, error.NotAnApp));
    // The DLL's version, for the console only.
    if (w.GetProcAddress(module, abi.version_symbol)) |p| {
        const version_fn: abi.VersionFn = @ptrCast(p);
        var v: abi.SemVer = .{ .major = 0, .minor = 0, .patch = 0 };
        version_fn(&v);
        console.print("[launcher] {s} es la versión {d}.{d}.{d}.", .{ dll_name, v.major, v.minor, v.patch });
    }
    ready = .{ .module = module, .run_fn = run_fn };
    return true;
}

fn unload(module: w.HINSTANCE, err: anyerror) bool {
    console.print("[launcher] ERROR: {s}: {s}", .{ dll_name, describe(err) });
    _ = w.FreeLibrary(module);
    return false;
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
