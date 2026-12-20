const std = @import("std");
const w = @import("win32");
const api = @import("engine_api");
const files = @import("files");
const net = @import("net.zig");
const feed = @import("feed.zig");
const db_mod = @import("db.zig");
const engine_versions = @import("engine_versions.zig");
const engine = @import("engine.zig");
const versionKey = engine_versions.versionKey;
const i_exe = engine_versions.i_exe;
const Latest = engine_versions.Latest;
const TextSink = engine_versions.TextSink;
const FetchError = engine_versions.FetchError;
const describe = engine_versions.describe;
const Needs = engine_versions.Needs;
const computeNeeds = engine_versions.computeNeeds;
const StageError = engine_versions.StageError;
const FileSink = engine_versions.FileSink;
const env = engine.env;
const log = engine.log;
const nowMs = engine.nowMs;
const lock = engine.lock;
const unlock = engine.unlock;

pub fn olderThanExe(ver: []const u8) bool {
    const mine = engine.exe_key orelse return false;
    const theirs = versionKey(ver) orelse return false;
    return theirs < mine;
}

/// Reads this channel's version.json. First from raw.githubusercontent.com, then, if that
/// fails for any reason (no network to that host, a 404, a 5xx, a cut answer, a body that does
/// not parse), from GitHub's contents API on api.github.com. A missing file on both sources is
/// `NoVersionFile`, never "no newer version": the caller keeps trying.
pub fn fetchLatest() FetchError!Latest {
    var tbuf: [1024]u8 = undefined;
    var ubuf: [256]u8 = undefined;
    const raw_url = feed.versionUrl(&ubuf, engine.repo(), env()) catch return error.BadAnswer;
    const first = readFrom(raw_url, null, &tbuf);
    const body = first catch |e1| blk: {
        var n1: [16]u8 = undefined;
        log("No pude leer {s}: {s}{s}. Pruebo con la API de GitHub.", .{ raw_url, describe(e1), statusNote(&n1, e1, net.last_status) });
        var abuf: [256]u8 = undefined;
        const api_url = feed.apiVersionUrl(&abuf, engine.repo(), env()) catch return e1;
        break :blk readFrom(api_url, feed.api_headers, &tbuf) catch |e2| {
            var n2: [16]u8 = undefined;
            log("Tampoco pude leer {s}: {s}{s}.", .{ api_url, describe(e2), statusNote(&n2, e2, net.last_status) });
            if (e1 == error.NotFound and e2 == error.NotFound) return error.NoVersionFile;
            if (e1 == error.NoVersions or e2 == error.NoVersions) return error.NoVersions;
            if (e1 == error.WrongChannel or e2 == error.WrongChannel) return error.WrongChannel;
            return if (e1 == error.Offline or e2 == error.Offline) error.Offline else e2;
        };
    };
    const l = Latest.parse(body) orelse return error.BadAnswer;
    if (engine.db_ok) {
        const now = nowMs();
        db_mod.putVersion(&engine.db, env(), l.m.ver(), body, now) catch log("No pude guardar la versión en la caché: {s}", .{engine.db.errmsg()});
        db_mod.putBlock(&engine.db, env(), l.m.ver(), l.min_exe, l.min_engine, now) catch log("No pude guardar el bloqueo en la caché: {s}", .{engine.db.errmsg()});
    }
    return l;
}

fn readFrom(url: []const u8, headers: ?[]const u8, out: []u8) FetchError![]const u8 {
    var json: TextSink = .{};
    net.last_status = 0;
    try net.getWith(url, &engine.agent, headers, &json);
    const body = try feed.toText(json.buf[0..json.len], env(), out);
    if (Latest.parse(body) == null) return error.BadAnswer;
    return body;
}

fn statusNote(buf: []u8, err: anyerror, status: u32) []const u8 {
    if (status == 0 or !(err == error.HttpStatus or err == error.NotFound or err == error.Gone)) return "";
    return std.fmt.bufPrint(buf, " (HTTP {d})", .{status}) catch "";
}

pub fn latestMatches(name: []const u8, e: api.Entry) bool {
    if (!e.present) return false;
    engine.scratch.join(&engine.latest, name) catch return false;
    const st = files.Stamp.of(engine.scratch.z());
    if (!st.exists or st.size != e.size) return false;
    if (engine.db_ok) {
        if (db_mod.getStamp(&engine.db, name, st.size, st.time) catch null) |sha| return std.mem.eql(u8, &sha, &e.sha);
    }
    const got = files.hash(engine.scratch.z()) orelse return false;
    if (engine.db_ok and got.size == st.size) db_mod.putStamp(&engine.db, name, st.size, st.time, got.sha) catch {};
    return got.size == e.size and std.mem.eql(u8, &got.sha, &e.sha);
}

