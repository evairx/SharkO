//! The app's asset file (`<app>.pak`): the 3D models (with the textures inside them) that the
//! DLL loads, kept out of the DLL so each can be replaced on its own. Written at build time by
//! src/tools/glbpack.zig (`--pak`); the launcher exe reads its header to check the contract and
//! the DLL reads the whole file (src/launcher/pak_models.zig).
//!
//! Layout, little endian:
//!   header (24 bytes): "APAK", u16 format, u16 contract (abi.zig), u16 major, u16 minor, u32 patch,
//!                      u32 count, u32 0
//!   count entries:     u16 name_len, name, u32 offset, u32 packed_len, u32 raw_len
//!   data:              each entry's raw deflate stream at its offset from the file start
const std = @import("std");
pub const abi = @import("abi.zig");

pub const magic = "APAK";
/// Layout of the file itself. A reader refuses any other.
pub const format: u16 = 2;
pub const header_len = 24;

pub const Version = struct {
    major: u16,
    minor: u16,
    patch: u32,
};

pub const Header = struct {
    /// The launcher contract the pak was built for (abi.contract).
    contract: u16,
    version: Version,
    count: u32,
};

pub const Entry = struct {
    name: []const u8,
    /// Raw deflate stream, inside the file's bytes.
    data: []const u8,
    /// Size once inflated.
    raw_len: u32,
};

pub const Error = error{ NotAPak, WrongFormat, Truncated };

pub fn readHeader(bytes: []const u8) Error!Header {
    if (bytes.len < header_len) return error.Truncated;
    if (!std.mem.eql(u8, bytes[0..4], magic)) return error.NotAPak;
    if (std.mem.readInt(u16, bytes[4..6], .little) != format) return error.WrongFormat;
    return .{
        .contract = std.mem.readInt(u16, bytes[6..8], .little),
        .version = .{
            .major = std.mem.readInt(u16, bytes[8..10], .little),
            .minor = std.mem.readInt(u16, bytes[10..12], .little),
            .patch = std.mem.readInt(u32, bytes[12..16], .little),
        },
        .count = std.mem.readInt(u32, bytes[16..20], .little),
    };
}

/// Walks the entries of a whole pak file.
pub const Iterator = struct {
    bytes: []const u8,
    left: u32,
    at: usize = header_len,

    pub fn init(bytes: []const u8) Error!Iterator {
        const h = try readHeader(bytes);
        return .{ .bytes = bytes, .left = h.count };
    }

    pub fn next(it: *Iterator) Error!?Entry {
        if (it.left == 0) return null;
        it.left -= 1;
        const b = it.bytes;
        if (it.at + 2 > b.len) return error.Truncated;
        const name_len = std.mem.readInt(u16, b[it.at..][0..2], .little);
        it.at += 2;
        if (it.at + name_len + 12 > b.len) return error.Truncated;
        const name = b[it.at..][0..name_len];
        it.at += name_len;
        const offset = std.mem.readInt(u32, b[it.at..][0..4], .little);
        const packed_len = std.mem.readInt(u32, b[it.at + 4 ..][0..4], .little);
        const raw_len = std.mem.readInt(u32, b[it.at + 8 ..][0..4], .little);
        it.at += 12;
        if (@as(u64, offset) + packed_len > b.len) return error.Truncated;
        return .{ .name = name, .data = b[offset..][0..packed_len], .raw_len = raw_len };
    }
};

pub const Packed = struct {
    name: []const u8,
    data: []const u8,
    raw_len: u32,
};

/// Builds a pak file from already-deflated entries.
pub fn write(a: std.mem.Allocator, version: Version, entries: []const Packed) ![]u8 {
    var out = std.ArrayList(u8).init(a);
    errdefer out.deinit();
    const ow = out.writer();
    try ow.writeAll(magic);
    try ow.writeInt(u16, format, .little);
    try ow.writeInt(u16, abi.contract, .little);
    try ow.writeInt(u16, version.major, .little);
    try ow.writeInt(u16, version.minor, .little);
    try ow.writeInt(u32, version.patch, .little);
    try ow.writeInt(u32, @intCast(entries.len), .little);
    try ow.writeInt(u32, 0, .little);

    var table_len: usize = 0;
    for (entries) |e| table_len += 2 + e.name.len + 12;
    var offset: usize = header_len + table_len;
    for (entries) |e| {
        try ow.writeInt(u16, @intCast(e.name.len), .little);
        try ow.writeAll(e.name);
        try ow.writeInt(u32, @intCast(offset), .little);
        try ow.writeInt(u32, @intCast(e.data.len), .little);
        try ow.writeInt(u32, e.raw_len, .little);
        offset += e.data.len;
    }
    for (entries) |e| try ow.writeAll(e.data);
    return out.toOwnedSlice();
}

test "a written pak reads back" {
    const a = std.testing.allocator;
    const bytes = try write(a, .{ .major = 1, .minor = 2, .patch = 30 }, &.{
        .{ .name = "shark-cute", .data = "abc", .raw_len = 10 },
        .{ .name = "x", .data = "", .raw_len = 0 },
    });
    defer a.free(bytes);
    const h = try readHeader(bytes);
    try std.testing.expectEqual(abi.contract, h.contract);
    try std.testing.expectEqual(@as(u16, 1), h.version.major);
    try std.testing.expectEqual(@as(u32, 30), h.version.patch);
    var it = try Iterator.init(bytes);
    const e1 = (try it.next()).?;
    try std.testing.expectEqualStrings("shark-cute", e1.name);
    try std.testing.expectEqualStrings("abc", e1.data);
    try std.testing.expectEqual(@as(u32, 10), e1.raw_len);
    const e2 = (try it.next()).?;
    try std.testing.expectEqualStrings("x", e2.name);
    try std.testing.expect((try it.next()) == null);
    try std.testing.expectError(error.NotAPak, readHeader("BPAK" ++ "\x00" ** 20));
}
