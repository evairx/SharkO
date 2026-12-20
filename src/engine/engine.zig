const std = @import("std");
const w = @import("win32");
const api = @import("engine_api");
const files = @import("files");
const opts = @import("engine_options");
const net = @import("net.zig");
const feed = @import("feed.zig");
const db_mod = @import("db.zig");
const decks = @import("decks.zig");
const engine_versions = @import("engine_versions.zig");
const engine_update = @import("engine_update.zig");

pub const panic = std.debug.no_panic;

const Path = files.Path;

pub var cfg: api.Config = undefined;
var repo_buf: [160]u8 = undefined;
var repo_len: usize = 0;
var env_buf: [16]u8 = undefined;
var env_len: usize = 0;

pub var agent: [96:0]u16 = undefined;
var log_fn: ?api.LogFn = null;
var status_fn: ?api.StatusFn = null;
var enabled = false;

pub var exe_key: ?u64 = null;
pub var db: db_mod.Db = .{};
pub var db_ok = false;
var mutex: ?w.HANDLE = null;
var stop_event: ?w.HANDLE = null;
var watch_thread: ?w.HANDLE = null;
var root: Path = .{};

pub var latest: Path = .{};
pub var update: Path = .{};
pub var scratch: Path = .{};
pub var scratch2: Path = .{};
pub var part: Path = .{};

const table: api.Api = .{
    .contract = opts.contract,
    .open = open,
    .startup = startup,
    .watch = watch,
    .close = close,
    .peek = peek,
    .decks = &decks.table,
    .version = version_z,
};

const version_z: [*:0]const u8 = std.fmt.comptimePrint("{s}", .{opts.version});

fn getApi() callconv(.c) *const api.Api {
    return &table;
}

comptime {
    @export(&getApi, .{ .name = api.symbol });
    if (opts.salt.len != 0) @export(&salt, .{ .name = "engine_salt" });
}
const salt = std.fmt.comptimePrint("{s}", .{opts.salt}).*;

pub fn env() []const u8 {
    return env_buf[0..env_len];
}

pub fn repo() []const u8 {
    return repo_buf[0..repo_len];
}

pub fn log(comptime fmt: []const u8, args: anytype) void {
    const f = log_fn orelse return;
    var buf: [1024]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "[engine] " ++ fmt, args) catch return;
    f(text.ptr, text.len);
}

pub fn ttlMs() i64 {
    return @as(i64, @min(cfg.cache_ttl_s, api.max_cache_ttl_s)) * 1000;
}

fn tell(st: api.Status) void {
    if (status_fn) |f| f(st);
}

pub fn nowMs() i64 {
    var ft: w.FILETIME = undefined;
    w.GetSystemTimePreciseAsFileTime(&ft);
    const ticks = (@as(i64, ft.dwHighDateTime) << 32) | ft.dwLowDateTime;
    return @divTrunc(ticks - 116444736000000000, 10_000);
}

fn open(c: *const api.Config) callconv(.c) i32 {
    const n = @min(c.size, @sizeOf(api.Config));
    @memcpy(std.mem.asBytes(&cfg)[0..n], @as([*]const u8, @ptrCast(c))[0..n]);
    log_fn = if (c.size >= @offsetOf(api.Config, "log") + @sizeOf(?api.LogFn)) c.log else null;
    status_fn = if (c.size >= @offsetOf(api.Config, "status") + @sizeOf(?api.StatusFn)) c.status else null;
    exe_key = if (c.size >= @offsetOf(api.Config, "exe_version") + @sizeOf([*:0]const u8)) versionKey(std.mem.span(c.exe_version)) else null;
    enabled = c.update_enabled != 0;
    const given = std.mem.span(c.host);
    const r = if (feed.validRepo(given)) given else opts.update_repo;
    const e = std.mem.span(c.env);
    if (r.len > repo_buf.len or e.len > env_buf.len) return 1;
    @memcpy(repo_buf[0..r.len], r);
    repo_len = r.len;
    @memcpy(env_buf[0..e.len], e);
    env_len = e.len;
    if (enabled and (!feed.validRepo(r) or !feed.validChannel(e))) {
        log("No entiendo el repositorio \"{s}\" o el canal \"{s}\": no actualizo.", .{ given, e });
        enabled = false;
        return 1;
    }
    var ag_buf: [96]u8 = undefined;
    const ag = std.fmt.bufPrint(&ag_buf, "{s}-engine/{d}", .{ std.mem.span(c.app_name), opts.contract }) catch "engine";
    for (ag, 0..) |ch, i| agent[i] = ch;
    agent[ag.len] = 0;

    root.set(std.mem.span(c.root)) catch return 2;
    latest.set(root.slice()) catch return 2;
    latest.append("\\latest") catch return 2;
    update.set(root.slice()) catch return 2;
    update.append("\\update") catch return 2;

    var name_buf: [128]u16 = undefined;
    const prefix = std.unicode.utf8ToUtf16LeStringLiteral("Local\\");
    const app = std.mem.span(c.app_name);
    const suffix = std.unicode.utf8ToUtf16LeStringLiteral("-update");
    if (prefix.len + app.len + suffix.len < name_buf.len) {
        @memcpy(name_buf[0..prefix.len], prefix);
        for (app, 0..) |ch, i| name_buf[prefix.len + i] = ch;
        @memcpy(name_buf[prefix.len + app.len ..][0..suffix.len], suffix);
        name_buf[prefix.len + app.len + suffix.len] = 0;
        mutex = w.CreateMutexW(null, 0, @ptrCast(&name_buf));
    }
    openDb();
    return 0;
}

