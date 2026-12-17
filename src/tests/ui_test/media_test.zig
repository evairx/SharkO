const std = @import("std");
const ui = @import("../../ui/ui.zig");
const layout = @import("../../layout.zig");
const font_mod = @import("../../font.zig");
const text = @import("../../ui/text.zig");
const rt = @import("../../ui/render_tree.zig");
const gpu = @import("../../renderer.zig");
const svg_mod = @import("../../svg.zig");
const media_mod = @import("../../media.zig");

test "svg parser and rasterizer render microphone paths with currentColor tinting" {
    const a = std.testing.allocator;
    const mic_svg =
        \\<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round">
        \\  <path stroke="none" d="M0 0h24v24H0z" fill="none" />
        \\  <path d="M9 5a3 3 0 0 1 3 -3a3 3 0 0 1 3 3v5a3 3 0 0 1 -3 3a3 3 0 0 1 -3 -3l0 -5" />
        \\  <path d="M5 10a7 7 0 0 0 14 0" />
        \\  <path d="M8 21l8 0" />
        \\  <path d="M12 17l0 4" />
        \\</svg>
    ;

    var doc = try svg_mod.parse(a, mic_svg);
    defer doc.deinit();

    try std.testing.expectEqual(@as(f32, 20), doc.width);
    try std.testing.expectEqual(@as(f32, 20), doc.height);
    try std.testing.expectEqual(@as(f32, 24), doc.vb_w);
    try std.testing.expect(doc.uses_current_color);
    try std.testing.expectEqual(@as(usize, 4), doc.shapes.items.len);

    const buf = try a.alloc(u8, 20 * 20 * 4);
    defer a.free(buf);
    svg_mod.rasterizeInto(&doc, buf, 20, 20, .{ .r = 1, .g = 1, .b = 1, .a = 1 }, 0);

    var lit_px: usize = 0;
    var i: usize = 0;
    while (i < buf.len) : (i += 4) {
        if (buf[i + 3] > 128) {
            lit_px += 1;
            try std.testing.expectEqual(buf[i + 3], buf[i]);
            try std.testing.expectEqual(buf[i + 3], buf[i + 1]);
            try std.testing.expectEqual(buf[i + 3], buf[i + 2]);
        }
    }
    try std.testing.expect(lit_px > 25);

    svg_mod.rasterizeInto(&doc, buf, 20, 20, .{ .r = 1, .g = 0, .b = 0, .a = 1 }, 0);
    var red_px: usize = 0;
    i = 0;
    while (i < buf.len) : (i += 4) {
        if (buf[i + 3] > 128) {
            red_px += 1;
            try std.testing.expect(buf[i + 2] > 128 and buf[i] == 0 and buf[i + 1] == 0);
        }
    }
    try std.testing.expectEqual(lit_px, red_px);
}

test "media decodes data-uri base64 PNG and base64 SVG without leaks" {
    const a = std.testing.allocator;
    const red_png_uri = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC";
    const loaded_png = try media_mod.loadBytes(a, red_png_uri, null);
    defer a.free(loaded_png.data);
    try std.testing.expect(!loaded_png.is_svg);

    const bmp = try media_mod.decodeRasterImage(a, loaded_png.data);
    defer a.free(bmp.bgra);
    try std.testing.expectEqual(@as(i32, 1), bmp.w);
    try std.testing.expectEqual(@as(i32, 1), bmp.h);
    try std.testing.expectEqual(@as(u8, 0), bmp.bgra[0]);
    try std.testing.expectEqual(@as(u8, 0), bmp.bgra[1]);
    try std.testing.expectEqual(@as(u8, 255), bmp.bgra[2]);
    try std.testing.expectEqual(@as(u8, 255), bmp.bgra[3]);

    const svg_uri = "data:image/svg+xml;base64,PHN2ZyB3aWR0aD0iMTYiIGhlaWdodD0iMTYiPjxjaXJjbGUgY3g9IjgiIGN5PSI4IiByPSI2IiBmaWxsPSIjMDBmZjAwIi8+PC9zdmc+";
    const loaded_svg = try media_mod.loadBytes(a, svg_uri, null);
    defer a.free(loaded_svg.data);
    try std.testing.expect(loaded_svg.is_svg);

    const img_el = try ui.image(a, red_png_uri);
    defer {
        img_el.deinit();
        a.destroy(img_el);
    }
    try std.testing.expect(img_el.media_state != null);
    try std.testing.expectEqual(@as(f32, 1), img_el.media_state.?.nat_w);
    try std.testing.expectEqual(@as(f32, 1), img_el.media_state.?.nat_h);
    try img_el.setImageSource(svg_uri);
    try std.testing.expectEqual(@as(f32, 16), img_el.media_state.?.nat_w);
    try std.testing.expectEqual(@as(f32, 16), img_el.media_state.?.nat_h);
    try img_el.setImageSource("");
    try std.testing.expectEqual(@as(f32, 0), img_el.media_state.?.nat_w);
}

