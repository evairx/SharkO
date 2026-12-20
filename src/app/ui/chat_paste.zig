//! Ctrl+V in the chat box and in the first screen's box: a copied picture
//! (a screenshot, "Copy image" in a browser) or copied files become
//! attachments, exactly like the "+" picker, so the agent gets and sees
//! them. Plain text is left to the input, which pastes it as words.

const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const picker = @import("picker.zig");
const clip = @import("slides/input/clip.zig");

const w = motor.win32;
const AppState = app_state.AppState;

/// Folder under data\ that keeps pasted pictures (they stay, because the
/// sent message and the slide tools refer to them by path).
pub const pastes_dir = "pastes";

pub fn onChatPaste(ctx: ?*anyopaque) bool {
    const state: *AppState = @ptrCast(@alignCast(ctx orelse return false));
    return paste(state, true);
}

pub fn onHomePaste(ctx: ?*anyopaque) bool {
    const state: *AppState = @ptrCast(@alignCast(ctx orelse return false));
    return paste(state, false);
}

/// True when the clipboard held files or a picture and they were attached
/// (or refused because every slot is taken): the input then pastes nothing.
fn paste(state: *AppState, for_chat: bool) bool {
    const a = state.a;
    if (w.getClipboardFiles(a)) |list| {
        defer a.free(list);
        var it = std.mem.splitScalar(u8, list, '\n');
        var any = false;
        while (it.next()) |path| {
            if (path.len == 0) continue;
            if (attach(state, path, for_chat)) any = true;
        }
        if (any) picker.showPickedAttachments(state);
        return true;
    }
    // Text wins over a picture copied along with it (Office copies both).
    if (w.getClipboardUtf8(a)) |text| {
        defer a.free(text);
        if (std.mem.trim(u8, text, " \t\r\n").len > 0) return false;
    }
    const png = pictureBytes(a) orelse return false;
    defer a.free(png);
    const path = savePicture(a, png) catch return true;
    defer a.free(path);
    if (attach(state, path, for_chat)) picker.showPickedAttachments(state);
    return true;
}

fn attach(state: *AppState, path: []const u8, for_chat: bool) bool {
    var item = picker.prepareAttachment(state.a, path, for_chat) catch return false;
    if (!picker.queuePicked(state, item)) {
        item.deinit(state.a);
        return false;
    }
    return true;
}

/// The clipboard's picture as PNG bytes (PNG as is, a DIB converted).
fn pictureBytes(a: std.mem.Allocator) ?[]u8 {
    if (w.getClipboardBytes(a, .png)) |bytes| return bytes;
    inline for (.{ w.ClipboardFormat.dibv5, w.ClipboardFormat.dib }) |fmt| {
        if (w.getClipboardBytes(a, fmt)) |dib| {
            defer a.free(dib);
            if (clip.dibToPng(a, dib)) |png| return png;
        }
    }
    return null;
}

/// Writes the picture to data\pastes\pasted-image-<time>.png and returns
/// its path.
fn savePicture(a: std.mem.Allocator, png: []const u8) ![]u8 {
    const data = try motor.deck.store.dataDir(a);
    defer a.free(data);
    const folder = try std.fs.path.join(a, &.{ data, pastes_dir });
    defer a.free(folder);
    try std.fs.cwd().makePath(folder);
    var name_buf: [64]u8 = undefined;
    const name = try pictureName(&name_buf, std.time.milliTimestamp());
    const path = try std.fs.path.join(a, &.{ folder, name });
    errdefer a.free(path);
    const file = try std.fs.createFileAbsolute(path, .{ .truncate = true });
    defer file.close();
    try file.writeAll(png);
    return path;
}

pub fn pictureName(buf: []u8, ms: i64) ![]const u8 {
    return std.fmt.bufPrint(buf, "pasted-image-{d}.png", .{ms});
}

test "pasted pictures get an English, unique name" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("pasted-image-1734700000000.png", try pictureName(&buf, 1734700000000));
}
