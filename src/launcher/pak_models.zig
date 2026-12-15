//! `@import("models")` for launcher builds: the same `Packed` and `find` as the file glbpack
//! generates for a plain build, but the models come from the app's .pak file, which the DLL entry
//! (app_dll.zig) reads before the app starts.
const std = @import("std");
pub const pak = @import("pak.zig");

pub const Packed = struct {
    /// Raw deflate stream of the .glb.
    data: []const u8,
    /// Size of the .glb once inflated.
    size: usize,
};

/// The whole .pak file, owned by app_dll.zig for the life of the process.
var bytes: []const u8 = &.{};

/// Makes the models of `pak_bytes` (a whole .pak file, already checked) available to `find`.
pub fn install(pak_bytes: []const u8) void {
    bytes = pak_bytes;
}

/// The packed model called `name` (its file name without `.glb`), or null.
pub fn find(name: []const u8) ?Packed {
    var it = pak.Iterator.init(bytes) catch return null;
    while (it.next() catch return null) |e| {
        if (std.mem.eql(u8, e.name, name)) return .{ .data = e.data, .size = e.raw_len };
    }
    return null;
}