test "icon button uses its fixed outer size and keeps intrinsic SVG sizing" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const icon = try ui.svg(a, "<svg width=\"18\" height=\"18\" viewBox=\"0 0 24 24\"><path d=\"M10 14l11 -11\"/></svg>");
    const button = try ui.button(a, "");
    _ = button.with(.{ .width = ui.px(30) })
        .with(.{ .height = ui.px(30) })
        .p(6)
        .itemsCenter()
        .justifyCenter()
        .children(&.{icon});

    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(100)).h(ui.px(100)).flex().itemsCenter().justifyCenter().children(&.{button});

    var dummy_font = font_mod.Font{};
    var ts = text.Typesetter.init(a, &dummy_font);
    defer ts.deinit();
    rt.resolve(&ts, root, rt.default_color, rt.default_font_size);
    layout.compute(root.node, 100, 100);

    const button_rect = button.node.getRect();
    const icon_rect = icon.node.getRect();
    try std.testing.expectEqual(@as(f32, 30), button_rect.w);
    try std.testing.expectEqual(@as(f32, 30), button_rect.h);
    try std.testing.expectEqual(@as(f32, 18), icon_rect.w);
    try std.testing.expectEqual(@as(f32, 18), icon_rect.h);
    try std.testing.expectEqual(button_rect.x + 6, icon_rect.x);
    try std.testing.expectEqual(button_rect.y + 6, icon_rect.y);
}

test "SVG and image content contain within a stretched element" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const icon = try ui.svg(a, "<svg width=\"20\" height=\"10\" viewBox=\"0 0 20 10\"><path d=\"M0 0h20v10H0z\"/></svg>");
    _ = icon.wFull().hFull();
    const box = try ui.div(a);
    defer {
        box.deinit();
        a.destroy(box);
    }
    _ = box.w(ui.px(40)).h(ui.px(40)).flex().itemsCenter().justifyCenter().children(&.{icon});

    var dummy_font = font_mod.Font{};
    var ts = text.Typesetter.init(a, &dummy_font);
    defer ts.deinit();
    rt.resolve(&ts, box, rt.default_color, rt.default_font_size);
    layout.compute(box.node, 40, 40);
    try std.testing.expectEqual(@as(f32, 40), icon.node.getRect().w);
    try std.testing.expectEqual(@as(f32, 40), icon.node.getRect().h);

    var rr = gpu.Renderer.init(a);
    defer rr.deinit();
    rr.begin(40, 40, 1);
    rt.paint(&rr, &ts, box, 1);

    var image_quad: ?usize = null;
    for (rr.ops.items) |op| {
        if (op.kind == .image) {
            image_quad = @as(usize, op.a) * gpu.floats_per_quad;
            break;
        }
    }
    try std.testing.expect(image_quad != null);
    const quad = image_quad.?;
    try std.testing.expectEqual(@as(f32, 0), rr.verts.items[quad]);
    try std.testing.expectEqual(@as(f32, 10), rr.verts.items[quad + 1]);
    try std.testing.expectEqual(@as(f32, 40), rr.verts.items[quad + 2]);
    try std.testing.expectEqual(@as(f32, 30), rr.verts.items[quad + 3]);
}

fn splitBmp(a: std.mem.Allocator, width: u32, height: u32, split: u32) ![]u8 {
    const row = (width * 3 + 3) & ~@as(u32, 3);
    const size = 54 + row * height;
    const bytes = try a.alloc(u8, size);
    @memset(bytes, 0);
    bytes[0] = 'B';
    bytes[1] = 'M';
    std.mem.writeInt(u32, bytes[2..6], size, .little);
    std.mem.writeInt(u32, bytes[10..14], 54, .little);
    std.mem.writeInt(u32, bytes[14..18], 40, .little);
    std.mem.writeInt(i32, bytes[18..22], @intCast(width), .little);
    std.mem.writeInt(i32, bytes[22..26], @intCast(height), .little);
    std.mem.writeInt(u16, bytes[26..28], 1, .little);
    std.mem.writeInt(u16, bytes[28..30], 24, .little);
    for (0..height) |y| {
        for (0..width) |x| {
            const o = 54 + y * row + x * 3;
            if (x < split) bytes[o + 2] = 255 else bytes[o] = 255;
        }
    }
    return bytes;
}

