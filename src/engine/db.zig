//! A thin wrapper over SQLite (third_party/sqlite, the official amalgamation, compiled into
//! engine.dll) and the cache database the engine keeps in `data\cache.db`:
//!   - version_cache: the Worker's last answer per environment and when it came;
//!   - update_block: the lowest exe and engine contracts the latest version needs, so a launch
//!     knows it is blocked without asking the network;
//!   - file_stamps: size, write time and SHA-256 of the files in latest\, so an unchanged file
//!     isn't hashed again at every launch.
//! WAL journal: a crash mid-write never leaves a broken database, and a reader never waits for a
//! writer. A database that can't be opened or read is deleted and made again (it only holds a
//! cache).
const std = @import("std");

const sqlite3 = opaque {};
const Stmt = opaque {};

extern fn sqlite3_initialize() c_int;
extern fn sqlite3_open_v2(filename: [*:0]const u8, db: *?*sqlite3, flags: c_int, vfs: ?[*:0]const u8) c_int;
extern fn sqlite3_close_v2(db: ?*sqlite3) c_int;
extern fn sqlite3_exec(db: *sqlite3, sql: [*:0]const u8, cb: ?*anyopaque, arg: ?*anyopaque, err: ?*?[*:0]u8) c_int;
extern fn sqlite3_busy_timeout(db: *sqlite3, ms: c_int) c_int;
extern fn sqlite3_prepare_v2(db: *sqlite3, sql: [*]const u8, len: c_int, stmt: *?*Stmt, tail: ?*?[*]const u8) c_int;
extern fn sqlite3_bind_text(stmt: *Stmt, idx: c_int, text: [*]const u8, len: c_int, destructor: isize) c_int;
extern fn sqlite3_bind_blob(stmt: *Stmt, idx: c_int, data: [*]const u8, len: c_int, destructor: isize) c_int;
extern fn sqlite3_bind_int64(stmt: *Stmt, idx: c_int, v: i64) c_int;
extern fn sqlite3_step(stmt: *Stmt) c_int;
extern fn sqlite3_column_int64(stmt: *Stmt, col: c_int) i64;
extern fn sqlite3_column_text(stmt: *Stmt, col: c_int) ?[*]const u8;
extern fn sqlite3_column_blob(stmt: *Stmt, col: c_int) ?[*]const u8;
extern fn sqlite3_column_bytes(stmt: *Stmt, col: c_int) c_int;
extern fn sqlite3_finalize(stmt: ?*Stmt) c_int;
extern fn sqlite3_errmsg(db: *sqlite3) [*:0]const u8;
extern fn sqlite3_libversion() [*:0]const u8;

const SQLITE_OK = 0;
const SQLITE_ROW = 100;
const SQLITE_DONE = 101;
const SQLITE_OPEN_READWRITE = 0x02;
const SQLITE_OPEN_CREATE = 0x04;
const SQLITE_OPEN_FULLMUTEX = 0x10000;
/// SQLITE_TRANSIENT: SQLite copies the bound bytes.
const transient: isize = -1;

pub const Error = error{ Open, Sql };

/// Bumped when the tables change; an older database is dropped and made again.
const schema_version = 1;
const schema =
    \\PRAGMA journal_mode=WAL;
    \\PRAGMA synchronous=NORMAL;
    \\CREATE TABLE IF NOT EXISTS version_cache(
    \\  env TEXT PRIMARY KEY,
    \\  version TEXT NOT NULL,
    \\  body TEXT NOT NULL,
    \\  fetched_at INTEGER NOT NULL);
    \\CREATE TABLE IF NOT EXISTS update_block(
    \\  env TEXT PRIMARY KEY,
    \\  version TEXT NOT NULL,
    \\  min_exe INTEGER NOT NULL,
    \\  min_engine INTEGER NOT NULL,
    \\  set_at INTEGER NOT NULL);
    \\CREATE TABLE IF NOT EXISTS file_stamps(
    \\  name TEXT PRIMARY KEY,
    \\  size INTEGER NOT NULL,
    \\  mtime INTEGER NOT NULL,
    \\  sha BLOB NOT NULL);
