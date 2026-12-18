const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const raster = motor.raster;
const pdf = motor.deck.pdf;
const paint = @import("../paint.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

pub const page_px: i32 = 1920;
pub const page_w_pt: f32 = 960;
const max_passes: usize = 12;
const white = gpu.Color{ .r = 1, .g = 1, .b = 1, .a = 1 };

pub fn pageSize(canvas_w: f32, canvas_h: f32) [2]i32 {
    const h: f32 = @round(@as(f32, @floatFromInt(page_px)) * canvas_h / @max(canvas_w, 1));
    return .{ page_px, @max(1, @as(i32, @intFromFloat(h))) };
}

pub fn render(ar: std.mem.Allocator, a: std.mem.Allocator, s: *SlidesState) ![]pdf.Page {
    const main_ts = s.ts orelse return error.NoFonts;
    const n = s.doc.slides.items.len;
    if (n == 0) return error.Empty;
    var ts = ui.Typesetter.init(a, main_ts.faces[0] orelse main_ts.font);
    defer ts.deinit();
    if (main_ts.faces[1]) |f| ts.setFace(.bold, f);
    if (main_ts.faces[2]) |f| ts.setFace(.black, f);

    const size = pageSize(s.doc.canvas_w, s.doc.canvas_h);
    const pw = size[0];
    const ph = size[1];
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

    const pages = try ar.alloc(pdf.Page, n);
    for (pages, 0..) |*page, i| {
        var pass: usize = 0;
        while (true) : (pass += 1) {
            s.painter.tick(&rr);
            rr.begin(pw, ph, 1);
            rr.clearColor(white);
            paint.thumbnail(&rr, &ts, s, i, 0, 0, fw, fh, 1, .{ .x0 = 0, .y0 = 0, .x1 = fw, .y1 = fh });
            rr.flush();
            if (!rr.want_redraw or pass + 1 >= max_passes) break;
        }
        @memset(px, 0xFFFFFFFF);
        rs.imgs = rr.imgs.items;
        rs.frame(white, rr.verts.items, rr.ops.items, rr.stage.items, &full);
        rs.imgs = &.{};
        const rgb = try ar.alloc(u8, count * 3);
        toRgb(px, rgb);
        page.* = .{
            .w_pt = page_w_pt,
            .h_pt = @round(page_w_pt * fh / fw * 100) / 100,
            .px_w = @intCast(pw),
            .px_h = @intCast(ph),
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
