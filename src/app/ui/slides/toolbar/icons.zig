const std = @import("std");
const motor = @import("motor");
const gpu = motor.renderer;
const svg = motor.svg;
const pool_mod = @import("../paint/pool.zig");

fn stroke(comptime w: []const u8, comptime inner: []const u8) []const u8 {
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"" ++ w ++ "\" stroke-linecap=\"round\" stroke-linejoin=\"round\">" ++ inner ++ "</svg>";
}

fn t(comptime inner: []const u8) []const u8 {
    return stroke("2", inner);
}

fn side(comptime edge: []const u8) []const u8 {
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><g opacity=\"0.4\" stroke-width=\"1.4\"><path d=\"M7 4h2.5M12 4h2.5M17 4h1a2 2 0 0 1 2 2\"/><path d=\"M20 9v2.5M20 14v2.5M20 19a2 2 0 0 1 -2 1h-1\"/><path d=\"M14.5 20h-2.5M9.5 20h-2.5M4.5 19.5a2 2 0 0 1 -.5 -1.5v-1\"/><path d=\"M4 14.5v-2.5M4 9.5v-2.5M4.5 4.5a2 2 0 0 1 1.5 -.5\"/></g><path d=\"" ++ edge ++ "\" stroke-width=\"2.8\"/></svg>";
}

pub const Icon = enum(u8) {
    trash,
    chevron_left,
    chevron_right,
    typography,
    caret_down,
    search,
    text_size,
    minus,
    plus,
    bold,
    italic,
    underline,
    link,
    list,
    cancel,
    list_numbers,
    list_details,
    list_letters,
    list_check,
    align_left,
    align_center,
    align_right,
    align_justify,
    x,
    background,
    border_weight,
    line_solid,
    line_dashed,
    line_dotted,
    side_all,
    side_top,
    side_right,
    side_bottom,
    side_left,
    border_corner,
    radius_sm,
    corners_split,
    corner_tl,
    corner_tr,
    corner_bl,
    corner_br,
    row_insert,
    stack_middle,
    layer_front,
    layer_up,
    layer_down,
    layer_back,
    spark,
    chevron_down,
    check,
    angle,
    color_picker,
    rotate,
    lock,
    lock_open,
    eye,
    eye_off,
    photo,
    stack,
    qrcode,
};

