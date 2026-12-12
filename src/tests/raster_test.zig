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

/// Rasterizes a still CPU ocean of `w` x `h` into `buf` through the given clips.
fn paintOcean(a: std.mem.Allocator, buf: []u32, w: i32, h: i32, clips: []const raster.irect) !void {
    var rs = raster.Raster.init(a);
    defer rs.deinit();
    rs.setTarget(buf, w, h, w);
    var rr = r.Renderer.init(a);
    defer rr.deinit();
    rr.begin(w, h, 1);
    rr.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });
    rr.oceanBackdrop(0, 0, @floatFromInt(w), @floatFromInt(h), .{ .time = 3.7, .pull = 12 });
    rr.flush();
    rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, clips);
}

fn luma(px: u32) u32 {
    return ((px >> 16) & 255) + ((px >> 8) & 255) + (px & 255);
}

test "still CPU ocean gives the same pixels whatever the clips" {
    const a = std.testing.allocator;
    // Odd sizes exercise the partial eight-pixel tails.
    const w: i32 = 203;
    const h: i32 = 131;
    const n: usize = @intCast(w * h);
    const full = try a.alloc(u32, n);
    defer a.free(full);
    const parts = try a.alloc(u32, n);
    defer a.free(parts);
    @memset(full, 0);
    @memset(parts, 0);
    try paintOcean(a, full, w, h, &.{.{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h }});
    try paintOcean(a, parts, w, h, &.{
        .{ .x0 = 0, .y0 = 0, .x1 = 37, .y1 = h },
        .{ .x0 = 37, .y0 = 0, .x1 = w, .y1 = 50 },
        .{ .x0 = 37, .y0 = 50, .x1 = 141, .y1 = h },
        .{ .x0 = 141, .y0 = 50, .x1 = w, .y1 = h },
    });
    try std.testing.expectEqualSlices(u32, full, parts);
}

test "still CPU ocean is lit from above, with a rippled surface and light shafts" {
    const a = std.testing.allocator;
    const w: i32 = 400;
    const h: i32 = 256;
    const buf = try a.alloc(u32, @intCast(w * h));
    defer a.free(buf);
    @memset(buf, 0);
    try paintOcean(a, buf, w, h, &.{.{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h }});

    const row = struct {
        fn stats(px: []const u32, y: i32, width: i32) struct { mean: u32, min: u32, max: u32 } {
            var sum: u32 = 0;
            var lo: u32 = 765;
            var hi: u32 = 0;
            for (px[@intCast(y * width)..@intCast((y + 1) * width)]) |p| {
                const l = luma(p);
                sum += l;
                lo = @min(lo, l);
                hi = @max(hi, l);
            }
            return .{ .mean = sum / @as(u32, @intCast(width)), .min = lo, .max = hi };
        }
    };
    const top = row.stats(buf, 4, w);
    const mid = row.stats(buf, @divTrunc(h, 2), w);
    const bottom = row.stats(buf, h - 3, w);
    try std.testing.expect(top.mean > mid.mean + 60);
    try std.testing.expect(mid.mean > bottom.mean);
    // Caustic ridges vary the light along a row under the surface.
    try std.testing.expect(top.max - top.min > 40);
    // A shaft stands out from the water around it below the surface.
    const shaft_row = row.stats(buf, @divTrunc(h * 2, 5), w);
    try std.testing.expect(shaft_row.max > shaft_row.min + 12);
}

test "CPU frames record the same ocean quad whatever the time" {
    const a = std.testing.allocator;
    var rr = r.Renderer.init(a);
    defer rr.deinit();
    rr.begin(64, 64, 1);
    rr.oceanBackdrop(0, 0, 64, 64, .{ .time = 1.0, .pull = 30 });
    rr.oceanBackdrop(0, 0, 64, 64, .{ .time = 2.5, .pull = 4 });
    const q = r.floats_per_quad;
    try std.testing.expectEqualSlices(f32, rr.verts.items[0..q], rr.verts.items[q .. 2 * q]);

    // On the GPU the shader animates, so the time reaches it.
    rr.gpu_active = true;
    rr.oceanBackdrop(0, 0, 64, 64, .{ .time = 2.5, .pull = 4 });
    try std.testing.expectEqual(@as(f32, 2.5), rr.verts.items[2 * q + 28]);
}

