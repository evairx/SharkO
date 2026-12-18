const std = @import("std");
const raster = @import("../../deck/pptx/raster.zig");

const Decoded = struct { w: u32, h: u32, rgba: []u8 };

fn decodePng(a: std.mem.Allocator, png: []const u8) !Decoded {
    try std.testing.expectEqualSlices(u8, "\x89PNG\r\n\x1a\n", png[0..8]);
    var pos: usize = 8;
    var w: u32 = 0;
    var h: u32 = 0;
    var idat = std.ArrayList(u8).init(a);
    defer idat.deinit();
    var seen_end = false;
    while (pos + 12 <= png.len) {
        const len = std.mem.readInt(u32, png[pos..][0..4], .big);
        const kind = png[pos + 4 ..][0..4];
        const data = png[pos + 8 ..][0..len];
        var crc = std.hash.Crc32.init();
        crc.update(kind);
        crc.update(data);
        try std.testing.expectEqual(crc.final(), std.mem.readInt(u32, png[pos + 8 + len ..][0..4], .big));
        if (std.mem.eql(u8, kind, "IHDR")) {
            w = std.mem.readInt(u32, data[0..4], .big);
            h = std.mem.readInt(u32, data[4..8], .big);
            try std.testing.expectEqual(@as(u8, 8), data[8]);
            try std.testing.expectEqual(@as(u8, 6), data[9]);
        } else if (std.mem.eql(u8, kind, "IDAT")) {
            try idat.appendSlice(data);
        } else if (std.mem.eql(u8, kind, "IEND")) seen_end = true;
        pos += 12 + len;
    }
    try std.testing.expect(seen_end);
    var stream = std.io.fixedBufferStream(idat.items);
    var dec = std.compress.zlib.decompressor(stream.reader());
    const raw = try dec.reader().readAllAlloc(a, 1 << 28);
    defer a.free(raw);
    const stride: usize = w * 4;
    try std.testing.expectEqual((stride + 1) * h, raw.len);
    const out = try a.alloc(u8, stride * h);
    var y: usize = 0;
    while (y < h) : (y += 1) {
        const ft = raw[y * (stride + 1)];
        const src = raw[y * (stride + 1) + 1 ..][0..stride];
        for (src, 0..) |v, i| {
            const left: u8 = if (i >= 4) out[y * stride + i - 4] else 0;
            const up: u8 = if (y > 0) out[(y - 1) * stride + i] else 0;
            out[y * stride + i] = switch (ft) {
                0 => v,
                1 => v +% left,
                2 => v +% up,
                else => return error.UnsupportedFilter,
            };
        }
    }
    return .{ .w = w, .h = h, .rgba = out };
}

test "mimeOf magic numbers" {
    try std.testing.expectEqual(raster.Mime.png, raster.mimeOf("\x89PNG\r\n\x1a\nxxxx"));
    try std.testing.expectEqual(raster.Mime.jpeg, raster.mimeOf("\xFF\xD8\xFF\xE0"));
    try std.testing.expectEqual(raster.Mime.gif, raster.mimeOf("GIF89a...."));
    try std.testing.expectEqual(raster.Mime.gif, raster.mimeOf("GIF87a...."));
    try std.testing.expectEqual(raster.Mime.bmp, raster.mimeOf("BM...."));
    try std.testing.expectEqual(raster.Mime.unknown, raster.mimeOf("hello"));
    try std.testing.expectEqual(raster.Mime.unknown, raster.mimeOf(""));
}

