//! Launcher exe: the app's first frame and nothing else. It opens the app's window, draws the
//! animated ocean and the loader on the CPU (splash.zig), and starts the app in that same
//! window from its set in %LOCALAPPDATA%\<app>\latest\ (not next to the exe, which may sit on the
//! Desktop):
//!   - `engine.dll`: the app's engine (src/engine/), loaded first. It owns the local database
//!     (data\cache.db: version cache and update block) and brings the set up to date;
//!   - `core.dll`: Direct3D 11 and the whole app;
//!   - `assets.pak`: the app's 3D models and their textures, which the core loads.
//! The exe carries none of them: on the first run (latest\ without engine.dll) its watcher thread
//! downloads engine.dll from the Worker, checked against the size and SHA-256 the Worker gives, and
//! the engine brings the rest. Folders and updates: sets.zig.
//!
//! At launch, before the window: a complete set waiting in update\ becomes latest\ (and the old
//! one old\); when it brings a new exe, the new exe starts and this one ends. Then engine.dll
//! loads and looks at latest\ (`peek`, no network): when latest\ holds a whole set this exe may
//! run, the first frame shows only the spinner and the watcher thread loads the core at once,
//! whatever the age of the engine's cache; the engine checks the Worker in the background once the
//! app runs and leaves a new version in update\ for the next launch. Otherwise (the first run, or
//! a set that isn't whole) the first frame says "Actualizando" and the watcher asks the engine what
//! to do (src/engine/api.zig, `Plan`): load the core, move a set it just downloaded into latest\
//! and ask again, wait (download failed, or this exe can't run the latest version and the new one
//! isn't here yet), or ask for a restart with a "Reiniciar" button.
//! A build's `<app>.dll`, `<app>.pak` and `<app>.engine.dll` next to the exe are copied into
//! latest\ when it has none (and, in local builds, which never update, whenever they change).
//! Dev builds open the dev console first and report every step there (no log file); the app keeps
//! writing to the same console.
//!
//! Files are handled with Win32 calls on UTF-16 paths: std.fs on Windows returns 64 KB path
//! buffers by value, which put ~200 KB of zeros into the exe.
const std = @import("std");
const builtin = @import("builtin");
const w = @import("win32");
const opts = @import("launcher_options");
const api = @import("engine_api");
const files = @import("files");
const net = @import("engine_net");
const abi = @import("abi.zig");
const console = @import("console.zig");
const splash = @import("splash.zig");
const sets = @import("sets.zig");

pub const panic = if (builtin.mode == .ReleaseSmall) std.debug.no_panic else std.debug.FullPanic(std.debug.defaultPanic);

comptime {
    // The core reads the engine's table through abi.EngineHead.
    if (@offsetOf(api.Api, "size") != @offsetOf(abi.EngineHead, "size") or
        @offsetOf(api.Api, "contract") != @offsetOf(abi.EngineHead, "contract")) @compileError("engine table and EngineHead differ");
}

/// The same files as a build leaves them next to the exe.
const beside_dll_name = opts.app_name ++ ".dll";
const beside_pak_name = opts.app_name ++ ".pak";
const beside_engine_name = opts.app_name ++ ".engine.dll";
const poll_ms: u32 = 2000;
/// Between tries to download engine.dll on the first run.
const engine_retry_ms: u32 = 5000;

const Path = files.Path;

// Globals, so the 64 KB path buffers live in .bss and not on the stack or in the file.
var beside_dll: Path = .{};
var beside_pak: Path = .{};
var beside_engine: Path = .{};
var dll_path: Path = .{};
var pak_path: Path = .{};
var engine_path: Path = .{};
var part: Path = .{};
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
/// looking. `refused_code` says why.
var refused_event: ?w.HANDLE = null;
var refused_code: i32 = 0;
var window: ?w.HWND = null;

/// engine.dll, loaded from latest\.
var engine_module: ?w.HINSTANCE = null;
var engine: ?*const api.Api = null;
/// The exe on disk was replaced by a newer one during this run.
var exe_replaced = false;
/// The engine's cache said, before the first frame, that latest\ is the latest version: the
/// watcher loads the core without asking the engine again.
var cache_says_load = false;

