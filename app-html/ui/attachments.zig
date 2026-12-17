const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const ui_file = @import("../ui.zig");
const ui = motor.ui;
const AppState = app_state.AppState;
const attachment_count = ui_file.attachment_count;

pub const card_light_strength: f32 = 0.3;

pub const card_light_lap_seconds: f32 = 7.0;

pub const attachment_card_px: f32 = 76;

pub const attachment_thumb_px: u32 = 2 * @as(u32, @intFromFloat(attachment_card_px));

pub const attachment_max_bytes: u64 = 25 * 1024 * 1024;

pub fn buildAttachmentPreview(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    var cards: [attachment_count]*ui.Element = undefined;
    for (0..attachment_count) |i| {
        const preview_image = try ui.image(a, "");
        _ = preview_image.absolute().inset(0).wFull().hFull().rounded(13);
        try ui.displayStore(a, preview_image, &state.attachment_is_image[i], .block, .none);
        state.attachment_images[i] = preview_image;

        const doc_icon = try ui.svg(a, "");
        _ = doc_icon.absolute().inset(0).wFull().hFull();
        state.attachment_doc_icons[i] = doc_icon;
        const letter = try ui.textStore([]const u8, a, &state.attachment_letters[i], "", "");
        _ = letter.fontSize(16).colorHex(0xFFFFFF).mt(5);
        const page = try ui.div(a);
        _ = page.relative().w(ui.px(32)).h(ui.px(38)).flex().itemsCenter().justifyCenter()
            .children(&.{ doc_icon, letter });
        const name = try ui.textStore([]const u8, a, &state.attachment_names[i], "", "");
        _ = name.fontSize(10).lineHeightPx(12).colorHex(0xD8EAF8);
        const doc_tile = try ui.div(a);
        _ = doc_tile.absolute().inset(0).flexCol().itemsCenter().justifyCenter().gap(5).px(4)
            .children(&.{ page, name });
        try ui.displayStore(a, doc_tile, &state.attachment_is_image[i], .none, .flex);

        const remove_label = try ui.textNode(a, "×");
        _ = remove_label.fontSize(13).colorHex(0xFFFFFF);
        const remove = try ui.button(a, "");
        state.remove_context[i] = .{ .state = state, .index = i };
        _ = remove.absolute().top(4).right(4).z(2).w(ui.px(20)).h(ui.px(20))
            .rounded(999).bgColor(ui.rgba(0xE6061829)).border(1, 0xFF4B7FB2)
            .hover_of(&.{.{ .bg = ui.rgb(0x1D5A8C) }})
            .children(&.{remove_label})
            .on_click_fn(AppState.onRemoveAttachment, &state.remove_context[i]);

        const light = try ui.div(a);
        _ = light.absolute().inset(0).rounded(14);
        try ui.nativeGlowStore(a, light, &state.attachment_glows[i]);

        const card = try ui.div(a);
        _ = card.relative().w(ui.px(attachment_card_px)).h(ui.px(attachment_card_px)).rounded(14)
            .bgColor(ui.rgba(0xFF0E2D4C)).border(1, 0xFF3A73A8)
            .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 6, .blur = 16, .spread = -4, .color = ui.rgba(0x80010810) } })
            .children(&.{ preview_image, doc_tile, light, remove });
        try ui.displayStore(a, card, &state.attachment_visible[i], .block, .none);
        try ui.motionStore(a, card, &state.card_motion[i]);
        cards[i] = card;
    }

    const row = try ui.div(a);
    _ = row.wFull().flex().itemsCenter().with(.{ .justify = .end }).gap(8).children(&.{
        cards[0], cards[1], cards[2], cards[3],
    });
    return row;
}

pub fn firstFreeAttachment(state: *AppState) ?usize {
    for (&state.attachment_visible, 0..) |*visible, i| {
        if (!visible.get()) return i;
    }
    return null;
}

pub fn removeAttachment(state: *AppState, index: usize) void {
    state.attachment_visible[index].set(false);
    state.attachment_names[index].set("");
    state.attachment_letters[index].set("");
    state.attachment_images[index].setImageThumbnail("", attachment_thumb_px) catch {};
    if (state.attachment_owned_names[index]) |name| state.a.free(name);
    state.attachment_owned_names[index] = null;
    if (state.attachment_paths[index]) |path| state.a.free(path);
    state.attachment_paths[index] = null;
}

