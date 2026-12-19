const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const ui_file = @import("../ui.zig");
const fx = @import("fx.zig");
const chat_icons = @import("chat_icons.zig");
const ui = motor.ui;

pub const chip_thumb_px: f32 = 24;
pub const name_max_chars: usize = 18;

const ellipsis = "…";
const max_ext_chars: usize = 6;

fn charCount(s: []const u8) usize {
    var n: usize = 0;
    for (s) |byte| {
        if (byte & 0xC0 != 0x80) n += 1;
    }
    return n;
}

fn prefixBytes(s: []const u8, chars: usize) usize {
    var index: usize = 0;
    var seen: usize = 0;
    while (index < s.len and seen < chars) : (seen += 1) {
        index += 1;
        while (index < s.len and s[index] & 0xC0 == 0x80) : (index += 1) {}
    }
    return index;
}

fn previousBoundary(s: []const u8, from: usize) usize {
    var index = from - 1;
    while (index > 0 and s[index] & 0xC0 == 0x80) : (index -= 1) {}
    return index;
}

pub fn shortenMiddle(out: []u8, name: []const u8, max_chars: usize) []const u8 {
    if (charCount(name) <= max_chars) return name;
    const dot = std.mem.lastIndexOfScalar(u8, name, '.');
    var ext: []const u8 = "";
    if (dot) |at| {
        const tail = name[at + 1 ..];
        if (at > 0 and tail.len > 0 and charCount(tail) <= max_ext_chars) ext = tail;
    }
    if (ellipsis.len + ext.len > out.len) return out[0..0];
    const stem = if (ext.len > 0) name[0 .. name.len - ext.len - 1] else name;
    const ext_chars = charCount(ext);
    const budget = if (max_chars > ext_chars + 1) max_chars - ext_chars - 1 else 1;
    var keep = prefixBytes(stem, budget);
    while (keep > 0 and keep + ellipsis.len + ext.len > out.len) keep = previousBoundary(stem, keep);
    @memcpy(out[0..keep], stem[0..keep]);
    @memcpy(out[keep .. keep + ellipsis.len], ellipsis);
    @memcpy(out[keep + ellipsis.len ..][0..ext.len], ext);
    return out[0 .. keep + ellipsis.len + ext.len];
}

pub fn labelAlloc(a: std.mem.Allocator, name: []const u8, max_chars: usize) ![]u8 {
    var buffer: [256]u8 = undefined;
    return a.dupe(u8, shortenMiddle(&buffer, name, max_chars));
}

pub const Tile = struct {
    item: *ui.Element,
    picture: *ui.Element,
    doc_icon: *ui.Element,
};

/// A file waiting in the chat's message box: a small picture (or the file
/// icon) with its name beside it and a button that takes it out.
pub fn build(
    a: std.mem.Allocator,
    name_store: *ui.Store([]const u8),
    is_image: *ui.Store(bool),
    remove_context: *app_state.AttachmentContext,
    on_remove: *const fn (?*anyopaque) void,
) !Tile {
    const picture = try ui.image(a, "");
    _ = picture.w(ui.px(chip_thumb_px)).h(ui.px(chip_thumb_px)).flexShrink(0).rounded(6);
    try ui.displayStore(a, picture, is_image, .block, .none);

    const doc_icon = try ui.svg(a, chat_icons.file_svg);
    _ = doc_icon.w(ui.px(16)).h(ui.px(16)).flexShrink(0);
    const doc_tile = try ui.div(a);
    _ = doc_tile.w(ui.px(chip_thumb_px)).h(ui.px(chip_thumb_px)).flexShrink(0).flex().itemsCenter().justifyCenter()
        .rounded(7).bgColor(ui.rgba(0xFF1B5684)).children(&.{doc_icon});
    try ui.displayStore(a, doc_tile, is_image, .none, .flex);

    const name = try ui.textStore([]const u8, a, name_store, "", "");
    _ = name.fontSize(12.5).colorHex(ui_file.chat_attach_icon);

    const remove_label = try ui.textNode(a, "×");
    _ = remove_label.fontSize(13).colorHex(0xFFFFFF);
    const remove = try ui.button(a, "");
    _ = remove.w(ui.px(18)).h(ui.px(18)).flexShrink(0).rounded(999).bgColor(ui.rgba(0x00000000))
        .children(&.{remove_label})
        .on_click_fn(on_remove, remove_context);
    _ = try fx.hover(a, remove, .{ .bg = 0x00000000, .hover_bg = ui_file.chat_attach_hover_bg, .hover_scale = 1.12, .press_scale = 0.82 });

    const item = try ui.div(a);
    _ = item.h(ui.px(32)).p4(0, 6, 0, 4).gap(7).flexShrink(0).flex().itemsCenter().rounded(10)
        .bgColor(ui.rgba(ui_file.chat_attach_bg)).border(1, ui_file.chat_attach_border).colorHex(ui_file.chat_attach_icon)
        .children(&.{ picture, doc_tile, name, remove });
    return .{ .item = item, .picture = picture, .doc_icon = doc_icon };
}

test "short names stay whole" {
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("foto.png", shortenMiddle(&buffer, "foto.png", 10));
    try std.testing.expectEqualStrings("", shortenMiddle(&buffer, "", 10));
}

test "long names keep the start and the extension" {
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Imagen…jpg", shortenMiddle(&buffer, "Imagen de vacaciones.jpg", 10));
    try std.testing.expectEqualStrings("Ima…jpg", shortenMiddle(&buffer, "Imagen de vacaciones.jpg", 7));
    try std.testing.expectEqualStrings("Prese…pptx", shortenMiddle(&buffer, "Presentación final.pptx", 10));
}

test "tildes and enye count as one character" {
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Camió…jpeg", shortenMiddle(&buffer, "Camión grande.jpeg", 10));
    try std.testing.expectEqualStrings("Año nu…png", shortenMiddle(&buffer, "Año nuevo muy largo.png", 10));
    try std.testing.expectEqualStrings("ñandú…txt", shortenMiddle(&buffer, "ñandú de campo.txt", 9));
}

test "names without an extension are cut at the end" {
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("documen…", shortenMiddle(&buffer, "documentoMuyLargo", 8));
    try std.testing.expectEqualStrings(".gitign…", shortenMiddle(&buffer, ".gitignore_largo", 8));
    try std.testing.expectEqualStrings("informa…", shortenMiddle(&buffer, "información.larguísimaextensión", 8));
}

test "shortened names are always valid utf8 and fit the buffer" {
    var buffer: [12]u8 = undefined;
    const names = [_][]const u8{ "ñññññññññññññññ.png", "áéíóúáéíóúáéíóú", "日本語のファイル名前.jpg", "a.b.c.d.e.f.g.h.i.j.k" };
    for (names) |name| {
        for (1..14) |max| {
            const result = shortenMiddle(&buffer, name, max);
            try std.testing.expect(std.unicode.utf8ValidateSlice(result));
            try std.testing.expect(result.len <= @max(buffer.len, name.len));
        }
    }
}

test "labelAlloc owns an exact copy" {
    const label = try labelAlloc(std.testing.allocator, "Imagen de vacaciones.jpg", 10);
    defer std.testing.allocator.free(label);
    try std.testing.expectEqualStrings("Imagen…jpg", label);
}