fn openDb() void {
    scratch.set(root.slice()) catch return;
    scratch.append("\\data") catch return;
    if (!files.makeDir(scratch.z())) {
        log("No pude crear la carpeta data: sigo sin caché.", .{});
        return;
    }
    if (decks.open(scratch.slice())) {
        log("Presentaciones abiertas: data\\decks.db (SQLite {s}, WAL).", .{db_mod.Db.libVersion()});
    } else {
        log("No pude abrir data\\decks.db: las presentaciones no se guardan (no toco el archivo).", .{});
    }
    scratch.append("\\cache.db") catch return;
    var utf8: [8192:0]u8 = undefined;
    const n = std.unicode.utf16LeToUtf8(&utf8, scratch.slice()) catch {
        log("La ruta de la caché es demasiado larga: sigo sin caché.", .{});
        return;
    };
    utf8[n] = 0;
    var attempt: u32 = 0;
    while (attempt < 2) : (attempt += 1) {
        if (db.open(@ptrCast(&utf8))) {
            db_ok = true;
            log("Caché abierta: data\\cache.db (SQLite {s}, WAL).", .{db_mod.Db.libVersion()});
            return;
        } else |_| {
            log("La caché no abre ({s}): la borro y la creo de nuevo.", .{db.errmsg()});
            db.close();
            _ = w.DeleteFileW(scratch.z());
            scratch2.set(scratch.slice()) catch return;
            scratch2.append("-wal") catch return;
            _ = w.DeleteFileW(scratch2.z());
            scratch2.set(scratch.slice()) catch return;
            scratch2.append("-shm") catch return;
            _ = w.DeleteFileW(scratch2.z());
        }
    }
    log("Sigo sin caché: no pude abrir data\\cache.db.", .{});
}

fn close() callconv(.c) void {
    if (watch_thread) |t| {
        if (stop_event) |e| _ = w.SetEvent(e);
        _ = w.WaitForSingleObject(t, 10_000);
        _ = w.CloseHandle(t);
        watch_thread = null;
    }
    if (stop_event) |e| _ = w.CloseHandle(e);
    stop_event = null;
    if (db_ok) db.close();
    db_ok = false;
    decks.close();
    if (mutex) |m| _ = w.CloseHandle(m);
    mutex = null;
}

pub fn lock() void {
    if (mutex) |m| _ = w.WaitForSingleObject(m, 60_000);
}

pub fn unlock() void {
    if (mutex) |m| _ = w.ReleaseMutex(m);
}

const versionKey = engine_versions.versionKey;
const i_engine = engine_versions.i_engine;
const i_core = engine_versions.i_core;
const i_pak = engine_versions.i_pak;
const Latest = engine_versions.Latest;
const describe = engine_versions.describe;
const computeNeeds = engine_versions.computeNeeds;
const olderThanExe = engine_update.olderThanExe;
const fetchLatest = engine_update.fetchLatest;

pub const latestMatches = engine_update.latestMatches;
const latestRunnable = engine_update.latestRunnable;

