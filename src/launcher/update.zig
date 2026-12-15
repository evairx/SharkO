//! The launcher's updater: asks the Worker "versiones" (worker/versiones/) for the latest version
//! of its environment and, when the DLL or the pak next to the exe aren't that version's files,
//! downloads them through the same Worker and puts them in place before the DLL is loaded.
//!
//! The Worker is one GET on `/` driven by headers (`v`, `f`, `env`); with `Accept: text/plain`
//! it describes the latest version as key=value lines:
//!   version=0.0.4
//!   env=dev
//!   core.dll=<bytes> <sha256 hex>
//!   assets.pak=<bytes> <sha256 hex>
//! A local file counts as current when its size and SHA-256 match. Downloads go to `<file>.part`,
//! are checked against the size and SHA-256 the Worker gave, and replace the old files only once
//! both new ones are good, so the folder never mixes two versions. An older version is never
//! downloaded: if a newer one is published between the two requests, the Worker answers 410 and
//! the updater starts over once.
//!
//! Each file is checked on its own: a pak that already is the latest version's stays, and only the
//! DLL is downloaded (and the other way round); a release with a new pak brings both.
//! Once the Worker has named the latest version, a DLL or pak that isn't it is never loaded: if
//! its download fails, the exe stays on "Actualizando" and tries again every 30 s.
//! Without internet, or when the Worker has never answered, the launcher goes on with the files
//! it has.
//! Local builds (version 0.0.0) never update, so a DLL built by hand isn't replaced.
//! HTTP is WinHTTP (winhttp.dll, a system DLL, loaded on first use); everything is streamed
//! through fixed buffers, nothing is allocated.
const std = @import("std");
const w = @import("win32");
const opts = @import("launcher_options");
const console = @import("console.zig");

pub const enabled = opts.update_host.len != 0 and !std.mem.eql(u8, opts.version, "0.0.0");

const Sha256 = std.crypto.hash.sha2.Sha256;
const max_path = 32768;
/// Largest file the updater accepts from the Worker.
const max_file: u64 = 512 << 20;

extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;

// --- WinHTTP, loaded on first use.

const HINTERNET = *anyopaque;

const Api = struct {
    open: *const fn ([*:0]const u16, u32, ?[*:0]const u16, ?[*:0]const u16, u32) callconv(.winapi) ?HINTERNET,
    set_timeouts: *const fn (HINTERNET, i32, i32, i32, i32) callconv(.winapi) i32,
    connect: *const fn (HINTERNET, [*:0]const u16, u16, u32) callconv(.winapi) ?HINTERNET,
    open_request: *const fn (HINTERNET, [*:0]const u16, [*:0]const u16, ?[*:0]const u16, ?[*:0]const u16, ?*const ?[*:0]const u16, u32) callconv(.winapi) ?HINTERNET,
    send_request: *const fn (HINTERNET, ?[*]const u16, u32, ?*anyopaque, u32, u32, usize) callconv(.winapi) i32,
    receive_response: *const fn (HINTERNET, ?*anyopaque) callconv(.winapi) i32,
    query_headers: *const fn (HINTERNET, u32, ?[*:0]const u16, ?*anyopaque, *u32, ?*u32) callconv(.winapi) i32,
    read_data: *const fn (HINTERNET, [*]u8, u32, *u32) callconv(.winapi) i32,
    close_handle: *const fn (HINTERNET) callconv(.winapi) i32,
};

var api: ?Api = null;

fn loadApi() ?Api {
    if (api) |a| return a;
    const dll = w.LoadLibraryW(w.utf16z("winhttp.dll")) orelse return null;
    api = .{
        .open = @ptrCast(w.GetProcAddress(dll, "WinHttpOpen") orelse return null),
        .set_timeouts = @ptrCast(w.GetProcAddress(dll, "WinHttpSetTimeouts") orelse return null),
        .connect = @ptrCast(w.GetProcAddress(dll, "WinHttpConnect") orelse return null),
        .open_request = @ptrCast(w.GetProcAddress(dll, "WinHttpOpenRequest") orelse return null),
        .send_request = @ptrCast(w.GetProcAddress(dll, "WinHttpSendRequest") orelse return null),
        .receive_response = @ptrCast(w.GetProcAddress(dll, "WinHttpReceiveResponse") orelse return null),
        .query_headers = @ptrCast(w.GetProcAddress(dll, "WinHttpQueryHeaders") orelse return null),
        .read_data = @ptrCast(w.GetProcAddress(dll, "WinHttpReadData") orelse return null),
        .close_handle = @ptrCast(w.GetProcAddress(dll, "WinHttpCloseHandle") orelse return null),
    };
    return api;
}

const WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY: u32 = 4;
const WINHTTP_ACCESS_TYPE_DEFAULT_PROXY: u32 = 0;
const WINHTTP_FLAG_SECURE: u32 = 0x00800000;
const WINHTTP_FLAG_REFRESH: u32 = 0x00000100;
const WINHTTP_QUERY_STATUS_CODE: u32 = 19;
const WINHTTP_QUERY_FLAG_NUMBER: u32 = 0x20000000;

const Error = error{ HttpUnavailable, HttpFailed, Gone, NotFound, HttpStatus, TooLarge, BadAnswer, WriteFailed, SizeMismatch, HashMismatch, PathTooLong, ReplaceFailed };

/// One GET of `https://<update_host>/` with `headers` (CRLF-separated, ASCII). Streams the body
/// into `sink.write(bytes)`.
fn get(headers: []const u8, sink: anytype) Error!void {
    const a = loadApi() orelse return error.HttpUnavailable;
    var hw: [512]u16 = undefined;
    if (headers.len > hw.len) return error.BadAnswer;
    for (headers, 0..) |c, i| hw[i] = c;

    const agent = w.utf16z(opts.app_name ++ "-launcher/" ++ opts.launcher_version);
    const session = a.open(agent, WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, null, null, 0) orelse
        a.open(agent, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, null, null, 0) orelse return error.HttpFailed;
    defer _ = a.close_handle(session);
    // Name resolution, connect, send and each receive: a dead network shouldn't hold the
    // launcher on "Actualizando" for long.
    _ = a.set_timeouts(session, 5_000, 5_000, 10_000, 20_000);
    const conn = a.connect(session, w.utf16z(opts.update_host), 443, 0) orelse return error.HttpFailed;
    defer _ = a.close_handle(conn);
    const req = a.open_request(conn, w.utf16z("GET"), w.utf16z("/"), null, null, null, WINHTTP_FLAG_SECURE | WINHTTP_FLAG_REFRESH) orelse return error.HttpFailed;
    defer _ = a.close_handle(req);
    if (a.send_request(req, &hw, @intCast(headers.len), null, 0, 0, 0) == 0) return error.HttpFailed;
    if (a.receive_response(req, null) == 0) return error.HttpFailed;

    var status: u32 = 0;
    var status_len: u32 = @sizeOf(u32);
    if (a.query_headers(req, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, null, &status, &status_len, null) == 0) return error.HttpFailed;
    switch (status) {
        200 => {},
        404 => return error.NotFound,
        410 => return error.Gone,
        else => {
            last_status = status;
            return error.HttpStatus;
        },
    }
    while (true) {
        var got: u32 = 0;
        if (a.read_data(req, &chunk, chunk.len, &got) == 0) return error.HttpFailed;
        if (got == 0) break;
        try sink.write(chunk[0..got]);
    }
}

var chunk: [64 * 1024]u8 = undefined;
var last_status: u32 = 0;

// --- What the Worker says the latest version is.

const Entry = struct {
    present: bool = false,
    size: u64 = 0,
    sha: [32]u8 = undefined,
};

const Latest = struct {
    version: [16]u8 = undefined,
    version_len: usize = 0,
    dll: Entry = .{},
    pak: Entry = .{},

    fn ver(self: *const Latest) []const u8 {
        return self.version[0..self.version_len];
    }
};

const TextSink = struct {
    buf: [4096]u8 = undefined,
    len: usize = 0,

    fn write(self: *TextSink, bytes: []const u8) Error!void {
        if (self.len + bytes.len > self.buf.len) return error.TooLarge;
        @memcpy(self.buf[self.len..][0..bytes.len], bytes);
        self.len += bytes.len;
    }
};

fn parseLatest(text: []const u8) Error!Latest {
    var out: Latest = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = line[0..eq];
        const value = line[eq + 1 ..];
        if (std.mem.eql(u8, key, "version")) {
            if (value.len == 0 or value.len > out.version.len) return error.BadAnswer;
            for (value) |c| if (!(c == '.' or (c >= '0' and c <= '9'))) return error.BadAnswer;
            @memcpy(out.version[0..value.len], value);
            out.version_len = value.len;
        } else if (std.mem.eql(u8, key, "core.dll")) {
            out.dll = try parseEntry(value);
        } else if (std.mem.eql(u8, key, "assets.pak")) {
            out.pak = try parseEntry(value);
        }
    }
    if (out.version_len == 0) return error.BadAnswer;
    return out;
}

