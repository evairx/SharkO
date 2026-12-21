const std = @import("std");
const builtin = @import("builtin");
const w = @import("win32");
const opts = @import("launcher_options");
const api = @import("engine_api");
const files = @import("files");
const net = @import("engine_net");
const feed = @import("engine_feed");
const abi = @import("abi.zig");
const console = @import("console.zig");
const splash = @import("splash.zig");
const sets = @import("sets.zig");
const single = @import("single.zig");

pub const panic = if (builtin.mode == .ReleaseSmall) std.debug.no_panic else std.debug.FullPanic(std.debug.defaultPanic);

comptime {
    if (@offsetOf(api.Api, "size") != @offsetOf(abi.EngineHead, "size") or
        @offsetOf(api.Api, "contract") != @offsetOf(abi.EngineHead, "contract")) @compileError("engine table and EngineHead differ");
}

const beside_dll_name = opts.app_name ++ ".dll";
const beside_pak_name = opts.app_name ++ ".pak";
const beside_engine_name = opts.app_name ++ ".engine.dll";
const poll_ms: u32 = 2000;
const engine_retry_ms: u32 = 5000;

const Path = files.Path;

var beside_dll: Path = .{};
var beside_pak: Path = .{};
var beside_engine: Path = .{};
var dll_path: Path = .{};
var pak_path: Path = .{};
var engine_path: Path = .{};
var part: Path = .{};
var show_buf: [4096]u8 = undefined;

const version = abi.parse(opts.launcher_version);

const Ready = struct {
    module: w.HINSTANCE,
    run_fn: abi.RunFn,
};
var ready: Ready = undefined;
var start_pending = std.atomic.Value(bool).init(false);
var start_event: ?w.HANDLE = null;
var refused_event: ?w.HANDLE = null;
var refused_code: i32 = 0;
var window: ?w.HWND = null;

var engine_module: ?w.HINSTANCE = null;
var engine: ?*const api.Api = null;
var exe_replaced = false;
var cache_says_load = false;

pub fn main() void {
    single.claimOrFocus(sets.waitForParent());
    console.open();
    sets.init() catch |err| fail(err);
    console.startLog(sets.root.slice());
    console.print("[launcher] {s} {d}.{d}.{d} (contrato de exe {d}): abro la ventana con el primer cuadro dibujado por CPU.", .{ opts.app_name, version.major, version.minor, version.patch, opts.exe_contract });
    console.print("[launcher] Los archivos de la app van en {s}", .{sets.showRoot()});
    if (console.showLogPath(&show_buf)) |p| console.print("[launcher] Esta consola también se guarda en {s} (se vacía en cada inicio).", .{p});
    sets.deleteOldExe();
    sets.deleteOldLogs();
    sets.migrateFlat();
    findFiles() catch |err| fail(err);
    if (sets.apply().exe_replaced) sets.relaunch();

    importBeside();
    cache_says_load = checkCache();
    splash.setMode(if (engine == null) .updating else .loading);
    console.print("[launcher] Primer cuadro: {s}.", .{if (cache_says_load) "solo el spinner, latest\\ es la versión de la caché" else if (engine != null) "solo el spinner mientras pregunto la versión; \"Actualizando\" si hay que bajar una" else "\"Actualizando\", falta engine.dll"});

    _ = w.SetProcessDpiAwarenessContext(@as(isize, -4));
    window = splash.open();
    if (window == null) console.print("[launcher] Sigo sin mi ventana: la app abrirá la suya al cargar.", .{});
    start_event = w.CreateEventW(null, 0, 0, null) orelse fail(error.NoEvent);
    refused_event = w.CreateEventW(null, 0, 0, null) orelse fail(error.NoEvent);
    const t = w.CreateThread(null, 0, watchMain, null, 0, null) orelse fail(error.NoThread);
    _ = w.CloseHandle(t);

    if (window != null) {
        var msg: w.MSG = undefined;
        while (w.GetMessageW(&msg, null, 0, 0) > 0) {
            if (msg.message == splash.WM_START) {
                if (start_pending.swap(false, .acq_rel)) startApp();
                continue;
            }
            if (msg.message == splash.WM_RESTART) sets.relaunch();
            _ = w.TranslateMessage(&msg);
            _ = w.DispatchMessageW(&msg);
        }
        console.exitNow(0, "la ventana terminó su bucle de mensajes");
    }
    while (true) {
        _ = w.WaitForSingleObject(start_event.?, w.INFINITE);
        if (start_pending.swap(false, .acq_rel)) startApp();
    }
}