test "imageSize from hand built headers" {
    var png: [33]u8 = .{0} ** 33;
    @memcpy(png[0..8], "\x89PNG\r\n\x1a\n");
    std.mem.writeInt(u32, png[8..12], 13, .big);
    @memcpy(png[12..16], "IHDR");
    std.mem.writeInt(u32, png[16..20], 640, .big);
    std.mem.writeInt(u32, png[20..24], 480, .big);
    try std.testing.expectEqual([2]u32{ 640, 480 }, raster.imageSize(&png).?);
    try std.testing.expect(raster.imageSize(png[0..20]) == null);

    const jpeg = [_]u8{ 0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 'J', 'F', 0xFF, 0xC0, 0, 17, 8, 0x01, 0xE0, 0x02, 0x80, 3 };
    try std.testing.expectEqual([2]u32{ 640, 480 }, raster.imageSize(&jpeg).?);
    var i: usize = 0;
    while (i < jpeg.len - 1) : (i += 1) _ = raster.imageSize(jpeg[0..i]);
    try std.testing.expect(raster.imageSize(jpeg[0..14]) == null);

    var gif: [13]u8 = .{0} ** 13;
    @memcpy(gif[0..6], "GIF89a");
    std.mem.writeInt(u16, gif[6..8], 320, .little);
    std.mem.writeInt(u16, gif[8..10], 200, .little);
    try std.testing.expectEqual([2]u32{ 320, 200 }, raster.imageSize(&gif).?);

    var bmp: [30]u8 = .{0} ** 30;
    @memcpy(bmp[0..2], "BM");
    std.mem.writeInt(u32, bmp[14..18], 40, .little);
    std.mem.writeInt(i32, bmp[18..22], 100, .little);
    std.mem.writeInt(i32, bmp[22..26], -50, .little);
    try std.testing.expectEqual([2]u32{ 100, 50 }, raster.imageSize(&bmp).?);
    try std.testing.expect(raster.imageSize("") == null);
}

test "encodePng roundtrip" {
    const a = std.testing.allocator;
    const w: u32 = 37;
    const h: u32 = 19;
    const px = try a.alloc(u8, w * h * 4);
    defer a.free(px);
    var prng = std.Random.DefaultPrng.init(7);
    for (px, 0..) |*p, i| {
        p.* = if (i % 3 == 0) prng.random().int(u8) else @intCast((i / 4) % 251);
    }
    const png = try raster.encodePng(a, px, w, h);
    defer a.free(png);
    try std.testing.expectEqual(raster.Mime.png, raster.mimeOf(png));
    try std.testing.expectEqual([2]u32{ w, h }, raster.imageSize(png).?);
    const d = try decodePng(a, png);
    defer a.free(d.rgba);
    try std.testing.expectEqualSlices(u8, px, d.rgba);
}

test "encodePng compresses flat images" {
    const a = std.testing.allocator;
    const px = try a.alloc(u8, 256 * 256 * 4);
    defer a.free(px);
    @memset(px, 200);
    const png = try raster.encodePng(a, px, 256, 256);
    defer a.free(png);
    try std.testing.expect(png.len < 4000);
}

test "encodePng rejects bad sizes" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.InvalidSize, raster.encodePng(a, "", 0, 1));
    try std.testing.expectError(error.InvalidSize, raster.encodePng(a, "", 1, 9000));
    try std.testing.expectError(error.InvalidSize, raster.encodePng(a, "abcd", 2, 2));
}

test "svgToPng red rect and transparent corners" {
    const a = std.testing.allocator;
    const src = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 20 20\"><rect x=\"5\" y=\"5\" width=\"10\" height=\"10\" fill=\"#ff0000\"/></svg>";
    const png = try raster.svgToPng(a, src, 0xFF000000, 40, 40);
    defer a.free(png);
    const d = try decodePng(a, png);
    defer a.free(d.rgba);
    try std.testing.expectEqual(@as(u32, 40), d.w);
    const mid = (20 * 40 + 20) * 4;
    try std.testing.expectEqualSlices(u8, &[_]u8{ 255, 0, 0, 255 }, d.rgba[mid..][0..4]);
    try std.testing.expectEqual(@as(u8, 0), d.rgba[3]);
    const br = (39 * 40 + 39) * 4;
    try std.testing.expectEqual(@as(u8, 0), d.rgba[br + 3]);
}

test "svgToPng currentColor and straight alpha" {
    const a = std.testing.allocator;
    const src = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 10 10\"><rect width=\"10\" height=\"10\" fill=\"currentColor\"/></svg>";
    const png = try raster.svgToPng(a, src, 0xFF2040C0, 8, 8);
    defer a.free(png);
    const d = try decodePng(a, png);
    defer a.free(d.rgba);
    const mid = (4 * 8 + 4) * 4;
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0x20, 0x40, 0xC0, 255 }, d.rgba[mid..][0..4]);
}

test "svgToPng rejects bad sizes and bad svg" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.InvalidSize, raster.svgToPng(a, "<svg/>", 0, 0, 10));
    try std.testing.expectError(error.InvalidSize, raster.svgToPng(a, "<svg/>", 0, 8193, 10));
    try std.testing.expectError(error.InvalidSvg, raster.svgToPng(a, "nope", 0, 10, 10));
}