fn parseEntry(value: []const u8) Error!Entry {
    const sp = std.mem.indexOfScalar(u8, value, ' ') orelse return error.BadAnswer;
    const size = std.fmt.parseInt(u64, value[0..sp], 10) catch return error.BadAnswer;
    const hex = std.mem.trim(u8, value[sp + 1 ..], " ");
    var e: Entry = .{ .present = true, .size = size };
    if (hex.len != 64) return error.BadAnswer;
    _ = std.fmt.hexToBytes(&e.sha, hex) catch return error.BadAnswer;
    if (size > max_file) return error.TooLarge;
    return e;
}

// --- Files.

fn openRead(path: [*:0]const u16) ?w.HANDLE {
    const raw = w.CreateFileW(path, w.GENERIC_READ, w.FILE_SHARE_READ, null, w.OPEN_EXISTING, w.FILE_ATTRIBUTE_NORMAL, null);
    if (raw == w.INVALID_HANDLE_VALUE) return null;
    return @ptrFromInt(@as(usize, @bitCast(raw)));
}

/// True when the file at `path` has the entry's size and SHA-256.
fn matches(path: [*:0]const u16, e: Entry) bool {
    const h = openRead(path) orelse return false;
    defer _ = w.CloseHandle(h);
    var hasher = Sha256.init(.{});
    var total: u64 = 0;
    while (true) {
        var got: u32 = 0;
        if (w.ReadFile(h, &chunk, chunk.len, &got, null) == 0) return false;
        if (got == 0) break;
        total += got;
        if (total > e.size) return false;
        hasher.update(chunk[0..got]);
    }
    if (total != e.size) return false;
    var sum: [32]u8 = undefined;
    hasher.final(&sum);
    return std.mem.eql(u8, &sum, &e.sha);
}

const FileSink = struct {
    h: w.HANDLE,
    hasher: Sha256 = Sha256.init(.{}),
    total: u64 = 0,
    limit: u64,

    fn write(self: *FileSink, bytes: []const u8) Error!void {
        self.total += bytes.len;
        if (self.total > self.limit) return error.SizeMismatch;
        self.hasher.update(bytes);
        var off: usize = 0;
        while (off < bytes.len) {
            var n: u32 = 0;
            if (w.WriteFile(self.h, bytes.ptr + off, @intCast(bytes.len - off), &n, null) == 0 or n == 0) return error.WriteFailed;
            off += n;
        }
    }
};

/// A UTF-16 path with room to append to it.
const Path = struct {
    buf: [max_path:0]u16 = undefined,
    len: usize = 0,

    fn set(self: *Path, base: []const u16, comptime suffix: []const u8) Error!void {
        const s = std.unicode.utf8ToUtf16LeStringLiteral(suffix);
        if (base.len + s.len >= max_path) return error.PathTooLong;
        @memcpy(self.buf[0..base.len], base);
        @memcpy(self.buf[base.len..][0..s.len], s);
        self.len = base.len + s.len;
        self.buf[self.len] = 0;
    }

    fn z(self: *const Path) [*:0]const u16 {
        return @ptrCast(&self.buf);
    }
};

// Globals, so the 64 KB path buffers live in .bss.
var dll_part: Path = .{};
var pak_part: Path = .{};
var dll_old: Path = .{};
var pak_old: Path = .{};
var dll_final: Path = .{};
var pak_final: Path = .{};

/// Downloads `file` of version `ver` into `part` and checks it against `e`.
fn download(ver: []const u8, comptime file: []const u8, part: *const Path, e: Entry) Error!void {
    var hbuf: [256]u8 = undefined;
    const headers = std.fmt.bufPrint(&hbuf, "v: {s}\r\nenv: " ++ opts.update_env ++ "\r\nf: " ++ file ++ "\r\n", .{ver}) catch return error.BadAnswer;
    const raw = w.CreateFileW(part.z(), w.GENERIC_WRITE, 0, null, w.CREATE_ALWAYS, w.FILE_ATTRIBUTE_NORMAL, null);
    if (raw == w.INVALID_HANDLE_VALUE) return error.WriteFailed;
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    var sink: FileSink = .{ .h = h, .limit = e.size };
    const result = get(headers, &sink);
    _ = w.CloseHandle(h);
    errdefer _ = w.DeleteFileW(part.z());
    try result;
    if (sink.total != e.size) return error.SizeMismatch;
    var sum: [32]u8 = undefined;
    sink.hasher.final(&sum);
    if (!std.mem.eql(u8, &sum, &e.sha)) return error.HashMismatch;
}