fn expectPixel(bgra: []const u8, side: usize, x: usize, y: usize, want: [4]u8) !void {
    const o = (y * side + x) * 4;
    try std.testing.expectEqualSlices(u8, &want, bgra[o .. o + 4]);
}

test "image thumbnail: centre square crop, exact box filter, no upscaling" {
    const a = std.testing.allocator;
    const red = [4]u8{ 0, 0, 255, 255 };
    const blue = [4]u8{ 255, 0, 0, 255 };

    const wide = try splitBmp(a, 64, 32, 32);
    defer a.free(wide);
    const thumb = try media_mod.decodeRasterThumbnail(a, wide, 8);
    defer a.free(thumb.bgra);
    try std.testing.expectEqual(@as(i32, 8), thumb.w);
    try std.testing.expectEqual(@as(i32, 8), thumb.h);
    for (0..8) |y| {
        for (0..8) |x| try expectPixel(thumb.bgra, 8, x, y, if (x < 4) red else blue);
    }

    const square = try splitBmp(a, 30, 30, 15);
    defer a.free(square);
    const frac = try media_mod.decodeRasterThumbnail(a, square, 4);
    defer a.free(frac.bgra);
    for (0..4) |y| {
        for (0..4) |x| try expectPixel(frac.bgra, 4, x, y, if (x < 2) red else blue);
    }

    const small = try splitBmp(a, 6, 10, 3);
    defer a.free(small);
    const kept = try media_mod.decodeRasterThumbnail(a, small, 64);
    defer a.free(kept.bgra);
    try std.testing.expectEqual(@as(i32, 6), kept.w);
    try std.testing.expectEqual(@as(i32, 6), kept.h);
}

test "image fit: keeps the whole picture and its proportion, exact box filter, no upscaling" {
    const a = std.testing.allocator;
    const red = [4]u8{ 0, 0, 255, 255 };
    const blue = [4]u8{ 255, 0, 0, 255 };

    try std.testing.expectEqual([2]u32{ 640, 360 }, media_mod.fitSize(1920, 1080, 640));
    try std.testing.expectEqual([2]u32{ 360, 640 }, media_mod.fitSize(1080, 1920, 640));
    try std.testing.expectEqual([2]u32{ 300, 200 }, media_mod.fitSize(300, 200, 640));
    try std.testing.expectEqual([2]u32{ 640, 1 }, media_mod.fitSize(5000, 2, 640));

    const wide = try splitBmp(a, 64, 32, 32);
    defer a.free(wide);
    const fit = try media_mod.decodeRasterFit(a, wide, 16);
    defer a.free(fit.bgra);
    try std.testing.expectEqual(@as(i32, 16), fit.w);
    try std.testing.expectEqual(@as(i32, 8), fit.h);
    for (0..8) |y| {
        for (0..16) |x| try expectPixel(fit.bgra, 16, x, y, if (x < 8) red else blue);
    }

    const small = try splitBmp(a, 6, 10, 3);
    defer a.free(small);
    const kept = try media_mod.decodeRasterFit(a, small, 64);
    defer a.free(kept.bgra);
    try std.testing.expectEqual(@as(i32, 6), kept.w);
    try std.testing.expectEqual(@as(i32, 10), kept.h);
    for (0..10) |y| {
        for (0..6) |x| try expectPixel(kept.bgra, 6, x, y, if (x < 3) red else blue);
    }
}

test "image element thumbnail keeps only the small square in memory" {
    const a = std.testing.allocator;
    const bmp = try splitBmp(a, 400, 300, 200);
    defer a.free(bmp);
    const b64_len = std.base64.standard.Encoder.calcSize(bmp.len);
    const uri = try a.alloc(u8, "data:image/bmp;base64,".len + b64_len);
    defer a.free(uri);
    @memcpy(uri[0.."data:image/bmp;base64,".len], "data:image/bmp;base64,");
    _ = std.base64.standard.Encoder.encode(uri["data:image/bmp;base64,".len..], bmp);

    const img = try ui.image(a, "");
    defer {
        img.deinit();
        a.destroy(img);
    }
    try img.setImageThumbnail(uri, 64);
    const ms = img.media_state.?;
    try std.testing.expectEqual(@as(f32, 64), ms.nat_w);
    try std.testing.expectEqual(@as(f32, 64), ms.nat_h);
    try std.testing.expectEqual(@as(usize, 64 * 64 * 4), ms.owned_bgra.len);

    try img.setImageThumbnail("", 64);
    try std.testing.expectEqual(@as(usize, 0), ms.owned_bgra.len);
}

