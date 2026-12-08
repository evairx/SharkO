const std = @import("std");
const r = @import("../renderer.zig");
const raster = @import("../raster.zig");

fn pxAt(rs: *raster.Raster, x: i32, y: i32) u32 {
    return rs.px[@intCast(y * rs.stride + x)];
}

fn fillRect(rr: *r.Renderer, x: f32, y: f32, w: f32, h: f32, col: r.Color) void {
    rr.rect(x, y, w, h, 0, 0, col, r.Color{});
}

test "solid opaque rect fills exactly its box" {
    const a = std.testing.allocator;
    const buf = try a.alloc(u32, 100 * 100);
    defer a.free(buf);
    @memset(buf, 0);

    var rs = raster.Raster.init(a);
    defer rs.deinit();
    rs.setTarget(buf, 100, 100, 100);

    var rr = r.Renderer.init(a);
    defer rr.deinit();
    rr.begin(100, 100, 1);
    rr.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });
    fillRect(&rr, 10, 20, 30, 40, .{ .r = 1, .g = 0, .b = 0, .a = 1 });
    rr.flush();

    const clip = [_]raster.irect{.{ .x0 = 0, .y0 = 0, .x1 = 100, .y1 = 100 }};
    rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);

    // Inside is red 0x00FF0000, outside black.
    try std.testing.expectEqual(@as(u32, 0x00FF0000), pxAt(&rs, 10, 20));
    try std.testing.expectEqual(@as(u32, 0x00FF0000), pxAt(&rs, 39, 59));
    try std.testing.expectEqual(@as(u32, 0x00000000), pxAt(&rs, 9, 25));
    try std.testing.expectEqual(@as(u32, 0x00000000), pxAt(&rs, 40, 25));
    try std.testing.expectEqual(@as(u32, 0x00000000), pxAt(&rs, 25, 19));
    try std.testing.expectEqual(@as(u32, 0x00000000), pxAt(&rs, 25, 60));
}

test "rounded corner is antialiased away from the fill" {
    const a = std.testing.allocator;
    const buf = try a.alloc(u32, 50 * 50);
    defer a.free(buf);
    @memset(buf, 0);

    var rs = raster.Raster.init(a);
    defer rs.deinit();
    rs.setTarget(buf, 50, 50, 50);

    var rr = r.Renderer.init(a);
    defer rr.deinit();
    rr.begin(50, 50, 1);
    rr.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });
    rr.rect(10, 10, 20, 20, 8, 0, .{ .r = 0, .g = 1, .b = 0, .a = 1 }, .{});
    rr.flush();

    const clip = [_]raster.irect{.{ .x0 = 0, .y0 = 0, .x1 = 50, .y1 = 50 }};
    rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);

    // Center green, extreme corner of the box transparent (black clear).
    try std.testing.expectEqual(@as(u32, 0x0000FF00), pxAt(&rs, 20, 20));
    try std.testing.expectEqual(@as(u32, 0x00000000), pxAt(&rs, 10, 10));
    // Some antialiased pixel along the arc must be neither fully green nor black.
    var aa = false;
    var y: i32 = 10;
    while (y < 18) : (y += 1) {
        var x: i32 = 10;
        while (x < 18) : (x += 1) {
            const v = pxAt(&rs, x, y);
            const g = (v >> 8) & 255;
            if (g > 0 and g < 255) aa = true;
        }
    }
    try std.testing.expect(aa);
}

test "native radial glow follows the cursor position without hard circles" {
    const a = std.testing.allocator;
    const buf = try a.alloc(u32, 100 * 80);
    defer a.free(buf);
    @memset(buf, 0);

    var rs = raster.Raster.init(a);
    defer rs.deinit();
    rs.setTarget(buf, 100, 80, 100);

    var rr = r.Renderer.init(a);
    defer rr.deinit();
    rr.begin(100, 80, 1);
    rr.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });
    rr.rect(10, 10, 80, 60, 12, 0, .{ .r = 0.1, .g = 0.1, .b = 0.1, .a = 1 }, .{});
    rr.radialGlow(10, 10, 80, 60, .{ .tl = 12, .tr = 12, .br = 12, .bl = 12 }, 40, 30, 40, 0.28, false);
    rr.flush();

    const clip = [_]raster.irect{.{ .x0 = 0, .y0 = 0, .x1 = 100, .y1 = 80 }};
    rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);

    const center = pxAt(&rs, 50, 40) & 255;
    const near = pxAt(&rs, 60, 40) & 255;
    const outside_glow = pxAt(&rs, 85, 40) & 255;
    try std.testing.expect(center > near);
    try std.testing.expect(near > outside_glow);
    try std.testing.expect(outside_glow > 0);
}

