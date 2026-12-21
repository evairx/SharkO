const std = @import("std");
const cutout = @import("picture_cutout.zig");

const Image = cutout.Image;

/// The backdrop an effect layer was painted on: black for light effects
/// (particles, glows, light rays), white for dark ones (ink, smoke, shadows).
pub const Backdrop = enum { black, white };

/// How close to the backdrop (0 to 255) a color still counts as backdrop:
/// that much is taken off every pixel, which clears the compression noise of
/// a JPEG without dimming the effect.
pub const noise_floor: u8 = 10;

/// How far from pure black or pure white the border may be, on average, for
/// the picture to count as painted on that backdrop.
const backdrop_reach: u32 = 48;

/// The backdrop of an effect layer, read from its border, or null when the
/// border is neither near black nor near white.
pub fn backdropOf(img: Image) ?Backdrop {
    if (img.w < 2 or img.h < 2) return null;
    var sum: u64 = 0;
    var n: u64 = 0;
    for (0..img.h) |y| {
        for (0..img.w) |x| {
            if (y != 0 and y != img.h - 1 and x != 0 and x != img.w - 1) continue;
            const p = img.rgba[(y * img.w + x) * 4 ..][0..3];
            sum += (@as(u32, p[0]) + p[1] + p[2]) / 3;
            n += 1;
        }
    }
    const mean = sum / n;
    if (mean <= backdrop_reach) return .black;
    if (mean >= 255 - backdrop_reach) return .white;
    return null;
}

/// Turns an effect painted on a flat black or white backdrop into a
/// transparent layer, in place: each pixel keeps the least opacity that,
/// laid over the backdrop, gives back its color (unmultiplying), so soft
/// glows, haze and particles keep every shade of their fade instead of a
/// hard cut. The picture keeps its size. Returns the backdrop, or null when
/// the picture is not on black or white (then it is unchanged).
pub fn effect(img: Image) ?Backdrop {
    const back = backdropOf(img) orelse return null;
    const key: f32 = if (back == .black) 0 else 255;
    var i: usize = 0;
    while (i + 3 < img.rgba.len) : (i += 4) {
        const px = img.rgba[i..][0..4];
        var reach: u8 = 0;
        for (px[0..3]) |c| reach = @max(reach, if (back == .black) c else 255 - c);
        if (reach <= noise_floor) {
            @memset(px, 0);
            continue;
        }
        const t = @as(f32, @floatFromInt(reach)) / 255;
        for (0..3) |c| {
            const mixed = @as(f32, @floatFromInt(px[c]));
            px[c] = @intFromFloat(std.math.clamp(@round(key + (mixed - key) / t), 0, 255));
        }
        const kept = @as(f32, @floatFromInt(reach - noise_floor)) / @as(f32, @floatFromInt(255 - noise_floor));
        px[3] = @intFromFloat(@round(kept * @as(f32, @floatFromInt(px[3]))));
    }
    return back;
}

fn testImage(a: std.mem.Allocator, w: u32, h: u32, c: [4]u8) !Image {
    const img = Image{ .w = w, .h = h, .rgba = try a.alloc(u8, @as(usize, w) * h * 4) };
    var i: usize = 0;
    while (i < img.rgba.len) : (i += 4) @memcpy(img.rgba[i..][0..4], &c);
    return img;
}

fn put(img: Image, x: usize, y: usize, c: [4]u8) void {
    @memcpy(img.rgba[(y * img.w + x) * 4 ..][0..4], &c);
}

fn at(img: Image, x: usize, y: usize) [4]u8 {
    return img.rgba[(y * img.w + x) * 4 ..][0..4].*;
}

test "light particles on black keep their glow and lose the black" {
    const a = std.testing.allocator;
    const img = try testImage(a, 16, 9, .{ 3, 2, 4, 255 });
    defer a.free(img.rgba);
    put(img, 5, 4, .{ 255, 230, 160, 255 });
    put(img, 6, 4, .{ 128, 115, 80, 255 });
    put(img, 7, 4, .{ 32, 29, 20, 255 });
    try std.testing.expectEqual(Backdrop.black, effect(img).?);
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 0 }, at(img, 0, 0));
    try std.testing.expectEqual([4]u8{ 255, 230, 160, 255 }, at(img, 5, 4));
    const half = at(img, 6, 4);
    try std.testing.expect(half[3] > 115 and half[3] < 130);
    try std.testing.expect(half[0] == 255 and half[1] > 225 and half[2] > 155);
    const faint = at(img, 7, 4);
    try std.testing.expect(faint[3] > 15 and faint[3] < 30);
    try std.testing.expectEqual(@as(u8, 255), faint[0]);
}

test "dark ink on white keeps its shade and loses the white" {
    const a = std.testing.allocator;
    const img = try testImage(a, 16, 9, .{ 252, 254, 253, 255 });
    defer a.free(img.rgba);
    put(img, 8, 4, .{ 20, 40, 60, 255 });
    put(img, 9, 4, .{ 138, 148, 158, 255 });
    try std.testing.expectEqual(Backdrop.white, effect(img).?);
    try std.testing.expectEqual(@as(u8, 0), at(img, 0, 8)[3]);
    const ink = at(img, 8, 4);
    try std.testing.expect(ink[3] > 225 and ink[3] < 240);
    try std.testing.expect(ink[0] == 0 and ink[1] > 15 and ink[1] < 28 and ink[2] > 38 and ink[2] < 50);
    const half = at(img, 9, 4);
    try std.testing.expect(half[3] > 100 and half[3] < 120);
    try std.testing.expect(half[0] < 8 and half[2] > 35 and half[2] < 55);
}

test "a picture on a mid-tone backdrop is not an effect and stays as it is" {
    const a = std.testing.allocator;
    const img = try testImage(a, 8, 8, .{ 40, 90, 160, 255 });
    defer a.free(img.rgba);
    const before = try a.dupe(u8, img.rgba);
    defer a.free(before);
    try std.testing.expect(effect(img) == null);
    try std.testing.expectEqualSlices(u8, before, img.rgba);
}
