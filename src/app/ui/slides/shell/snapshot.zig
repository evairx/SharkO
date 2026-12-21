const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const raster = motor.raster;
const pptx = motor.deck.pptx;
const paint = @import("../paint.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

/// The widest screenshot: one pixel per slide unit on a standard slide.
pub const max_px: f32 = 1280;
const max_passes: usize = 12;
const white = gpu.Color{ .r = 1, .g = 1, .b = 1, .a = 1 };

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
    const main_ts = s.ts orelse return error.NoFonts;
    if (index >= s.doc.slides.items.len) return error.NoSlide;
    var ts = ui.Typesetter.init(a, main_ts.faces[0] orelse main_ts.font);
    defer ts.deinit();
    if (main_ts.faces[1]) |f| ts.setFace(.bold, f);
    if (main_ts.faces[2]) |f| ts.setFace(.black, f);

    const px_size = size(s.doc.canvas_w, s.doc.canvas_h);
    const pw = px_size[0];
    const ph = px_size[1];
    const count: usize = @intCast(pw * ph);
    const px = try a.alloc(u32, count);
    defer a.free(px);
    var rr = gpu.Renderer.init(a);
    defer rr.deinit();
    var rs = raster.Raster.init(a);
    defer rs.deinit();
    rs.setTarget(px, pw, ph, pw);
    var painter: paint.PaintState = .{};
    try painter.init(a);
    const saved = s.painter;
    s.painter = painter;
    defer {
        painter = s.painter;
        s.painter = saved;
        s.ts = main_ts;
        painter.deinit();
    }

    const fw: f32 = @floatFromInt(pw);
    const fh: f32 = @floatFromInt(ph);
    const full = [_]raster.irect{.{ .x0 = 0, .y0 = 0, .x1 = pw, .y1 = ph }};
    var pass: usize = 0;
    while (true) : (pass += 1) {
        s.painter.tick(&rr);
        rr.begin(pw, ph, 1);
        rr.clearColor(white);
        paint.thumbnail(&rr, &ts, s, index, 0, 0, fw, fh, 1, .{ .x0 = 0, .y0 = 0, .x1 = fw, .y1 = fh });
        rr.flush();
        if (!rr.want_redraw or pass + 1 >= max_passes) break;
    }
    @memset(px, 0xFFFFFFFF);
    rs.imgs = rr.imgs.items;
    rs.frame(white, rr.verts.items, rr.ops.items, rr.stage.items, &full);
    rs.imgs = &.{};
    const rgba = try a.alloc(u8, count * 4);
    defer a.free(rgba);
    toRgba(px, rgba);
    return pptx.raster.encodePng(a, rgba, @intCast(pw), @intCast(ph));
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