test "image thumbnail decoded on a worker thread is shown by the element without leaks" {
    const a = std.testing.allocator;
    const bmp = try splitBmp(a, 400, 300, 200);
    defer a.free(bmp);
    const b64_len = std.base64.standard.Encoder.calcSize(bmp.len);
    const uri = try a.alloc(u8, "data:image/bmp;base64,".len + b64_len);
    defer a.free(uri);
    @memcpy(uri[0.."data:image/bmp;base64,".len], "data:image/bmp;base64,");
    _ = std.base64.standard.Encoder.encode(uri["data:image/bmp;base64,".len..], bmp);

    const Worker = struct {
        fn run(allocator: std.mem.Allocator, source: []const u8, out: *anyerror!ui.PreparedImage) void {
            out.* = ui.prepareImageThumbnail(allocator, source, 64);
        }
    };
    var result: anyerror!ui.PreparedImage = error.NotRun;
    const thread = try std.Thread.spawn(.{}, Worker.run, .{ a, uri, &result });
    thread.join();
    var prepared = try result;
    defer prepared.deinit();
    try std.testing.expect(prepared.decoded());

    const img = try ui.image(a, "");
    defer {
        img.deinit();
        a.destroy(img);
    }
    const ms = img.media_state.?;
    try std.testing.expectEqual(@as(f32, 0), ms.nat_w);
    try img.setImagePrepared(&prepared);
    try std.testing.expectEqual(@as(f32, 64), ms.nat_w);
    try std.testing.expectEqual(@as(f32, 64), ms.nat_h);
    try std.testing.expectEqual(@as(usize, 64 * 64 * 4), ms.owned_bgra.len);
    try std.testing.expect(!prepared.decoded());

    var not_image = try ui.prepareImageThumbnail(a, "data:text/plain;base64,aGVsbG8=", 64);
    defer not_image.deinit();
    try std.testing.expect(!not_image.decoded());
}

const line_svg = "<svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"#ffffff\" stroke-width=\"2\"><path d=\"M2 12h20\"/></svg>";

fn rasterLine(a: std.mem.Allocator, src: []const u8, side: i32, min_stroke_scale: f32) ![]u8 {
    var doc = try svg_mod.parse(a, src);
    defer doc.deinit();
    const buf = try a.alloc(u8, @as(usize, @intCast(side * side)) * 4);
    svg_mod.rasterizeInto(&doc, buf, side, side, .{ .r = 1, .g = 1, .b = 1, .a = 1 }, min_stroke_scale);
    return buf;
}

fn alphaAt(bgra: []const u8, side: usize, x: usize, y: usize) u8 {
    return bgra[(y * side + x) * 4 + 3];
}

fn columnCoverage(bgra: []const u8, side: usize, x: usize) f32 {
    var sum: f32 = 0;
    for (0..side) |y| sum += @as(f32, @floatFromInt(alphaAt(bgra, side, x, y))) / 255.0;
    return sum;
}

fn expectRows(bgra: []const u8, side: usize, x: usize, first: usize, count: usize) !void {
    for (0..side) |y| {
        const want: u8 = if (y >= first and y < first + count) 255 else 0;
        try std.testing.expectEqual(want, alphaAt(bgra, side, x, y));
    }
}

test "svg stroke keeps its width in pixels when an icon is drawn smaller than its viewBox" {
    const a = std.testing.allocator;

    const icon_12 = try rasterLine(a, line_svg, 12, 1);
    defer a.free(icon_12);
    try expectRows(icon_12, 12, 6, 5, 2);

    const icon_12_at_150 = try rasterLine(a, line_svg, 18, 1.5);
    defer a.free(icon_12_at_150);
    try expectRows(icon_12_at_150, 18, 9, 8, 3);

    const icon_12_at_125 = try rasterLine(a, line_svg, 15, 1.25);
    defer a.free(icon_12_at_125);
    try std.testing.expectApproxEqAbs(@as(f32, 2.5), columnCoverage(icon_12_at_125, 15, 7), 0.02);

    const icon_48 = try rasterLine(a, line_svg, 48, 1);
    defer a.free(icon_48);
    try expectRows(icon_48, 48, 24, 22, 4);

    const thin_src = "<svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"#ffffff\" stroke-width=\"1.75\"><path d=\"M2 12h20\"/></svg>";
    const thin_16 = try rasterLine(a, thin_src, 16, 1);
    defer a.free(thin_16);
    try std.testing.expectApproxEqAbs(@as(f32, 1.75), columnCoverage(thin_16, 16, 8), 0.02);
}

