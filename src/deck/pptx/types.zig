const std = @import("std");

pub const Error = error{ OutOfMemory, Empty, WriteFailed, PathTooLong };

pub const Assets = struct {
    ctx: ?*anyopaque = null,
    get: *const fn (ctx: ?*anyopaque, name: []const u8) ?[]const u8,
};

pub const FontFiles = struct {
    ctx: ?*anyopaque = null,
    get: *const fn (ctx: ?*anyopaque, family: []const u8, bold: bool, italic: bool) ?[]const u8,
};

pub const Options = struct {
    assets: ?Assets = null,
    fonts: ?FontFiles = null,
    embed_fonts: bool = true,
    compress: bool = true,
    now_unix_s: i64 = 0,
};

pub const Alloc = std.mem.Allocator;