test "native cursor spotlight is clipped to the rounded border" {
    const a = std.testing.allocator;
    const buf = try a.alloc(u32, 100 * 80);
    defer a.free(buf);
    @memset(buf, 0);

    var rs = raster.Raster.init(a);
    defer rs.deinit();
    rs.setTarget(buf, 100, 80, 100);

    var rr = r.Renderer.init(a);
    defer rr.deinit();
    rr.begin(100, 80, 1);
    rr.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });
    rr.rect(10, 10, 80, 60, 12, 0, .{ .r = 0.1, .g = 0.1, .b = 0.1, .a = 1 }, .{});
    rr.radialGlow(10, 10, 80, 60, .{ .tl = 12, .tr = 12, .br = 12, .bl = 12 }, 78, 30, 40, 0.28, true);
    rr.flush();

    const clip = [_]raster.irect{.{ .x0 = 0, .y0 = 0, .x1 = 100, .y1 = 80 }};
    rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);

    const edge = pxAt(&rs, 89, 40) & 255;
    const interior = pxAt(&rs, 70, 40) & 255;
    try std.testing.expect(edge > interior);
}

test "native edge glow orbits along the rounded border" {
    const a = std.testing.allocator;
    const buf = try a.alloc(u32, 100 * 80);
    defer a.free(buf);
    @memset(buf, 0);

    var rs = raster.Raster.init(a);
    defer rs.deinit();
    rs.setTarget(buf, 100, 80, 100);

    var rr = r.Renderer.init(a);
    defer rr.deinit();
    rr.begin(100, 80, 1);
    rr.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });
    rr.rect(10, 10, 80, 60, 12, 0, .{ .r = 0.1, .g = 0.1, .b = 0.1, .a = 1 }, .{});
    rr.edgeGlow(10, 10, 80, 60, .{ .tl = 12, .tr = 12, .br = 12, .bl = 12 }, 0, 2.5, 1);
    rr.flush();

    const clip = [_]raster.irect{.{ .x0 = 0, .y0 = 0, .x1 = 100, .y1 = 80 }};
    rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);

    const beam = pxAt(&rs, 89, 40) & 255;
    const opposite = pxAt(&rs, 10, 40) & 255;
    try std.testing.expect(beam > opposite);
}

test "glyph uses atlas coverage, alpha 0 leaves pixels untouched" {
    const a = std.testing.allocator;
    const buf = try a.alloc(u32, 20 * 20);
    defer a.free(buf);
    @memset(buf, 0);

    var rs = raster.Raster.init(a);
    defer rs.deinit();
    rs.setTarget(buf, 20, 20, 20);

    var rr = r.Renderer.init(a);
    defer rr.deinit();
    rr.begin(20, 20, 1);
    rr.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });

    const coverage = [_]u8{ 255, 0, 128, 255 };
    const region = rr.upload(2, 2, &coverage).?;
    rr.glyph(5, 5, region, .{ .r = 1, .g = 1, .b = 1, .a = 1 });
    rr.flush();

    const clip = [_]raster.irect{.{ .x0 = 0, .y0 = 0, .x1 = 20, .y1 = 20 }};
    rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);

    try std.testing.expectEqual(@as(u32, 0x00FFFFFF), pxAt(&rs, 5, 5)); // cov 255
    try std.testing.expectEqual(@as(u32, 0x00000000), pxAt(&rs, 6, 5)); // cov 0
    const mid = pxAt(&rs, 5, 6); // cov 128
    const m = mid & 255;
    try std.testing.expect(m > 100 and m < 160);
}

test "partial clip only paints inside the clip" {
    const a = std.testing.allocator;
    const buf = try a.alloc(u32, 60 * 60);
    defer a.free(buf);
    @memset(buf, 0);

    var rs = raster.Raster.init(a);
    defer rs.deinit();
    rs.setTarget(buf, 60, 60, 60);

    var rr = r.Renderer.init(a);
    defer rr.deinit();
    rr.begin(60, 60, 1);
    rr.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });
    fillRect(&rr, 0, 0, 60, 60, .{ .r = 0, .g = 0, .b = 1, .a = 1 });
    rr.flush();

    const clip = [_]raster.irect{.{ .x0 = 10, .y0 = 10, .x1 = 20, .y1 = 20 }};
    rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);

    try std.testing.expectEqual(@as(u32, 0x000000FF), pxAt(&rs, 15, 15));
    try std.testing.expectEqual(@as(u32, 0x00000000), pxAt(&rs, 5, 5));
    try std.testing.expectEqual(@as(u32, 0x00000000), pxAt(&rs, 25, 25));
}

