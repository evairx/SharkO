const std = @import("std");
const build_options = @import("build_options");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const attachments = @import("attachments.zig");
const attachment_preview = @import("attachment_preview.zig");
const ui_file = @import("../ui.zig");
const ui = motor.ui;
const chat_fx = @import("chat_fx.zig");
const codex_chat = @import("codex_chat.zig");
const dev_console = build_options.devtools;
const AppState = app_state.AppState;
const baseName = attachments.baseName;
const PickedAttachment = attachments.PickedAttachment;
const attachment_count = ui_file.attachment_count;
const chat_slots = ui_file.chat_slots;
const chat_box_bg = ui_file.chat_box_bg;
const chat_box_border = ui_file.chat_box_border;
const chat_attach_bg = ui_file.chat_attach_bg;
const chat_attach_border = ui_file.chat_attach_border;
const chat_attach_icon = ui_file.chat_attach_icon;
const chat_list_pad_bottom = ui_file.chat_list_pad_bottom;

pub const chat_media_px: f32 = 56;

pub fn buildFirstMessageMedia(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    var items: [attachment_count]*ui.Element = undefined;
    for (0..attachment_count) |i| {
        const picture = try ui.image(a, "");
        _ = picture.w(ui.px(chat_media_px)).h(ui.px(chat_media_px)).flexShrink(0).rounded(10)
            .bgColor(ui.rgba(chat_box_bg)).border(1, chat_box_border)
            .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 3, .blur = 10, .spread = -4, .color = ui.rgba(0x80010810) } });
        try ui.displayStore(a, picture, &state.first_media_is_image[i], .block, .none);
        state.first_media_images[i] = picture;

        const name = try ui.textStore([]const u8, a, &state.first_media_names[i], "", "");
        _ = name.fontSize(13).colorHex(chat_attach_icon);
        const chip = try ui.div(a);
        _ = chip.h(ui.px(30)).px(12).flex().itemsCenter().rounded(999)
            .bgColor(ui.rgba(chat_attach_bg)).border(1, chat_attach_border)
            .children(&.{name});
        try ui.displayStore(a, chip, &state.first_media_is_image[i], .none, .flex);

        const item = try ui.div(a);
        _ = item.flex().itemsCenter().children(&.{ picture, chip });
        try ui.displayStore(a, item, &state.first_media_visible[i], .flex, .none);
        items[i] = item;
    }
    const strip = try ui.div(a);
    _ = strip.maxW(ui.pct(85)).flex().with(.{ .wrap = true }).with(.{ .justify = .end })
        .itemsCenter().gap(8).children(&items);
    try ui.displayStore(a, strip, &state.first_media_any, .flex, .none);
    return strip;
}

pub fn moveAttachmentsToChat(state: *AppState) bool {
    var shown: usize = 0;
    for (0..attachment_count) |i| {
        if (!state.attachment_visible[i].get()) continue;
        const is_image = state.attachment_is_image[i].get();
        state.first_media_names[shown].set("");
        if (state.first_media_owned_names[shown]) |old| state.a.free(old);
        state.first_media_owned_names[shown] = null;
        if (is_image) {
            state.first_media_images[shown].moveImageFrom(state.attachment_images[i]) catch continue;
        } else {
            const path = state.attachment_paths[i] orelse continue;
            const label = state.a.dupe(u8, baseName(path)) catch continue;
            state.first_media_owned_names[shown] = label;
            state.first_media_names[shown].set(label);
        }
        state.first_media_is_image[shown].set(is_image);
        state.first_media_visible[shown].set(true);
        shown += 1;
    }
    state.first_media_any.set(shown > 0);
    return shown > 0;
}

pub fn clearFirstMedia(state: *AppState) void {
    for (0..attachment_count) |i| {
        state.first_media_visible[i].set(false);
        state.first_media_names[i].set("");
        if (state.first_media_owned_names[i]) |owned| state.a.free(owned);
        state.first_media_owned_names[i] = null;
        state.first_media_images[i].setImageSource("") catch {};
    }
    state.first_media_any.set(false);
    state.first_text_shown.set(true);
}

pub fn sendChatMessage(state: *AppState, value: []const u8) void {
    const trimmed = std.mem.trim(u8, value, " \t\r\n");
    const has_files = state.chat_files_any.get();
    if (trimmed.len == 0 and !has_files) return;
    if (codex_chat.blocksSend(state)) return;
    if (dev_console) {
        for (state.chat_file_paths, 0..) |path, index| {
            if (!state.chat_file_visible[index].get()) continue;
            if (path) |full| state.console.attachment(baseName(full), full);
        }
        state.console.message(trimmed);
    }
    if (trimmed.len > 0) {
        appendChat(state, trimmed);
    } else {
        appendChatFileNames(state);
    }
    for (0..attachment_count) |index| removeChatFile(state, index);
    if (state.sidebar_input) |input| _ = input.value("");
    codex_chat.afterUserMessage(state, trimmed);
}

pub fn appendChatFileNames(state: *AppState) void {
    var names = std.ArrayListUnmanaged(u8){};
    defer names.deinit(state.a);
    for (state.chat_file_paths, 0..) |path, index| {
        if (!state.chat_file_visible[index].get()) continue;
        const full = path orelse continue;
        if (names.items.len > 0) names.appendSlice(state.a, ", ") catch return;
        names.appendSlice(state.a, baseName(full)) catch return;
    }
    if (names.items.len > 0) appendChat(state, names.items);
}