fn startApp() void {
    app_started.store(true, .release);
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
            console.exitNow(@bitCast(code), "la app volvió al exe");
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
    if (w.CopyFileW(src.z(), part.z(), 0) == 0 or !files.moveReplace(part.z(), dst.z())) {
        _ = w.DeleteFileW(part.z());
        console.print("[launcher] No pude copiar " ++ src_name ++ " a latest\\.", .{});
        return;
    }
    console.print("[launcher] Copié " ++ src_name ++ " de junto al exe como latest\\" ++ dst_name ++ ".", .{});
}

fn loadEngine() bool {
    if (openEngine(false)) return true else |err| {
        if (files.Stamp.of(engine_path.z()).exists) console.print("[launcher] latest\\engine.dll no sirve: {s}. Bajo el engine de la última versión.", .{describe(err)});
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
    if (openEngine(true)) return true else |err| {
        console.print("[launcher] ERROR: el engine.dll que bajé no sirve: {s}.", .{describe(err)});
        return false;
    }
}

var offline = false;

const TextSink = struct {
    buf: [feed.max_json]u8 = undefined,
    len: usize = 0,
    pub const WriteError = error{TooLarge};

    pub fn write(self: *TextSink, bytes: []const u8) WriteError!void {
        if (self.len + bytes.len > self.buf.len) return error.TooLarge;
        @memcpy(self.buf[self.len..][0..bytes.len], bytes);
        self.len += bytes.len;
    }
};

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

fn downloadEngine() !void {
    var ubuf: [256]u8 = undefined;
    const url = try feed.versionUrl(&ubuf, opts.update_repo, opts.update_env);
    console.print("[launcher] Leo el version.json de la rama {s} para bajar engine.dll...", .{opts.update_env});
    var tbuf: [1024]u8 = undefined;
    const answer = readVersionJson(url, null, &tbuf) catch |e1| blk: {
        console.print("[launcher] No pude leer {s}: {s}. Pruebo con la API de GitHub.", .{ url, describe(e1) });
        var abuf: [256]u8 = undefined;
        const api_url = try feed.apiVersionUrl(&abuf, opts.update_repo, opts.update_env);
        break :blk readVersionJson(api_url, feed.api_headers, &tbuf) catch |e2| {
            console.print("[launcher] Tampoco pude leer {s}: {s}.", .{ api_url, describe(e2) });
            return if (e1 == error.Offline or e2 == error.Offline) error.Offline else e2;
        };
    };
    const m = files.Manifest.parse(answer) orelse return error.BadAnswer;
    const e = m.entries[0];
    if (!e.present) return error.NoEngine;
    if (contractIn(answer, "engine_contract")) |c| {
        if (c != 0 and c < abi.engine_contract) return error.EngineTooOld;
    }
    _ = files.makeDir(sets.latest.z());
    part.set(engine_path.slice()) catch return error.PathTooLong;
    part.append(".part") catch return error.PathTooLong;
    var abuf: [256]u8 = undefined;
    const asset_url = try feed.assetUrl(&abuf, opts.update_repo, m.ver(), api.engine_file);
    const h = files.createWrite(part.z()) orelse return error.WriteFailed;
    var sink: FileSink = .{ .h = h, .limit = e.size };
    const got = net.get(asset_url, agent, &sink);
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

fn readVersionJson(url: []const u8, headers: ?[]const u8, out: []u8) ![]const u8 {
    var json: TextSink = .{};
    try net.getWith(url, agent, headers, &json);
    const answer = try feed.toText(json.buf[0..json.len], opts.update_env, out);
    if (files.Manifest.parse(answer) == null) return error.BadAnswer;
    return answer;
}

fn contractIn(text: []const u8, comptime key: []const u8) ?u16 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, key ++ "=")) continue;
        return std.fmt.parseInt(u16, line[key.len + 1 ..], 10) catch null;
    }
    return null;
}