pub fn source(ic: Icon) []const u8 {
    return switch (ic) {
        .trash => t("<path d=\"M4 7l16 0\"/><path d=\"M10 11l0 6\"/><path d=\"M14 11l0 6\"/><path d=\"M5 7l1 12a2 2 0 0 0 2 2h8a2 2 0 0 0 2 -2l1 -12\"/><path d=\"M9 7v-3a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v3\"/>"),
        .lock => t("<path d=\"M5 13a2 2 0 0 1 2 -2h10a2 2 0 0 1 2 2v6a2 2 0 0 1 -2 2h-10a2 2 0 0 1 -2 -2v-6\"/><path d=\"M11 16a1 1 0 1 0 2 0a1 1 0 0 0 -2 0\"/><path d=\"M8 11v-4a4 4 0 1 1 8 0v4\"/>"),
        .lock_open => t("<path d=\"M3 13a2 2 0 0 1 2 -2h10a2 2 0 0 1 2 2v6a2 2 0 0 1 -2 2h-10a2 2 0 0 1 -2 -2l0 -6\"/><path d=\"M9 16a1 1 0 1 0 2 0a1 1 0 0 0 -2 0\"/><path d=\"M13 11v-4a4 4 0 1 1 8 0v4\"/>"),
        .eye => t("<path d=\"M10 12a2 2 0 1 0 4 0a2 2 0 0 0 -4 0\"/><path d=\"M21 12c-2.4 4 -5.4 6 -9 6c-3.6 0 -6.6 -2 -9 -6c2.4 -4 5.4 -6 9 -6c3.6 0 6.6 2 9 6\"/>"),
        .eye_off => t("<path d=\"M10.585 10.587a2 2 0 0 0 2.829 2.828\"/><path d=\"M16.681 16.673a8.717 8.717 0 0 1 -4.681 1.327c-3.6 0 -6.6 -2 -9 -6c1.272 -2.12 2.712 -3.678 4.32 -4.674m2.86 -1.146a9.055 9.055 0 0 1 1.82 -.18c3.6 0 6.6 2 9 6c-.666 1.11 -1.379 2.067 -2.138 2.87\"/><path d=\"M3 3l18 18\"/>"),
        .qrcode => @import("../shell/qr.zig").svg_qr,
        .photo => t("<path d=\"M15 8h.01\"/><path d=\"M3 6a3 3 0 0 1 3 -3h12a3 3 0 0 1 3 3v12a3 3 0 0 1 -3 3h-12a3 3 0 0 1 -3 -3v-12z\"/><path d=\"M3 16l5 -5c.928 -.893 2.072 -.893 3 0l5 5\"/><path d=\"M14 14l1 -1c.928 -.893 2.072 -.893 3 0l3 3\"/>"),
        .stack => t("<path d=\"M12 4l-8 4l8 4l8 -4l-8 -4\"/><path d=\"M4 12l8 4l8 -4\"/><path d=\"M4 16l8 4l8 -4\"/>"),
        .chevron_left => t("<path d=\"M15 6l-6 6l6 6\"/>"),
        .chevron_right => t("<path d=\"M9 6l6 6l-6 6\"/>"),
        .typography => t("<path d=\"M4 20l3 0\"/><path d=\"M14 20l7 0\"/><path d=\"M6.9 15l6.9 0\"/><path d=\"M10.2 6.3l5.8 13.7\"/><path d=\"M5 20l6 -16l2 0l7 16\"/>"),
        .caret_down => "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\" fill=\"currentColor\"><path d=\"M18 9c.852 0 1.297 .986 .783 1.623l-.076 .084l-6 6a1 1 0 0 1 -1.32 .083l-.094 -.083l-6 -6l-.083 -.094l-.054 -.077l-.054 -.096l-.017 -.036l-.027 -.067l-.032 -.108l-.01 -.053l-.01 -.06l-.004 -.057v-.118l.005 -.058l.009 -.06l.01 -.052l.032 -.108l.027 -.067l.07 -.132l.065 -.09l.073 -.081l.094 -.083l.077 -.054l.096 -.054l.036 -.017l.067 -.027l.108 -.032l.053 -.01l.06 -.01l.057 -.004l12.059 -.002z\"/></svg>",
        .search => t("<path d=\"M10 10m-7 0a7 7 0 1 0 14 0a7 7 0 1 0 -14 0\"/><path d=\"M21 21l-6 -6\"/>"),
        .text_size => t("<path d=\"M3 7v-2h13v2\"/><path d=\"M10 5v14\"/><path d=\"M12 19h-4\"/><path d=\"M15 13v-1h6v1\"/><path d=\"M18 12v7\"/><path d=\"M17 19h2\"/>"),
        .minus => t("<path d=\"M5 12l14 0\"/>"),
        .plus => t("<path d=\"M12 5l0 14\"/><path d=\"M5 12l14 0\"/>"),
        .bold => t("<path d=\"M7 5h6a3.5 3.5 0 0 1 0 7h-6l0 -7\"/><path d=\"M13 12h1a3.5 3.5 0 0 1 0 7h-7v-7\"/>"),
        .italic => t("<path d=\"M11 5l6 0\"/><path d=\"M7 19l6 0\"/><path d=\"M14 5l-4 14\"/>"),
        .underline => t("<path d=\"M7 5v5a5 5 0 0 0 10 0v-5\"/><path d=\"M5 19h14\"/>"),
        .link => t("<path d=\"M9 15l6 -6\"/><path d=\"M11 6l.463 -.536a5 5 0 0 1 7.071 7.072l-.534 .464\"/><path d=\"M13 18l-.397 .534a5.068 5.068 0 0 1 -7.127 0a4.972 4.972 0 0 1 0 -7.071l.524 -.463\"/>"),
        .list => t("<path d=\"M9 6l11 0\"/><path d=\"M9 12l11 0\"/><path d=\"M9 18l11 0\"/><path d=\"M5 6l0 .01\"/><path d=\"M5 12l0 .01\"/><path d=\"M5 18l0 .01\"/>"),
        .cancel => t("<path d=\"M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0\"/><path d=\"M18.364 5.636l-12.728 12.728\"/>"),
        .list_numbers => t("<path d=\"M11 6h9\"/><path d=\"M11 12h9\"/><path d=\"M12 18h8\"/><path d=\"M4 16a2 2 0 1 1 4 0c0 .591 -.5 1 -1 1.5l-3 2.5h4\"/><path d=\"M6 10v-6l-2 2\"/>"),
        .list_details => t("<path d=\"M13 5h8\"/><path d=\"M13 9h5\"/><path d=\"M13 15h8\"/><path d=\"M13 19h5\"/><path d=\"M3 5a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v4a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1l0 -4\"/><path d=\"M3 15a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v4a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1l0 -4\"/>"),
        .list_letters => t("<path d=\"M11 6h9\"/><path d=\"M11 12h9\"/><path d=\"M11 18h9\"/><path d=\"M4 10v-4.5a1.5 1.5 0 0 1 3 0v4.5\"/><path d=\"M4 8h3\"/><path d=\"M4 20h1.5a1.5 1.5 0 0 0 0 -3h-1.5h1.5a1.5 1.5 0 0 0 0 -3h-1.5v6\"/>"),
        .list_check => t("<path d=\"M3.5 5.5l1.5 1.5l2.5 -2.5\"/><path d=\"M3.5 11.5l1.5 1.5l2.5 -2.5\"/><path d=\"M3.5 17.5l1.5 1.5l2.5 -2.5\"/><path d=\"M11 6l9 0\"/><path d=\"M11 12l9 0\"/><path d=\"M11 18l9 0\"/>"),
        .align_left => t("<path d=\"M4 4v16\"/><path d=\"M8 6h12\"/><path d=\"M8 12h6\"/><path d=\"M8 18h10\"/>"),
        .align_center => t("<path d=\"M4 6l16 0\"/><path d=\"M8 12l8 0\"/><path d=\"M6 18l12 0\"/>"),
        .align_right => t("<path d=\"M20 4v16\"/><path d=\"M4 6h12\"/><path d=\"M10 12h6\"/><path d=\"M6 18h10\"/>"),
        .align_justify => t("<path d=\"M4 6H20\"/><path d=\"M10 12L20 12\"/><path d=\"M4 12H7\"/><path d=\"M4 18H14\"/><path d=\"M17 18H20\"/>"),
        .x => t("<path d=\"M18 6l-12 12\"/><path d=\"M6 6l12 12\"/>"),
        .background => t("<path d=\"M4 8l4 -4\"/><path d=\"M14 4l-10 10\"/><path d=\"M4 20l16 -16\"/><path d=\"M20 10l-10 10\"/><path d=\"M20 16l-4 4\"/>"),
        .border_weight => "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-linecap=\"round\"><path d=\"M4 6h16\" stroke-width=\"1.5\"/><path d=\"M4 12h16\" stroke-width=\"2.5\"/><path d=\"M4 18h16\" stroke-width=\"3.75\"/></svg>",
        .line_solid => t("<path d=\"M5 12l14 0\"/>"),
        .line_dashed => t("<path d=\"M5 12h2\"/><path d=\"M17 12h2\"/><path d=\"M11 12h2\"/>"),
        .line_dotted => t("<path d=\"M4 12v.01\"/><path d=\"M8 12v.01\"/><path d=\"M12 12v.01\"/><path d=\"M16 12v.01\"/><path d=\"M20 12v.01\"/>"),
        .side_all => stroke("2.2", "<rect x=\"4\" y=\"4\" width=\"16\" height=\"16\" rx=\"2\"/>"),
        .side_top => side("M5 4h14"),
        .side_right => side("M20 5v14"),
        .side_bottom => side("M5 20h14"),
        .side_left => side("M4 5v14"),
        .border_corner, .radius_sm => t("<path d=\"M4 20c0 -6.559 0 -9.838 1.628 -12.162a9 9 0 0 1 2.21 -2.21c2.324 -1.628 5.602 -1.628 12.162 -1.628\"/>"),
        .corners_split => t("<path d=\"M4 8v-2a2 2 0 0 1 2 -2h2\"/><path d=\"M4 16v2a2 2 0 0 0 2 2h2\"/><path d=\"M16 4h2a2 2 0 0 1 2 2v2\"/><path d=\"M16 20h2a2 2 0 0 0 2 -2v-2\"/>"),
        .corner_tl => stroke("2.2", "<path d=\"M5 17V9a4 4 0 0 1 4-4h8\"/>"),
        .corner_tr => stroke("2.2", "<path d=\"M7 5h8a4 4 0 0 1 4 4v8\"/>"),
        .corner_bl => stroke("2.2", "<path d=\"M5 7v8a4 4 0 0 0 4 4h8\"/>"),
        .corner_br => stroke("2.2", "<path d=\"M7 19h8a4 4 0 0 0 4-4V7\"/>"),
        .row_insert => t("<path d=\"M20 6v4a1 1 0 0 1 -1 1h-14a1 1 0 0 1 -1 -1v-4a1 1 0 0 1 1 -1h14a1 1 0 0 1 1 1z\"/><path d=\"M12 15l0 4\"/><path d=\"M14 17l-4 0\"/>"),
        .stack_middle => t("<path d=\"M16 10l4 -2l-8 -4l-8 4l4 2\"/><path d=\"M12 12l-4 -2l-4 2l8 4l8 -4l-4 -2l-4 2\" fill=\"currentColor\"/><path d=\"M8 14l-4 2l8 4l8 -4l-4 -2\"/>"),
        .layer_front => t("<path d=\"M12 10l0 10\"/><path d=\"M12 10l4 4\"/><path d=\"M12 10l-4 4\"/><path d=\"M4 4l16 0\"/>"),
        .layer_up => t("<path d=\"M12 5l0 14\"/><path d=\"M16 9l-4 -4\"/><path d=\"M8 9l4 -4\"/>"),
        .layer_down => t("<path d=\"M12 5l0 14\"/><path d=\"M16 15l-4 4\"/><path d=\"M8 15l4 4\"/>"),
        .layer_back => t("<path d=\"M12 4l0 10\"/><path d=\"M12 14l4 -4\"/><path d=\"M12 14l-4 -4\"/><path d=\"M4 20l16 0\"/>"),
        .spark => t("<path d=\"M11.614 19.972c-1.335 -.052 -2.673 -.369 -3.914 -.972l-4.7 1l1.3 -3.9c-2.324 -3.437 -1.426 -7.872 2.1 -10.374c3.526 -2.501 8.59 -2.296 11.845 .48c1.84 1.57 2.78 3.686 2.769 5.814\"/><path d=\"M19 22.5a4.75 4.75 0 0 1 3.5 -3.5a4.75 4.75 0 0 1 -3.5 -3.5a4.75 4.75 0 0 1 -3.5 3.5a4.75 4.75 0 0 1 3.5 3.5\"/>"),
        .chevron_down => stroke("2.2", "<path d=\"M6 9l6 6l6 -6\"/>"),
        .check => stroke("2.4", "<path d=\"M5 12l5 5l10 -10\"/>"),
        .angle => stroke("1.6", "<path d=\"M21 19h-18l9 -15\"/><path d=\"M20.615 15.171h.015\"/><path d=\"M19.515 11.771h.015\"/><path d=\"M17.715 8.671h.015\"/><path d=\"M15.415 5.971h.015\"/>"),
        .color_picker => t("<path d=\"M11 7l6 6\"/><path d=\"M4 16l11.7 -11.7a1 1 0 0 1 1.4 0l2.6 2.6a1 1 0 0 1 0 1.4l-11.7 11.7h-4v-4z\"/>"),
        .rotate => t("<path d=\"M20 11a8.1 8.1 0 0 0 -15.5 -2m-.5 -4v4h4\"/><path d=\"M4 13a8.1 8.1 0 0 0 15.5 2m.5 4v-4h-4\"/>"),
    };
}

