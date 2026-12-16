//! engine.dll: the app's local engine. The launcher exe loads it first from `latest\` (the first
//! run downloads it there: the exe carries none) and asks it what to do; for now it holds two
//! things, both in its own SQLite database at `%LOCALAPPDATA%\<app>\data\cache.db`:
//!   - the version cache: the Worker's last answer. A launch with a whole set in latest\ opens at
//!     once without it; the background check while the app is open refreshes it;
//!   - the update block: the lowest exe contract the latest version needs. A launch whose exe is
//!     below it knows at once, without the network, that it must not start the core.
//! It also brings the app's set up to the latest version: files that changed are downloaded into
//! the hidden `update\` folder (unchanged ones copied from `latest\`), checked against the size
//! and SHA-256 the Worker gave, and the folder is marked complete with a manifest written last.
//! The exe moves `update\` into `latest\` (and `latest\` into `old\`) when nothing of them is
//! loaded: at once at startup, or at the next launch when the app is already open.
//! Only this DLL opens the database; the exe and the core never do. It is the only part of the
//! app with a third-party library: SQLite, compiled from the official amalgamation.
const std = @import("std");
const w = @import("win32");
const api = @import("engine_api");
const files = @import("files");
const opts = @import("engine_options");
const net = @import("net.zig");
const db_mod = @import("db.zig");

pub const panic = std.debug.no_panic;

const Path = files.Path;

// --- State, set by `open`.

var cfg: api.Config = undefined;
var host_buf: [256]u8 = undefined;
var env_buf: [16]u8 = undefined;
var env_len: usize = 0;
var target: net.Target = .{};
var agent: [96:0]u16 = undefined;
var log_fn: ?api.LogFn = null;
var enabled = false;
/// The exe's version as `versionKey` orders it; null when an older exe didn't say.
var exe_key: ?u64 = null;

var db: db_mod.Db = .{};
var db_ok = false;
var mutex: ?w.HANDLE = null;
var stop_event: ?w.HANDLE = null;
var watch_thread: ?w.HANDLE = null;

// Globals, so the 64 KB path buffers live in .bss.
var root: Path = .{};
var latest: Path = .{};
var update: Path = .{};
var scratch: Path = .{};
var scratch2: Path = .{};
var part: Path = .{};

/// The function table the exe looks up.
const table: api.Api = .{
    .contract = opts.contract,
    .open = open,
    .startup = startup,
    .watch = watch,
    .close = close,
    .peek = peek,
};

fn getApi() callconv(.c) *const api.Api {
    return &table;
}

comptime {
    @export(&getApi, .{ .name = api.symbol });
    // Changes the DLL's bytes (and so its hash) without changing what it does: lets the update
    // tests publish a "new engine".
    if (opts.salt.len != 0) @export(&salt, .{ .name = "engine_salt" });
}
const salt = std.fmt.comptimePrint("{s}", .{opts.salt}).*;

fn env() []const u8 {
    return env_buf[0..env_len];
}

fn log(comptime fmt: []const u8, args: anytype) void {
    const f = log_fn orelse return;
    var buf: [1024]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "[engine] " ++ fmt, args) catch return;
    f(text.ptr, text.len);
}

fn nowMs() i64 {
    var ft: w.FILETIME = undefined;
    w.GetSystemTimePreciseAsFileTime(&ft);
    const ticks = (@as(i64, ft.dwHighDateTime) << 32) | ft.dwLowDateTime;
    return @divTrunc(ticks - 116444736000000000, 10_000);
}

// --- open / close.

fn open(c: *const api.Config) callconv(.c) i32 {
    // An older exe hands a shorter Config: take only what it filled in.
    const n = @min(c.size, @sizeOf(api.Config));
    @memcpy(std.mem.asBytes(&cfg)[0..n], @as([*]const u8, @ptrCast(c))[0..n]);
    log_fn = if (c.size >= @offsetOf(api.Config, "log") + @sizeOf(?api.LogFn)) c.log else null;
    exe_key = if (c.size >= @offsetOf(api.Config, "exe_version") + @sizeOf([*:0]const u8)) versionKey(std.mem.span(c.exe_version)) else null;
    enabled = c.update_enabled != 0;
    const host = std.mem.span(c.host);
    const e = std.mem.span(c.env);
    if (host.len >= host_buf.len or e.len > env_buf.len) return 1;
    @memcpy(host_buf[0..host.len], host);
    @memcpy(env_buf[0..e.len], e);
    env_len = e.len;
    if (enabled) target = net.Target.parse(host) orelse {
        log("No entiendo el servidor de versiones \"{s}\": no actualizo.", .{host});
        enabled = false;
        return 1;
    };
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
            // It only holds a cache: start it over.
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
    if (mutex) |m| _ = w.CloseHandle(m);
    mutex = null;
}

