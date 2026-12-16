//! What the launcher exe, the app DLL and the app's .pak agree on.
//!
//! The exe is meant to stay the same for a long time while the DLL and the pak change with every
//! release, so the exe decides nothing about versions: it loads the DLL, calls `app_run` with a
//! `Host`, and stays on "Actualizando" if the app says no. The DLL decides:
//!   - `host_contract` names the `Host` layout and the symbols the exe looks up. Raising it means
//!     a new exe has to ship; a DLL accepts every host contract from `min_host_contract` up to
//!     the one it was built with, so new DLLs keep working on old exes.
//!   - `pak_contract` says which pak a DLL reads. Only the DLL checks it.
//!   - the version (major.minor.patch) only names a release. The DLL and the pak take theirs from
//!     the versions database in CI (0.0.1 ... 0.0.9, 0.1.0 ... 0.9.9, 1.0.0 and on); the exe has
//!     its own, set by hand in build.zig when a new exe ships.
pub const host_contract: u16 = 1;
/// The oldest exe's host contract this DLL still runs on.
pub const min_host_contract: u16 = 1;
pub const pak_contract: u16 = 2;

pub const SemVer = extern struct {
    major: u16,
    minor: u16,
    patch: u32,
};

/// "major.minor.patch" to a SemVer, at compile time (the build checks the text).
pub fn parse(comptime text: []const u8) SemVer {
    comptime {
        var parts: [3]u32 = .{ 0, 0, 0 };
        var i: usize = 0;
        for (text) |c| {
            if (c == '.') {
                i += 1;
                if (i == 3) @compileError("version must be major.minor.patch: " ++ text);
            } else if (c >= '0' and c <= '9') {
                parts[i] = parts[i] * 10 + (c - '0');
            } else @compileError("version must be major.minor.patch: " ++ text);
        }
        if (i != 2) @compileError("version must be major.minor.patch: " ++ text);
        return .{ .major = @intCast(parts[0]), .minor = @intCast(parts[1]), .patch = parts[2] };
    }
}

/// Exported by the DLL: writes its version. Only for the console; optional.
pub const version_symbol = "app_semver";
pub const VersionFn = *const fn (out: *SemVer) callconv(.c) void;

/// Exported by the DLL: runs the app until its window closes; returns the exit code.
pub const run_symbol = "app_run";
pub const RunFn = *const fn (host: *const Host) callconv(.c) i32;

/// `app_run` returns this when the pak can't be read; the app never touched the window.
pub const exit_bad_pak: i32 = 20;
/// `app_run` returns this when it can't run on this exe (its host contract is too old or too new);
/// the app never touched the window.
pub const exit_bad_host: i32 = 21;

/// What the launcher hands to the app. Keep the fields of a host contract as they are: a later one
/// only adds fields at the end.
pub const Host = extern struct {
    /// `@sizeOf(Host)` as the exe built it.
    size: u32 = @sizeOf(Host),
    host_contract: u16 = host_contract,
    launcher_version: SemVer,
    /// Full path of the .pak file, UTF-16 with a terminating zero.
    pak_path: [*:0]const u16,
    /// The launcher's window (an HWND), on screen with the first frame. The app takes it over and
    /// draws into it: the user sees one window from the first frame to the app. It belongs to the
    /// thread that calls `app_run`. Null when the launcher could not open one.
    window: ?*anyopaque,
    /// Called once, on the app's render thread, right before the app's first frame reaches
    /// `window`: the launcher stops drawing its spinner there.
    release_window: ?*const fn () callconv(.c) void,
    /// Added after host contract 1 shipped, so an older exe passes a smaller `size` without it:
    /// read it only when `size` reaches past it (`hasSeaSharks`). Fills `out` with up to `max`
    /// sharks the window's first frame shows right now, back to front in the app's nine slots,
    /// and returns how many; the app carries on with them so nothing jumps. Null or 0: none.
    sea_sharks: ?*const fn (out: [*]SeaShark, max: u32) callconv(.c) u32 = null,

    /// `size` of the first Host, before `sea_sharks`: the least the app accepts.
    pub const v1_size: u32 = @offsetOf(Host, "sea_sharks");

    pub fn hasSeaSharks(self: *const Host) bool {
        return self.size >= @offsetOf(Host, "sea_sharks") + @sizeOf(?*const fn ([*]SeaShark, u32) callconv(.c) u32);
    }
};

/// A shark of the launcher's first frame: model kind (0 cute, 1 hammerhead, 2 tiger, 3 basking,
/// 4 whale), where it is as a share of the window's width and height at rest, its heading and
/// climb in radians, model size, and cruising speed in px/s. Same layout as
/// `shark_outline.Snapshot`; both builds check it.
pub const SeaShark = extern struct {
    kind: u8 = 0,
    active: u8 = 0,
    _pad: [2]u8 = .{ 0, 0 },
    x: f32 = 0,
    y: f32 = 0,
    yaw: f32 = 0,
    pitch: f32 = 0,
    size: f32 = 1,
    speed: f32 = 0,
};