;

pub const Db = struct {
    h: ?*sqlite3 = null,

    pub fn libVersion() []const u8 {
        return std.mem.span(sqlite3_libversion());
    }

    /// Opens `path` (UTF-8), creating it and its tables when missing.
    pub fn open(self: *Db, path: [*:0]const u8) Error!void {
        _ = sqlite3_initialize();
        var h: ?*sqlite3 = null;
        if (sqlite3_open_v2(path, &h, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, null) != SQLITE_OK) {
            _ = sqlite3_close_v2(h);
            return error.Open;
        }
        self.h = h;
        errdefer self.close();
        // Another instance of the app may be writing: wait for it instead of failing.
        _ = sqlite3_busy_timeout(h.?, 3000);
        var v: i64 = 0;
        {
            var st = try self.prepare("PRAGMA user_version");
            defer st.done();
            if (try st.row()) v = st.int(0);
        }
        if (v != 0 and v != schema_version) {
            try self.exec("DROP TABLE IF EXISTS version_cache; DROP TABLE IF EXISTS update_block; DROP TABLE IF EXISTS file_stamps;");
        }
        try self.exec(schema);
        try self.exec(std.fmt.comptimePrint("PRAGMA user_version={d};", .{schema_version}));
    }

    pub fn close(self: *Db) void {
        _ = sqlite3_close_v2(self.h);
        self.h = null;
    }

    pub fn errmsg(self: *Db) []const u8 {
        const h = self.h orelse return "sin base";
        return std.mem.span(sqlite3_errmsg(h));
    }

    pub fn exec(self: *Db, sql: [*:0]const u8) Error!void {
        if (sqlite3_exec(self.h orelse return error.Sql, sql, null, null, null) != SQLITE_OK) return error.Sql;
    }

    pub fn prepare(self: *Db, sql: []const u8) Error!Statement {
        var st: ?*Stmt = null;
        if (sqlite3_prepare_v2(self.h orelse return error.Sql, sql.ptr, @intCast(sql.len), &st, null) != SQLITE_OK) return error.Sql;
        return .{ .st = st.? };
    }
};

pub const Statement = struct {
    st: *Stmt,

    pub fn text(self: Statement, idx: c_int, s: []const u8) Error!void {
        if (sqlite3_bind_text(self.st, idx, s.ptr, @intCast(s.len), transient) != SQLITE_OK) return error.Sql;
    }
    pub fn blob(self: Statement, idx: c_int, s: []const u8) Error!void {
        if (sqlite3_bind_blob(self.st, idx, s.ptr, @intCast(s.len), transient) != SQLITE_OK) return error.Sql;
    }
    pub fn int64(self: Statement, idx: c_int, v: i64) Error!void {
        if (sqlite3_bind_int64(self.st, idx, v) != SQLITE_OK) return error.Sql;
    }
    /// Next row: true when there is one.
    pub fn row(self: Statement) Error!bool {
        return switch (sqlite3_step(self.st)) {
            SQLITE_ROW => true,
            SQLITE_DONE => false,
            else => error.Sql,
        };
    }
    pub fn run(self: Statement) Error!void {
        if (sqlite3_step(self.st) != SQLITE_DONE) return error.Sql;
    }
    pub fn int(self: Statement, col: c_int) i64 {
        return sqlite3_column_int64(self.st, col);
    }
    /// Column bytes, valid until the next step or `done`.
    pub fn bytes(self: Statement, col: c_int) []const u8 {
        const p = sqlite3_column_blob(self.st, col) orelse return "";
        const n = sqlite3_column_bytes(self.st, col);
        return p[0..@intCast(@max(n, 0))];
    }
    pub fn done(self: *Statement) void {
        _ = sqlite3_finalize(self.st);
    }
};

// --- The cache.

