//! The buttons under the chat's messages.
//!
//! - Copy puts the message's text on the clipboard.
//! - Undo (the user's messages) takes that message and everything after it
//!   out of the chat and out of Codex's conversation, and puts its text, its
//!   files and its slide elements back in the message box to edit and send
//!   again. A reply being written stops.
//! - Regenerate (Codex's replies) drops that reply and everything after it,
//!   cuts the conversation back to the question before it and asks again.

const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const chat = @import("chat.zig");
const chat_log = @import("chat_log.zig");
const chat_refs = @import("chat_refs.zig");
const chat_scroll = @import("chat_scroll.zig");
const codex = @import("../codex.zig");
const codex_chat = @import("codex_chat.zig");
const cmdc_chat = @import("cmdc_chat.zig");
const agy_chat = @import("agy_chat.zig");
const picker = @import("picker.zig");
const ui = motor.ui;
const w = motor.win32;
const AppState = app_state.AppState;

pub fn copy(state: *AppState, index: usize) void {
    if (index >= state.chat_log.len()) return;
    const m = state.chat_log.at(index);
    if (m.str().len == 0) return;
    const text = chat_refs.readableAlloc(state.a, m) orelse return;
    defer state.a.free(text);
    if (w.setClipboardUtf8(state.a, text)) m.copied_ns = w.clockNow();
}

fn takePaths(state: *AppState, m: *const chat_log.Message, out: *[chat_log.max_files]?[]u8) void {
    for (out) |*p| p.* = null;
    for (m.files[0..m.file_count], 0..) |f, i| out[i] = state.a.dupe(u8, f.path) catch null;
}

fn cutHistory(state: *AppState, turns: usize) void {
    if (agy_chat.chosen(state)) {
        agy_chat.cutHistory(state, turns);
    } else if (cmdc_chat.chosen(state)) {
        cmdc_chat.cutHistory(state, turns);
    } else {
        codex_chat.cutHistory(state, turns);
    }
}

pub fn undo(state: *AppState, index: usize) void {
    const log = &state.chat_log;
    if (index >= log.len()) return;
    const m = log.at(index);
    if (m.agent) return;
    var paths: [chat_log.max_files]?[]u8 = undefined;
    takePaths(state, m, &paths);
    defer for (paths) |p| if (p) |owned| state.a.free(owned);
    chat_refs.clear(state);
    const text = chat_refs.restore(state, m) orelse (state.a.dupe(u8, m.str()) catch return);
    defer state.a.free(text);
    cutHistory(state, log.historyTurnsFrom(index));
    log.truncate(index);
    for (0..chat_log.max_files) |i| chat.removeChatFile(state, i);
    for (paths) |p| {
        const path = p orelse continue;
        var item = picker.prepareAttachment(state.a, path, true) catch continue;
        chat.showChatFile(state, &item) catch item.deinit(state.a);
    }
    if (state.sidebar_input) |input| {
        _ = input.value(text);
        ui.requestFocus(input);
    }
    chat_scroll.pin();
}

pub fn regenerate(state: *AppState, index: usize) void {
    const log = &state.chat_log;
    if (index >= log.len() or !log.at(index).agent) return;
    if (!codex_chat.codexChosen(state) and !cmdc_chat.chosen(state) and !agy_chat.chosen(state)) return;
    var ask: ?usize = null;
    var i = index;
    while (i > 0) {
        i -= 1;
        if (!log.at(i).agent) {
            ask = i;
            break;
        }
    }
    const q = ask orelse return;
    const m = log.at(q);
    const said = chat_refs.aiTextAlloc(state.a, m) orelse return;
    defer state.a.free(said);
    const prompt = chat.promptAlloc(state.a, said, m.payload) orelse return;
    defer state.a.free(prompt);
    var files: [chat_log.max_files]codex.wire.FileRef = undefined;
    var n: usize = 0;
    for (m.files[0..m.file_count]) |f| {
        files[n] = .{ .name = f.name, .path = f.path };
        n += 1;
    }
    cutHistory(state, log.historyTurnsFrom(q));
    log.truncate(q + 1);
    log.at(q).in_history = false;
    chat_scroll.pin();
    codex_chat.afterUserMessage(state, prompt, files[0..n]);
    cmdc_chat.afterUserMessage(state, prompt, files[0..n]);
    agy_chat.afterUserMessage(state, prompt, files[0..n]);
}