pub fn latestRunnable() bool {
    engine.scratch.join(&engine.latest, api.core_file) catch return false;
    if (!files.Stamp.of(engine.scratch.z()).exists) return false;
    engine.scratch.join(&engine.latest, api.pak_file) catch return false;
    return files.Stamp.of(engine.scratch.z()).exists;
}

pub fn exeOutdated(l: *const Latest) bool {
    return l.m.entries[i_exe].present and engine.cfg.exe_contract < l.exe_contract and engine.cfg.exe_replaced == 0;
}

pub fn alreadyStaged(l: *const Latest) bool {
    const m = files.readManifest(&engine.update, &engine.scratch) orelse return false;
    if (!std.mem.eql(u8, m.ver(), l.m.ver())) return false;
    if (exeOutdated(l) and !m.entries[i_exe].present) return false;
    return files.verifySet(&engine.update, &m, &engine.scratch);
}

pub fn download(ver: []const u8, name: []const u8, e: api.Entry) StageError!void {
    var ubuf: [256]u8 = undefined;
    const url = feed.assetUrl(&ubuf, engine.repo(), ver, name) catch return error.BadAnswer;
    engine.part.join(&engine.update, name) catch return error.PathTooLong;
    engine.part.append(".part") catch return error.PathTooLong;
    const h = files.createWrite(engine.part.z()) orelse return error.WriteFailed;
    var sink: FileSink = .{ .h = h, .limit = e.size };
    const result = net.get(url, &engine.agent, &sink);
    const flushed = w.FlushFileBuffers(h) != 0;
    _ = w.CloseHandle(h);
    errdefer _ = w.DeleteFileW(engine.part.z());
    result catch |err| return if (err == error.NotFound) error.Gone else err;
    if (!flushed) return error.WriteFailed;
    if (sink.total != e.size) return error.SizeMismatch;
    var sum: [32]u8 = undefined;
    sink.hasher.final(&sum);
    if (!std.mem.eql(u8, &sum, &e.sha)) return error.HashMismatch;
    engine.scratch2.join(&engine.update, name) catch return error.PathTooLong;
    if (!files.moveReplace(engine.part.z(), engine.scratch2.z())) return error.WriteFailed;
}

pub fn stage(l: *const Latest, needs: Needs) StageError!void {
    lock();
    defer unlock();
    if (!files.makeDir(engine.update.z())) return error.WriteFailed;
    _ = w.SetFileAttributesW(engine.update.z(), w.FILE_ATTRIBUTE_HIDDEN);
    _ = files.clearDir(&engine.update, &engine.scratch, false);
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
            engine.scratch.join(&engine.latest, name) catch return error.PathTooLong;
            const got = files.hash(engine.scratch.z()) orelse continue;
            engine.scratch2.join(&engine.update, name) catch return error.PathTooLong;
            if (w.CopyFileW(engine.scratch.z(), engine.scratch2.z(), 0) == 0) return error.CopyFailed;
            m.entries[i] = .{ .present = true, .size = got.size, .sha = got.sha };
            continue;
        }
        if (!needs.file[i]) {
            engine.scratch.join(&engine.latest, name) catch return error.PathTooLong;
            engine.scratch2.join(&engine.update, name) catch return error.PathTooLong;
            if (w.CopyFileW(engine.scratch.z(), engine.scratch2.z(), 0) != 0 and files.matches(engine.scratch2.z(), e)) {
                m.entries[i] = e;
                continue;
            }
        }
        log("Descargo {s} ({d} KB) de la versión {s}...", .{ name, e.size / 1024, l.m.ver() });
        try download(l.m.ver(), name, e);
        m.entries[i] = e;
    }
    var buf: [1024]u8 = undefined;
    engine.scratch.join(&engine.update, api.manifest_file) catch return error.PathTooLong;
    if (!files.writeWhole(&engine.scratch, &engine.part, m.format(&buf))) return error.WriteFailed;
    log("update\\ tiene la versión {s} completa y comprobada.", .{l.m.ver()});
}

pub fn stageLatest(l: *Latest, needs: *Needs) StageError!void {
    stage(l, needs.*) catch |err| {
        if (err != error.Gone) return err;
        log("Salió otra versión mientras descargaba: pregunto de nuevo.", .{});
        l.* = fetchLatest() catch |e2| return switch (e2) {
            error.NoVersions, error.NoVersionFile => error.NotFound,
            error.TooLarge, error.WrongChannel => error.BadAnswer,
            else => |x| x,
        };
        needs.* = computeNeeds(l);
        if (!needs.any()) return;
        return stage(l, needs.*);
    };
}

pub fn setVersion(plan: *api.Plan, v: []const u8) void {
    const n = @min(v.len, plan.version.len - 1);
    @memset(&plan.version, 0);
    @memcpy(plan.version[0..n], v[0..n]);
}
