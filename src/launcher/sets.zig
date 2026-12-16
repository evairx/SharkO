//! The app's folders under %LOCALAPPDATA%\<app>, as the exe sees them:
//!   latest\   the set in use: engine.dll, core.dll, assets.pak (and its manifest);
//!   old\      the set before it, exactly one, kept until the next update;
//!   update\   hidden; a complete set waiting to become latest\ (engine.dll stages it), only
//!             while something waits;
//!   data\     the engine's database (cache.db), never moved by updates.
//! `apply` moves update\ into latest\ (and latest\ into old\) when nothing of them is loaded:
//! before the window opens, or at startup with the engine freed. A set is moved whole or not at
//! all, and only when its manifest is there and every file it lists has its size and SHA-256.
//! When the set brings a new exe, the running exe is renamed to `<exe>.old` (Windows allows that
//! for a running exe) and the new one is copied under the original name.
const std = @import("std");
const w = @import("win32");
const opts = @import("launcher_options");
const api = @import("engine_api");
const files = @import("files");
const console = @import("console.zig");

const Path = files.Path;

// Globals, so the 64 KB path buffers live in .bss.
pub var exe_path: Path = .{};
pub var exe_dir: Path = .{};
var exe_old: Path = .{};
pub var root: Path = .{};
pub var latest: Path = .{};
var old: Path = .{};
pub var update: Path = .{};
var scratch: Path = .{};
var scratch2: Path = .{};
var show_buf: [4096]u8 = undefined;

var mutex: ?w.HANDLE = null;

/// Finds the exe and the app's folder (created if missing; the exe's own folder without
/// LOCALAPPDATA).
pub fn init() !void {
    const n = w.GetModuleFileNameW(null, &exe_path.buf, files.max_path);
    if (n == 0 or n >= files.max_path) return error.ExeFolderUnknown;
    exe_path.len = n;
    const slash = std.mem.lastIndexOfScalar(u16, exe_path.buf[0..n], '\\') orelse return error.ExeFolderUnknown;
    try exe_dir.set(exe_path.buf[0..slash]);
    try exe_old.set(exe_path.slice());
    try exe_old.append(".old");

    const base = w.GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("LOCALAPPDATA"), &root.buf, files.max_path);
    if (base != 0 and base < files.max_path) {
        root.len = base;
        try root.append("\\" ++ opts.app_name);
        if (!files.makeDir(root.z())) {
            console.print("[launcher] No pude crear {s}: uso la carpeta del exe.", .{root.show(&show_buf)});
            root.len = 0;
        }
    }
    if (root.len == 0) try root.set(exe_dir.slice());
    try latest.set(root.slice());
    try latest.append("\\latest");
    try old.set(root.slice());
    try old.append("\\old");
    try update.set(root.slice());
    try update.append("\\update");
    mutex = w.CreateMutexW(null, 0, std.unicode.utf8ToUtf16LeStringLiteral(api.mutexName(opts.app_name)));
}

pub fn showRoot() []const u8 {
    return root.show(&show_buf);
}

pub fn lock() void {
    if (mutex) |m| _ = w.WaitForSingleObject(m, 60_000);
}

pub fn unlock() void {
    if (mutex) |m| _ = w.ReleaseMutex(m);
}

/// `latest\<name>` into `out`.
pub fn inLatest(out: *Path, name: []const u8) !void {
    try out.join(&latest, name);
}

/// The leftover `<exe>.old` of the last exe update; still in use if that exe hasn't closed yet.
pub fn deleteOldExe() void {
    if (files.exists(exe_old.z()) and w.DeleteFileW(exe_old.z()) != 0)
        console.print("[launcher] Borré el exe anterior que quedó de la última actualización.", .{});
}

/// Before folders: core.dll and assets.pak sat right in the app's folder. Moves them into
/// latest\ so the first update keeps working from them.
pub fn migrateFlat() void {
    var moved = false;
    inline for (.{ api.core_file, api.pak_file }) |name| {
        scratch.join(&root, name) catch return;
        if (files.Stamp.of(scratch.z()).exists) {
            _ = files.makeDir(latest.z());
            scratch2.join(&latest, name) catch return;
            if (files.Stamp.of(scratch2.z()).exists) {
                _ = w.DeleteFileW(scratch.z());
            } else if (files.rename(scratch.z(), scratch2.z())) {
                moved = true;
            }
        }
        // Leftovers of the old updater.
        inline for (.{ ".old", ".part" }) |ext| {
            scratch.join(&root, name ++ ext) catch return;
            _ = w.DeleteFileW(scratch.z());
        }
    }
    if (moved) console.print("[launcher] Pasé core.dll y assets.pak a latest\\ (la carpeta de la versión en uso).", .{});
}

/// Removes the log files earlier dev builds left in the app's folder (launcher.log and
/// golayout.log): nothing writes them any more.
pub fn deleteOldLogs() void {
    inline for (.{ "launcher.log", "golayout.log" }) |name| {
        scratch.join(&root, name) catch return;
        if (files.exists(scratch.z()) and w.DeleteFileW(scratch.z()) != 0)
            console.print("[launcher] Borré " ++ name ++ ", que dejaba una versión anterior.", .{});
    }
}

