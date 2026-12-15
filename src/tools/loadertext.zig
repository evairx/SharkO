//! Build-time tool (host, never shipped): draws the launcher's "Actualizando" label the way the
//! app's typesetter draws it (src/ui/text.zig: sub-pixel pen, the same coverage curve) at a few
//! display scales, and writes the masks to one file the launcher exe embeds
//! (src/launcher/loader_text.bin). The exe then shows the label in Lato without carrying a font
//! or a font rasterizer.
//!
//! Usage: loadertext <out.bin> <font.ttf|font.woff2> <size_px> <text>
//! WOFF2 fonts unpack through DirectWrite, so they need a Windows host; a TTF works anywhere.
//!
//! File layout (little endian):
//!   "LTXT" u32 format=1
//!   f32 width     text advance at <size_px>, logical px
//!   f32 ascent    ascent at <size_px>, logical px
//!   f32 line_h    ascent + descent + line gap at <size_px>, logical px
//!   u32 count
//!   count x { u16 scale_x100, u16 w, u16 h, i16 left, i16 top, u16 0, w*h coverage bytes }
//!   `left` is the mask's first column relative to the pen start, `top` its first row relative to
//!   the baseline, both in device px at that scale.
const std = @import("std");
const builtin = @import("builtin");
const font_mod = @import("font");

/// Display scales the masks are drawn for (Windows' 100 % to 200 % steps).
const scales = [_]u16{ 100, 125, 150, 175, 200 };

/// Must match src/ui/text.zig.
const subpixel_bins = 4;
const coverage_gamma: f32 = 1.25;

pub fn main() !void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    const args = try std.process.argsAlloc(a);
    if (args.len != 5) {
        std.debug.print("usage: loadertext <out.bin> <font.ttf|font.woff2> <size_px> <text>\n", .{});
        return error.InvalidArguments;
    }
    const raw = try std.fs.cwd().readFileAlloc(a, args[2], 16 << 20);
    const ttf = if (font_mod.isWoffContainer(raw)) blk: {
        if (builtin.os.tag != .windows) {
            std.debug.print("loadertext: WOFF2 fonts need a Windows host; pass a .ttf\n", .{});
            return error.Unsupported;
        }
        break :blk try font_mod.unpackWoff(a, raw);
    } else raw;
    var font = try font_mod.Font.parse(ttf);
    const size = try std.fmt.parseFloat(f32, args[3]);
    const text = args[4];

    var lut: [256]u8 = undefined;
    for (&lut, 0..) |*v, i| {
        const f = @as(f32, @floatFromInt(i)) / 255.0;
        v.* = @intFromFloat(@round(std.math.pow(f32, f, 1.0 / coverage_gamma) * 255.0));
    }

    var out = std.ArrayList(u8).init(a);
    const ow = out.writer();
    try ow.writeAll("LTXT");
    try ow.writeInt(u32, 1, .little);
    const m = font.metrics(size);
    try ow.writeInt(u32, @bitCast(textWidth(&font, text, size)), .little);
    try ow.writeInt(u32, @bitCast(m.ascent), .little);
    try ow.writeInt(u32, @bitCast(m.ascent + m.descent + m.line_gap), .little);
    try ow.writeInt(u32, scales.len, .little);

    for (scales) |pct| {
        const k = @as(f32, @floatFromInt(pct)) / 100.0;
        const mask = try drawLine(a, &font, text, size * k, &lut);
        try ow.writeInt(u16, pct, .little);
        try ow.writeInt(u16, @intCast(mask.w), .little);
        try ow.writeInt(u16, @intCast(mask.h), .little);
        try ow.writeInt(i16, @intCast(mask.left), .little);
        try ow.writeInt(i16, @intCast(mask.top), .little);
        try ow.writeInt(u16, 0, .little);
        try ow.writeAll(mask.px);
    }
    try std.fs.cwd().writeFile(.{ .sub_path = args[1], .data = out.items });
}

fn textWidth(font: *const font_mod.Font, text: []const u8, size: f32) f32 {
    var wsum: f32 = 0;
    var view = std.unicode.Utf8View.init(text) catch return 0;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| wsum += font.advance(font.glyphIndex(cp), size);
    return wsum;
}

const Mask = struct { w: i32, h: i32, left: i32, top: i32, px: []u8 };

const Placed = struct { g: font_mod.Glyph, x: i32, y: i32 };

/// Draws `text` with the pen starting on a whole pixel and the baseline at row 0.
fn drawLine(a: std.mem.Allocator, font: *const font_mod.Font, text: []const u8, size: f32, lut: *const [256]u8) !Mask {
    var placed = std.ArrayList(Placed).init(a);
    var x0: i32 = std.math.maxInt(i32);
    var y0: i32 = std.math.maxInt(i32);
    var x1: i32 = std.math.minInt(i32);
    var y1: i32 = std.math.minInt(i32);
    var pen: f32 = 0;
    var view = try std.unicode.Utf8View.init(text);
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        const g = font.glyphIndex(cp);
        var whole = @floor(pen);
        var bin: i32 = @intFromFloat(@round((pen - whole) * subpixel_bins));
        if (bin >= subpixel_bins) {
            whole += 1;
            bin = 0;
        }
        const dx = @as(f32, @floatFromInt(bin)) / subpixel_bins;
        const bm = try font.rasterizeShifted(a, g, size, dx);
        pen += font.advance(g, size);
        if (bm.w == 0 or bm.h == 0) continue;
        for (bm.alpha) |*v| v.* = lut[v.*];
        const gx = @as(i32, @intFromFloat(whole)) + bm.left;
        const gy = bm.top;
        try placed.append(.{ .g = bm, .x = gx, .y = gy });
        x0 = @min(x0, gx);
        y0 = @min(y0, gy);
        x1 = @max(x1, gx + @as(i32, @intCast(bm.w)));
        y1 = @max(y1, gy + @as(i32, @intCast(bm.h)));
    }
    if (placed.items.len == 0) return .{ .w = 0, .h = 0, .left = 0, .top = 0, .px = &.{} };
    const w = x1 - x0;
    const h = y1 - y0;
    const px = try a.alloc(u8, @intCast(w * h));
    @memset(px, 0);
    for (placed.items) |p| {
        const gw: usize = p.g.w;
        for (0..p.g.h) |row| {
            for (0..gw) |col| {
                const src: u32 = p.g.alpha[row * gw + col];
                if (src == 0) continue;
                const di: usize = @intCast((p.y - y0 + @as(i32, @intCast(row))) * w + (p.x - x0 + @as(i32, @intCast(col))));
                // Source-over of two coverages, as the rasterizer blends overlapping glyphs.
                const dst: u32 = px[di];
                px[di] = @intCast(src + (dst * (255 - src) + 127) / 255);
            }
        }
    }
    return .{ .w = w, .h = h, .left = x0, .top = y0, .px = px };
}