pub fn main() void {
    console.open();
    sets.init() catch |err| fail(err);
    console.print("[launcher] {s} {d}.{d}.{d} (contrato de exe {d}): abro la ventana con el primer cuadro dibujado por CPU.", .{ opts.app_name, version.major, version.minor, version.patch, opts.exe_contract });
    console.print("[launcher] Los archivos de la app van en {s}", .{sets.showRoot()});
    sets.waitForParent();
    sets.deleteOldExe();
    sets.deleteOldLogs();
    sets.migrateFlat();
    findFiles() catch |err| fail(err);
    // A set the engine left in update\ (the app was open then) becomes latest\ now, before
    // anything of it is loaded. With a new exe in it, the new exe takes it from here.
    if (sets.apply().exe_replaced) sets.relaunch();

    // engine.dll and its cache come first, before the first frame: they decide what it says.
    importBeside();
    cache_says_load = checkCache();
    splash.setMode(if (cache_says_load) .loading else .updating);
    console.print("[launcher] Primer cuadro: {s}.", .{if (cache_says_load) "solo el spinner, latest\\ está completo" else "\"Actualizando\""});

    // Per-monitor v2 DPI awareness, as the app's window uses.
    _ = w.SetProcessDpiAwarenessContext(@as(isize, -4));
    window = splash.open();
    if (window == null) console.print("[launcher] Sigo sin mi ventana: la app abrirá la suya al cargar.", .{});
    start_event = w.CreateEventW(null, 0, 0, null) orelse fail(error.NoEvent);
    refused_event = w.CreateEventW(null, 0, 0, null) orelse fail(error.NoEvent);
    const t = w.CreateThread(null, 0, watchMain, null, 0, null) orelse fail(error.NoThread);
    _ = w.CloseHandle(t);

    // The main thread owns the window: it pumps its messages while the watcher prepares the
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
            if (msg.message == splash.WM_RESTART) sets.relaunch();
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
        .host_contract = opts.exe_contract,
        .launcher_version = version,
        .pak_path = pak_path.z(),
        .window = window,
        .release_window = if (window != null) splash.release else null,
        .sea_sharks = if (window != null) splash.seaSharks else null,
        .engine = if (engine) |e| @ptrCast(e) else null,
    };
    const code = ready.run_fn(&host);
    switch (code) {
        abi.exit_bad_pak => console.print("[launcher] El core no acepta assets.pak: es de otra versión, está incompleto o dañado.", .{}),
        abi.exit_bad_host => console.print("[launcher] El core no corre en este exe (contrato {d}): hace falta un exe nuevo.", .{opts.exe_contract}),
        abi.exit_needs_restart => console.print("[launcher] El core necesita un engine más nuevo que el cargado: hace falta reiniciar.", .{}),
        else => {
            console.print("[launcher] La app se cerró (código {d}).", .{code});
            // Ends here, without the DLLs' own goodbyes: a driver's or WinHTTP's that waits on a
            // thread ExitProcess already stopped would leave the process, and the dev console,
            // open with no window.
            _ = w.TerminateProcess(w.GetCurrentProcess(), @bitCast(code));
            w.ExitProcess(@bitCast(code));
        },
    }
    refused_code = code;
    _ = w.SetEvent(refused_event.?);
}

fn findFiles() !void {
    try beside_dll.join(&sets.exe_dir, beside_dll_name);
    try beside_pak.join(&sets.exe_dir, beside_pak_name);
    try beside_engine.join(&sets.exe_dir, beside_engine_name);
    try sets.inLatest(&dll_path, api.core_file);
    try sets.inLatest(&pak_path, api.pak_file);
    try sets.inLatest(&engine_path, api.engine_file);
}

/// Copies a build's `<app>.dll`, `<app>.pak` and `<app>.engine.dll` from next to the exe into
/// latest\: when it has none, and in local builds (which never update) whenever they differ. The
/// copy keeps the file's write time, so an unchanged file isn't copied again.
fn importBeside() void {
    importOne(&beside_dll, &dll_path, beside_dll_name, api.core_file);
    importOne(&beside_pak, &pak_path, beside_pak_name, api.pak_file);
    importOne(&beside_engine, &engine_path, beside_engine_name, api.engine_file);
}

fn importOne(src: *const Path, dst: *const Path, comptime src_name: []const u8, comptime dst_name: []const u8) void {
    const from = files.Stamp.of(src.z());
    if (!from.exists) return;
    const to = files.Stamp.of(dst.z());
    if (to.exists and (opts.update_enabled or std.meta.eql(from, to))) return;
    _ = files.makeDir(sets.latest.z());
    part.set(dst.slice()) catch return;
    part.append(".part") catch return;
    // Copied beside the target first, then put in place, so the folder never holds half a file.
    if (w.CopyFileW(src.z(), part.z(), 0) == 0 or !files.moveReplace(part.z(), dst.z())) {
        _ = w.DeleteFileW(part.z());
        console.print("[launcher] No pude copiar " ++ src_name ++ " a latest\\.", .{});
        return;
    }
    console.print("[launcher] Copié " ++ src_name ++ " de junto al exe como latest\\" ++ dst_name ++ ".", .{});
}