pub const exeOutdated = engine_update.exeOutdated;
const alreadyStaged = engine_update.alreadyStaged;
const stageLatest = engine_update.stageLatest;
const setVersion = engine_update.setVersion;

fn startup(plan: *api.Plan) callconv(.c) void {
    plan.* = .{ .retry_s = opts.retry_s };
    if (!enabled) {
        log("Build local: no pregunto por versiones.", .{});
        plan.action = if (latestRunnable()) .load else .wait;
        return;
    }
    const now = nowMs();
    const ttl_ms = ttlMs();

    var cached: db_mod.CachedVersion = .{};
    const have = db_ok and (db_mod.getVersion(&db, env(), &cached) catch false);
    var latest_v: ?Latest = null;
    var from_net = false;
    if (have and now - cached.fetched_at >= 0 and now - cached.fetched_at < ttl_ms) {
        latest_v = Latest.parse(cached.text());
        if (latest_v) |l| {
            if (olderThanExe(l.m.ver())) {
                log("La caché dice {s}, más vieja que este exe: no me sirve.", .{l.m.ver()});
                latest_v = null;
            } else {
                log("Uso la versión en caché: {s} (de hace {d} s; vence en {d} s).", .{ l.m.ver(), @divTrunc(now - cached.fetched_at, 1000), @divTrunc(ttl_ms - (now - cached.fetched_at), 1000) });
            }
        }
    }
    var server_behind = false;
    if (latest_v == null) {
        log("Leo el version.json de la rama {s} en {s}...", .{ env(), repo() });
        var tries: u32 = 0;
        while (true) : (tries += 1) {
            if (fetchLatest()) |l| {
                if (olderThanExe(l.m.ver())) {
                    server_behind = true;
                    log("El version.json dice que la última es {s}, más vieja que este exe: no vuelvo atrás y abro lo que tiene latest\\.", .{l.m.ver()});
                } else {
                    latest_v = l;
                    from_net = true;
                    log("La última versión es {s} (contrato de exe {d}, mínimo {d}; engine {d}, mínimo {d}).", .{ l.m.ver(), l.exe_contract, l.min_exe, l.engine_contract, l.min_engine });
                }
                break;
            } else |err| {
                if (tries == 0 and err != error.WrongChannel and err != error.NoVersions) {
                    log("No pude leer el version.json ({s}): pruebo otra vez en {d} s.", .{ describe(err), fetch_retry_ms / 1000 });
                    w.Sleep(fetch_retry_ms);
                    continue;
                }
                if (err == error.Offline) plan.offline = 1;
                if (err == error.NoVersions) {
                    log("{s} no tiene versiones publicadas: sigo con lo que hay.", .{env()});
                } else {
                    log("No pude leer el version.json: {s}. Esto no quiere decir que no haya versión nueva: vuelvo a preguntar en {d} s.", .{ describe(err), opts.retry_s });
                }
                if (have) {
                    if (Latest.parse(cached.text())) |l| {
                        if (!olderThanExe(l.m.ver())) {
                            latest_v = l;
                            log("Mientras tanto uso la versión de la caché vencida: {s} (de hace {d} min).", .{ l.m.ver(), @divTrunc(now - cached.fetched_at, 60_000) });
                        } else {
                            log("La caché vencida dice {s}, más vieja que este exe ({s}): no me sirve.", .{ l.m.ver(), std.mem.span(cfg.exe_version) });
                        }
                    }
                }
                break;
            }
        }
    }
    const old_install = installOlderThanExe();

    var min_exe: u16 = 0;
    if (latest_v) |l| {
        min_exe = l.min_exe;
    } else if (db_ok) {
        if (db_mod.getBlock(&db, env()) catch null) |b| {
            min_exe = b.min_exe;
            setVersion(plan, std.mem.sliceTo(&b.version, 0));
        }
    }
    const blocked = cfg.exe_contract < min_exe;
    plan.exe_required = @intFromBool(blocked);
    if (blocked) log("Este exe (contrato {d}) no puede abrir la última versión: pide un exe de contrato {d} o más. No abro el core.", .{ cfg.exe_contract, min_exe });

    var l = latest_v orelse {
        const may_open = !blocked and latestRunnable() and (server_behind or !old_install);
        plan.action = if (may_open) .load else .wait;
        if (!may_open and old_install and latestRunnable()) {
            log("latest\\ tiene una versión más vieja que este exe ({s}): no la abro. Espero a poder bajar una igual o más nueva y pruebo de nuevo en {d} s.", .{ std.mem.span(cfg.exe_version), plan.retry_s });
        } else if (plan.action == .wait) {
            log("No tengo con qué abrir la app todavía: espero y pruebo de nuevo en {d} s.", .{plan.retry_s});
        }
        return;
    };
    setVersion(plan, l.m.ver());

    var needs = computeNeeds(&l);
    if (!needs.any()) {
        if (!blocked) {
            log("latest\\ ya es la versión {s}.", .{l.m.ver()});
            plan.action = .load;
        } else if (cfg.exe_replaced != 0) {
            plan.action = .restart;
        } else {
            log("La versión {s} no trae un exe que pueda bajar: espero.", .{l.m.ver()});
            plan.action = .wait;
        }
        return;
    }
    var names: [96]u8 = undefined;
    log("latest\\ no es la versión {s}: falta {s}.", .{ l.m.ver(), needs.list(&names) });
    if (alreadyStaged(&l)) {
        log("update\\ ya tiene la versión {s} lista.", .{l.m.ver()});
        plan.action = .apply;
        return;
    }
    tell(.downloading);
    log("Bajo la versión {s} con la ventana abierta; al terminar la abro en esta misma ventana.", .{l.m.ver()});
    stageLatest(&l, &needs) catch |err| {
        if (err == error.HttpStatus) {
            log("No pude bajar la versión {s}: {s} (HTTP {d}).", .{ l.m.ver(), describe(err), net.last_status });
        } else {
            log("No pude bajar la versión {s}: {s}.", .{ l.m.ver(), describe(err) });
        }
        const offline_now = err == error.Offline;
        if (offline_now) plan.offline = 1;
        const strict = from_net or !offline_now;
        if (!blocked and !strict and !old_install and latestRunnable()) {
            log("Sin conexión: abro la app con la versión que ya tengo.", .{});
            plan.action = .load;
        } else {
            log("Sigo en \"Actualizando\" y pruebo de nuevo en {d} s.", .{plan.retry_s});
            plan.action = .wait;
        }
        return;
    };
    setVersion(plan, l.m.ver());
    plan.action = if (needs.any()) .apply else .load;
}