const MOVEFILE_REPLACE_EXISTING: u32 = 0x1;
const MOVEFILE_WRITE_THROUGH: u32 = 0x8;

/// Puts `part` in place of `final`. When `final` can't be overwritten (in use), it is first
/// renamed to `old`, which Windows allows even for a loaded DLL.
fn replace(part: *const Path, final: *const Path, old: *const Path) Error!void {
    const flags = MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH;
    if (w.MoveFileExW(part.z(), final.z(), flags) != 0) return;
    if (w.MoveFileExW(final.z(), old.z(), flags) != 0 and w.MoveFileExW(part.z(), final.z(), flags) != 0) return;
    return error.ReplaceFailed;
}

fn describe(err: anyerror) []const u8 {
    return switch (err) {
        error.HttpUnavailable => "Windows no tiene WinHTTP",
        error.HttpFailed => "no hay conexión con el servidor de versiones",
        error.NotFound => "el servidor no tiene versiones publicadas para este entorno",
        error.Gone => "se publicó otra versión mientras descargaba",
        error.HttpStatus => "el servidor de versiones respondió con un error",
        error.TooLarge, error.BadAnswer => "la respuesta del servidor no es válida",
        error.WriteFailed => "no pude escribir el archivo junto al exe",
        error.SizeMismatch => "el archivo llegó con otro tamaño",
        error.HashMismatch => "el archivo llegó dañado (SHA-256 distinto)",
        error.PathTooLong => "la ruta de la carpeta es demasiado larga",
        error.ReplaceFailed => "no pude reemplazar el archivo (¿está abierto?)",
        else => @errorName(err),
    };
}

// --- The check.

/// When the last check ran, so a launcher stuck on "Actualizando" asks again only every
/// `retry_ms`.
var last_check: u64 = 0;
var checked_once = false;
pub const retry_ms: u64 = 30_000;

/// True when a check is due: the first one, then every `retry_ms` while the exe waits.
pub fn due() bool {
    if (!enabled) return false;
    return !checked_once or GetTickCount64() -% last_check >= retry_ms;
}

/// What the launcher may do with the files next to it after a check.
pub const Verdict = enum {
    /// Both files are the latest version's (already, or just downloaded): load them.
    current,
    /// The latest version isn't known (no internet, Worker down, no versions published, local
    /// build): load what is there.
    unknown,
    /// The Worker named the latest version, a file here isn't it and its download failed: don't
    /// load anything, stay on "Actualizando" and try again in `retry_ms`.
    blocked,
};

/// The last version the Worker described, so a check that can't reach it later still knows
/// which files are right.
var known: ?Latest = null;

/// Asks the Worker for the latest version and brings `dll` and `pak` (full paths, no NUL) up to
/// it, each on its own: a file whose size and SHA-256 already match stays; one that doesn't is
/// downloaded to `<file>.part`, checked, and only then put in place of the old one. Nothing is
/// loaded during the check, so the window stays on its CPU frame and "Actualizando".
pub fn check(dll: []const u16, pak: []const u16) Verdict {
    if (!enabled) return .unknown;
    checked_once = true;
    defer last_check = GetTickCount64();
    var attempt: u32 = 0;
    while (attempt < 2) : (attempt += 1) {
        return once(dll, pak) catch |err| {
            if (err == error.Gone) {
                console.print("[update] Salió una versión nueva mientras descargaba: pregunto de nuevo.", .{});
                continue;
            }
            if (err == error.HttpStatus) {
                console.print("[update] No pude actualizar: {s} (HTTP {d}).", .{ describe(err), last_status });
            } else {
                console.print("[update] No pude actualizar: {s}.", .{describe(err)});
            }
            return judgeLocal();
        };
    }
    return judgeLocal();
}

