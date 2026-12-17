const std = @import("std");
const constants = @import("constants.zig");
const user32 = @import("user32.zig");
const kernel32 = @import("kernel32.zig");
const CF_UNICODETEXT = constants.CF_UNICODETEXT;
const GMEM_MOVEABLE = constants.GMEM_MOVEABLE;
const OpenClipboard = user32.OpenClipboard;
const CloseClipboard = user32.CloseClipboard;
const EmptyClipboard = user32.EmptyClipboard;
const GetClipboardData = user32.GetClipboardData;
const SetClipboardData = user32.SetClipboardData;
const GlobalAlloc = kernel32.GlobalAlloc;
const GlobalFree = kernel32.GlobalFree;
const GlobalLock = kernel32.GlobalLock;
const GlobalUnlock = kernel32.GlobalUnlock;

pub fn getClipboardUtf8(a: std.mem.Allocator) ?[]u8 {
    if (OpenClipboard(null) == 0) return null;
    defer _ = CloseClipboard();
    const h = GetClipboardData(CF_UNICODETEXT) orelse return null;
    const ptr = GlobalLock(h) orelse return null;
    defer _ = GlobalUnlock(h);
    const wptr: [*:0]const u16 = @ptrCast(@alignCast(ptr));
    const wslice = std.mem.span(wptr);
    return std.unicode.utf16LeToUtf8Alloc(a, wslice) catch null;
}

pub fn setClipboardUtf8(a: std.mem.Allocator, text: []const u8) bool {
    const wslice = std.unicode.utf8ToUtf16LeAllocZ(a, text) catch return false;
    defer a.free(wslice);
    const byte_len = (wslice.len + 1) * @sizeOf(u16);
    const h = GlobalAlloc(GMEM_MOVEABLE, byte_len) orelse return false;
    var transferred = false;
    defer {
        if (!transferred) _ = GlobalFree(h);
    }
    const dst = GlobalLock(h) orelse return false;
    const dst_u16: [*]u16 = @ptrCast(@alignCast(dst));
    @memcpy(dst_u16[0 .. wslice.len + 1], wslice[0 .. wslice.len + 1]);
    _ = GlobalUnlock(h);
    if (OpenClipboard(null) == 0) return false;
    defer _ = CloseClipboard();
    if (EmptyClipboard() == 0) return false;
    if (SetClipboardData(CF_UNICODETEXT, h) == null) return false;
    transferred = true;
    return true;
}