fn peek(plan: *api.Plan) callconv(.c) void {
    plan.* = .{ .action = .wait, .retry_s = opts.retry_s };
    if (!enabled) {
        if (latestRunnable()) plan.action = .load;
        return;
    }
    if (db_ok) {
        if (db_mod.getBlock(&db, env()) catch null) |b| {
            if (cfg.exe_contract < b.min_exe) {
                setVersion(plan, std.mem.sliceTo(&b.version, 0));
                plan.exe_required = 1;
                return;
            }
        }
    }
    const m = files.readManifest(&latest, &scratch) orelse return;
    if (olderThanExe(m.ver())) {
        log("latest\\ tiene la versión {s}, más vieja que este exe ({s}): no uso la caché y leo el version.json antes de abrir.", .{ m.ver(), std.mem.span(cfg.exe_version) });
        return;
    }
    if (!m.entries[i_core].present or !m.entries[i_pak].present) return;
    inline for (.{ i_engine, i_core, i_pak }) |i| {
        const e = m.entries[i];
        if (e.present and !latestMatches(files.set_files[i], e)) return;
    }
    var cached: db_mod.CachedVersion = .{};
    if (!db_ok or !(db_mod.getVersion(&db, env(), &cached) catch false)) {
        log("latest\\ tiene la versión {s}, pero no hay versión en caché: leo el version.json antes de abrir.", .{m.ver()});
        return;
    }
    const age = nowMs() - cached.fetched_at;
    if (age < 0 or age >= ttlMs()) {
        log("La versión en caché venció (de hace {d} min; dura {d} min): leo el version.json antes de abrir.", .{ @divTrunc(@max(age, 0), 60_000), @divTrunc(ttlMs(), 60_000) });
        return;
    }
    const cl = Latest.parse(cached.text()) orelse return;
    if (!std.mem.eql(u8, cl.m.ver(), m.ver())) {
        log("La caché dice que la última es {s} y latest\\ tiene {s}: la bajo antes de abrir.", .{ cl.m.ver(), m.ver() });
        return;
    }
    setVersion(plan, m.ver());
    log("latest\\ tiene la versión {s}, la misma de la caché (de hace {d} min; vence en {d} min): abro la app sin esperar a la red.", .{ m.ver(), @divTrunc(age, 60_000), @divTrunc(ttlMs() - age, 60_000) });
    plan.action = .load;
}