fn lock() void {
    if (mutex) |m| _ = w.WaitForSingleObject(m, 60_000);
}

fn unlock() void {
    if (mutex) |m| _ = w.ReleaseMutex(m);
}

// --- Versions.

/// "major.minor.patch" as one number that orders like the version; null when it isn't one.
fn versionKey(text: []const u8) ?u64 {
    var parts = [3]u64{ 0, 0, 0 };
    var i: usize = 0;
    var digits = false;
    for (text) |ch| {
        if (ch == '.') {
            if (!digits or i == 2) return null;
            i += 1;
            digits = false;
        } else if (ch >= '0' and ch <= '9') {
            parts[i] = parts[i] * 10 + (ch - '0');
            if (parts[i] >= 1 << 20) return null;
            digits = true;
        } else return null;
    }
    if (i != 2 or !digits) return null;
    return (parts[0] << 40) | (parts[1] << 20) | parts[2];
}

/// A version older than the exe is never a target: the exe comes from a release at least that
/// new, so a cached answer naming an older one is stale, and the Worker naming one (after the
/// versions were reset) must not take the app back to files an older engine would bring.
fn olderThanExe(ver: []const u8) bool {
    const mine = exe_key orelse return false;
    const theirs = versionKey(ver) orelse return false;
    return theirs < mine;
}

// --- The latest version.

const file_count = files.set_files.len;
const i_engine = 0;
const i_core = 1;
const i_pak = 2;
const i_exe = 3;

const Latest = struct {
    m: files.Manifest = .{},
    exe_contract: u16 = 0,
    engine_contract: u16 = 0,
    min_exe: u16 = 0,
    min_engine: u16 = 0,

    fn parse(text: []const u8) ?Latest {
        var l: Latest = .{ .m = files.Manifest.parse(text) orelse return null };
        for (l.m.ver()) |ch| if (!(ch == '.' or (ch >= '0' and ch <= '9'))) return null;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            const v = std.fmt.parseInt(u16, line[eq + 1 ..], 10) catch continue;
            const key = line[0..eq];
            if (std.mem.eql(u8, key, "exe_contract")) l.exe_contract = v;
            if (std.mem.eql(u8, key, "engine_contract")) l.engine_contract = v;
            if (std.mem.eql(u8, key, "min_exe")) l.min_exe = v;
            if (std.mem.eql(u8, key, "min_engine")) l.min_engine = v;
        }
        // A version without the core and the pak isn't one the app can run.
        if (!l.m.entries[i_core].present or !l.m.entries[i_pak].present) return null;
        return l;
    }
};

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

const FetchError = net.Error || error{ TooLarge, NoVersions };

/// Asks the Worker for the latest version and keeps the answer in the cache (version and block).
fn fetchLatest() FetchError!Latest {
    var hbuf: [128]u8 = undefined;
    const headers = std.fmt.bufPrint(&hbuf, "v: latest\r\nenv: {s}\r\nAccept: text/plain\r\n", .{env()}) catch return error.BadAnswer;
    var text: TextSink = .{};
    net.get(&target, &agent, headers, &text) catch |err| {
        if (err == error.NotFound) return error.NoVersions;
        return err;
    };
    const body = text.buf[0..text.len];
    const l = Latest.parse(body) orelse return error.BadAnswer;
    if (db_ok) {
        const now = nowMs();
        db_mod.putVersion(&db, env(), l.m.ver(), body, now) catch log("No pude guardar la versión en la caché: {s}", .{db.errmsg()});
        db_mod.putBlock(&db, env(), l.m.ver(), l.min_exe, l.min_engine, now) catch log("No pude guardar el bloqueo en la caché: {s}", .{db.errmsg()});
    }
    return l;
}

fn describe(err: anyerror) []const u8 {
    return switch (err) {
        error.Offline => "sin conexión con el servidor de versiones",
        error.HttpUnavailable => "Windows no tiene WinHTTP",
        error.NotFound => "el servidor no tiene ese archivo",
        error.NoVersions => "el entorno no tiene versiones publicadas",
        error.Gone => "se publicó otra versión mientras descargaba",
        error.HttpStatus => "el servidor de versiones respondió con un error",
        error.BadAnswer, error.TooLarge => "la respuesta del servidor no es válida",
        error.WriteFailed => "no pude escribir en update",
        error.SizeMismatch => "la descarga se cortó o llegó con otro tamaño",
        error.HashMismatch => "el archivo llegó dañado (SHA-256 distinto)",
        error.CopyFailed => "no pude copiar un archivo de latest a update",
        error.PathTooLong => "la ruta de la carpeta es demasiado larga",
        else => @errorName(err),
    };
}

