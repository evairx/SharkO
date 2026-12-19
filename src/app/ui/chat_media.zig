const std = @import("std");
const motor = @import("motor");
const codex = @import("../codex.zig");
const app_state = @import("app_state.zig");
const attachments = @import("attachments.zig");
const ui_file = @import("../ui.zig");
const ui = motor.ui;
const AppState = app_state.AppState;
const attachment_count = ui_file.attachment_count;
const chat_slots = ui_file.chat_slots;

pub const thumb_px: f32 = 64;
pub const thumb_decode_px: u32 = 128;

pub const Item = struct {
    visible: ui.Store(bool),
    is_image: ui.Store(bool),
    name: ui.Store([]const u8),
    owned_name: ?[]u8 = null,
    image: *ui.Element = undefined,
};

pub const Slot = struct {
    any: ui.Store(bool),
    bubble_shown: ui.Store(bool),
    items: [attachment_count]Item,

    pub fn init(a: std.mem.Allocator) Slot {
        var slot = Slot{
            .any = ui.stores(bool, a, false),
            .bubble_shown = ui.stores(bool, a, false),
            .items = undefined,
        };
        for (&slot.items) |*item| item.* = .{
            .visible = ui.stores(bool, a, false),
            .is_image = ui.stores(bool, a, false),
            .name = ui.stores([]const u8, a, ""),
        };
        return slot;
    }

    pub fn deinit(self: *Slot, a: std.mem.Allocator) void {
        self.any.deinit();
        self.bubble_shown.deinit();
        for (&self.items) |*item| {
            item.visible.deinit();
            item.is_image.deinit();
            item.name.deinit();
            if (item.owned_name) |owned| a.free(owned);
            item.owned_name = null;
        }
    }

    fn clear(self: *Slot, a: std.mem.Allocator) void {
        for (&self.items) |*item| {
            item.visible.set(false);
            item.name.set("");
            if (item.owned_name) |owned| a.free(owned);
            item.owned_name = null;
            item.image.setImageSource("") catch {};
        }
        self.any.set(false);
    }
};

pub fn build(a: std.mem.Allocator, slot: *Slot) !*ui.Element {
    var entries: [attachment_count]*ui.Element = undefined;
    for (&slot.items, 0..) |*item, i| {
        const picture = try ui.image(a, "");
        _ = picture.w(ui.px(thumb_px)).h(ui.px(thumb_px)).flexShrink(0).rounded(12)
            .bgColor(ui.rgba(ui_file.chat_box_bg)).border(1, ui_file.chat_box_border)
            .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 3, .blur = 10, .spread = -4, .color = ui.rgba(0x80010810) } });
        try ui.displayStore(a, picture, &item.is_image, .block, .none);
        item.image = picture;

        const icon = try ui.svg(a, attachments.text_page);
        _ = icon.w(ui.px(13)).h(ui.px(15)).flexShrink(0);
        const name = try ui.textStore([]const u8, a, &item.name, "", "");
        _ = name.fontSize(13).colorHex(ui_file.chat_attach_icon);
        const chip = try ui.div(a);
        _ = chip.h(ui.px(30)).px(12).gap(7).flex().itemsCenter().rounded(999)
            .bgColor(ui.rgba(ui_file.chat_attach_bg)).border(1, ui_file.chat_attach_border)
            .children(&.{ icon, name });
        try ui.displayStore(a, chip, &item.is_image, .none, .flex);

        const entry = try ui.div(a);
        _ = entry.flex().itemsCenter().children(&.{ picture, chip });
        try ui.displayStore(a, entry, &item.visible, .flex, .none);
        entries[i] = entry;
    }
    const strip = try ui.div(a);
    _ = strip.maxW(ui.pct(85)).flex().with(.{ .wrap = true }).with(.{ .justify = .end })
        .itemsCenter().gap(8).children(&entries);
    try ui.displayStore(a, strip, &slot.any, .flex, .none);
    return strip;
}

fn addFile(a: std.mem.Allocator, slot: *Slot, index: usize, label: []const u8, path: []const u8) void {
    const item = &slot.items[index];
    item.name.set("");
    if (item.owned_name) |old| a.free(old);
    item.owned_name = a.dupe(u8, label) catch null;
    item.name.set(item.owned_name orelse "");
    var shows_image = false;
    if (codex.attach.isImageName(label)) {
        if (ui.prepareImageThumbnail(a, path, thumb_decode_px)) |decoded| {
            var prepared = decoded;
            defer prepared.deinit();
            if (prepared.decoded()) {
                if (item.image.setImagePrepared(&prepared)) {
                    shows_image = true;
                } else |_| {}
            }
        } else |_| {}
    }
    item.is_image.set(shows_image);
    item.visible.set(true);
    slot.any.set(true);
}

pub fn showSentChatFiles(state: *AppState, row: usize) void {
    const slot = &state.chat_media[row];
    var shown: usize = 0;
    for (0..attachment_count) |i| {
        if (!state.chat_file_visible[i].get()) continue;
        const path = state.chat_file_paths[i] orelse continue;
        const label = state.chat_file_owned_names[i] orelse attachments.baseName(path);
        addFile(state.a, slot, shown, label, path);
        shown += 1;
    }
}

pub fn homeFiles(state: *AppState, out: *[attachment_count]codex.wire.FileRef) []const codex.wire.FileRef {
    var count: usize = 0;
    for (0..attachment_count) |i| {
        if (!state.attachment_visible[i].get()) continue;
        const path = state.attachment_paths[i] orelse continue;
        out[count] = .{ .name = attachments.baseName(path), .path = path };
        count += 1;
    }
    return out[0..count];
}

pub fn chatFiles(state: *AppState, out: *[attachment_count]codex.wire.FileRef) []const codex.wire.FileRef {
    var count: usize = 0;
    for (0..attachment_count) |i| {
        if (!state.chat_file_visible[i].get()) continue;
        const path = state.chat_file_paths[i] orelse continue;
        out[count] = .{ .name = attachments.baseName(path), .path = path };
        count += 1;
    }
    return out[0..count];
}

pub fn shiftUp(slots: *[chat_slots]Slot, a: std.mem.Allocator) void {
    for (0..chat_slots - 1) |i| moveSlot(&slots[i], &slots[i + 1], a);
}

fn moveSlot(dst: *Slot, src: *Slot, a: std.mem.Allocator) void {
    for (&dst.items, &src.items) |*to, *from| {
        to.name.set("");
        if (to.owned_name) |old| a.free(old);
        to.owned_name = from.owned_name;
        from.owned_name = null;
        to.name.set(to.owned_name orelse "");
        from.name.set("");
        to.image.moveImageFrom(from.image) catch {};
        to.is_image.set(from.is_image.get());
        to.visible.set(from.visible.get());
        from.visible.set(false);
    }
    dst.any.set(src.any.get());
    src.any.set(false);
}

pub fn clearAll(slots: *[chat_slots]Slot, a: std.mem.Allocator) void {
    for (slots) |*slot| slot.clear(a);
}

pub fn syncBubbles(slots: *[chat_slots]Slot, owned: *const [chat_slots]?[]u8) void {
    for (slots, owned) |*slot, text| slot.bubble_shown.set(if (text) |t| t.len > 0 else false);
}
