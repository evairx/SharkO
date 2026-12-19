const std = @import("std");
const font = @import("../font.zig");

test "parse system font and rasterize 'A'" {
    const a = std.testing.allocator;
    const windir = std.process.getEnvVarOwned(a, "WINDIR") catch "C:\\Windows";
    defer a.free(windir);
    const path = try std.fmt.allocPrint(a, "{s}\\Fonts\\segoeui.ttf", .{windir});
    defer a.free(path);

    const data = try std.fs.cwd().readFileAlloc(a, path, 64 << 20);
    defer a.free(data);

    var f = try font.Font.parse(data);
    defer f.deinit();

    try std.testing.expect(f.num_glyphs > 0);
    const g = f.glyphIndex('A');
    try std.testing.expect(g != 0);

    const size: f32 = 32;
    const adv = f.advance(g, size);
    try std.testing.expect(adv > 10 and adv < 40);

    const gl = try f.rasterize(a, g, size);
    defer a.free(gl.alpha);
    try std.testing.expect(gl.w > 0 and gl.h > 0);
    try std.testing.expectEqual(@as(usize, gl.w * gl.h), gl.alpha.len);

    var ink: u64 = 0;
    for (gl.alpha) |c| ink += c;
    try std.testing.expect(ink > 0);
}

test "space has advance but no bitmap" {
    const a = std.testing.allocator;
    const windir = std.process.getEnvVarOwned(a, "WINDIR") catch "C:\\Windows";
    defer a.free(windir);
    const path = try std.fmt.allocPrint(a, "{s}\\Fonts\\segoeui.ttf", .{windir});
    defer a.free(path);
    const data = try std.fs.cwd().readFileAlloc(a, path, 64 << 20);
    defer a.free(data);
    var f = try font.Font.parse(data);
    defer f.deinit();

    const g = f.glyphIndex(' ');
    try std.testing.expect(g != 0);
    try std.testing.expect(f.advance(g, 16) > 0);
    const gl = try f.rasterize(a, g, 16);
    try std.testing.expectEqual(@as(u32, 0), gl.w);
}

test "unpack and rasterize Lato WOFF2 font" {
    const a = std.testing.allocator;
    const woff2 = std.fs.cwd().readFileAlloc(a, "src/app/fonts/Lato-Regular.woff2", 4 << 20) catch return error.SkipZigTest;
    defer a.free(woff2);
    try std.testing.expect(font.isWoffContainer(woff2));

    const ttf = try font.unpackWoff(a, woff2);
    defer a.free(ttf);

    var f = try font.Font.parse(ttf);
    defer f.deinit();
    try std.testing.expect(f.num_glyphs > 100);

    for ([_]u21{ 'A', 'g', 0x00F3, 0x00F1 }) |cp| {
        const g = f.glyphIndex(cp);
        try std.testing.expect(g != 0);
        const gl = try f.rasterize(a, g, 20);
        defer if (gl.alpha.len > 0) a.free(gl.alpha);
        try std.testing.expect(gl.w > 0 and gl.h > 0);
    }
}

fn columnSharpness(gl: font.Glyph) f32 {
    var total: f32 = 0;
    var x: usize = 0;
    while (x < gl.w) : (x += 1) {
        var col: f32 = 0;
        var y: usize = 0;
        while (y < gl.h) : (y += 1) col += @floatFromInt(gl.alpha[y * gl.w + x]);
        total += col * col;
    }
    return total;
}

fn loadLato(a: std.mem.Allocator) ![]u8 {
    const woff2 = std.fs.cwd().readFileAlloc(a, "src/app/fonts/Lato-Regular.woff2", 4 << 20) catch return error.SkipZigTest;
    defer a.free(woff2);
    return font.unpackWoff(a, woff2);
}