// --- Files in latest\.

/// True when `latest\<name>` has the entry's size and SHA-256. The hash of an unchanged file
/// (same size and write time) comes from the cache instead of reading it again.
fn latestMatches(name: []const u8, e: api.Entry) bool {
    if (!e.present) return false;
    scratch.join(&latest, name) catch return false;
    const st = files.Stamp.of(scratch.z());
    if (!st.exists or st.size != e.size) return false;
    if (db_ok) {
        if (db_mod.getStamp(&db, name, st.size, st.time) catch null) |sha| return std.mem.eql(u8, &sha, &e.sha);
    }
    const got = files.hash(scratch.z()) orelse return false;
    if (db_ok and got.size == st.size) db_mod.putStamp(&db, name, st.size, st.time, got.sha) catch {};
    return got.size == e.size and std.mem.eql(u8, &got.sha, &e.sha);
}

/// latest\ holds a core and a pak to start the app with.
fn latestRunnable() bool {
    scratch.join(&latest, api.core_file) catch return false;
    if (!files.Stamp.of(scratch.z()).exists) return false;
    scratch.join(&latest, api.pak_file) catch return false;
    return files.Stamp.of(scratch.z()).exists;
}

const Needs = struct {
    file: [file_count]bool = [_]bool{false} ** file_count,

    fn any(self: Needs) bool {
        for (self.file) |b| if (b) return true;
        return false;
    }

    fn list(self: Needs, out: []u8) []const u8 {
        var n: usize = 0;
        for (files.set_files, self.file) |name, b| {
            if (!b) continue;
            if (n != 0 and n + 2 <= out.len) {
                @memcpy(out[n..][0..2], ", ");
                n += 2;
            }
            if (n + name.len > out.len) break;
            @memcpy(out[n..][0..name.len], name);
            n += name.len;
        }
        return out[0..n];
    }
};

fn exeOutdated(l: *const Latest) bool {
    return l.m.entries[i_exe].present and cfg.exe_contract < l.exe_contract and cfg.exe_replaced == 0;
}

fn computeNeeds(l: *const Latest) Needs {
    var n: Needs = .{};
    inline for (.{ i_engine, i_core, i_pak }) |i| {
        const e = l.m.entries[i];
        if (e.present) n.file[i] = !latestMatches(files.set_files[i], e);
    }
    n.file[i_exe] = exeOutdated(l);
    return n;
}

/// update\ already holds this version, complete and intact.
fn alreadyStaged(l: *const Latest) bool {
    const m = files.readManifest(&update, &scratch) orelse return false;
    if (!std.mem.eql(u8, m.ver(), l.m.ver())) return false;
    // The exe must be in it when this run needs it.
    if (exeOutdated(l) and !m.entries[i_exe].present) return false;
    return files.verifySet(&update, &m, &scratch);
}

// --- Staging into update\.

const StageError = net.Error || error{ HashMismatch, CopyFailed, PathTooLong };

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

/// Downloads `name` of version `ver` to `update\<name>` through `.part`, checked against `e`.
fn download(ver: []const u8, name: []const u8, e: api.Entry) StageError!void {
    var hbuf: [192]u8 = undefined;
    const headers = std.fmt.bufPrint(&hbuf, "v: {s}\r\nenv: {s}\r\nf: {s}\r\n", .{ ver, env(), name }) catch return error.BadAnswer;
    part.join(&update, name) catch return error.PathTooLong;
    part.append(".part") catch return error.PathTooLong;
    const h = files.createWrite(part.z()) orelse return error.WriteFailed;
    var sink: FileSink = .{ .h = h, .limit = e.size };
    const result = net.get(&target, &agent, headers, &sink);
    const flushed = w.FlushFileBuffers(h) != 0;
    _ = w.CloseHandle(h);
    errdefer _ = w.DeleteFileW(part.z());
    try result;
    if (!flushed) return error.WriteFailed;
    if (sink.total != e.size) return error.SizeMismatch;
    var sum: [32]u8 = undefined;
    sink.hasher.final(&sum);
    if (!std.mem.eql(u8, &sum, &e.sha)) return error.HashMismatch;
    scratch2.join(&update, name) catch return error.PathTooLong;
    if (!files.moveReplace(part.z(), scratch2.z())) return error.WriteFailed;
}

