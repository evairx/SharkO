const std = @import("std");
pub const pak = @import("pak.zig");

pub const Packed = struct {
    data: []const u8,
    size: usize,
};

var bytes: []const u8 = &.{};
var owner: ?std.mem.Allocator = null;

pub fn install(pak_bytes: []const u8, allocator: std.mem.Allocator) void {
    bytes = pak_bytes;
    owner = allocator;
}

pub fn release() usize {
    const a = owner orelse return 0;
    const len = bytes.len;
    a.free(bytes);
    bytes = &.{};
    owner = null;
    return len;
}

pub fn find(name: []const u8) ?Packed {
    var it = pak.Iterator.init(bytes) catch return null;
    while (it.next() catch return null) |e| {
        if (std.mem.eql(u8, e.name, name)) return .{ .data = e.data, .size = e.raw_len };
    }
    return null;
}