/// The edge glow pixel loop as it was before interior rows were skipped: every pixel of
/// the quad is evaluated. Used as the reference the fast path must match bit for bit.
const ReferenceEdgeGlow = struct {
    fn smoothstep(edge0: f32, edge1: f32, value: f32) f32 {
        const t = std.math.clamp((value - edge0) / (edge1 - edge0), 0, 1);
        return t * t * (3 - 2 * t);
    }

    fn mul255(a: u32, b: u32) u32 {
        const t = a * b + 128;
        return (t + (t >> 8)) >> 8;
    }

    fn blend(dst: *u32, sr: u32, sg: u32, sb: u32, sa: u32) void {
        if (sa >= 255) {
            dst.* = sr << 16 | sg << 8 | sb;
            return;
        }
        if (sa == 0 and (sr | sg | sb) == 0) return;
        const ia = 255 - sa;
        const d = dst.*;
        const rr: u32 = @min(sr + mul255((d >> 16) & 255, ia), 255);
        const gg: u32 = @min(sg + mul255((d >> 8) & 255, ia), 255);
        const bb: u32 = @min(sb + mul255(d & 255, ia), 255);
        dst.* = rr << 16 | gg << 8 | bb;
    }

    fn paint(px: []u32, stride: usize, w: i32, h: i32, v: []const f32) void {
        const x0 = v[0];
        const y0 = v[1];
        const ix0 = @max(@as(i32, @intFromFloat(@ceil(x0 - 0.5))), 0);
        const iy0 = @max(@as(i32, @intFromFloat(@ceil(y0 - 0.5))), 0);
        const ix1 = @min(@as(i32, @intFromFloat(@ceil(v[2] - 0.5))), w);
        const iy1 = @min(@as(i32, @intFromFloat(@ceil(v[3] - 0.5))), h);
        const bx = (v[6] - v[4]) / (v[2] - x0);
        const by = (v[7] - v[5]) / (v[3] - y0);
        const hw = v[8];
        const hh = v[9];
        var y = iy0;
        while (y < iy1) : (y += 1) {
            const local_y = v[5] + (@as(f32, @floatFromInt(y)) + 0.5 - y0) * by;
            var x = ix0;
            while (x < ix1) : (x += 1) {
                const local_x = v[4] + (@as(f32, @floatFromInt(x)) + 0.5 - x0) * bx;
                const radius = if (local_y < 0)
                    (if (local_x < 0) v[12] else v[13])
                else
                    (if (local_x < 0) v[15] else v[14]);
                const qx = @abs(local_x) - hw + radius;
                const qy = @abs(local_y) - hh + radius;
                const ox = @max(qx, 0);
                const oy = @max(qy, 0);
                const distance = @sqrt(ox * ox + oy * oy) + @min(@max(qx, qy), 0) - radius;
                const radial_x = local_x / @max(hw, 1);
                const radial_y = local_y / @max(hh, 1);
                const radial_len = @sqrt(@max(radial_x * radial_x + radial_y * radial_y, 0.0001));
                const direction = (radial_x * v[20] + radial_y * v[21]) / radial_len;
                const core = smoothstep(v[22], 1, direction);
                const halo = smoothstep(0.78, 1, direction);
                const ring = 1 - smoothstep(0, @max(v[10], 0.5), @abs(distance));
                const opacity = (0.72 * core + 0.22 * halo) * ring * v[23];
                if (opacity <= 0) continue;
                blend(&px[@as(usize, @intCast(y)) * stride + @as(usize, @intCast(x))], raster.u8v(v[16] * opacity), raster.u8v(v[17] * opacity), raster.u8v(v[18] * opacity), raster.u8v(v[19] * opacity));
            }
        }
    }
};