test "linear gradient interpolates left to right and stays inside the box" {
    const a = std.testing.allocator;
    const buf = try a.alloc(u32, 100 * 40);
    defer a.free(buf);
    @memset(buf, 0);

    var rs = raster.Raster.init(a);
    defer rs.deinit();
    rs.setTarget(buf, 100, 40, 100);

    var rr = r.Renderer.init(a);
    defer rr.deinit();
    rr.begin(100, 40, 1);
    rr.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });
    rr.linearGradient(10, 10, 80, 20, .{}, .{ .r = 1, .g = 0, .b = 0, .a = 1 }, .{ .r = 0, .g = 0, .b = 1, .a = 1 }, 0);
    rr.flush();

    const clip = [_]raster.irect{.{ .x0 = 0, .y0 = 0, .x1 = 100, .y1 = 40 }};
    rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);

    const left = pxAt(&rs, 12, 20);
    const right = pxAt(&rs, 87, 20);
    const lr = (left >> 16) & 255;
    const lb = left & 255;
    const rr8 = (right >> 16) & 255;
    const rb = right & 255;
    try std.testing.expect(lr > rr8);
    try std.testing.expect(rb > lb);
    try std.testing.expectEqual(@as(u32, 0), pxAt(&rs, 5, 20));
    try std.testing.expectEqual(@as(u32, 0), pxAt(&rs, 95, 20));
}

test "radial gradient is brightest at its center" {
    const a = std.testing.allocator;
    const buf = try a.alloc(u32, 80 * 80);
    defer a.free(buf);
    @memset(buf, 0);

    var rs = raster.Raster.init(a);
    defer rs.deinit();
    rs.setTarget(buf, 80, 80, 80);

    var rr = r.Renderer.init(a);
    defer rr.deinit();
    rr.begin(80, 80, 1);
    rr.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });
    rr.radialGradient(10, 10, 60, 60, .{}, .{ .r = 1, .g = 1, .b = 1, .a = 1 }, .{ .r = 0, .g = 0, .b = 0, .a = 0 }, 0, 0, 30);
    rr.flush();

    const clip = [_]raster.irect{.{ .x0 = 0, .y0 = 0, .x1 = 80, .y1 = 80 }};
    rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);

    const center = pxAt(&rs, 40, 40) & 255;
    const edge = pxAt(&rs, 68, 40) & 255;
    try std.testing.expect(center > edge);
}

test "circle ring paints only its annulus" {
    const a = std.testing.allocator;
    const buf = try a.alloc(u32, 60 * 60);
    defer a.free(buf);
    @memset(buf, 0);

    var rs = raster.Raster.init(a);
    defer rs.deinit();
    rs.setTarget(buf, 60, 60, 60);

    var rr = r.Renderer.init(a);
    defer rr.deinit();
    rr.begin(60, 60, 1);
    rr.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });
    rr.circleRing(0, 0, 60, 60, 0, 0, 20, 3, .{ .r = 1, .g = 1, .b = 1, .a = 1 });
    rr.flush();

    const clip = [_]raster.irect{.{ .x0 = 0, .y0 = 0, .x1 = 60, .y1 = 60 }};
    rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);

    // Center is hollow, the ring at x=40 (r=10 from center 30,30 -> not ring at 20) ...
    try std.testing.expectEqual(@as(u32, 0x00000000), pxAt(&rs, 30, 30));
    const on_ring = pxAt(&rs, 50, 30) & 255;
    try std.testing.expect(on_ring > 200);
}

test "rotated image swaps its footprint 90 degrees" {
    const a = std.testing.allocator;
    const buf = try a.alloc(u32, 80 * 80);
    defer a.free(buf);
    @memset(buf, 0);

    var rs = raster.Raster.init(a);
    defer rs.deinit();
    rs.setTarget(buf, 80, 80, 80);

    var rr = r.Renderer.init(a);
    defer rr.deinit();
    rr.begin(80, 80, 1);
    rr.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });

    // 16x4 opaque green texture drawn into a 40x4 box, rotated 90 degrees.
    const img_data = try a.alloc(u8, 16 * 4 * 4);
    defer a.free(img_data);
    var i: usize = 0;
    while (i < 16 * 4) : (i += 1) {
        img_data[i * 4 + 0] = 0;
        img_data[i * 4 + 1] = 255;
        img_data[i * 4 + 2] = 0;
        img_data[i * 4 + 3] = 255;
    }
    var img = r.Image{ .w = 16, .h = 4, .bgra = img_data };
    rr.drawImageRotated(20, 38, 40, 4, &img, std.math.pi / 2.0);
    rr.flush();
    rs.imgs = rr.imgs.items;

    const clip = [_]raster.irect{.{ .x0 = 0, .y0 = 0, .x1 = 80, .y1 = 80 }};
    rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);

    // After a 90-degree rotation the bar is tall: pixel above center is green,
    // pixel on the original long axis (left of center) is untouched.
    try std.testing.expect(((pxAt(&rs, 40, 22) >> 8) & 255) > 200);
    try std.testing.expect(((pxAt(&rs, 24, 40) >> 8) & 255) < 40);
}

test "fillUint32 fills full span for odd lengths" {
    var buf: [100]u32 = undefined;
    var len: usize = 1;
    while (len <= 100) : (len += 7) {
        @memset(&buf, 0);
        raster.fillUint32(buf[0..len], 0xDEADBEEF);
        for (buf[0..len]) |v| try std.testing.expectEqual(@as(u32, 0xDEADBEEF), v);
        if (len < 100) try std.testing.expectEqual(@as(u32, 0), buf[len]);
    }
}
