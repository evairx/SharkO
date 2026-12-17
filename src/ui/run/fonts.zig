const std = @import("std");
const font_mod = @import("../../font.zig");
const w = @import("../../win32.zig");

pub const FontMapping = struct {
    fnt: *font_mod.Font,
    data: []const u8,
    mapped: bool,
};

pub fn mapFileReadOnlyW(path_w: [*:0]const u16) ?[]const u8 {
    const h_raw = w.CreateFileW(path_w, w.GENERIC_READ, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, w.FILE_ATTRIBUTE_NORMAL, null);
    if (h_raw == w.INVALID_HANDLE_VALUE) return null;
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(h_raw)));
    defer _ = w.CloseHandle(h);

    var sz: w.LARGE_INTEGER = undefined;
    if (w.GetFileSizeEx(h, &sz) == 0 or sz.QuadPart <= 0 or sz.QuadPart > (64 << 20)) return null;
    const mapping = w.CreateFileMappingW(h, null, w.PAGE_READONLY, 0, 0, null) orelse return null;
    defer _ = w.CloseHandle(mapping);
    const view = w.MapViewOfFile(mapping, w.FILE_MAP_READ, 0, 0, 0) orelse return null;
    const ptr: [*]const u8 = @ptrCast(view);
    return ptr[0..@intCast(sz.QuadPart)];
}

pub fn readFileAllocW(a: std.mem.Allocator, path_w: [*:0]const u16) ?[]u8 {
    const h_raw = w.CreateFileW(path_w, w.GENERIC_READ, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, w.FILE_ATTRIBUTE_NORMAL, null);
    if (h_raw == w.INVALID_HANDLE_VALUE) return null;
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(h_raw)));
    defer _ = w.CloseHandle(h);

    var sz: w.LARGE_INTEGER = undefined;
    if (w.GetFileSizeEx(h, &sz) == 0 or sz.QuadPart <= 0 or sz.QuadPart > (64 << 20)) return null;
    const total: usize = @intCast(sz.QuadPart);
    const buf = a.alloc(u8, total) catch return null;
    var off: usize = 0;
    while (off < total) {
        const chunk: u32 = @intCast(@min(total - off, 1 << 24));
        var got: u32 = 0;
        if (w.ReadFile(h, buf.ptr + off, chunk, &got, null) == 0 or got == 0) {
            a.free(buf);
            return null;
        }
        off += got;
    }
    return buf;
}

pub fn loadCustomFont(a: std.mem.Allocator, raw: []const u8) !FontMapping {
    const owned: []u8 = if (font_mod.isWoffContainer(raw))
        try font_mod.unpackWoff(a, raw)
    else
        try a.dupe(u8, raw);
    errdefer a.free(owned);
    const f = try a.create(font_mod.Font);
    errdefer a.destroy(f);
    f.* = try font_mod.Font.parse(owned);
    return .{ .fnt = f, .data = owned, .mapped = false };
}

pub fn loadSystemFont(a: std.mem.Allocator) !FontMapping {
    var path_buf: [512]u16 = undefined;
    var base_len: usize = w.GetEnvironmentVariableW(w.utf16z("WINDIR"), &path_buf, 384);
    if (base_len == 0 or base_len >= 384) {
        const def = std.unicode.utf8ToUtf16LeStringLiteral("C:\\Windows");
        @memcpy(path_buf[0..def.len], def);
        base_len = def.len;
    }
    const suffixes = [_][]const u16{
        std.unicode.utf8ToUtf16LeStringLiteral("\\Fonts\\segoeui.ttf"),
        std.unicode.utf8ToUtf16LeStringLiteral("\\Fonts\\arial.ttf"),
    };
    for (suffixes) |suf| {
        if (base_len + suf.len + 1 > path_buf.len) continue;
        @memcpy(path_buf[base_len .. base_len + suf.len], suf);
        path_buf[base_len + suf.len] = 0;
        const path_w: [*:0]const u16 = @ptrCast(&path_buf[0]);
        if (mapFileReadOnlyW(path_w)) |mapped| {
            const f = a.create(font_mod.Font) catch {
                _ = w.UnmapViewOfFile(mapped.ptr);
                return error.OutOfMemory;
            };
            f.* = font_mod.Font.parse(mapped) catch {
                a.destroy(f);
                _ = w.UnmapViewOfFile(mapped.ptr);
                continue;
            };
            return .{ .fnt = f, .data = mapped, .mapped = true };
        }
        if (readFileAllocW(a, path_w)) |data| {
            const f = a.create(font_mod.Font) catch {
                a.free(data);
                return error.OutOfMemory;
            };
            f.* = font_mod.Font.parse(data) catch {
                a.destroy(f);
                a.free(data);
                continue;
            };
            return .{ .fnt = f, .data = data, .mapped = false };
        }
    }
    return error.NoFont;
}
