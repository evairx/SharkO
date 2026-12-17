const std = @import("std");
const w = @import("../win32.zig");
const devtrace = @import("../devtrace.zig");
const d3d11 = @import("../d3d11_backend.zig");

pub const Prewarmed = union(enum) {
    ready: d3d11.Backend,
    failed: []const u8,
};

var thread: ?std.Thread = null;
var result: Prewarmed = .{ .failed = "" };

pub fn start() void {
    if (thread != null) return;
    devtrace.mark("DX11 empieza a prepararse ya, en paralelo con la carga del core.", .{});
    thread = std.Thread.spawn(.{}, run, .{}) catch null;
}

fn run() void {
    result = if (d3d11.Backend.initDevice(w.heap_allocator)) |backend|
        .{ .ready = backend }
    else |err|
        .{ .failed = @errorName(err) };
}

pub fn take() ?Prewarmed {
    const t = thread orelse return null;
    t.join();
    thread = null;
    return result;
}