const first_check_ms: i64 = 4000;
const fetch_retry_ms: u32 = 2000;

/// True when latest\ holds a version older than the exe that runs it (or no readable version
/// at all). A newer exe never opens an older install: it waits until it can download a version
/// at least as new as itself, unless the channel itself has nothing that new yet.
fn installOlderThanExe() bool {
    const mine = exe_key orelse return false;
    const m = files.readManifest(&latest, &scratch) orelse return latestRunnable();
    const theirs = versionKey(m.ver()) orelse return true;
    return theirs < mine;
}

fn watch() callconv(.c) void {
    if (!enabled or watch_thread != null) return;
    stop_event = w.CreateEventW(null, 1, 0, null) orelse return;
    watch_thread = w.CreateThread(null, 0, watchMain, null, 0, null);
}

fn watchMain(_: ?*anyopaque) callconv(.winapi) u32 {
    const ttl_ms = ttlMs();
    var wait_ms: i64 = first_check_ms;
    if (db_ok) {
        var cached: db_mod.CachedVersion = .{};
        if (db_mod.getVersion(&db, env(), &cached) catch false) {
            const age = nowMs() - cached.fetched_at;
            if (age >= 0 and age < ttl_ms) wait_ms = @max(ttl_ms - age, first_check_ms);
        }
    }
    log("Reviso versiones en segundo plano en {d} s.", .{@divTrunc(wait_ms, 1000)});
    while (true) {
        const ms: u32 = @intCast(std.math.clamp(wait_ms, 1000, 24 * 3600 * 1000));
        if (w.WaitForSingleObject(stop_event.?, ms) == 0) return 0;
        wait_ms = ttl_ms;
        var l = fetchLatest() catch |err| {
            log("Revisión en segundo plano: no pude preguntar ({s}); pruebo en {d} s.", .{ describe(err), opts.retry_s });
            wait_ms = @as(i64, opts.retry_s) * 1000;
            continue;
        };
        if (olderThanExe(l.m.ver())) {
            log("Revisión en segundo plano: el version.json dice {s}, más vieja que este exe; no la bajo.", .{l.m.ver()});
            continue;
        }
        var needs = computeNeeds(&l);
        if (!needs.any()) {
            log("Revisión en segundo plano: sigue siendo la versión {s}.", .{l.m.ver()});
            continue;
        }
        if (alreadyStaged(&l)) continue;
        var names: [96]u8 = undefined;
        log("Revisión en segundo plano: salió la versión {s} ({s}); la dejo lista en update\\ para la próxima vez que abras la app.", .{ l.m.ver(), needs.list(&names) });
        stageLatest(&l, &needs) catch |err| {
            log("No pude dejar lista la versión {s}: {s}; pruebo en {d} s.", .{ l.m.ver(), describe(err), opts.retry_s });
            wait_ms = @as(i64, opts.retry_s) * 1000;
        };
    }
}

