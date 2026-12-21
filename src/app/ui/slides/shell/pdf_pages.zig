const std = @import("std");
const motor = @import("motor");
const pdf = motor.deck.pdf;
const offscreen = @import("offscreen.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

pub const page_px: i32 = 1920;
pub const page_w_pt: f32 = 960;

pub fn pageSize(canvas_w: f32, canvas_h: f32) [2]i32 {
    const h: f32 = @round(@as(f32, @floatFromInt(page_px)) * canvas_h / @max(canvas_w, 1));
    return .{ page_px, @max(1, @as(i32, @intFromFloat(h))) };
}

pub fn render(ar: std.mem.Allocator, a: std.mem.Allocator, s: *SlidesState) ![]pdf.Page {
    const n = s.doc.slides.items.len;
    if (n == 0) return error.Empty;
    const size = pageSize(s.doc.canvas_w, s.doc.canvas_h);
    var canvas: offscreen.Canvas = undefined;
    try canvas.init(a, s, size[0], size[1]);
    defer canvas.deinit();

    const fw: f32 = @floatFromInt(size[0]);
    const fh: f32 = @floatFromInt(size[1]);
    const pages = try ar.alloc(pdf.Page, n);
    for (pages, 0..) |*page, i| {
        canvas.draw(i);
        const rgb = try ar.alloc(u8, canvas.px.len * 3);
        toRgb(canvas.px, rgb);
        page.* = .{
            .w_pt = page_w_pt,
            .h_pt = @round(page_w_pt * fh / fw * 100) / 100,
            .px_w = @intCast(size[0]),
            .px_h = @intCast(size[1]),
            .rgb = rgb,
        };
    }
    return pages;
}

pub fn toRgb(px: []const u32, rgb: []u8) void {
    for (px, 0..) |c, i| {
        rgb[i * 3] = @truncate(c >> 16);
        rgb[i * 3 + 1] = @truncate(c >> 8);
        rgb[i * 3 + 2] = @truncate(c);
    }
}

test "pages keep the slide's shape at 1920 px wide" {
    try std.testing.expectEqual([2]i32{ 1920, 1080 }, pageSize(1280, 720));
    try std.testing.expectEqual([2]i32{ 1920, 1440 }, pageSize(1024, 768));
}

test "pixels turn into packed rgb" {
    const px = [_]u32{ 0xFF112233, 0xFFAABBCC };
    var rgb: [6]u8 = undefined;
    toRgb(&px, &rgb);
    try std.testing.expectEqualSlices(u8, &.{ 0x11, 0x22, 0x33, 0xAA, 0xBB, 0xCC }, &rgb);
}
