const std = @import("std");
const build_options = @import("build_options");
const w = @import("../win32.zig");
const devtrace = @import("../devtrace.zig");

const grace_ms: u32 = 1500;
const detach_wait_ms: u32 = 300;

var started = std.atomic.Value(bool).init(false);
var ending = std.atomic.Value(bool).init(false);
var exit_code: u32 = 0;

pub fn closing() bool {
    return started.load(.acquire);
}

pub fn begin(source: []const u8) void {
    if (started.swap(true, .acq_rel)) return;
    devtrace.mark("ventana cerrada ({s}): cierro la app.", .{source});
    const t = w.CreateThread(null, 64 * 1024, watchdog, null, 0, null) orelse {
        now(0, "no pude crear el hilo de cierre");
    };
    _ = w.CloseHandle(t);
}

fn watchdog(_: ?*anyopaque) callconv(.winapi) u32 {
    w.Sleep(grace_ms);
    now(0, "ERROR: la app seguía abierta 1.5 s después de cerrar la ventana");
}

pub fn now(code: u32, why: []const u8) noreturn {
    if (ending.swap(true, .acq_rel)) {
        while (true) w.Sleep(1000);
    }
    exit_code = code;
    devtrace.mark("{s}: termino el proceso y suelto la consola.", .{why});
    if (build_options.devtools) {
        devtrace.console.flush(150);
        if (w.CreateThread(null, 64 * 1024, detach, null, 0, null)) |t| {
            _ = w.WaitForSingleObject(t, detach_wait_ms);
            _ = w.CloseHandle(t);
        }
    }
    _ = w.TerminateProcess(w.GetCurrentProcess(), exit_code);
    w.ExitProcess(exit_code);
}

fn detach(_: ?*anyopaque) callconv(.winapi) u32 {
    _ = w.FreeConsole();
    return 0;
}
