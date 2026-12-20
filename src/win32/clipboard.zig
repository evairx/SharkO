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

const IsClipboardFormatAvailable = user32.IsClipboardFormatAvailable;
const RegisterClipboardFormatW = user32.RegisterClipboardFormatW;
const GlobalSize = kernel32.GlobalSize;

const CF_DIB: u32 = 8;
const CF_HDROP: u32 = 15;
const CF_DIBV5: u32 = 17;
const max_clip_bytes: usize = 64 << 20;

/// Clipboard formats read as raw bytes (images and HTML).
pub const Format = enum {
    png,
    dibv5,
    dib,
    html,

    fn id(self: Format) u32 {
        return switch (self) {
            .png => RegisterClipboardFormatW(std.unicode.utf8ToUtf16LeStringLiteral("PNG")),
            .dibv5 => CF_DIBV5,
            .dib => CF_DIB,
            .html => RegisterClipboardFormatW(std.unicode.utf8ToUtf16LeStringLiteral("HTML Format")),
        };
    }
};

/// Changes every time any app writes to the clipboard.
pub fn clipboardSequence() u32 {
    return user32.GetClipboardSequenceNumber();
}

fn copyHandle(a: std.mem.Allocator, h: @import("types.zig").HANDLE) ?[]u8 {
    const size = GlobalSize(h);
    if (size == 0 or size > max_clip_bytes) return null;
    const ptr = GlobalLock(h) orelse return null;
    defer _ = GlobalUnlock(h);
    const src: [*]const u8 = @ptrCast(ptr);
    return a.dupe(u8, src[0..size]) catch null;
}

/// The clipboard's data in one format, or null when it has none.
pub fn getClipboardBytes(a: std.mem.Allocator, format: Format) ?[]u8 {
    const fid = format.id();
    if (fid == 0 or IsClipboardFormatAvailable(fid) == 0) return null;
    if (OpenClipboard(null) == 0) return null;
    defer _ = CloseClipboard();
    const h = GetClipboardData(fid) orelse return null;
    return copyHandle(a, h);
}

/// Paths of the files copied in the Explorer (UTF-8, newline separated), or
/// null when the clipboard holds no files.
pub fn getClipboardFiles(a: std.mem.Allocator) ?[]u8 {
    if (IsClipboardFormatAvailable(CF_HDROP) == 0) return null;
    if (OpenClipboard(null) == 0) return null;
    defer _ = CloseClipboard();
    const h = GetClipboardData(CF_HDROP) orelse return null;
    const raw = copyHandle(a, h) orelse return null;
    defer a.free(raw);
    return parseDropFiles(a, raw);
}

/// Reads a DROPFILES block (offset of the list, then wide or ANSI paths ended
/// by an empty one) into newline separated UTF-8 paths.
pub fn parseDropFiles(a: std.mem.Allocator, raw: []const u8) ?[]u8 {
    if (raw.len < 20) return null;
    const off = std.mem.readInt(u32, raw[0..4], .little);
    const wide = std.mem.readInt(u32, raw[16..20], .little) != 0;
    if (off < 20 or off >= raw.len) return null;
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    var i: usize = off;
    if (wide) {
        var start = i;
        while (i + 1 < raw.len) : (i += 2) {
            const c = std.mem.readInt(u16, raw[i..][0..2], .little);
            if (c != 0) continue;
            if (i == start) break;
            const n = (i - start) / 2;
            const units = a.alloc(u16, n) catch return null;
            defer a.free(units);
            for (0..n) |k| units[k] = std.mem.readInt(u16, raw[start + 2 * k ..][0..2], .little);
            const utf8 = std.unicode.utf16LeToUtf8Alloc(a, units) catch return null;
            defer a.free(utf8);
            if (out.items.len > 0) out.append(a, '\n') catch return null;
            out.appendSlice(a, utf8) catch return null;
            start = i + 2;
        }
    } else {
        var start = i;
        while (i < raw.len) : (i += 1) {
            if (raw[i] != 0) continue;
            if (i == start) break;
            if (out.items.len > 0) out.append(a, '\n') catch return null;
            out.appendSlice(a, raw[start..i]) catch return null;
            start = i + 1;
        }
    }
    if (out.items.len == 0) {
        out.deinit(a);
        return null;
    }
    return out.toOwnedSlice(a) catch null;
}

test "drop files list reads wide paths" {
    const a = std.testing.allocator;
    var raw: [20 + 2 * 12]u8 = .{0} ** (20 + 2 * 12);
    std.mem.writeInt(u32, raw[0..4], 20, .little);
    std.mem.writeInt(u32, raw[16..20], 1, .little);
    const paths = "C:\\a.png\x00b\x00\x00";
    for (paths, 0..) |c, k| raw[20 + 2 * k] = c;
    const got = parseDropFiles(a, &raw).?;
    defer a.free(got);
    try std.testing.expectEqualStrings("C:\\a.png\nb", got);
}