/// Fills update\ with version `l`: changed files downloaded, the rest copied from latest\, the
/// manifest last. Holds the update mutex, so another instance never swaps folders meanwhile.
fn stage(l: *const Latest, needs: Needs) StageError!void {
    lock();
    defer unlock();
    if (!files.makeDir(update.z())) return error.WriteFailed;
    _ = w.SetFileAttributesW(update.z(), w.FILE_ATTRIBUTE_HIDDEN);
    // A set that was being staged before (another version, or cut off) is started over.
    _ = files.clearDir(&update, &scratch, false);
    var m: files.Manifest = .{};
    m.setVersion(l.m.ver());
    for (files.set_files, 0..) |name, i| {
        const e = l.m.entries[i];
        if (i == i_exe) {
            if (needs.file[i_exe]) {
                log("Descargo el exe nuevo ({d} KB) de la versión {s}...", .{ e.size / 1024, l.m.ver() });
                try download(l.m.ver(), name, e);
                m.entries[i] = e;
            }
            continue;
        }
        if (!e.present) {
            // The Worker doesn't list this file (an engine before engine.dll was published):
            // keep the one in latest\.
            scratch.join(&latest, name) catch return error.PathTooLong;
            const got = files.hash(scratch.z()) orelse continue;
            scratch2.join(&update, name) catch return error.PathTooLong;
            if (w.CopyFileW(scratch.z(), scratch2.z(), 0) == 0) return error.CopyFailed;
            m.entries[i] = .{ .present = true, .size = got.size, .sha = got.sha };
            continue;
        }
        if (!needs.file[i]) {
            scratch.join(&latest, name) catch return error.PathTooLong;
            scratch2.join(&update, name) catch return error.PathTooLong;
            if (w.CopyFileW(scratch.z(), scratch2.z(), 0) != 0 and files.matches(scratch2.z(), e)) {
                m.entries[i] = e;
                continue;
            }
            // A copy that fails or doesn't match after all: download it.
        }
        log("Descargo {s} ({d} KB) de la versión {s}...", .{ name, e.size / 1024, l.m.ver() });
        try download(l.m.ver(), name, e);
        m.entries[i] = e;
    }
    var buf: [1024]u8 = undefined;
    scratch.join(&update, api.manifest_file) catch return error.PathTooLong;
    if (!files.writeWhole(&scratch, &part, m.format(&buf))) return error.WriteFailed;
    log("update\\ tiene la versión {s} completa y comprobada.", .{l.m.ver()});
}

/// Stages `l`, asking the Worker once more when it published a newer version meanwhile.
fn stageLatest(l: *Latest, needs: *Needs) StageError!void {
    stage(l, needs.*) catch |err| {
        if (err != error.Gone) return err;
        log("Salió otra versión mientras descargaba: pregunto de nuevo.", .{});
        l.* = fetchLatest() catch |e2| return switch (e2) {
            error.NoVersions => error.NotFound,
            error.TooLarge => error.BadAnswer,
            else => |x| x,
        };
        needs.* = computeNeeds(l);
        if (!needs.any()) return;
        return stage(l, needs.*);
    };
}

// --- Startup.

fn setVersion(plan: *api.Plan, v: []const u8) void {
    const n = @min(v.len, plan.version.len - 1);
    @memset(&plan.version, 0);
    @memcpy(plan.version[0..n], v[0..n]);
}