// --- engine.dll.

/// Loads latest\engine.dll; on the first run (none there, or one that doesn't load) downloads the
/// latest version's engine first. False when there is no engine yet: the caller shows
/// "Actualizando" and tries again later.
fn loadEngine() bool {
    if (openEngine()) return true else |err| {
        if (files.Stamp.of(engine_path.z()).exists) console.print("[launcher] latest\\engine.dll no sirve: {s}.", .{describe(err)});
    }
    if (!opts.update_enabled) {
        console.print("[launcher] Build local: falta " ++ beside_engine_name ++ " junto al exe.", .{});
        return false;
    }
    downloadEngine() catch |err| {
        if (err == error.Offline) offline = true;
        console.print("[launcher] No pude bajar engine.dll: {s}.", .{describe(err)});
        return false;
    };
    offline = false;
    if (openEngine()) return true else |err| {
        console.print("[launcher] ERROR: el engine.dll que bajé no sirve: {s}.", .{describe(err)});
        return false;
    }
}

/// The last try to reach the Worker for engine.dll failed for lack of connection.
var offline = false;

/// Collects a short text answer (the Worker's description of a version).
const TextSink = struct {
    buf: [4096]u8 = undefined,
    len: usize = 0,
    pub const WriteError = error{TooLarge};

    pub fn write(self: *TextSink, bytes: []const u8) WriteError!void {
        if (self.len + bytes.len > self.buf.len) return error.TooLarge;
        @memcpy(self.buf[self.len..][0..bytes.len], bytes);
        self.len += bytes.len;
    }
};

/// Writes a download to its file and hashes it on the way.
const FileSink = struct {
    h: w.HANDLE,
    hasher: std.crypto.hash.sha2.Sha256 = std.crypto.hash.sha2.Sha256.init(.{}),
    total: u64 = 0,
    limit: u64,
    pub const WriteError = error{ SizeMismatch, WriteFailed };

    pub fn write(self: *FileSink, bytes: []const u8) WriteError!void {
        self.total += bytes.len;
        if (self.total > self.limit) return error.SizeMismatch;
        self.hasher.update(bytes);
        if (!files.writeAll(self.h, bytes)) return error.WriteFailed;
    }
};

const agent = std.unicode.utf8ToUtf16LeStringLiteral(opts.app_name ++ "-exe");

/// Asks the Worker for the latest version and downloads its engine.dll into latest\ through
/// `.part`, checked against the size and SHA-256 the Worker gives.
fn downloadEngine() !void {
    const target = net.Target.parse(opts.update_host) orelse return error.BadHost;
    console.print("[launcher] Primera vez: pido engine.dll al servidor de versiones ({s})...", .{opts.update_env});
    var text: TextSink = .{};
    try net.get(&target, agent, "v: latest\r\nenv: " ++ opts.update_env ++ "\r\nAccept: text/plain\r\n", &text);
    const answer = text.buf[0..text.len];
    const m = files.Manifest.parse(answer) orelse return error.BadAnswer;
    const e = m.entries[0];
    if (!e.present) return error.NoEngine;
    if (contractIn(answer, "engine_contract")) |c| {
        if (c < abi.engine_contract) return error.EngineTooOld;
    }
    _ = files.makeDir(sets.latest.z());
    part.set(engine_path.slice()) catch return error.PathTooLong;
    part.append(".part") catch return error.PathTooLong;
    var hbuf: [160]u8 = undefined;
    const headers = std.fmt.bufPrint(&hbuf, "v: {s}\r\nenv: " ++ opts.update_env ++ "\r\nf: " ++ api.engine_file ++ "\r\n", .{m.ver()}) catch return error.BadAnswer;
    const h = files.createWrite(part.z()) orelse return error.WriteFailed;
    var sink: FileSink = .{ .h = h, .limit = e.size };
    const got = net.get(&target, agent, headers, &sink);
    const flushed = w.FlushFileBuffers(h) != 0;
    _ = w.CloseHandle(h);
    errdefer _ = w.DeleteFileW(part.z());
    try got;
    if (!flushed) return error.WriteFailed;
    if (sink.total != e.size) return error.SizeMismatch;
    var sum: [32]u8 = undefined;
    sink.hasher.final(&sum);
    if (!std.mem.eql(u8, &sum, &e.sha)) return error.HashMismatch;
    if (!files.moveReplace(part.z(), engine_path.z())) return error.WriteFailed;
    console.print("[launcher] Bajé engine.dll de la versión {s} ({d} KB) a latest\\.", .{ m.ver(), e.size / 1024 });
}

