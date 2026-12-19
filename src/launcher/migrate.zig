const std = @import("std");
const w = @import("win32");
const opts = @import("launcher_options");
const files = @import("files");
const console = @import("console.zig");

const Path = files.Path;

const legacy = opts.update_enabled and opts.legacy_name.len != 0;
const max_depth: u8 = 8;
const rename_tries: u32 = 5;
const rename_wait_ms: u32 = 200;
const program_dirs = [_][]const u8{ "latest", "old", "update" };
const disposable = [_][]const u8{ "cache.db", "cache.db-wal", "cache.db-shm" };

var from: Path = .{};
var to: Path = .{};
var scratch: Path = .{};
var scratch2: Path = .{};
var rel: Path = .{};
var from_base: usize = 0;
var report: [8 * 1024]u8 = undefined;
var report_len: usize = 0;
var show_a: [2048]u8 = undefined;
var show_b: [2048]u8 = undefined;

pub fn fromLegacy(local: []const u16, root: *const Path) void {
    if (!legacy) return;
    from.set(local) catch return;
    from.append("\\" ++ opts.legacy_name) catch return;
    if (!isDir(from.z())) return;
    if (!files.exists(root.z())) {
        if (renameWhole(root)) {
            console.print("[launcher] Pasé tu carpeta {s} a {s}: tus presentaciones, pizarras y la sesión de Codex siguen ahí.", .{ from.show(&show_a), root.show(&show_b) });
            return;
        }
        console.print("[launcher] No pude mover {s} entero (código {d}): la paso archivo por archivo.", .{ from.show(&show_a), w.GetLastError() });
    }
    if (!files.makeDir(root.z())) {
        console.print("[launcher] No pude crear {s}: dejo tus datos en {s}.", .{ root.show(&show_b), from.show(&show_a) });
        return;
    }
    to.set(root.slice()) catch return;
    from_base = from.len;
    report_len = 0;
    merge(0);
    if (w.RemoveDirectoryW(from.z()) != 0) {
        console.print("[launcher] Moví tus datos de {s} a {s} y quité la carpeta vieja.", .{ from.show(&show_a), root.show(&show_b) });
        return;
    }
    console.print("[launcher] Moví lo que pude de {s} a {s}; lo que quedó está anotado en data\\migration.log.", .{ from.show(&show_a), root.show(&show_b) });
    writeReport(root);
}

fn renameWhole(root: *const Path) bool {
    var i: u32 = 0;
    while (i < rename_tries) : (i += 1) {
        if (files.rename(from.z(), root.z())) return true;
        w.Sleep(rename_wait_ms);
    }
    return false;
}

fn isDir(path: [*:0]const u16) bool {
    const a = w.GetFileAttributesW(path);
    return a != w.INVALID_FILE_ATTRIBUTES and a & w.FILE_ATTRIBUTE_DIRECTORY != 0;
}

fn named(name: []const u16, comptime list: []const []const u8) bool {
    inline for (list) |item| {
        const wide = std.unicode.utf8ToUtf16LeStringLiteral(item);
        if (name.len == wide.len and w.CompareStringOrdinal(name.ptr, @intCast(name.len), wide.ptr, @intCast(wide.len), 1) == 2) return true;
    }
    return false;
}

fn cut(p: *Path, len: usize) void {
    p.len = len;
    p.buf[len] = 0;
}

fn merge(depth: u8) void {
    const from_len = from.len;
    const to_len = to.len;
    defer {
        cut(&from, from_len);
        cut(&to, to_len);
    }
    scratch.set(from.slice()) catch return;
    scratch.append("\\*") catch return;
    var fd: w.WIN32_FIND_DATAW = undefined;
    const find = w.FindFirstFileW(scratch.z(), &fd);
    if (find == w.INVALID_HANDLE_VALUE) return;
    defer _ = w.FindClose(find);
    var more = true;
    while (more) : (more = w.FindNextFileW(find, &fd) != 0) {
        const name = std.mem.sliceTo(&fd.cFileName, 0);
        const dot = (name.len == 1 and name[0] == '.') or (name.len == 2 and name[0] == '.' and name[1] == '.');
        if (dot) continue;
        cut(&from, from_len);
        cut(&to, to_len);
        from.append("\\") catch continue;
        from.appendUtf16(name) catch continue;
        to.append("\\") catch continue;
        to.appendUtf16(name) catch continue;
        moveEntry(name, depth, fd.dwFileAttributes & w.FILE_ATTRIBUTE_DIRECTORY != 0);
    }
}

fn moveEntry(name: []const u16, depth: u8, dir: bool) void {
    if (!files.exists(to.z())) {
        if (!files.rename(from.z(), to.z())) note("no pude moverlo (código {d})", .{w.GetLastError()});
        return;
    }
    if (dir and depth == 0 and named(name, &program_dirs)) {
        if (!files.clearDir(&from, &scratch2, true)) note("es de la versión vieja y no pude borrarlo", .{});
        return;
    }
    if (dir and isDir(to.z()) and depth < max_depth) {
        merge(depth + 1);
        _ = w.RemoveDirectoryW(from.z());
        return;
    }
    if (!dir and named(name, &disposable)) {
        _ = w.SetFileAttributesW(from.z(), w.FILE_ATTRIBUTE_NORMAL);
        if (w.DeleteFileW(from.z()) == 0) note("es caché y no pude borrarlo", .{});
        return;
    }
    note("ya existe en la carpeta nueva; no lo toqué", .{});
}

fn note(comptime why: []const u8, args: anytype) void {
    const tail = if (from.len > from_base + 1) from.slice()[from_base + 1 ..] else from.slice();
    rel.set(tail) catch return;
    const shown = rel.show(&show_a);
    console.print("[launcher] Dejé {s} en la carpeta vieja: " ++ why ++ ".", .{shown} ++ args);
    const line = std.fmt.bufPrint(report[report_len..], "{s}: " ++ why ++ "\r\n", .{shown} ++ args) catch return;
    report_len += line.len;
}

fn writeReport(root: *const Path) void {
    if (report_len == 0) return;
    scratch.set(root.slice()) catch return;
    scratch.append("\\data") catch return;
    _ = files.makeDir(scratch.z());
    scratch.append("\\migration.log") catch return;
    var head_buf: [1024]u8 = undefined;
    const head = std.fmt.bufPrint(&head_buf, "Quedaron en {s} al pasar a {s}:\r\n", .{ from.show(&show_a), root.show(&show_b) }) catch "";
    var whole: [9 * 1024]u8 = undefined;
    if (head.len + report_len > whole.len) return;
    @memcpy(whole[0..head.len], head);
    @memcpy(whole[head.len..][0..report_len], report[0..report_len]);
    if (!files.writeWhole(&scratch, &scratch2, whole[0 .. head.len + report_len]))
        console.print("[launcher] No pude escribir data\\migration.log.", .{});
}