fn startup(plan: *api.Plan) callconv(.c) void {
    plan.* = .{ .retry_s = opts.retry_s };
    if (!enabled) {
        log("Build local: no pregunto por versiones.", .{});
        plan.action = if (latestRunnable()) .load else .wait;
        return;
    }
    const now = nowMs();
    const ttl_ms = @as(i64, cfg.cache_ttl_s) * 1000;

    var cached: db_mod.CachedVersion = .{};
    const have = db_ok and (db_mod.getVersion(&db, env(), &cached) catch false);
    var latest_v: ?Latest = null;
    // This run read the Worker's answer itself (not the cache).
    var from_net = false;
    if (have and now - cached.fetched_at < ttl_ms) {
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
    if (latest_v == null) {
        log("Pregunto al servidor de versiones por la última de {s}...", .{env()});
        if (fetchLatest()) |l| {
            if (olderThanExe(l.m.ver())) {
                log("El servidor dice que la última es {s}, más vieja que este exe: no vuelvo atrás y abro lo que tiene latest\\.", .{l.m.ver()});
            } else {
                latest_v = l;
                from_net = true;
                log("La última versión es {s} (contrato de exe {d}, mínimo {d}; engine {d}, mínimo {d}).", .{ l.m.ver(), l.exe_contract, l.min_exe, l.engine_contract, l.min_engine });
            }
        } else |err| {
            if (err == error.Offline) plan.offline = 1;
            if (err == error.NoVersions) {
                log("{s} no tiene versiones publicadas: sigo con lo que hay.", .{env()});
            } else if (err == error.HttpStatus) {
                log("No pude preguntar: {s} (HTTP {d}).", .{ describe(err), net.last_status });
            } else {
                log("No pude preguntar: {s}.", .{describe(err)});
            }
            if (have) {
                if (Latest.parse(cached.text())) |l| {
                    if (!olderThanExe(l.m.ver())) {
                        latest_v = l;
                        log("Me quedo con la versión en caché: {s} (de hace {d} min).", .{ l.m.ver(), @divTrunc(now - cached.fetched_at, 60_000) });
                    }
                }
            }
        }
    }

    // The block: from this answer, or the cache when there is none.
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
        plan.action = if (!blocked and latestRunnable()) .load else .wait;
        if (plan.action == .wait) log("No tengo con qué abrir la app todavía: espero y pruebo de nuevo en {d} s.", .{plan.retry_s});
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
    stageLatest(&l, &needs) catch |err| {
        if (err == error.HttpStatus) {
            log("No pude bajar la versión {s}: {s} (HTTP {d}).", .{ l.m.ver(), describe(err), net.last_status });
        } else {
            log("No pude bajar la versión {s}: {s}.", .{ l.m.ver(), describe(err) });
        }
        const offline_now = err == error.Offline;
        if (offline_now) plan.offline = 1;
        // Once the Worker named the latest version in this run, files that aren't it are never
        // loaded. Without connection (and only the cache's word), the app opens with what it has.
        const strict = from_net or !offline_now;
        if (!blocked and !strict and latestRunnable()) {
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

/// `Api.peek`: what the exe does before its first frame, without the network or any download.
/// `.load` when latest\ holds a whole set (its manifest, and every file it lists with its size
/// and SHA-256) that is no older than the exe and that the cached block lets this exe run,
/// however old the cached answer is: the app opens at once, and `watch` asks the Worker in the
/// background and leaves a newer version in update\ for the next launch. Anything else (the first
/// run, a set that isn't whole, a blocked exe) is `.wait`: the exe calls `startup`.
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
    if (olderThanExe(m.ver())) return;
    // The core and the pak are what the app starts with.
    if (!m.entries[i_core].present or !m.entries[i_pak].present) return;
    inline for (.{ i_engine, i_core, i_pak }) |i| {
        const e = m.entries[i];
        if (e.present and !latestMatches(files.set_files[i], e)) return;
    }
    setVersion(plan, m.ver());
    log("latest\\ tiene la versión {s} completa: abro la app sin esperar a la red (reviso versiones en segundo plano).", .{m.ver()});
    plan.action = .load;
}

// --- While the app runs.

/// How long after the app opens the background check asks the Worker.
const first_check_ms: i64 = 4000;
/// An answer this young came from `startup` in this same launch: no need to ask again at once.
const fresh_ms: i64 = 60_000;

fn watch() callconv(.c) void {
    if (!enabled or watch_thread != null) return;
    stop_event = w.CreateEventW(null, 1, 0, null) orelse return;
    watch_thread = w.CreateThread(null, 0, watchMain, null, 0, null);
}

/// Asks the Worker a few seconds after the app opens (unless `startup` just did), then each time
/// the cached answer expires, and stages a new version into update\ for the next launch:
/// latest\ is in use and is never touched while the app runs.
fn watchMain(_: ?*anyopaque) callconv(.winapi) u32 {
    const ttl_ms = @as(i64, cfg.cache_ttl_s) * 1000;
    // Late enough not to take the network or the disk from the app's first seconds.
    var wait_ms: i64 = first_check_ms;
    if (db_ok) {
        var cached: db_mod.CachedVersion = .{};
        if (db_mod.getVersion(&db, env(), &cached) catch false) {
            const age = nowMs() - cached.fetched_at;
            if (age < fresh_ms) wait_ms = ttl_ms - age;
        }
    }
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
            log("Revisión en segundo plano: el servidor dice {s}, más vieja que este exe; no la bajo.", .{l.m.ver()});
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

test "parse the Worker's answer" {
    const text = "version=0.0.12\nenv=dev\nengine.dll=10 " ++ "aa" ** 32 ++ "\ncore.dll=200 " ++ "bb" ** 32 ++
        "\nassets.pak=300 " ++ "cc" ** 32 ++ "\nexe_contract=2\nmin_exe=1\nmin_engine=1\nengine_contract=1\n";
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
    _ = files;
}