/// The number after `<key>=` on a line of the Worker's answer.
fn contractIn(text: []const u8, comptime key: []const u8) ?u16 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, key ++ "=")) continue;
        return std.fmt.parseInt(u16, line[key.len + 1 ..], 10) catch null;
    }
    return null;
}

fn openEngine() !void {
    const module = try load(&engine_path);
    errdefer _ = w.FreeLibrary(module);
    const get: api.GetApiFn = @ptrCast(w.GetProcAddress(module, api.symbol) orelse return error.NotAnEngine);
    const e = get();
    if (e.size < @sizeOf(api.Api) or e.contract < abi.engine_contract) return error.EngineTooOld;
    const cfg: api.Config = .{
        .root = sets.root.z(),
        .host = std.fmt.comptimePrint("{s}", .{opts.update_host}),
        .env = std.fmt.comptimePrint("{s}", .{opts.update_env}),
        .app_name = std.fmt.comptimePrint("{s}", .{opts.app_name}),
        .exe_contract = opts.exe_contract,
        .update_enabled = @intFromBool(opts.update_enabled),
        .exe_replaced = @intFromBool(exe_replaced),
        .cache_ttl_s = opts.cache_ttl_s,
        .log = console.engineLog,
        .exe_version = std.fmt.comptimePrint("{s}", .{opts.launcher_version}),
    };
    if (e.open(&cfg) != 0) console.print("[launcher] El engine abrió con problemas: sigue sin actualizar.", .{});
    engine_module = module;
    engine = e;
}

/// Loads latest\engine.dll and asks it, without the network, whether the core can load now.
/// False when there is no engine yet (the first run: the watcher downloads it) or latest\ can't
/// start the app as it is.
fn checkCache() bool {
    openEngine() catch return false;
    const e = engine orelse return false;
    var plan: api.Plan = .{};
    e.peek(&plan);
    return plan.action == .load;
}

fn unloadEngine() void {
    if (engine) |e| e.close();
    if (engine_module) |m| _ = w.FreeLibrary(m);
    engine = null;
    engine_module = null;
}

// --- The watcher.

/// Sleeps `ms`, waking early when latest\'s core or pak change (a local rebuild).
fn nap(ms: u32) void {
    const before = [2]files.Stamp{ files.Stamp.of(dll_path.z()), files.Stamp.of(pak_path.z()) };
    var left = ms;
    while (left > 0) {
        const step = @min(left, poll_ms);
        w.Sleep(step);
        left -= step;
        if (!opts.update_enabled) importBeside();
        const now = [2]files.Stamp{ files.Stamp.of(dll_path.z()), files.Stamp.of(pak_path.z()) };
        if (!std.meta.eql(before, now)) {
            // Wait until a file still being copied holds still.
            w.Sleep(poll_ms);
            return;
        }
    }
}

/// Stays on the restart screen until the button relaunches the exe.
fn parkOnRestart() noreturn {
    splash.setMode(.restart);
    console.print("[launcher] Pido reiniciar: el botón \"Reiniciar\" abre la app de nuevo.", .{});
    while (true) w.Sleep(w.INFINITE);
}

/// The watcher thread: asks the engine what to do until the app starts, and again whenever it
/// refuses.
fn watchMain(_: ?*anyopaque) callconv(.winapi) u32 {
    var apply_failed = false;
    var from_cache = cache_says_load;
    while (true) {
        if (engine == null and !loadEngine()) {
            splash.setMode(if (offline) .offline else .updating);
            console.print("[launcher] Sigo en \"Actualizando\" sin engine. Pruebo de nuevo en {d} s.", .{engine_retry_ms / 1000});
            nap(engine_retry_ms);
            continue;
        }
        var plan: api.Plan = .{};
        // Only the first time round: anything after that asks the engine again.
        if (from_cache) {
            from_cache = false;
        } else {
            engine.?.startup(&plan);
        }
        const retry_ms: u32 = @max(plan.retry_s, 1) * 1000;
        switch (plan.action) {
            .load => {},
            .apply => {
                if (!apply_failed) {
                    unloadEngine();
                    const a = sets.apply();
                    if (a.exe_replaced) exe_replaced = true;
                    if (!a.applied) apply_failed = true;
                    continue;
                }
                // update\ can't become latest\ in this run (another window of the app holds it):
                // go on with latest\ unless this exe can't run the new version.
                if (plan.exe_required != 0) {
                    splash.setMode(.updating);
                    nap(retry_ms);
                    unloadEngine();
                    apply_failed = false;
                    continue;
                }
            },
            .restart => parkOnRestart(),
            else => {
                splash.setMode(if (plan.offline != 0) .offline else .updating);
                nap(retry_ms);
                continue;
            },
        }
        // Nothing to update (any more): only the spinner stays while the core loads, as the app's
        // own loader shows it.
        splash.setMode(.loading);
        if (prepare()) {
            // The engine keeps checking in the background while the app runs.
            engine.?.watch();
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
            unloadEngine();
            if (refused_code == abi.exit_needs_restart) parkOnRestart();
        }
        splash.setMode(.updating);
        console.print("[launcher] Sigo en \"Actualizando\". Reviso de nuevo en {d} s o cuando cambien core.dll o assets.pak.", .{retry_ms / 1000});
        nap(retry_ms);
    }
}

