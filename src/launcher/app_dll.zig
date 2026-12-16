//! Root of the app DLL. The app itself (`@import("app")`, its `ui.zig` or `main.zig`) is
//! unchanged: this file exports the entry points the launcher looks up, reads the app's .pak
//! (its models) and runs the app's `main`, which takes over the launcher's window and draws the
//! app in it.
const std = @import("std");
const app = @import("app");
const motor = @import("motor");
const models = @import("models");
/// abi.zig through the models module, which reaches it through pak.zig: one file, one module.
const abi = models.pak.abi;
const build = @import("launcher_options");
const w = motor.win32;

/// The app's own panic handler and std options apply in the DLL as they do in a plain exe.
pub const panic = if (@hasDecl(app, "panic")) app.panic else std.debug.FullPanic(std.debug.defaultPanic);
pub const std_options: std.Options = if (@hasDecl(app, "std_options")) app.std_options else .{};

const version = abi.parse(build.version);

comptime {
    sameLayout(abi.SeaShark, motor.shark_outline.Snapshot);
}

/// The exe and the app each declare the snapshot of a shark; they must agree byte for byte.
fn sameLayout(comptime A: type, comptime B: type) void {
    if (@sizeOf(A) != @sizeOf(B)) @compileError("SeaShark and Snapshot differ in size");
    for (@typeInfo(A).@"struct".fields) |f| {
        if (@offsetOf(A, f.name) != @offsetOf(B, f.name) or @sizeOf(f.type) != @sizeOf(@FieldType(B, f.name)))
            @compileError("SeaShark and Snapshot differ at " ++ f.name);
    }
}

fn appSemver(out: *abi.SemVer) callconv(.c) void {
    out.* = version;
}

/// The DLL decides whether it runs on this exe and this pak; the exe only reports what it says.
fn appRun(host: *const abi.Host) callconv(.c) i32 {
    motor.devtrace.mark("app_run: el core arranca.", .{});
    // build.host_contract is abi.host_contract unless a test build raised the exe's.
    if (host.host_contract < abi.min_host_contract or host.host_contract > build.host_contract or
        host.size < abi.Host.v1_size) return abi.exit_bad_host;
    // A host that hands an engine must hand one this DLL can use: an older engine means the new
    // one is waiting in update\ for a restart. Exes before host contract 2 hand none, and the
    // app doesn't need one yet.
    if (host.hasEngine()) {
        if (host.engine) |e| {
            if (e.contract < build.min_engine_contract) return abi.exit_needs_restart;
        }
    }
    const pak_bytes = readWhole(host.pak_path) catch return abi.exit_bad_pak;
    if (!pakFits(pak_bytes)) {
        w.heap_allocator.free(pak_bytes);
        return abi.exit_bad_pak;
    }
    models.install(pak_bytes);
    motor.devtrace.mark("assets.pak leído y comprobado ({d} KB).", .{pak_bytes.len / 1024});

    // From here on the app owns the launcher's window.
    motor.window.from_launcher = host.window != null;
    motor.window.app_version = "v" ++ build.version;
    motor.window.launcher = .{
        .hwnd = @ptrCast(host.window),
        .release = host.release_window,
        .sea_sharks = if (host.hasSeaSharks()) @ptrCast(host.sea_sharks) else null,
    };
    const ret = @typeInfo(@TypeOf(app.main)).@"fn".return_type.?;
    if (@typeInfo(ret) == .error_union) {
        app.main() catch return 1;
    } else {
        app.main();
    }
    return 0;
}

/// A pak this DLL can run with: its own pak contract, the same version as the DLL (the two are
/// built together), and every entry inside the file. Anything else stays with the launcher on
/// "Actualizando" instead of starting the app with models it can't load.
fn pakFits(bytes: []const u8) bool {
    const header = models.pak.readHeader(bytes) catch return false;
    if (header.contract != abi.pak_contract) return false;
    const v = header.version;
    if (v.major != version.major or v.minor != version.minor or v.patch != version.patch) return false;
    var it = models.pak.Iterator.init(bytes) catch return false;
    while (it.next() catch return false) |_| {}
    return true;
}

/// Reads a whole file into memory that stays for the life of the process: the models point into it.
fn readWhole(path: [*:0]const u16) ![]const u8 {
    const raw = w.CreateFileW(path, w.GENERIC_READ, w.FILE_SHARE_READ, null, w.OPEN_EXISTING, 0, null);
    if (raw == w.INVALID_HANDLE_VALUE) return error.CantOpen;
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    defer _ = w.CloseHandle(h);
    var size: w.LARGE_INTEGER = undefined;
    if (w.GetFileSizeEx(h, &size) == 0 or size.QuadPart <= 0 or size.QuadPart > 1 << 30) return error.BadSize;
    const len: usize = @intCast(size.QuadPart);
    const buf = try w.heap_allocator.alloc(u8, len);
    errdefer w.heap_allocator.free(buf);
    var off: usize = 0;
    while (off < len) {
        var got: u32 = 0;
        const want: u32 = @intCast(@min(len - off, 1 << 20));
        if (w.ReadFile(h, buf.ptr + off, want, &got, null) == 0 or got == 0) return error.CantRead;
        off += got;
    }
    return buf;
}

comptime {
    @export(&appSemver, .{ .name = abi.version_symbol });
    @export(&appRun, .{ .name = abi.run_symbol });
}
