//! Contract between the launcher exe, the app DLL and the app's .pak.
//!
//! Two numbers, kept apart:
//!   - `contract` says whether the three files fit together: the exe starts a DLL and a pak only
//!     when both carry the exe's contract, and stays on "Actualizando" otherwise. A change to
//!     `Host`, to the symbols below or to what the exe expects of the pak is a new contract:
//!     raise it, and the exe of that contract has to ship too.
//!   - the version (major.minor.patch) only names a release. CI takes it from the versions
//!     database: one more than the environment's last, counting 0.0.1 ... 0.0.9, 0.1.0 ... 0.9.9,
//!     1.0.0 and on. The three files of a release carry the same version. It decides nothing.
pub const contract: u16 = 2;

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

/// Exported by the DLL: writes its version.
pub const version_symbol = "app_semver";
pub const VersionFn = *const fn (out: *SemVer) callconv(.c) void;

/// Exported by the DLL: the contract it was built for.
pub const contract_symbol = "app_contract";
pub const ContractFn = *const fn () callconv(.c) u16;

/// Exported by the DLL: runs the app until its window closes; returns the exit code.
pub const run_symbol = "app_run";
pub const RunFn = *const fn (host: *const Host) callconv(.c) i32;

/// `app_run` returns this when the pak can't be read; the app never touched the window.
pub const exit_bad_pak: i32 = 20;
/// `app_run` returns this when the `Host` it gets is not the one it was built for; the app never
/// touched the window.
pub const exit_bad_host: i32 = 21;

/// What the launcher hands to the app.
pub const Host = extern struct {
    /// `@sizeOf(Host)` as the exe built it.
    size: u32 = @sizeOf(Host),
    contract: u16 = contract,
    launcher_version: SemVer,
    app_version: SemVer,
    pak_version: SemVer,
    /// Full path of the .pak file, UTF-16 with a terminating zero.
    pak_path: [*:0]const u16,
    /// The launcher's window (an HWND), on screen with the first frame. The app takes it over and
    /// draws into it: the user sees one window from the first frame to the app. It belongs to the
    /// thread that calls `app_run`. Null when the launcher could not open one.
    window: ?*anyopaque,
    /// Called once, on the app's render thread, right before the app's first frame reaches
    /// `window`: the launcher stops drawing its spinner there.
    release_window: ?*const fn () callconv(.c) void,
};
