const std = @import("std");

pub const Mime = enum { png, jpeg, gif, bmp, unknown };

pub fn mimeOf(bytes: []const u8) Mime {
    _ = bytes;
    return .unknown;
}

pub fn mimeText(m: Mime) []const u8 {
    return switch (m) {
        .png => "image/png",
        .jpeg => "image/jpeg",
        .gif => "image/gif",
        .bmp => "image/bmp",
        .unknown => "application/octet-stream",
    };
}

pub fn extOf(m: Mime) []const u8 {
    return switch (m) {
        .png => "png",
        .jpeg => "jpeg",
        .gif => "gif",
        .bmp => "bmp",
        .unknown => "bin",
    };
}

pub fn imageSize(bytes: []const u8) ?[2]u32 {
    _ = bytes;
    return null;
}

pub fn encodePng(a: std.mem.Allocator, rgba: []const u8, w: u32, h: u32) ![]u8 {
    _ = a;
    _ = rgba;
    _ = w;
    _ = h;
    return error.Unsupported;
}

pub fn svgToPng(a: std.mem.Allocator, source: []const u8, color: u32, w: u32, h: u32) ![]u8 {
    _ = a;
    _ = source;
    _ = color;
    _ = w;
    _ = h;
    return error.Unsupported;
}
