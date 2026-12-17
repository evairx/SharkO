const std = @import("std");
const r = @import("../../renderer.zig");
const raster = @import("../../raster.zig");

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
    try std.testing.expect(top.max - top.min > 40);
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

    rr.gpu_active = true;
    rr.oceanBackdrop(0, 0, 64, 64, .{ .time = 2.5, .pull = 4 });
    try std.testing.expectEqual(@as(f32, 2.5), rr.verts.items[2 * q + 28]);
}