test "parse a channel's version.json" {
    const json =
        \\{"schema":1,"channel":"production","version":"0.0.12","tag":"v0.0.12",
        \\ "contracts":{"exe_contract":2,"min_exe":1,"engine_contract":1,"min_engine":1},
        \\ "assets":[
    ++ "{\"name\":\"engine.dll\",\"size\":10,\"sha256\":\"" ++ "aa" ** 32 ++ "\"}," ++
        "{\"name\":\"core.dll\",\"size\":200,\"sha256\":\"" ++ "bb" ** 32 ++ "\"}," ++
        "{\"name\":\"assets.pak\",\"size\":300,\"sha256\":\"" ++ "cc" ** 32 ++ "\"}]}";
    var buf: [1024]u8 = undefined;
    const text = try feed.toText(json, "production", &buf);
    const l = Latest.parse(text).?;
    try std.testing.expectEqualStrings("0.0.12", l.m.ver());
    try std.testing.expect(l.m.entries[i_engine].present and l.m.entries[i_core].size == 200);
    try std.testing.expect(l.exe_contract == 2 and l.min_exe == 1);
    try std.testing.expect(Latest.parse("version=1.0.0\n") == null);
}

test "versions order as numbers, not as text" {
    try std.testing.expect(versionKey("0.1.0").? > versionKey("0.0.9").?);
    try std.testing.expect(versionKey("1.0.0").? > versionKey("0.9.9").?);
    try std.testing.expect(versionKey("0.0.10").? > versionKey("0.0.9").?);
    try std.testing.expect(versionKey("0.1.0").? == versionKey("0.1.0").?);
    try std.testing.expect(versionKey("1.2") == null);
    try std.testing.expect(versionKey("1..2") == null);
    try std.testing.expect(versionKey("1.2.3.4") == null);
    try std.testing.expect(versionKey("v1.2.3") == null);
    try std.testing.expect(versionKey("") == null);
}

test "prereleases order like Semantic Versioning" {
    try std.testing.expect(versionKey("0.1.0-canary.2").? > versionKey("0.1.0-canary.1").?);
    try std.testing.expect(versionKey("0.1.0-canary.10").? > versionKey("0.1.0-canary.9").?);
    try std.testing.expect(versionKey("0.1.0-rc.1").? > versionKey("0.1.0-canary.99").?);
    try std.testing.expect(versionKey("0.1.0").? > versionKey("0.1.0-rc.7").?);
    try std.testing.expect(versionKey("0.1.1-canary.1").? > versionKey("0.1.0").?);
    try std.testing.expect(versionKey("0.2.0-canary.1").? > versionKey("0.1.9-rc.3").?);
    try std.testing.expect(versionKey("0.1.0-beta.1") == null);
    try std.testing.expect(versionKey("0.1.0-canary") == null);
    try std.testing.expect(versionKey("0.1.0-canary.0") == null);
    try std.testing.expect(versionKey("0.1.0-canary.01") == null);
    try std.testing.expect(versionKey("0.1.0-rc-1") == null);
    const l = Latest.parse("version=0.1.0-canary.3\ncore.dll=1 " ++ "aa" ** 32 ++ "\nassets.pak=1 " ++ "bb" ** 32 ++ "\n").?;
    try std.testing.expectEqualStrings("0.1.0-canary.3", l.m.ver());
}

test "the cache database keeps the version and the block" {
    var dir_buf: [260:0]u8 = undefined;
    const tmp = std.process.getEnvVarOwned(std.testing.allocator, "TEMP") catch return error.SkipZigTest;
    defer std.testing.allocator.free(tmp);
    const path = try std.fmt.bufPrintZ(&dir_buf, "{s}\\engine-test-{d}.db", .{ tmp, nowMs() });
    var tdb: db_mod.Db = .{};
    try tdb.open(path.ptr);
    defer {
        tdb.close();
        std.fs.deleteFileAbsolute(path) catch {};
        var side: [270]u8 = undefined;
        std.fs.deleteFileAbsolute(std.fmt.bufPrint(&side, "{s}-wal", .{path}) catch "") catch {};
        std.fs.deleteFileAbsolute(std.fmt.bufPrint(&side, "{s}-shm", .{path}) catch "") catch {};
    }
    try db_mod.putVersion(&tdb, "dev", "0.0.12", "version=0.0.12\n", 1000);
    var cached: db_mod.CachedVersion = undefined;
    try std.testing.expect(try db_mod.getVersion(&tdb, "dev", &cached));
    try std.testing.expectEqualStrings("version=0.0.12\n", cached.text());
    try std.testing.expect(!try db_mod.getVersion(&tdb, "prod", &cached));
    try db_mod.putBlock(&tdb, "dev", "0.0.12", 3, 2, 1000);
    const blk = (try db_mod.getBlock(&tdb, "dev")).?;
    try std.testing.expect(blk.min_exe == 3 and blk.min_engine == 2);
    const sha = [_]u8{7} ** 32;
    try db_mod.putStamp(&tdb, "core.dll", 10, 20, sha);
    try std.testing.expect(std.mem.eql(u8, &(try db_mod.getStamp(&tdb, "core.dll", 10, 20)).?, &sha));
    try std.testing.expect(try db_mod.getStamp(&tdb, "core.dll", 11, 20) == null);
}

test {
    _ = net;
    _ = feed;
    _ = files;
    _ = decks;
}