pub const AttachmentKind = enum { image, svg, pdf, office, text };

pub const AttachmentType = struct {
    ext: []const u8,
    kind: AttachmentKind,
    letter: []const u8 = "",
    page_svg: []const u8 = "",
};

pub fn pageSvg(comptime fill: []const u8, comptime fold: []const u8) []const u8 {
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"32\" height=\"38\" viewBox=\"0 0 32 38\">" ++
        "<path d=\"M5 0h16l11 11v22a5 5 0 0 1-5 5H5a5 5 0 0 1-5-5V5a5 5 0 0 1 5-5z\" fill=\"" ++ fill ++ "\"/>" ++
        "<path d=\"M21 0l11 11h-7a4 4 0 0 1-4-4z\" fill=\"" ++ fold ++ "\"/></svg>";
}

pub const pdf_page = pageSvg("#D9434B", "#F09A9E");

pub const word_page = pageSvg("#2F6FE0", "#93B6F2");

pub const slides_page = pageSvg("#E0762F", "#F2B88F");

pub const sheet_page = pageSvg("#25935A", "#8DD0AB");

pub const text_page = pageSvg("#5D7690", "#AFC0D1");

pub const attachment_types = [_]AttachmentType{
    .{ .ext = ".png", .kind = .image },
    .{ .ext = ".jpg", .kind = .image },
    .{ .ext = ".jpeg", .kind = .image },
    .{ .ext = ".gif", .kind = .image },
    .{ .ext = ".bmp", .kind = .image },
    .{ .ext = ".tif", .kind = .image },
    .{ .ext = ".tiff", .kind = .image },
    .{ .ext = ".svg", .kind = .svg },
    .{ .ext = ".pdf", .kind = .pdf, .letter = "P", .page_svg = pdf_page },
    .{ .ext = ".docx", .kind = .office, .letter = "D", .page_svg = word_page },
    .{ .ext = ".pptx", .kind = .office, .letter = "P", .page_svg = slides_page },
    .{ .ext = ".xlsx", .kind = .office, .letter = "X", .page_svg = sheet_page },
    .{ .ext = ".csv", .kind = .text, .letter = "C", .page_svg = sheet_page },
    .{ .ext = ".txt", .kind = .text, .letter = "T", .page_svg = text_page },
    .{ .ext = ".md", .kind = .text, .letter = "M", .page_svg = text_page },
};

pub const picker_filter = blk: {
    var all: []const u8 = "";
    var images: []const u8 = "";
    var documents: []const u8 = "";
    for (attachment_types) |t| {
        const pattern = "*" ++ t.ext;
        all = all ++ (if (all.len > 0) ";" else "") ++ pattern;
        if (t.kind == .image or t.kind == .svg) {
            images = images ++ (if (images.len > 0) ";" else "") ++ pattern;
        } else {
            documents = documents ++ (if (documents.len > 0) ";" else "") ++ pattern;
        }
    }
    const utf8 = "Imágenes y documentos\x00" ++ all ++ "\x00Imágenes\x00" ++ images ++
        "\x00Documentos\x00" ++ documents ++ "\x00\x00";
    @setEvalBranchQuota(20_000);
    break :blk std.unicode.utf8ToUtf16LeStringLiteral(utf8);
};

pub fn attachmentType(name: []const u8) ?AttachmentType {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return null;
    for (attachment_types) |t| {
        if (std.ascii.eqlIgnoreCase(name[dot..], t.ext)) return t;
    }
    return null;
}

pub fn baseName(path: []const u8) []const u8 {
    const separator = std.mem.lastIndexOfAny(u8, path, "\\/");
    return if (separator) |at| path[at + 1 ..] else path;
}

pub const PickedAttachment = struct {
    kind: AttachmentType,
    short_name: []u8,
    path: []u8,
    image: ?ui.PreparedImage,
    for_chat: bool,

    pub fn deinit(self: *PickedAttachment, a: std.mem.Allocator) void {
        a.free(self.short_name);
        a.free(self.path);
        if (self.image) |*image| image.deinit();
    }
};
