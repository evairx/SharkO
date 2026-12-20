const std = @import("std");
const motor = @import("motor");
const w = motor.win32;
const model = motor.deck.model;
const ops = motor.deck.ops;
const raster = motor.deck.pptx.raster;
const state = @import("../state.zig");
const files = @import("../shell/files.zig");

const SlidesState = state.SlidesState;

/// Largest pasted picture side we keep (the PNG encoder's limit).
const max_side: u32 = 8192;
const max_svg_bytes: usize = 100_000;

/// Pastes what another app put on the Windows clipboard: a copied file, a
/// picture (PNG, DIB), SVG markup as an SVG element, plain text as a text box
/// or the <img> of a copied web page. False when the clipboard held nothing
/// usable.
pub fn pasteSystem(s: *SlidesState) bool {
    if (w.getClipboardFiles(s.a)) |list| {
        defer s.a.free(list);
        if (pasteFiles(s, list)) return true;
    }
    if (w.getClipboardBytes(s.a, .png)) |bytes| {
        if (files.insertImageBytes(s, bytes)) return true;
    }
    inline for (.{ w.ClipboardFormat.dibv5, w.ClipboardFormat.dib }) |fmt| {
        if (w.getClipboardBytes(s.a, fmt)) |dib| {
            defer s.a.free(dib);
            if (dibToPng(s.a, dib)) |png| {
                if (files.insertImageBytes(s, png)) return true;
            }
        }
    }
    if (w.getClipboardUtf8(s.a)) |text| {
        defer s.a.free(text);
        if (pasteText(s, text)) return true;
    }
    if (w.getClipboardBytes(s.a, .html)) |html| {
        defer s.a.free(html);
        if (pasteHtml(s, html)) return true;
    }
    return false;
}

fn pasteFiles(s: *SlidesState, list: []const u8) bool {
    var it = std.mem.splitScalar(u8, list, '\n');
    var any = false;
    while (it.next()) |path| {
        const loaded = motor.media.loadBytes(s.a, path, null) catch continue;
        if (loaded.is_svg) {
            defer s.a.free(loaded.data);
            if (addSvg(s, loaded.data)) any = true;
            continue;
        }
        if (files.insertImageBytes(s, loaded.data)) any = true;
    }
    return any;
}

fn stripCarriage(text: []u8) []u8 {
    var n: usize = 0;
    for (text) |c| {
        if (c == '\r') continue;
        text[n] = c;
        n += 1;
    }
    return text[0..n];
}

fn pasteText(s: *SlidesState, text: []u8) bool {
    const clean = stripCarriage(text);
    const trimmed = std.mem.trim(u8, clean, " \t\n\xEF\xBB\xBF");
    if (trimmed.len == 0) return false;
    if (isSvgMarkup(trimmed) and addSvg(s, trimmed)) return true;
    const sl = s.slide() orelse return false;
    s.record(state.editKey("paste", 0));
    const id = ops.addText(s.a, sl, 80, 80, 480, clean, .{}) catch return false;
    if (id == 0) return false;
    if (sl.find(id)) |e| {
        e.body.text.auto_width = true;
        @import("../text_layout.zig").fit(s, e);
    }
    s.selectOnly(id);
    s.changed();
    return true;
}

/// True for text that is a whole SVG document (`<svg ...>`, optionally after
/// an XML header or comments) and ends with `</svg>`.
pub fn isSvgMarkup(text: []const u8) bool {
    const t = std.mem.trim(u8, text, " \t\r\n\xEF\xBB\xBF");
    if (t.len < 10 or t.len > max_svg_bytes) return false;
    if (!motor.media.looksLikeSvgBytes(t)) return false;
    var end = t.len;
    while (end > 0 and t[end - 1] == '>') {
        const close = std.mem.lastIndexOfScalar(u8, t[0..end], '<') orelse return false;
        const tag = t[close..end];
        if (std.ascii.startsWithIgnoreCase(tag, "</svg")) return true;
        if (!std.mem.startsWith(u8, tag, "<!--")) return false;
        end = close;
        while (end > 0 and std.ascii.isWhitespace(t[end - 1])) end -= 1;
    }
    return false;
}

