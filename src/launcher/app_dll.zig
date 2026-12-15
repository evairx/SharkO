//! Root of the app DLL. The app itself (`@import("app")`, its `ui.zig` or `main.zig`) is
//! unchanged: this file exports the entry points the launcher looks up and runs its `main`.
const std = @import("std");
const app = @import("app");
const abi = @import("abi.zig");
const build = @import("launcher_options");

/// The app's own panic handler and std options apply in the DLL as they do in a plain exe.
pub const panic = if (@hasDecl(app, "panic")) app.panic else std.debug.FullPanic(std.debug.defaultPanic);
pub const std_options: std.Options = if (@hasDecl(app, "std_options")) app.std_options else .{};

fn appAbi() callconv(.c) u32 {
    return abi.version;
}

fn appVersion() callconv(.c) u32 {
    return build.version;
}

fn appRun(host: *const abi.Host) callconv(.c) i32 {
    if (host.abi != abi.version) return 2;
    const ret = @typeInfo(@TypeOf(app.main)).@"fn".return_type.?;
    if (@typeInfo(ret) == .error_union) {
        app.main() catch return 1;
    } else {
        app.main();
    }
    return 0;
}

comptime {
    @export(&appAbi, .{ .name = abi.abi_symbol });
    @export(&appVersion, .{ .name = abi.version_symbol });
    @export(&appRun, .{ .name = abi.run_symbol });
}