pub fn showChatFile(state: *AppState, item: *PickedAttachment) !void {
    const index = for (&state.chat_file_visible, 0..) |*visible, i| {
        if (!visible.get()) break i;
    } else return error.NoFreeSlot;
    const name = baseName(item.path);
    const label = try attachment_preview.labelAlloc(state.a, name, attachment_preview.name_max_chars);
    errdefer state.a.free(label);
    const shows_image = item.image != null;
    if (item.image) |*prepared| {
        try state.chat_file_images[index].setImagePrepared(prepared);
    } else {
        try state.chat_file_icons[index].setImageSource(item.kind.page_svg);
    }
    const path = item.path;
    item.path = item.path[0..0];
    item.deinit(state.a);

    state.chat_file_names[index].set("");
    if (state.chat_file_owned_names[index]) |old| state.a.free(old);
    state.chat_file_owned_names[index] = label;
    state.chat_file_names[index].set(label);
    if (state.chat_file_paths[index]) |old| state.a.free(old);
    state.chat_file_paths[index] = path;
    state.chat_file_is_image[index].set(shows_image);
    state.chat_file_visible[index].set(true);
    state.chat_files_any.set(true);
}

pub fn removeChatFile(state: *AppState, index: usize) void {
    state.chat_file_visible[index].set(false);
    state.chat_file_names[index].set("");
    state.chat_file_is_image[index].set(false);
    state.chat_file_images[index].setImageSource("") catch {};
    if (state.chat_file_owned_names[index]) |name| state.a.free(name);
    state.chat_file_owned_names[index] = null;
    if (state.chat_file_paths[index]) |path| state.a.free(path);
    state.chat_file_paths[index] = null;
    var any = false;
    for (&state.chat_file_visible) |*visible| any = any or visible.get();
    state.chat_files_any.set(any);
}

pub fn appendChat(state: *AppState, text: []const u8) void {
    appendChatRow(state, text, false);
}

pub fn appendAgentChat(state: *AppState, text: []const u8) void {
    appendChatRow(state, text, true);
}

fn shiftRowsUp(state: *AppState) ?[]u8 {
    const dropped = state.chat_owned[0];
    std.mem.copyForwards(?[]u8, state.chat_owned[0 .. chat_slots - 1], state.chat_owned[1..]);
    std.mem.copyForwards(bool, state.chat_roles[0 .. chat_slots - 1], state.chat_roles[1..]);
    state.chat_owned[chat_slots - 1] = null;
    state.chat_roles[chat_slots - 1] = false;
    state.chat_count -= 1;
    return dropped;
}

fn appendChatRow(state: *AppState, text: []const u8, agent: bool) void {
    const copy = state.a.dupe(u8, text) catch return;
    var dropped: ?[]u8 = null;
    if (state.chat_count == chat_slots) {
        chat_fx.shiftUp(oldestRowSpan(state));
        dropped = shiftRowsUp(state);
        clearFirstMedia(state);
    }
    state.chat_owned[state.chat_count] = copy;
    state.chat_roles[state.chat_count] = agent;
    state.chat_count += 1;
    syncChat(state, dropped);
    chat_fx.popIn(state.chat_count - 1);
}

/// Height the list loses when its first row leaves: the row plus the gap.
fn oldestRowSpan(state: *AppState) f32 {
    const r = state.chat_rows[0].node.getRect();
    return if (r.h > 0) r.h + ui_file.chat_list_gap else 0;
}

pub fn dropOldestChat(state: *AppState) void {
    if (state.chat_count == 0) return;
    chat_fx.shiftUp(oldestRowSpan(state));
    const dropped = shiftRowsUp(state);
    clearFirstMedia(state);
    syncChat(state, dropped);
}

pub fn clearChat(state: *AppState) void {
    for (&state.chat_texts) |*chat_text| chat_text.set("");
    for (&state.chat_owned) |*message| {
        if (message.*) |owned| state.a.free(owned);
        message.* = null;
    }
    state.chat_roles = .{false} ** chat_slots;
    for (&state.chat_agent) |*agent| agent.set(false);
    state.chat_count = 0;
    for (&state.chat_visible) |*visible| visible.set(false);
    clearFirstMedia(state);
}

pub fn syncChat(state: *AppState, dropped: ?[]u8) void {
    for (&state.chat_texts) |*chat_text| chat_text.set("");
    if (dropped) |owned| state.a.free(owned);
    for (0..chat_slots) |i| {
        state.chat_texts[i].set(state.chat_owned[i] orelse "");
        state.chat_agent[i].set(state.chat_roles[i]);
        state.chat_visible[i].set(i < state.chat_count);
    }
}

pub fn replaceLastChat(state: *AppState, text: []const u8) void {
    if (state.chat_count == 0) return;
    const index = state.chat_count - 1;
    const copy = state.a.dupe(u8, text) catch return;
    state.chat_texts[index].set(copy);
    if (state.chat_owned[index]) |old| state.a.free(old);
    state.chat_owned[index] = copy;
}

pub fn fitChat(state: *AppState) void {
    if (state.chat_count < 2 or !state.workspace_shown.get()) return;
    const area = state.chat_area orelse return;
    const ab = area.node.getRect();
    if (ab.h <= 0) return;
    const last = state.chat_rows[state.chat_count - 1].node.getRect();
    if (last.h > 0 and last.y + last.h > ab.y + ab.h - chat_list_pad_bottom + 0.5) dropOldestChat(state);
}
