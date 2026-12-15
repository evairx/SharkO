//! Contract between the launcher exe, the app DLL and the app's .pak. All three carry a semantic
//! version (major.minor.patch) and they work together only with the same major:
//!   - a new minor or patch of the DLL or the pak runs with the exe already installed;
//!   - a new major changes this contract, so it needs the exe of that major too. An exe that
//!     finds a DLL or a pak of another major stays on "Actualizando".
//! A change to `Host` or to the exported symbols below is such a change: raise `major`.
pub const major: u16 = 1;

/// Version of the launcher exe. It only changes when the exe itself does.
pub const launcher_version: SemVer = .{ .major = major, .minor = 0, .patch = 0 };
/// Minor version of the DLL and the pak this source builds; their patch is the build number
/// (the CI run number, 0 for a local build).
pub const app_minor: u16 = 0;

pub const SemVer = extern struct {
    major: u16,
    minor: u16,
    patch: u32,
};

/// Exported by the DLL: writes its version.
pub const version_symbol = "app_semver";
pub const VersionFn = *const fn (out: *SemVer) callconv(.c) void;

/// Exported by the DLL: runs the app until its window closes; returns the exit code.
pub const run_symbol = "app_run";
pub const RunFn = *const fn (host: *const Host) callconv(.c) i32;

/// `app_run` returns this when the pak can't be read; the app's window never opened.
pub const exit_bad_pak: i32 = 20;
/// `app_run` returns this when the `Host` it gets is not the one it was built for; the app's window
/// never opened.
pub const exit_bad_host: i32 = 21;

/// What the launcher hands to the app.
pub const Host = extern struct {
    /// `@sizeOf(Host)` as the exe built it.
    size: u32 = @sizeOf(Host),
    launcher_version: SemVer = launcher_version,
    app_version: SemVer,
    pak_version: SemVer,
    /// Full path of the .pak file, UTF-16 with a terminating zero.
    pak_path: [*:0]const u16,
    /// The launcher's window (an HWND): the app opens its window behind it, at its place and size.
    splash: ?*anyopaque,
    /// The app calls this once its own window (an HWND) is on screen behind the launcher's; the
    /// launcher then fades its window out, hands the focus to the app's and closes. Runs on the
    /// app's UI thread.
    splash_done: ?*const fn (app_window: ?*anyopaque) callconv(.c) void,
};