/// Checks the app's files and loads the core into `ready`. False when the exe should stay on
/// "Actualizando".
fn prepare() bool {
    const dll_st = files.Stamp.of(dll_path.z());
    const pak_st = files.Stamp.of(pak_path.z());
    if (!dll_st.exists) console.print("[launcher] No encuentro latest\\{s}.", .{api.core_file});
    if (!pak_st.exists) console.print("[launcher] No encuentro latest\\{s}.", .{api.pak_file});
    if (!dll_st.exists or !pak_st.exists) return false;

    console.print("[launcher] Cargo {s} ({d} KB)...", .{ api.core_file, dll_st.size / 1024 });
    const module = load(&dll_path) catch |err| {
        console.print("[launcher] ERROR: no pude cargar {s}: {s}", .{ dll_path.show(&show_buf), describe(err) });
        return false;
    };
    const run_fn: abi.RunFn = @ptrCast(w.GetProcAddress(module, abi.run_symbol) orelse return unload(module, error.NotAnApp));
    // The core's version, for the console only.
    if (w.GetProcAddress(module, abi.version_symbol)) |p| {
        const version_fn: abi.VersionFn = @ptrCast(p);
        var v: abi.SemVer = .{ .major = 0, .minor = 0, .patch = 0 };
        version_fn(&v);
        console.print("[launcher] {s} es la versión {d}.{d}.{d}.", .{ api.core_file, v.major, v.minor, v.patch });
    }
    ready = .{ .module = module, .run_fn = run_fn };
    return true;
}

fn unload(module: w.HINSTANCE, err: anyerror) bool {
    console.print("[launcher] ERROR: {s}: {s}", .{ api.core_file, describe(err) });
    _ = w.FreeLibrary(module);
    return false;
}

fn load(path: *const Path) !w.HINSTANCE {
    // A file that isn't a valid DLL makes Windows show a "Bad Image" box and block until someone
    // closes it. Turn those boxes off while loading so the failure comes back as an error we log.
    var old_mode: u32 = 0;
    _ = w.SetThreadErrorMode(0x0001 | 0x8000, &old_mode); // SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX
    defer _ = w.SetThreadErrorMode(old_mode, null);
    // LOAD_WITH_ALTERED_SEARCH_PATH: the DLL's own dependencies resolve from its folder, then System32.
    return w.LoadLibraryExW(path.z(), null, 0x00000008) orelse lastError();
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
        error.NotAnEngine => "no es el engine de esta app",
        error.EngineTooOld => "es un engine más viejo que el que necesita este exe",
        error.AccessDenied => "acceso denegado",
        error.FileBusy => "el archivo está en uso (¿se está copiando?)",
        error.FileNotFound => "no existe",
        error.ExeFolderUnknown => "no sé en qué carpeta está el exe",
        error.PathTooLong => "la ruta de la carpeta es demasiado larga",
        error.NoThread, error.NoEvent => "Windows no dejó crear el hilo que prepara los archivos",
        error.Offline => "sin conexión con el servidor de versiones",
        error.HttpUnavailable => "Windows no tiene WinHTTP",
        error.NotFound, error.NoEngine => "el servidor no tiene engine.dll para esta versión",
        error.Gone => "se publicó otra versión mientras descargaba",
        error.HttpStatus => "el servidor de versiones respondió con un error",
        error.BadAnswer, error.TooLarge, error.BadHost => "la respuesta del servidor no es válida",
        error.SizeMismatch => "la descarga se cortó o llegó con otro tamaño",
        error.HashMismatch => "el archivo llegó dañado (SHA-256 distinto)",
        error.WriteFailed => "no pude escribir en latest",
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