/// Size of a pasted SVG on the slide: its own size, with small icons grown
/// to 240 and large drawings kept inside 60% of the slide.
pub fn svgBox(doc_w: f32, doc_h: f32, cw: f32, ch: f32) [2]f32 {
    const vw = if (doc_w > 0) doc_w else 24;
    const vh = if (doc_h > 0) doc_h else 24;
    const side = @max(vw, vh);
    var k: f32 = 1;
    if (side < 120) k = 240 / side;
    k = @min(k, @min(cw * 0.6 / vw, ch * 0.6 / vh));
    return .{ @max(vw * k, 1), @max(vh * k, 1) };
}

fn addSvg(s: *SlidesState, source: []const u8) bool {
    const src = std.mem.trim(u8, source, " \t\r\n\xEF\xBB\xBF");
    if (src.len == 0 or src.len > max_svg_bytes) return false;
    var doc = motor.svg.parse(s.a, src) catch return false;
    defer doc.deinit();
    if (doc.shapes.items.len == 0) return false;
    const sl = s.slide() orelse return false;
    const size = svgBox(doc.vb_w, doc.vb_h, s.doc.canvas_w, s.doc.canvas_h);
    s.record(state.editKey("paste", 0));
    const id = ops.addSvg(s.a, sl, src, s.doc.theme.ink, (s.doc.canvas_w - size[0]) / 2, (s.doc.canvas_h - size[1]) / 2, size[0], size[1]) catch return false;
    s.selectOnly(id);
    s.changed();
    return true;
}

fn pasteHtml(s: *SlidesState, html: []const u8) bool {
    var buf: [4096]u8 = undefined;
    const src = imgSrc(html, &buf) orelse return false;
    if (std.ascii.startsWithIgnoreCase(src, "data:")) {
        const loaded = motor.media.loadBytes(s.a, src, null) catch return false;
        if (loaded.is_svg) {
            defer s.a.free(loaded.data);
            return addSvg(s, loaded.data);
        }
        return files.insertImageBytes(s, loaded.data);
    }
    if (std.ascii.startsWithIgnoreCase(src, "https://") or std.ascii.startsWithIgnoreCase(src, "http://")) {
        files.fetchImage(s, src);
        return true;
    }
    return false;
}

/// The `src` of the first <img> in the clipboard's HTML, with `&amp;`
/// decoded, written to `out`.
pub fn imgSrc(html: []const u8, out: []u8) ?[]const u8 {
    var at: usize = 0;
    while (std.ascii.indexOfIgnoreCasePos(html, at, "<img")) |i| {
        const tag_end = std.mem.indexOfScalarPos(u8, html, i, '>') orelse return null;
        const tag = html[i..tag_end];
        at = tag_end;
        var p: usize = 0;
        while (std.ascii.indexOfIgnoreCasePos(tag, p, "src")) |k| {
            p = k + 3;
            if (k > 0 and !std.ascii.isWhitespace(tag[k - 1])) continue;
            var j = p;
            while (j < tag.len and std.ascii.isWhitespace(tag[j])) j += 1;
            if (j >= tag.len or tag[j] != '=') continue;
            j += 1;
            while (j < tag.len and std.ascii.isWhitespace(tag[j])) j += 1;
            if (j >= tag.len) return null;
            const quote = tag[j];
            const value = if (quote == '"' or quote == '\'') blk: {
                const close = std.mem.indexOfScalarPos(u8, tag, j + 1, quote) orelse return null;
                break :blk tag[j + 1 .. close];
            } else blk: {
                var e = j;
                while (e < tag.len and !std.ascii.isWhitespace(tag[e])) e += 1;
                break :blk tag[j..e];
            };
            return unescape(value, out);
        }
    }
    return null;
}

fn unescape(value: []const u8, out: []u8) ?[]const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < value.len) {
        if (n >= out.len) return null;
        if (std.mem.startsWith(u8, value[i..], "&amp;")) {
            out[n] = '&';
            i += 5;
        } else {
            out[n] = value[i];
            i += 1;
        }
        n += 1;
    }
    const t = std.mem.trim(u8, out[0..n], " \t\r\n");
    return if (t.len == 0) null else t;
}

fn rd16(b: []const u8, o: usize) u32 {
    return std.mem.readInt(u16, b[o..][0..2], .little);
}

fn rd32(b: []const u8, o: usize) u32 {
    return std.mem.readInt(u32, b[o..][0..4], .little);
}