fn quant(v: f32) u64 {
    return @intFromFloat(std.math.clamp(@round(v * 4), 0, 4095));
}

pub const Cache = struct {
    a: std.mem.Allocator,
    pool: *pool_mod.Pool,

    pub fn get(self: *Cache, rr: *gpu.Renderer, ic: Icon, px_f: f32, c: u32) ?*gpu.Image {
        _ = rr;
        const px: usize = @intFromFloat(std.math.clamp(@round(px_f), 4, 128));
        const key: u64 = (0x1C0 << 48) | (@as(u64, @intFromEnum(ic)) << 40) | (@as(u64, px) << 32) | c;
        if (self.pool.find(key)) |img| return img;
        const slot = self.pool.alloc(key, px, px) orelse return null;
        var doc = svg.parse(self.a, source(ic)) catch return slot.img;
        defer doc.deinit();
        const col = svg.Rgba{
            .r = @as(f32, @floatFromInt((c >> 16) & 0xFF)) / 255,
            .g = @as(f32, @floatFromInt((c >> 8) & 0xFF)) / 255,
            .b = @as(f32, @floatFromInt(c & 0xFF)) / 255,
            .a = @as(f32, @floatFromInt(c >> 24)) / 255,
        };
        svg.rasterizeInto(&doc, slot.px, @intCast(px), @intCast(px), col, 1);
        return slot.img;
    }

    pub fn checker(self: *Cache, w_f: f32, h_f: f32, cell_f: f32, r_f: f32, dark: u32, light: u32) ?*gpu.Image {
        const w: usize = @intFromFloat(std.math.clamp(@ceil(w_f), 1, 1024));
        const h: usize = @intFromFloat(std.math.clamp(@ceil(h_f), 1, 1024));
        const cell = @max(cell_f, 1);
        const key: u64 = (0xC4E << 52) | (@as(u64, w) << 40) | (@as(u64, h) << 28) | (quant(cell) << 16) | (quant(r_f) << 4) | 1;
        if (self.pool.find(key)) |img| return img;
        const slot = self.pool.alloc(key, w, h) orelse return null;
        const fw: f32 = @floatFromInt(w);
        const fh: f32 = @floatFromInt(h);
        const r = @min(r_f, @min(fw, fh) / 2);
        for (0..h) |yi| {
            for (0..w) |xi| {
                const px = @as(f32, @floatFromInt(xi)) + 0.5;
                const py = @as(f32, @floatFromInt(yi)) + 0.5;
                const cx: u32 = @intFromFloat(@floor(px / cell));
                const cy: u32 = @intFromFloat(@floor(py / cell));
                const c = if ((cx + cy) % 2 == 1) dark else light;
                const dx = @max(@max(r - px, px - (fw - r)), 0);
                const dy = @max(@max(r - py, py - (fh - r)), 0);
                const d = @sqrt(dx * dx + dy * dy) - r;
                const cover = if (r <= 0) 1 else std.math.clamp(0.5 - d, 0, 1);
                const o = (yi * w + xi) * 4;
                slot.px[o + 0] = @intFromFloat(@as(f32, @floatFromInt(c & 0xFF)) * cover);
                slot.px[o + 1] = @intFromFloat(@as(f32, @floatFromInt((c >> 8) & 0xFF)) * cover);
                slot.px[o + 2] = @intFromFloat(@as(f32, @floatFromInt((c >> 16) & 0xFF)) * cover);
                slot.px[o + 3] = @intFromFloat(255 * cover);
            }
        }
        return slot.img;
    }

    pub fn hueBar(self: *Cache, w_f: f32, h_f: f32) ?*gpu.Image {
        const w: usize = @intFromFloat(std.math.clamp(@ceil(w_f), 1, 1024));
        const h: usize = @intFromFloat(std.math.clamp(@ceil(h_f), 1, 1024));
        const key: u64 = (0x4E5 << 52) | (@as(u64, w) << 32) | (@as(u64, h) << 12) | 3;
        if (self.pool.find(key)) |img| return img;
        const slot = self.pool.alloc(key, w, h) orelse return null;
        const color = @import("color.zig");
        const fw: f32 = @floatFromInt(w);
        const fh: f32 = @floatFromInt(h);
        const r = fh / 2;
        for (0..h) |yi| {
            for (0..w) |xi| {
                const px = @as(f32, @floatFromInt(xi)) + 0.5;
                const py = @as(f32, @floatFromInt(yi)) + 0.5;
                const rgb = color.fromHsv(.{ .h = px / fw * 360, .s = 1, .v = 1 });
                const dx = @max(@max(r - px, px - (fw - r)), 0);
                const dy = @max(@max(r - py, py - (fh - r)), 0);
                const cover = std.math.clamp(0.5 - (@sqrt(dx * dx + dy * dy) - r), 0, 1);
                const o = (yi * w + xi) * 4;
                slot.px[o + 0] = @intFromFloat(@as(f32, @floatFromInt(rgb[2])) * cover);
                slot.px[o + 1] = @intFromFloat(@as(f32, @floatFromInt(rgb[1])) * cover);
                slot.px[o + 2] = @intFromFloat(@as(f32, @floatFromInt(rgb[0])) * cover);
                slot.px[o + 3] = @intFromFloat(255 * cover);
            }
        }
        return slot.img;
    }
};

test "every icon parses" {
    for (std.enums.values(Icon)) |ic| {
        var doc = try svg.parse(std.testing.allocator, source(ic));
        doc.deinit();
    }
}