test "svg straight lines put one edge on the pixel grid and keep their exact width" {
    const a = std.testing.allocator;
    const src = "<svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"#ffffff\" stroke-width=\"1.5\"><path d=\"M2 12h20\"/><path d=\"M12 2v8\"/></svg>";

    const icon_16 = try rasterLine(a, src, 16, 1);
    defer a.free(icon_16);
    for (0..16) |y| {
        const want: u8 = if (y == 7) 255 else if (y == 8) 128 else 0;
        try std.testing.expectEqual(want, alphaAt(icon_16, 16, 3, y));
    }
    for (0..16) |x| {
        const want: u8 = if (x == 7) 255 else if (x == 8) 128 else 0;
        try std.testing.expectEqual(want, alphaAt(icon_16, 16, x, 4));
    }

    const icon_16_at_125 = try rasterLine(a, src, 20, 1.25);
    defer a.free(icon_16_at_125);
    try std.testing.expectEqual(@as(u8, 255), alphaAt(icon_16_at_125, 20, 4, 9));
    try std.testing.expectApproxEqAbs(@as(f32, 1.875), columnCoverage(icon_16_at_125, 20, 4), 0.02);
}

test "svg stroke scales with the drawing like a web image when no minimum is given" {
    const a = std.testing.allocator;

    const image_12 = try rasterLine(a, line_svg, 12, 0);
    defer a.free(image_12);
    try expectRows(image_12, 12, 6, 6, 1);

    const image_16 = try rasterLine(a, line_svg, 16, 0);
    defer a.free(image_16);
    try std.testing.expectApproxEqAbs(@as(f32, 4.0 / 3.0), columnCoverage(image_16, 16, 8), 0.02);

    var fill_doc = try svg_mod.parse(a, "<svg viewBox=\"0 0 24 24\"><path d=\"M2 2h20v20H2z\"/></svg>");
    defer fill_doc.deinit();
    try std.testing.expect(!fill_doc.has_stroke);
    try std.testing.expectEqual(@as(f32, 0.5), svg_mod.strokeScale(&fill_doc, 12, 12, 1));

    var line_doc = try svg_mod.parse(a, line_svg);
    defer line_doc.deinit();
    try std.testing.expect(line_doc.has_stroke);
    try std.testing.expectEqual(@as(f32, 1), svg_mod.strokeScale(&line_doc, 12, 12, 1));
    try std.testing.expectEqual(@as(f32, 2), svg_mod.strokeScale(&line_doc, 48, 48, 1));
}

test "ui.svg icons keep stroke pixels while SVG shown by ui.image scales them" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const icon = try ui.svg(a, line_svg);
    _ = icon.w(ui.px(12)).h(ui.px(12));
    const picture = try ui.image(a, line_svg);
    _ = picture.w(ui.px(12)).h(ui.px(12));
    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(24)).h(ui.px(12)).flex().children(&.{ icon, picture });

    var dummy_font = font_mod.Font{};
    var ts = text.Typesetter.init(a, &dummy_font);
    defer ts.deinit();
    rt.resolve(&ts, root, rt.default_color, rt.default_font_size);
    layout.compute(root.node, 24, 12);

    var rr = gpu.Renderer.init(a);
    defer rr.deinit();
    rr.begin(24, 12, 1);
    rt.paint(&rr, &ts, root, 1);

    const icon_ms = icon.media_state.?;
    const picture_ms = picture.media_state.?;
    try std.testing.expectEqual(@as(i32, 12), icon_ms.cached_w);
    try std.testing.expectEqual(@as(i32, 12), picture_ms.cached_w);
    try expectRows(icon_ms.owned_bgra, 12, 6, 5, 2);
    try expectRows(picture_ms.owned_bgra, 12, 6, 6, 1);

    const first_id = icon_ms.img.id;
    rr.begin(24, 12, 1);
    rt.paint(&rr, &ts, root, 1);
    try std.testing.expectEqual(first_id, icon_ms.img.id);
}