fn maskShift(mask: u32) u5 {
    if (mask == 0) return 0;
    return @intCast(@ctz(mask));
}

fn maskValue(px: u32, mask: u32) u8 {
    if (mask == 0) return 0;
    const v = (px & mask) >> maskShift(mask);
    const max = mask >> maskShift(mask);
    if (max == 0) return 0;
    return @intCast((v * 255 + max / 2) / max);
}

/// Turns a clipboard DIB (BITMAPINFOHEADER, V4 or V5 header, then pixels)
/// into a PNG with straight alpha. Handles 1/4/8-bit palettes, 16, 24 and
/// 32-bit, BI_RGB and BI_BITFIELDS, top-down and bottom-up rows. A 32-bit
/// picture whose alpha is all zero is opaque.
pub fn dibToPng(a: std.mem.Allocator, dib: []const u8) ?[]u8 {
    if (dib.len < 40) return null;
    const hdr = rd32(dib, 0);
    if (hdr < 40 or hdr > dib.len) return null;
    const width: i32 = @bitCast(rd32(dib, 4));
    const height_raw: i32 = @bitCast(rd32(dib, 8));
    const bpp = rd16(dib, 14);
    const comp = rd32(dib, 16);
    const used = rd32(dib, 32);
    if (width <= 0 or height_raw == 0) return null;
    const pw: u32 = @intCast(width);
    const ph: u32 = @abs(height_raw);
    if (pw > max_side or ph > max_side) return null;
    const top_down = height_raw < 0;
    if (comp != 0 and comp != 3) return null;
    var rm: u32 = 0;
    var gm: u32 = 0;
    var bm: u32 = 0;
    var am: u32 = 0;
    var off: usize = hdr;
    if (comp == 3) {
        if (hdr >= 52) {
            rm = rd32(dib, 40);
            gm = rd32(dib, 44);
            bm = rd32(dib, 48);
            if (hdr >= 56) am = rd32(dib, 52);
        } else {
            if (dib.len < hdr + 12) return null;
            rm = rd32(dib, hdr);
            gm = rd32(dib, hdr + 4);
            bm = rd32(dib, hdr + 8);
            off += 12;
        }
    } else if (bpp == 16) {
        rm = 0x7C00;
        gm = 0x03E0;
        bm = 0x001F;
    } else if (bpp == 32) {
        rm = 0x00FF0000;
        gm = 0x0000FF00;
        bm = 0x000000FF;
        am = 0xFF000000;
    }
    var colors: usize = 0;
    if (bpp <= 8) {
        if (bpp != 1 and bpp != 4 and bpp != 8) return null;
        colors = if (used != 0) @min(used, @as(u32, 1) << @intCast(bpp)) else @as(usize, 1) << @intCast(bpp);
    } else if (bpp != 16 and bpp != 24 and bpp != 32) return null;
    const palette = off;
    off += colors * 4;
    const stride: usize = ((@as(usize, pw) * bpp + 31) / 32) * 4;
    const need = stride * ph;
    // Some apps put the three masks after a V5 header too.
    if (comp == 3 and hdr > 40 and dib.len >= off + 12 + need and dib.len < off + 2 * need) off += 12;
    if (dib.len < off + need) return null;
    const rgba = a.alloc(u8, @as(usize, pw) * ph * 4) catch return null;
    defer a.free(rgba);
    var any_alpha = false;
    for (0..ph) |y| {
        const src_row = if (top_down) y else ph - 1 - y;
        const row = dib[off + src_row * stride ..][0..stride];
        for (0..pw) |x| {
            const o = (y * pw + x) * 4;
            var r: u8 = 0;
            var g: u8 = 0;
            var b: u8 = 0;
            var al: u8 = 255;
            switch (bpp) {
                1, 4, 8 => {
                    const bits: usize = bpp;
                    const bit = x * bits;
                    const byte = row[bit / 8];
                    const shift: u3 = @intCast(8 - bits - bit % 8);
                    const mask: u8 = @intCast((@as(u16, 1) << @intCast(bits)) - 1);
                    const idx: usize = (byte >> shift) & mask;
                    if (idx >= colors) return null;
                    const c = palette + idx * 4;
                    b = dib[c];
                    g = dib[c + 1];
                    r = dib[c + 2];
                },
                24 => {
                    b = row[x * 3];
                    g = row[x * 3 + 1];
                    r = row[x * 3 + 2];
                },
                16 => {
                    const v = rd16(row, x * 2);
                    r = maskValue(v, rm);
                    g = maskValue(v, gm);
                    b = maskValue(v, bm);
                },
                else => {
                    const v = rd32(row, x * 4);
                    r = maskValue(v, rm);
                    g = maskValue(v, gm);
                    b = maskValue(v, bm);
                    al = if (am != 0) maskValue(v, am) else 255;
                    if (al != 0) any_alpha = true;
                },
            }
            rgba[o] = r;
            rgba[o + 1] = g;
            rgba[o + 2] = b;
            rgba[o + 3] = al;
        }
    }
    if (bpp == 32 and !any_alpha) {
        var i: usize = 3;
        while (i < rgba.len) : (i += 4) rgba[i] = 255;
    }
    return raster.encodePng(a, rgba, pw, ph) catch null;
}