/// After a failed check: when the Worker described a version earlier, the files must be that
/// version's to load; otherwise the launcher goes on with what it has.
fn judgeLocal() Verdict {
    const l = known orelse {
        console.print("[update] No sé cuál es la última versión: sigo con los archivos que tengo.", .{});
        return .unknown;
    };
    const dll_ok = matches(dll_final.z(), l.dll);
    const pak_ok = matches(pak_final.z(), l.pak);
    if (dll_ok and pak_ok) return .current;
    console.print("[update] {s}{s}{s} no es de la versión {s}: no lo cargo y sigo en \"Actualizando\". Pruebo de nuevo en {d} s.", .{
        if (dll_ok) "" else "core.dll",
        if (!dll_ok and !pak_ok) " ni " else "",
        if (pak_ok) "" else "assets.pak",
        l.ver(),
        retry_ms / 1000,
    });
    return .blocked;
}

fn once(dll: []const u16, pak: []const u16) Error!Verdict {
    try dll_final.set(dll, "");
    try pak_final.set(pak, "");
    try dll_part.set(dll, ".part");
    try pak_part.set(pak, ".part");
    try dll_old.set(dll, ".old");
    try pak_old.set(pak, ".old");

    console.print("[update] Pregunto a {s} por la última versión de " ++ opts.update_env ++ "...", .{opts.update_host});
    var text: TextSink = .{};
    get("v: latest\r\nenv: " ++ opts.update_env ++ "\r\nAccept: text/plain\r\n", &text) catch |err| {
        if (err == error.NotFound) {
            // The Worker answered: this environment has no versions at all, so none is "the latest".
            console.print("[update] " ++ opts.update_env ++ " no tiene versiones publicadas: sigo con los archivos que tengo.", .{});
            known = null;
            return .unknown;
        }
        return err;
    };
    const latest = try parseLatest(text.buf[0..text.len]);
    if (!latest.dll.present or !latest.pak.present) {
        console.print("[update] La versión {s} no trae core.dll y assets.pak: sigo con los archivos que tengo.", .{latest.ver()});
        known = null;
        return .unknown;
    }
    known = latest;
    const need_dll = !matches(dll_final.z(), latest.dll);
    const need_pak = !matches(pak_final.z(), latest.pak);
    if (!need_dll and !need_pak) {
        console.print("[update] La DLL y el pak ya son la versión {s}.", .{latest.ver()});
        return .current;
    }
    console.print("[update] La última versión es {s}. {s} el pak {s}: descargo {s}.", .{
        latest.ver(),
        if (need_dll) "La DLL no es esa versión;" else "La DLL ya es esa versión;",
        if (need_pak) "tampoco" else "sí, lo dejo",
        if (need_dll and need_pak) "los dos" else if (need_dll) "solo core.dll" else "solo assets.pak",
    });
    // Both downloads first; the old files are replaced only once every new one is good, so the
    // folder never holds a DLL of one version and a pak of another.
    if (need_dll) try download(latest.ver(), "core.dll", &dll_part, latest.dll);
    if (need_pak) download(latest.ver(), "assets.pak", &pak_part, latest.pak) catch |err| {
        if (need_dll) _ = w.DeleteFileW(dll_part.z());
        return err;
    };
    if (need_dll) try replace(&dll_part, &dll_final, &dll_old);
    if (need_pak) try replace(&pak_part, &pak_final, &pak_old);
    console.print("[update] Listo: {s} de la versión {s} junto al exe (hash comprobado).", .{
        if (need_dll and need_pak) "core.dll y assets.pak" else if (need_dll) "core.dll" else "assets.pak",
        latest.ver(),
    });
    return .current;
}

test "parse the Worker's description" {
    const text =
        "version=0.0.4\nenv=dev\napp.exe=10 " ++ "aa" ** 32 ++ "\ncore.dll=200 " ++ "bb" ** 32 ++
        "\nassets.pak=300 " ++ "cc" ** 32 ++ "\n";
    const l = try parseLatest(text);
    try std.testing.expectEqualStrings("0.0.4", l.ver());
    try std.testing.expect(l.dll.present and l.dll.size == 200 and l.dll.sha[0] == 0xbb);
    try std.testing.expect(l.pak.present and l.pak.size == 300 and l.pak.sha[31] == 0xcc);
    try std.testing.expectError(error.BadAnswer, parseLatest("env=dev\n"));
    try std.testing.expectError(error.BadAnswer, parseLatest("version=1.0.0\ncore.dll=5 abc\n"));
    try std.testing.expectError(error.BadAnswer, parseLatest("version=1;0\n"));
}