/// Opens latest\engine.dll. An engine older than this exe (or one too old to say its version,
/// like every engine up to 0.1.0-canary.30) is refused unless `allow_older`: an old engine may
/// speak to an update server that no longer exists and keep the app on an old version forever.
/// `allow_older` is only for the engine just downloaded from the channel's version.json, which is
/// the newest the channel has even when the exe is a few minutes ahead of it.
fn openEngine(allow_older: bool) !void {
    const module = try load(&engine_path);
    errdefer _ = w.FreeLibrary(module);
    const get: api.GetApiFn = @ptrCast(w.GetProcAddress(module, api.symbol) orelse return error.NotAnEngine);
    const e = get();
    if (e.size < api.Api.v2_size or e.contract < abi.engine_contract) return error.EngineTooOld;
    if (opts.update_enabled and feed.olderThan(e.versionText(), opts.launcher_version)) {
        if (!allow_older) {
            console.print("[launcher] latest\\engine.dll es de la versión {s}, más vieja que este exe ({s}).", .{ e.versionText() orelse "0.1.0-canary.30 o anterior", opts.launcher_version });
            return error.EngineOlderThanExe;
        }
        console.print("[launcher] El engine que bajé es de la versión {s}, la más nueva del canal aunque este exe es {s}: lo uso.", .{ e.versionText() orelse "?", opts.launcher_version });
    }
    const cfg: api.Config = .{
        .root = sets.root.z(),
        .host = std.fmt.comptimePrint("{s}", .{opts.update_repo}),
        .env = std.fmt.comptimePrint("{s}", .{opts.update_env}),
        .app_name = std.fmt.comptimePrint("{s}", .{opts.app_name}),
        .exe_contract = opts.exe_contract,
        .update_enabled = @intFromBool(opts.update_enabled),
        .exe_replaced = @intFromBool(exe_replaced),
        .cache_ttl_s = opts.cache_ttl_s,
        .log = console.engineLog,
        .exe_version = std.fmt.comptimePrint("{s}", .{opts.launcher_version}),
        .status = engineStatus,
    };
    if (e.open(&cfg) != 0) console.print("[launcher] El engine abrió con problemas: sigue sin actualizar.", .{});
    engine_module = module;
    engine = e;
}

var app_started = std.atomic.Value(bool).init(false);

fn engineStatus(status: api.Status) callconv(.c) void {
    if (app_started.load(.acquire)) return;
    if (status == .downloading) {
        splash.setMode(.updating);
        console.print("[launcher] Hay una versión nueva: muestro \"Actualizando\" mientras baja; la app abre en esta misma ventana al terminar.", .{});
    }
}

fn checkCache() bool {
    openEngine(false) catch return false;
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
            w.Sleep(poll_ms);
            return;
        }
    }
}

fn parkOnRestart() noreturn {
    splash.setMode(.restart);
    console.print("[launcher] Pido reiniciar: el botón \"Reiniciar\" abre la app de nuevo.", .{});
    while (true) w.Sleep(w.INFINITE);
}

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
        splash.setMode(.loading);
        if (prepare()) {
            engine.?.watch();
            start_pending.store(true, .release);
            if (window) |h| _ = w.PostMessageW(h, splash.WM_START, 0, 0) else _ = w.SetEvent(start_event.?);
            while (w.WaitForSingleObject(refused_event.?, poll_ms) != 0) {
                if (window) |h| {
                    if (start_pending.load(.acquire)) _ = w.PostMessageW(h, splash.WM_START, 0, 0);
                }
            }
            _ = w.FreeLibrary(ready.module);
            app_started.store(false, .release);
            unloadEngine();
            if (refused_code == abi.exit_needs_restart) parkOnRestart();
        }
        splash.setMode(.updating);
        console.print("[launcher] Sigo en \"Actualizando\". Reviso de nuevo en {d} s o cuando cambien core.dll o assets.pak.", .{retry_ms / 1000});
        nap(retry_ms);
    }
}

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
    var old_mode: u32 = 0;
    _ = w.SetThreadErrorMode(0x0001 | 0x8000, &old_mode);
    defer _ = w.SetThreadErrorMode(old_mode, null);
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
        error.EngineOlderThanExe => "es de una versión anterior a este exe y no lo uso",
        error.AccessDenied => "acceso denegado",
        error.FileBusy => "el archivo está en uso (¿se está copiando?)",
        error.FileNotFound => "no existe",
        error.ExeFolderUnknown => "no sé en qué carpeta está el exe",
        error.PathTooLong => "la ruta de la carpeta es demasiado larga",
        error.NoThread, error.NoEvent => "Windows no dejó crear el hilo que prepara los archivos",
        error.Offline => "sin conexión con GitHub",
        error.HttpUnavailable => "Windows no tiene WinHTTP",
        error.NotFound, error.NoEngine => "la release no tiene engine.dll",
        error.NoVersions => "el canal no tiene versiones publicadas",
        error.WrongChannel => "el version.json de la rama es de otro canal",
        error.Gone => "se publicó otra versión mientras descargaba",
        error.HttpStatus => "GitHub respondió con un error",
        error.BadAnswer, error.TooLarge => "el version.json no es válido",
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
