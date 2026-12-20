//! The menu's icons: a sample of each module shape and each eye part, in
//! `currentColor`, drawn with the same code as the QR itself.

const std = @import("std");
const style = @import("style.zig");
const encode = @import("encode.zig");
const Matrix = encode.Matrix;
const Out = style.Out;
const Config = style.Config;
const Body = style.Body;
const Frame = style.Frame;
const Ball = style.Ball;
const body = style.body;
const drawFrame = style.drawFrame;
const drawBall = style.drawBall;

const icon_head = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"";

const icon_rows = [5]u5{ 0b11011, 0b10110, 0b01101, 0b11011, 0b10111 };

/// A small sample of `b` (5 by 5 modules) in `currentColor`, for the menu.
pub fn iconBody(a: std.mem.Allocator, b: Body) ![]u8 {
    var m: Matrix = .{ .size = 5 };
    for (0..5) |y| for (0..5) |x| {
        m.dark[y][x] = ((icon_rows[y] >> @intCast(4 - x)) & 1) != 0;
    };
    var o = Out.init(a);
    errdefer o.deinit();
    const cfg: Config = .{ .body = b };
    try o.appendSlice(icon_head ++ "-0.4 -0.4 5.8 5.8\"><path fill=\"currentColor\" d=\"");
    try body(&o, .{ .m = &m, .with_eyes = true }, &cfg, 0, 0);
    try o.appendSlice("\"/></svg>");
    return o.toOwnedSlice();
}

/// The eye frame alone, in `currentColor`.
pub fn iconFrame(a: std.mem.Allocator, f: Frame) ![]u8 {
    var o = Out.init(a);
    errdefer o.deinit();
    try o.appendSlice(icon_head ++ "-0.4 -0.4 7.8 7.8\"><path fill-rule=\"evenodd\" fill=\"currentColor\" d=\"");
    try drawFrame(.{ .o = &o }, f, 0, 0);
    try o.appendSlice("\"/></svg>");
    return o.toOwnedSlice();
}

/// The eye's center alone, in `currentColor`.
pub fn iconBall(a: std.mem.Allocator, b: Ball) ![]u8 {
    var o = Out.init(a);
    errdefer o.deinit();
    try o.appendSlice(icon_head ++ "1.5 1.5 4 4\"><path fill=\"currentColor\" d=\"");
    try drawBall(.{ .o = &o }, b, 0, 0);
    try o.appendSlice("\"/></svg>");
    return o.toOwnedSlice();
}

test "the menu's icons are SVGs" {
    const a = std.testing.allocator;
    inline for (std.meta.fields(Body)) |f| {
        const s = try iconBody(a, @enumFromInt(f.value));
        defer a.free(s);
        try std.testing.expect(std.mem.endsWith(u8, s, "</svg>"));
    }
    const fr = try iconFrame(a, .drop);
    defer a.free(fr);
    const bl = try iconBall(a, .star);
    defer a.free(bl);
}