test "edge glow skips only the dark interior: bit-identical to evaluating every pixel" {
    const a = std.testing.allocator;
    const W: i32 = 720;
    const H: i32 = 220;
    const n: usize = @intCast(W * H);
    const background = try a.alloc(u32, n);
    defer a.free(background);
    const got = try a.alloc(u32, n);
    defer a.free(got);
    const want = try a.alloc(u32, n);
    defer a.free(want);

    const Case = struct { x: f32, y: f32, w: f32, h: f32, radii: r.Radii, angle: f32, ring: f32, strength: f32 };
    const cases = [_]Case{
        .{ .x = 10, .y = 10, .w = 80, .h = 60, .radii = .{ .tl = 12, .tr = 12, .br = 12, .bl = 12 }, .angle = 0, .ring = 2.5, .strength = 1 },
        .{ .x = 40, .y = 30, .w = 630, .h = 126, .radii = .{ .tl = 18, .tr = 18, .br = 18, .bl = 18 }, .angle = 2.2, .ring = 14, .strength = 0.26 },
        .{ .x = 40, .y = 30, .w = 630, .h = 126, .radii = .{ .tl = 18, .tr = 18, .br = 18, .bl = 18 }, .angle = 4.1, .ring = 2.5, .strength = 1 },
        .{ .x = 25.3, .y = 17.7, .w = 600.6, .h = 150.2, .radii = .{ .tl = 6, .tr = 30, .br = 0, .bl = 18 }, .angle = 5.5, .ring = 14, .strength = 0.6 },
        .{ .x = 100.5, .y = 60.25, .w = 300, .h = 40, .radii = .{ .tl = 20, .tr = 20, .br = 20, .bl = 20 }, .angle = 1.3, .ring = 0.2, .strength = 0.8 },
        .{ .x = -50, .y = -20, .w = 800, .h = 260, .radii = .{ .tl = 40, .tr = 40, .br = 40, .bl = 40 }, .angle = 3.0, .ring = 14, .strength = 1 },
    };

    var rs = raster.Raster.init(a);
    defer rs.deinit();
    var rr = r.Renderer.init(a);
    defer rr.deinit();
    const clip = [_]raster.irect{.{ .x0 = 0, .y0 = 0, .x1 = W, .y1 = H }};

    for (cases) |c| {
        // Background: a gradient, so blending over it is checked too.
        rs.setTarget(background, W, H, W);
        rr.begin(W, H, 1);
        rr.clearColor(.{ .r = 0.02, .g = 0.05, .b = 0.1, .a = 1 });
        rr.linearGradient(0, 0, @floatFromInt(W), @floatFromInt(H), .{}, .{ .r = 0.05, .g = 0.1, .b = 0.2, .a = 1 }, .{ .r = 0.3, .g = 0.2, .b = 0.1, .a = 1 }, 0.4);
        rr.flush();
        rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);
        @memcpy(want, background);

        rs.setTarget(got, W, H, W);
        rr.begin(W, H, 1);
        rr.clearColor(.{ .r = 0.02, .g = 0.05, .b = 0.1, .a = 1 });
        rr.linearGradient(0, 0, @floatFromInt(W), @floatFromInt(H), .{}, .{ .r = 0.05, .g = 0.1, .b = 0.2, .a = 1 }, .{ .r = 0.3, .g = 0.2, .b = 0.1, .a = 1 }, 0.4);
        rr.edgeGlow(c.x, c.y, c.w, c.h, c.radii, c.angle, c.ring, c.strength);
        rr.flush();
        rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);

        const glow_quad = rr.verts.items[rr.verts.items.len - r.floats_per_quad ..];
        ReferenceEdgeGlow.paint(want, @intCast(W), W, H, glow_quad);
        try std.testing.expectEqualSlices(u32, want, got);
    }
}
