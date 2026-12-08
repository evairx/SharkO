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

    // Some ink must be present.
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
    const woff2 = std.fs.cwd().readFileAlloc(a, "app-html/fonts/Lato-Regular.woff2", 4 << 20) catch return error.SkipZigTest;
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