test "snapped glyphs put the vertical stems on whole pixels" {
    const a = std.testing.allocator;
    const ttf = try loadLato(a);
    defer a.free(ttf);
    var f = try font.Font.parse(ttf);
    defer f.deinit();
    for ([_]u21{ 'f', 'l', 'd', 'H' }) |cp| {
        const g = f.glyphIndex(cp);
        const snapped = try f.rasterizeSnapped(a, g, 15);
        defer if (snapped.alpha.len > 0) a.free(snapped.alpha);
        try std.testing.expect(snapped.shift >= 0 and snapped.shift < 1);
        var sum: f32 = 0;
        var k: usize = 0;
        while (k < 8) : (k += 1) {
            const gl = try f.rasterizeShifted(a, g, 15, @as(f32, @floatFromInt(k)) / 8);
            defer if (gl.alpha.len > 0) a.free(gl.alpha);
            sum += columnSharpness(gl);
        }
        try std.testing.expect(columnSharpness(snapped) >= sum / 8);
    }
}

test "a word wider than the line is split by letter, never drawn past it" {
    const a = std.testing.allocator;
    const text = @import("../ui/text.zig");
    const Word = @import("../ui/element.zig").Element.Word;
    const ttf = try loadLato(a);
    defer a.free(ttf);
    var f = try font.Font.parse(ttf);
    defer f.deinit();
    var ts = text.Typesetter.init(a, &f);
    defer ts.deinit();

    const long = "efsfsdfsdfsdfsdffffffffffffffffffffffffffffffffff";
    const size: f32 = 15;
    const words = [_]Word{
        .{ .s = "hola", .w = ts.width("hola", size), .para = false },
        .{ .s = long, .w = ts.width(long, size), .para = false },
        .{ .s = "xd", .w = ts.width("xd", size), .para = false },
    };
    const max_w: f32 = 80;
    var spans = std.ArrayListUnmanaged(text.Span){};
    defer spans.deinit(a);
    ts.wrapInto(&spans, &words, ts.width(" ", size), max_w, size);
    try std.testing.expectEqual(@as(i32, @intCast(spans.items.len)), ts.countLines(&words, ts.width(" ", size), max_w, size));
    try std.testing.expect(spans.items.len >= 4);

    var joined = std.ArrayListUnmanaged(u8){};
    defer joined.deinit(a);
    for (spans.items) |l| {
        try std.testing.expect(l.w <= max_w);
        var wi = l.start;
        while (wi < l.end) : (wi += 1) {
            const piece = l.piece(&words, wi);
            try std.testing.expectApproxEqAbs(ts.width(piece, size), if (l.end - l.start == 1) l.w else ts.width(piece, size), 0.01);
            try joined.appendSlice(a, piece);
        }
    }
    try std.testing.expectEqualStrings("hola" ++ long ++ "xd", joined.items);
}

test "Lato draws Spanish punctuation and never returns a box for fallback characters" {
    const a = std.testing.allocator;
    const ttf = try loadLato(a);
    defer a.free(ttf);
    var f = try font.Font.parse(ttf);
    defer f.deinit();

    for ([_]u21{ 0x00BF, 0x00A1, 0x201C, 0x201D, 0x2018, 0x2019, 0x2026, 0x2013, 0x2014, 0x2022, 0x00A0, 0x202F, 0xFF1F, 0x1F600 }) |cp| {
        try std.testing.expect(f.glyphIndex(cp) != 0);
    }
    try std.testing.expectEqual(f.glyphIndex(' '), f.glyphIndex(0x00A0));
    try std.testing.expectEqual(f.glyphIndex(' '), f.glyphIndex(0x202F));
    try std.testing.expectEqual(f.glyphIndex('?'), f.glyphIndex(0xFF1F));
    for ([_]u21{ 0x200B, 0x200D, 0xFE0F, 0x2060 }) |cp| {
        const g = f.glyphIndex(cp);
        try std.testing.expectEqual(font.Font.no_glyph, g);
        try std.testing.expectEqual(@as(f32, 0), f.advance(g, 16));
        const gl = try f.rasterize(a, g, 16);
        try std.testing.expectEqual(@as(u32, 0), gl.w);
    }
    try std.testing.expectEqual(@as(u16, 0), f.glyphIndex(0x4E2D));
    try std.testing.expect(f.advance(f.glyphIndex(0x00BF), 16) > 0);
}