pub const CachedVersion = struct {
    body: [4096]u8 = undefined,
    body_len: usize = 0,
    fetched_at: i64 = 0,

    pub fn text(self: *const CachedVersion) []const u8 {
        return self.body[0..self.body_len];
    }
};

pub fn getVersion(db: *Db, env: []const u8, out: *CachedVersion) Error!bool {
    var st = try db.prepare("SELECT body, fetched_at FROM version_cache WHERE env=?1");
    defer st.done();
    try st.text(1, env);
    if (!try st.row()) return false;
    const b = st.bytes(0);
    if (b.len > out.body.len) return false;
    @memcpy(out.body[0..b.len], b);
    out.body_len = b.len;
    out.fetched_at = st.int(1);
    return true;
}

pub fn putVersion(db: *Db, env: []const u8, version: []const u8, body: []const u8, now_ms: i64) Error!void {
    var st = try db.prepare("INSERT INTO version_cache(env, version, body, fetched_at) VALUES(?1, ?2, ?3, ?4) " ++
        "ON CONFLICT(env) DO UPDATE SET version=excluded.version, body=excluded.body, fetched_at=excluded.fetched_at");
    defer st.done();
    try st.text(1, env);
    try st.text(2, version);
    try st.text(3, body);
    try st.int64(4, now_ms);
    try st.run();
}

pub const Block = struct {
    min_exe: u16 = 0,
    min_engine: u16 = 0,
    version: [24]u8 = [_]u8{0} ** 24,
};

pub fn getBlock(db: *Db, env: []const u8) Error!?Block {
    var st = try db.prepare("SELECT min_exe, min_engine, version FROM update_block WHERE env=?1");
    defer st.done();
    try st.text(1, env);
    if (!try st.row()) return null;
    var b: Block = .{
        .min_exe = @intCast(std.math.clamp(st.int(0), 0, 65535)),
        .min_engine = @intCast(std.math.clamp(st.int(1), 0, 65535)),
    };
    const v = st.bytes(2);
    const n = @min(v.len, b.version.len - 1);
    @memcpy(b.version[0..n], v[0..n]);
    return b;
}

pub fn putBlock(db: *Db, env: []const u8, version: []const u8, min_exe: u16, min_engine: u16, now_ms: i64) Error!void {
    var st = try db.prepare("INSERT INTO update_block(env, version, min_exe, min_engine, set_at) VALUES(?1, ?2, ?3, ?4, ?5) " ++
        "ON CONFLICT(env) DO UPDATE SET version=excluded.version, min_exe=excluded.min_exe, min_engine=excluded.min_engine, set_at=excluded.set_at");
    defer st.done();
    try st.text(1, env);
    try st.text(2, version);
    try st.int64(3, min_exe);
    try st.int64(4, min_engine);
    try st.int64(5, now_ms);
    try st.run();
}

/// The SHA-256 recorded for `name` when its size and write time still match.
pub fn getStamp(db: *Db, name: []const u8, size: u64, mtime: u64) Error!?[32]u8 {
    var st = try db.prepare("SELECT sha FROM file_stamps WHERE name=?1 AND size=?2 AND mtime=?3");
    defer st.done();
    try st.text(1, name);
    try st.int64(2, @bitCast(size));
    try st.int64(3, @bitCast(mtime));
    if (!try st.row()) return null;
    const b = st.bytes(0);
    if (b.len != 32) return null;
    return b[0..32].*;
}

pub fn putStamp(db: *Db, name: []const u8, size: u64, mtime: u64, sha: [32]u8) Error!void {
    var st = try db.prepare("INSERT INTO file_stamps(name, size, mtime, sha) VALUES(?1, ?2, ?3, ?4) " ++
        "ON CONFLICT(name) DO UPDATE SET size=excluded.size, mtime=excluded.mtime, sha=excluded.sha");
    defer st.done();
    try st.text(1, name);
    try st.int64(2, @bitCast(size));
    try st.int64(3, @bitCast(mtime));
    try st.blob(4, &sha);
    try st.run();
}
