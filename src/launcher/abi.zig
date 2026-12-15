//! Contract between the launcher exe and the app DLL it loads. Both sides are built from this
//! file. A change that breaks it raises `version`: a launcher only runs DLLs built with its own
//! `version`, so such a change needs a new exe.
pub const version: u32 = 1;

/// Exported by the DLL: the `version` above, as the DLL was built with it.
pub const abi_symbol = "app_abi";
pub const AbiFn = *const fn () callconv(.c) u32;

/// Exported by the DLL: its build number (the CI run number; 0 for a local build).
pub const version_symbol = "app_version";
pub const VersionFn = *const fn () callconv(.c) u32;

/// Exported by the DLL: runs the app until its window closes; returns the exit code.
pub const run_symbol = "app_run";
pub const RunFn = *const fn (host: *const Host) callconv(.c) i32;

/// What the launcher hands to the app.
pub const Host = extern struct {
    abi: u32 = version,
    /// Build number of the DLL being run.
    app_version: u32,
    /// Build number of the launcher exe (and of the DLL it carries).
    launcher_version: u32,
};
