const std = @import("std");
const model = @import("model.zig");
pub const font = @import("pptx/font.zig");
pub const raster = @import("pptx/raster.zig");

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
    now_unix_s: i64 = 0,
};

pub fn compile(a: std.mem.Allocator, deck: *const model.Deck, opts: Options) Error![]u8 {
    _ = a;
    _ = deck;
    _ = opts;
    return error.Empty;
}

pub fn writeFile(a: std.mem.Allocator, deck: *const model.Deck, opts: Options, path_utf8: []const u8) Error!void {
    const bytes = try compile(a, deck, opts);
    defer a.free(bytes);
    _ = path_utf8;
    return error.WriteFailed;
}