pub const Applied = struct {
    /// update\ became latest\.
    applied: bool = false,
    /// The exe on disk was replaced by the set's new exe.
    exe_replaced: bool = false,
};

/// Moves a complete update\ into latest\, latest\ into old\, and puts the set's exe in place of
/// this one when it brings one. An incomplete or damaged update\ is thrown away.
pub fn apply() Applied {
    if (!files.exists(update.z())) return .{};
    lock();
    defer unlock();
    const m = files.readManifest(&update, &scratch) orelse {
        console.print("[launcher] update\\ está incompleto (sin manifiesto): lo descarto.", .{});
        _ = files.clearDir(&update, &scratch, true);
        return .{};
    };
    if (!files.verifySet(&update, &m, &scratch)) {
        console.print("[launcher] update\\ (versión {s}) tiene un archivo que no coincide: lo descarto.", .{m.ver()});
        _ = files.clearDir(&update, &scratch, true);
        return .{};
    }
    if (files.exists(old.z()) and !files.clearDir(&old, &scratch, true)) {
        console.print("[launcher] No pude vaciar old\\ (¿un archivo abierto?): dejo update\\ para la próxima vez.", .{});
        return .{};
    }
    const had_latest = files.exists(latest.z());
    if (had_latest and !files.rename(latest.z(), old.z())) {
        console.print("[launcher] latest\\ está en uso (¿otra ventana de la app abierta?): dejo update\\ para la próxima vez.", .{});
        return .{};
    }
    if (!files.rename(update.z(), latest.z())) {
        console.print("[launcher] No pude mover update\\ a latest\\ (código {d}): vuelvo a la versión anterior.", .{w.GetLastError()});
        if (had_latest) _ = files.rename(old.z(), latest.z());
        return .{};
    }
    _ = w.SetFileAttributesW(latest.z(), w.FILE_ATTRIBUTE_NORMAL);
    console.print("[launcher] Actualicé a la versión {s}: update\\ pasó a latest\\ y la anterior quedó en old\\.", .{m.ver()});

    var out: Applied = .{ .applied = true };
    scratch.join(&latest, api.exe_file) catch return out;
    if (files.exists(scratch.z())) {
        out.exe_replaced = replaceExe();
        // Taken out either way, so the next update doesn't try it again.
        _ = w.DeleteFileW(scratch.z());
    }
    return out;
}

/// Puts `latest\app.exe` in place of the running exe. Fails where the user can't write next to
/// the exe (Program Files without admin rights).
fn replaceExe() bool {
    _ = w.DeleteFileW(exe_old.z());
    if (!files.rename(exe_path.z(), exe_old.z())) {
        console.print("[launcher] No pude reemplazar el exe en {s} (código {d}): sigue el anterior.", .{ exe_dir.show(&show_buf), w.GetLastError() });
        return false;
    }
    if (w.CopyFileW(scratch.z(), exe_path.z(), 0) == 0) {
        console.print("[launcher] No pude copiar el exe nuevo (código {d}): vuelvo al anterior.", .{w.GetLastError()});
        _ = files.rename(exe_old.z(), exe_path.z());
        return false;
    }
    console.print("[launcher] El exe nuevo quedó en su lugar; el anterior se borra en el próximo inicio.", .{});
    return true;
}

/// Starts the exe again (the new one when it was replaced) and ends this process. The new
/// process waits for this one to close before it touches the folders.
pub fn relaunch() noreturn {
    var cmd: [files.max_path + 64:0]u16 = undefined;
    var n: usize = 0;
    cmd[n] = '"';
    n += 1;
    @memcpy(cmd[n..][0..exe_path.len], exe_path.slice());
    n += exe_path.len;
    var tail: [48]u8 = undefined;
    const t = std.fmt.bufPrint(&tail, "\" --after {d}", .{w.GetCurrentProcessId()}) catch unreachable;
    for (t) |c| {
        cmd[n] = c;
        n += 1;
    }
    cmd[n] = 0;
    var si: w.STARTUPINFOW = .{};
    var pi: w.PROCESS_INFORMATION = .{};
    console.print("[launcher] Reinicio la app.", .{});
    if (w.CreateProcessW(exe_path.z(), &cmd, null, null, 0, 0, null, exe_dir.z(), &si, &pi) != 0) {
        if (pi.hProcess) |h| _ = w.CloseHandle(h);
        if (pi.hThread) |h| _ = w.CloseHandle(h);
    } else {
        console.print("[launcher] No pude abrir el exe de nuevo (código {d}).", .{w.GetLastError()});
    }
    w.ExitProcess(0);
}

/// With `--after <pid>` (a relaunch), waits up to 10 s for that process to close.
pub fn waitForParent() void {
    const line = std.mem.span(w.GetCommandLineW());
    const key = std.unicode.utf8ToUtf16LeStringLiteral("--after ");
    const at = std.mem.indexOf(u16, line, key) orelse return;
    var pid: u32 = 0;
    for (line[at + key.len ..]) |c| {
        if (c < '0' or c > '9') break;
        pid = pid *% 10 +% (c - '0');
    }
    if (pid == 0) return;
    const h = w.OpenProcess(w.SYNCHRONIZE, 0, pid) orelse return;
    _ = w.WaitForSingleObject(h, 10_000);
    _ = w.CloseHandle(h);
}
