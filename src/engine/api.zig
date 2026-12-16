//! What the launcher exe and engine.dll agree on. The exe loads `latest\engine.dll` first (on the
//! first run it downloads it from the Worker: the exe carries none), opens it with a `Config`, and
//! asks it what to do at startup (`Plan`). Only engine.dll reads and writes the local database
//! (SQLite, `data\cache.db`); the exe and the app's core never open it.
//!
//! The engine's contract (`Api.contract`) is a number, not a version: it rises only when the
//! engine's functions change in a way older callers can't use. Its value lives in
//! src/launcher/abi.zig (`engine_contract`), next to the other contracts.
//! Layouts only grow at the end; `size` says how much the caller filled in.

/// Exported by engine.dll: returns its function table.
pub const symbol = "engine_api";
pub const GetApiFn = *const fn () callconv(.c) *const Api;

/// The engine's messages for the exe's dev console and log: UTF-8, no newline.
pub const LogFn = *const fn (text: [*]const u8, len: usize) callconv(.c) void;

pub const Config = extern struct {
    size: u32 = @sizeOf(Config),
    /// The app's folder, `%LOCALAPPDATA%\<app>`: UTF-16, zero-terminated. latest\, old\, update\
    /// and data\ are inside it.
    root: [*:0]const u16,
    /// Host of the Worker "versiones" (`name.workers.dev`, HTTPS), or `http://127.0.0.1:<port>`
    /// for local tests. Zero-terminated UTF-8.
    host: [*:0]const u8,
    /// Environment asked for: `dev` or `prod`.
    env: [*:0]const u8,
    /// User agent prefix (the app's name).
    app_name: [*:0]const u8,
    /// The running exe's contract (abi.host_contract, or the build's override).
    exe_contract: u16,
    /// 0 for local builds: the engine never asks the Worker and never stages anything.
    update_enabled: u8,
    /// 1 when the exe on disk was already replaced by a newer one during this run: the engine
    /// doesn't stage the exe again, and asks for a restart when this exe can't run the latest.
    exe_replaced: u8,
    /// How long a version answer stays fresh in the cache, in seconds.
    cache_ttl_s: u32,
    log: ?LogFn,
    /// Added in engine contract 2: the exe's own version, "major.minor.patch", zero-terminated.
    /// Read it only when `size` reaches past it. A version older than this is never a target:
    /// a cached answer naming one is stale, and the Worker naming one doesn't take the app back.
    exe_version: [*:0]const u8,
};

pub const Action = enum(u32) {
    /// Load `latest\core.dll` and `latest\assets.pak` now.
    load = 0,
    /// A complete set waits in `update\`: free the engine, move it into `latest\` and open the
    /// engine again (startup asks again).
    apply = 1,
    /// Nothing can be loaded yet (a download failed, or this exe is blocked and the new one isn't
    /// here): stay on the first frame and call startup again later.
    wait = 2,
    /// The exe on disk is already the new one and this process can't run the latest version:
    /// show "restart" and relaunch the exe on the button.
    restart = 3,
    _,
};

pub const Plan = extern struct {
    action: Action = .load,
    /// The latest version needs a newer exe than this one (cached or just read): never load the
    /// core with this exe.
    exe_required: u8 = 0,
    /// The last try to reach the Worker failed for lack of connection.
    offline: u8 = 0,
    _pad: [2]u8 = .{ 0, 0 },
    /// Seconds before calling startup again after `wait`.
    retry_s: u32 = 30,
    /// The latest version the engine knows, zero-terminated (empty when none).
    version: [24]u8 = [_]u8{0} ** 24,
};

pub const Api = extern struct {
    size: u32 = @sizeOf(Api),
    contract: u16,
    _pad: u16 = 0,
    /// Opens (or creates) the cache database and remembers the config. 0 when it worked.
    open: *const fn (cfg: *const Config) callconv(.c) i32,
    /// Decides what the exe does now. May ask the Worker and download into `update\`.
    startup: *const fn (plan: *Plan) callconv(.c) void,
    /// Starts the background thread that checks while the app runs (a few seconds after it opens,
    /// then each time the cached answer expires) and stages new versions into `update\` for the
    /// next launch.
    watch: *const fn () callconv(.c) void,
    /// Stops the thread and closes the database, before the exe frees the DLL.
    close: *const fn () callconv(.c) void,
    /// Added in engine contract 2. Decides in a few milliseconds, without the network or any
    /// download; the exe calls it before its first frame. `.load` when latest\ holds a whole set
    /// (manifest and files intact), no older than the exe, that the cached block lets the exe
    /// run, however old the cached answer is: `watch` then checks for a newer version in the
    /// background. Anything else is `.wait`: the exe calls `startup`.
    peek: *const fn (plan: *Plan) callconv(.c) void,
};

/// Name of the mutex that the exe and the engine hold while they write `update\` or swap folders.
pub fn mutexName(comptime app_name: []const u8) []const u8 {
    return "Local\\" ++ app_name ++ "-update";
}

/// The file names of a set, as the Worker serves them.
pub const engine_file = "engine.dll";
pub const core_file = "core.dll";
pub const pak_file = "assets.pak";
pub const exe_file = "app.exe";
/// Written last into a staged set: its version and each file's size and SHA-256. A folder without
/// it is incomplete.
pub const manifest_file = "manifest";

/// One line of a manifest or of the Worker's answer: `<name>=<size> <sha256 hex>`.
pub const Entry = struct {
    present: bool = false,
    size: u64 = 0,
    sha: [32]u8 = [_]u8{0} ** 32,
};

pub fn parseEntry(value: []const u8) ?Entry {
    const std = @import("std");
    const sp = std.mem.indexOfScalar(u8, value, ' ') orelse return null;
    const size = std.fmt.parseInt(u64, value[0..sp], 10) catch return null;
    const hex = std.mem.trim(u8, value[sp + 1 ..], " \r");
    if (hex.len != 64) return null;
    var e: Entry = .{ .present = true, .size = size };
    _ = std.fmt.hexToBytes(&e.sha, hex) catch return null;
    return e;
}
