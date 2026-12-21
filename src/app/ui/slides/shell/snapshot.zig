const std = @import("std");
const motor = @import("motor");
const pptx = motor.deck.pptx;
const offscreen = @import("offscreen.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

/// The widest screenshot: one pixel per slide unit on a standard slide.
pub const max_px: f32 = 1280;

/// The screenshot's size in pixels: the slide's own units, at most
/// `max_px` wide, keeping the slide's shape.
pub fn size(canvas_w: f32, canvas_h: f32) [2]i32 {
    const cw = @max(canvas_w, 1);
    const scale = @min(1, max_px / cw);
    const w: i32 = @max(1, @as(i32, @intFromFloat(@round(cw * scale))));
    const h: i32 = @max(1, @as(i32, @intFromFloat(@round(@max(canvas_h, 1) * scale))));
    return .{ w, h };
}

/// A PNG of slide `index` drawn exactly as the editor draws it, without the
/// selection or any editing marks (the same path as the PDF export). The
/// caller frees it with `a`.
pub fn png(a: std.mem.Allocator, s: *SlidesState, index: usize) ![]u8 {
    if (index >= s.doc.slides.items.len) return error.NoSlide;
    const px_size = size(s.doc.canvas_w, s.doc.canvas_h);
    var canvas: offscreen.Canvas = undefined;
    try canvas.init(a, s, px_size[0], px_size[1]);
    defer canvas.deinit();
    canvas.draw(index);
    const rgba = try a.alloc(u8, canvas.px.len * 4);
    defer a.free(rgba);
    toRgba(canvas.px, rgba);
    return pptx.raster.encodePng(a, rgba, @intCast(px_size[0]), @intCast(px_size[1]));
}

/// Packed ARGB pixels to opaque RGBA bytes.
pub fn toRgba(px: []const u32, rgba: []u8) void {
    for (px, 0..) |c, i| {
        rgba[i * 4] = @truncate(c >> 16);
        rgba[i * 4 + 1] = @truncate(c >> 8);
        rgba[i * 4 + 2] = @truncate(c);
        rgba[i * 4 + 3] = 0xFF;
    }
}

test "a screenshot is one pixel per unit, at most 1280 wide" {
    try std.testing.expectEqual([2]i32{ 1280, 720 }, size(1280, 720));
    try std.testing.expectEqual([2]i32{ 1024, 768 }, size(1024, 768));
    try std.testing.expectEqual([2]i32{ 1280, 720 }, size(1920, 1080));
}

test "pixels turn into opaque rgba" {
    const px = [_]u32{ 0xFF112233, 0x80AABBCC };
    var rgba: [8]u8 = undefined;
    toRgba(&px, &rgba);
    try std.testing.expectEqualSlices(u8, &.{ 0x11, 0x22, 0x33, 0xFF, 0xAA, 0xBB, 0xCC, 0xFF }, &rgba);
}
