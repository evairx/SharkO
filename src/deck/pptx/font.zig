const std = @import("std");

pub const Info = struct {
    family: []const u8 = "",
    bold: bool = false,
    italic: bool = false,
    fs_type: u16 = 0,
    panose: [10]u8 = [_]u8{0} ** 10,
    charset: u8 = 1,
    pitch_family: u8 = 0,
};

pub fn info(ttf: []const u8, family_buf: []u8) ?Info {
    _ = ttf;
    _ = family_buf;
    return null;
}

pub fn embeddable(fs_type: u16) bool {
    _ = fs_type;
    return false;
}

pub fn eotFromTtf(a: std.mem.Allocator, ttf: []const u8) !?[]u8 {
    _ = a;
    _ = ttf;
    return null;
}

pub fn officeHasFont(family: []const u8) bool {
    _ = family;
    return true;
}
