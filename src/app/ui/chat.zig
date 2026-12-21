const std = @import("std");
const build_options = @import("build_options");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const attachments = @import("attachments.zig");
const attachment_preview = @import("attachment_preview.zig");
const chat_icons = @import("chat_icons.zig");
const chat_log = @import("chat_log.zig");
const chat_refs = @import("chat_refs.zig");
const chat_scroll = @import("chat_scroll.zig");
const ui_file = @import("../ui.zig");
const codex = @import("../codex.zig");
const codex_chat = @import("codex_chat.zig");
const cmdc_chat = @import("cmdc_chat.zig");
const agy_chat = @import("agy_chat.zig");
const ui = motor.ui;
const w = motor.win32;
const dev_console = build_options.devtools;
const AppState = app_state.AppState;
const baseName = attachments.baseName;
const PickedAttachment = attachments.PickedAttachment;
const attachment_count = ui_file.attachment_count;

/// The text that goes to the assistant: what the user wrote, in their own
/// language, then the English block with the slide elements they handed
/// over (if any). With a block, the user's words go in their own tags too,
/// so the two never mix.
pub fn promptAlloc(a: std.mem.Allocator, text: []const u8, payload: ?[]const u8) ?[]u8 {
    const p = payload orelse return a.dupe(u8, text) catch null;
    if (text.len == 0) return a.dupe(u8, p) catch null;
    return std.mem.concat(a, u8, &.{ "<user_message>\n", text, "\n</user_message>\n\n", p }) catch null;
}

fn composerFiles(state: *AppState, out: *[attachment_count]codex.wire.FileRef) []const codex.wire.FileRef {
    var count: usize = 0;
    for (0..attachment_count) |i| {
        if (!state.chat_file_visible[i].get()) continue;
        const path = state.chat_file_paths[i] orelse continue;
        out[count] = .{ .name = baseName(path), .path = path };
        count += 1;
    }
    return out[0..count];
}

fn homeFiles(state: *AppState, out: *[attachment_count]codex.wire.FileRef) []const codex.wire.FileRef {
    var count: usize = 0;
    for (0..attachment_count) |i| {
        if (!state.attachment_visible[i].get()) continue;
        const path = state.attachment_paths[i] orelse continue;
        out[count] = .{ .name = baseName(path), .path = path };
        count += 1;
    }
    return out[0..count];
}

/// Adds the user's message with its files and chips, and hands it to the
/// assistant. Returns false when nothing was sent.
fn post(state: *AppState, c: *const chat_refs.Composed, files: []const codex.wire.FileRef, with_refs: bool) bool {
    const payload = if (with_refs) chat_refs.payloadAlloc(state, c) else null;
    if (c.bubble.len == 0 and files.len == 0 and payload == null) return false;
    if (dev_console) {
        for (files) |f| state.console.attachment(f.name, f.path);
        state.console.message(c.readable);
    }
    const index = state.chat_log.push(false, c.bubble, w.clockNow()) orelse {
        if (payload) |p| state.a.free(p);
        return false;
    };
    const m = state.chat_log.at(index);
    for (files) |f| {
        const kind = attachments.attachmentType(f.name);
        const is_image = if (kind) |t| t.kind == .image or t.kind == .svg else false;
        m.addFile(state.a, f.path, f.name, is_image);
    }
    if (with_refs) chat_refs.moveToMessage(state, m, c);
    m.payload = payload;
    chat_scroll.pin();
    const prompt = promptAlloc(state.a, c.ai, payload) orelse return true;
    defer state.a.free(prompt);
    if (payload != null) chat_refs.logPayload(state, prompt);
    codex_chat.afterUserMessage(state, prompt, files);
    cmdc_chat.afterUserMessage(state, prompt, files);
    agy_chat.afterUserMessage(state, prompt, files);
    return true;
}

/// The stop button: the agent's turn ends where it is. What it already
/// wrote and did stays in the chat, marked as stopped.
pub fn stopReply(state: *AppState) void {
    if (dev_console) state.console.write("[chat] detenido por el usuario\n");
    if (agy_chat.chosen(state)) {
        agy_chat.stop(state);
    } else if (cmdc_chat.chosen(state)) {
        cmdc_chat.stop(state);
    } else {
        codex_chat.stop(state);
    }
}

pub fn sendChatMessage(state: *AppState, value: []const u8) void {
    const trimmed = std.mem.trim(u8, value, " \t\r\n");
    var c = chat_refs.compose(state, trimmed) catch return;
    defer c.deinit(state.a);
    // While the agent asks something, what the user sends is the answer.
    if (state.questions.isOpen()) {
        if (c.readable.len == 0) return;
        if (state.questions.answerText(c.readable)) {
            if (state.sidebar_input) |input| _ = input.value("");
            chat_refs.clear(state);
        }
        return;
    }
    if (codex_chat.blocksSend(state) or cmdc_chat.blocksSend(state) or agy_chat.blocksSend(state)) return;
    var buf: [attachment_count]codex.wire.FileRef = undefined;
    const files = composerFiles(state, &buf);
    if (!post(state, &c, files, true)) return;
    for (0..attachment_count) |index| removeChatFile(state, index);
    chat_refs.clear(state);
    if (state.sidebar_input) |input| _ = input.value("");
}

/// The first screen's message opens a new chat with it and its files.
pub fn sendFromHome(state: *AppState, trimmed: []const u8) void {
    clearChat(state);
    var c = chat_refs.plain(state, trimmed) catch return;
    defer c.deinit(state.a);
    var buf: [attachment_count]codex.wire.FileRef = undefined;
    _ = post(state, &c, homeFiles(state, &buf), false);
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
        try state.chat_file_icons[index].setImageSource(chat_icons.file_svg);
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
    state.syncComposerChips();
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
    state.syncComposerChips();
}

pub fn appendChat(state: *AppState, text: []const u8) void {
    _ = state.chat_log.push(false, text, w.clockNow());
    chat_scroll.pin();
}

pub fn appendAgentChat(state: *AppState, text: []const u8) void {
    _ = state.chat_log.push(true, text, w.clockNow());
}

pub fn clearChat(state: *AppState) void {
    state.chat_log.clear();
    chat_scroll.reset();
}

pub fn replaceLastChat(state: *AppState, text: []const u8) void {
    const m = state.chat_log.last() orelse return;
    m.setText(state.a, text);
    m.sent_ns = w.clockNow();
}

test "the prompt keeps the user's words first and apart from the context" {
    const a = std.testing.allocator;
    const p = promptAlloc(a, "hola", "<selected_elements>\nE\n</selected_elements>").?;
    defer a.free(p);
    try std.testing.expectEqualStrings("<user_message>\nhola\n</user_message>\n\n<selected_elements>\nE\n</selected_elements>", p);
    const q = promptAlloc(a, "", "[E]").?;
    defer a.free(q);
    try std.testing.expectEqualStrings("[E]", q);
    const r = promptAlloc(a, "solo texto", null).?;
    defer a.free(r);
    try std.testing.expectEqualStrings("solo texto", r);
}