test "svg markup is told from plain text" {
    try std.testing.expect(isSvgMarkup("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\"><path d=\"M4 4h16\"/></svg>"));
    try std.testing.expect(isSvgMarkup("  <?xml version=\"1.0\"?>\n<svg viewBox=\"0 0 10 10\"><rect width=\"10\" height=\"10\"/></svg>\n<!-- fin -->\n"));
    try std.testing.expect(!isSvgMarkup("Hola <svg> es una etiqueta"));
    try std.testing.expect(!isSvgMarkup("<svg viewBox=\"0 0 10 10\"><rect/>"));
    try std.testing.expect(!isSvgMarkup("<div><svg></svg></div>"));
}

test "a small icon grows and a big drawing fits the slide" {
    const icon = svgBox(24, 24, 1280, 720);
    try std.testing.expectApproxEqAbs(@as(f32, 240), icon[0], 0.01);
    const big = svgBox(2000, 1000, 1280, 720);
    try std.testing.expect(big[0] <= 1280 * 0.6 + 0.01 and big[1] <= 720 * 0.6 + 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 2), big[0] / big[1], 0.01);
}

test "the first img src of copied html is found and unescaped" {
    var buf: [256]u8 = undefined;
    const html = "Version:0.9\r\n<html><body><!--StartFragment--><img alt=\"x\" src=\"https://i.pinimg.com/a.jpg?w=1&amp;h=2\"><!--EndFragment--></body></html>";
    try std.testing.expectEqualStrings("https://i.pinimg.com/a.jpg?w=1&h=2", imgSrc(html, &buf).?);
    try std.testing.expect(imgSrc("<p>texto</p>", &buf) == null);
    try std.testing.expectEqualStrings("data:image/png;base64,AAAA", imgSrc("<IMG data-src='no' SRC='data:image/png;base64,AAAA'>", &buf).?);
}

test "a bottom-up 24-bit dib becomes a png of the same size" {
    const a = std.testing.allocator;
    var dib: [40 + 8 * 2]u8 = .{0} ** (40 + 8 * 2);
    std.mem.writeInt(u32, dib[0..4], 40, .little);
    std.mem.writeInt(i32, dib[4..8], 2, .little);
    std.mem.writeInt(i32, dib[8..12], 2, .little);
    std.mem.writeInt(u16, dib[12..14], 1, .little);
    std.mem.writeInt(u16, dib[14..16], 24, .little);
    dib[40 + 2] = 0xFF; // bottom row, first pixel red
    const png = dibToPng(a, &dib).?;
    defer a.free(png);
    const size = raster.imageSize(png).?;
    try std.testing.expectEqual(@as(u32, 2), size[0]);
    try std.testing.expectEqual(@as(u32, 2), size[1]);
}

test "a 32-bit dib with an empty alpha channel is opaque" {
    const a = std.testing.allocator;
    var dib: [40 + 4]u8 = .{0} ** 44;
    std.mem.writeInt(u32, dib[0..4], 40, .little);
    std.mem.writeInt(i32, dib[4..8], 1, .little);
    std.mem.writeInt(i32, dib[8..12], -1, .little);
    std.mem.writeInt(u16, dib[14..16], 32, .little);
    dib[40] = 0x10;
    const png = dibToPng(a, &dib).?;
    defer a.free(png);
    try std.testing.expect(raster.imageSize(png) != null);
}
