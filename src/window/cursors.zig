const std = @import("std");
const w = @import("../win32.zig");
const r = @import("../renderer.zig");
const svg = @import("../svg.zig");

pub const count = @typeInfo(r.Cursor).@"enum".fields.len;

const size = 32;
const rotate_svg = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24'><g fill='none' stroke-linecap='round' stroke-linejoin='round'><path d='M7 15.5A8 8 0 0 1 15.5 7' stroke='#ffffff' stroke-width='3.6'/><path d='M4.8 13.8L7 16.5L9.4 14M13.8 4.8L16.5 7L14 9.4' stroke='#ffffff' stroke-width='3.6'/><path d='M7 15.5A8 8 0 0 1 15.5 7' stroke='#111827' stroke-width='1.75'/><path d='M4.8 13.8L7 16.5L9.4 14M13.8 4.8L16.5 7L14 9.4' stroke='#111827' stroke-width='1.75'/></g></svg>";

fn system(id: usize) ?w.HCURSOR {
    return w.LoadCursorW(null, id);
}

fn turnInto(src: []const u8, dst: []u8, quarter: u2) void {
    for (0..size) |y| {
        for (0..size) |x| {
            const sx, const sy = switch (quarter) {
                0 => .{ x, y },
                1 => .{ y, size - 1 - x },
                2 => .{ size - 1 - x, size - 1 - y },
                3 => .{ size - 1 - y, x },
            };
            const s = (sy * size + sx) * 4;
            const d = (y * size + x) * 4;
            @memcpy(dst[d .. d + 4], src[s .. s + 4]);
        }
    }
}

fn rotate(quarter: u2) ?w.HCURSOR {
    var raw: [size * size * 4]u8 = [_]u8{0} ** (size * size * 4);
    var doc = svg.parse(std.heap.page_allocator, rotate_svg) catch return system(w.IDC_HAND);
    defer doc.deinit();
    svg.rasterizeInto(&doc, &raw, size, size, .{ .r = 1, .g = 1, .b = 1, .a = 1 }, 1);
    const bmi = w.BITMAPINFO{
        .bmiHeader = .{
            .biSize = @sizeOf(w.BITMAPINFOHEADER),
            .biWidth = size,
            .biHeight = -size,
            .biPlanes = 1,
            .biBitCount = 32,
            .biCompression = 0,
            .biSizeImage = 0,
            .biXPelsPerMeter = 0,
            .biYPelsPerMeter = 0,
            .biClrUsed = 0,
            .biClrImportant = 0,
        },
        .bmiColors = .{0},
    };
    var bits: ?*anyopaque = null;
    const color = w.CreateDIBSection(null, &bmi, w.DIB_RGB_COLORS, &bits, null, 0) orelse return system(w.IDC_HAND);
    defer _ = w.DeleteObject(color);
    const dst: [*]u8 = @ptrCast(bits orelse return system(w.IDC_HAND));
    turnInto(&raw, dst[0 .. size * size * 4], quarter);
    const mask_bits = [_]u8{0} ** (size * size / 8);
    const mask = w.CreateBitmap(size, size, 1, 1, &mask_bits) orelse return system(w.IDC_HAND);
    defer _ = w.DeleteObject(mask);
    const info = w.ICONINFO{ .fIcon = 0, .xHotspot = size / 2, .yHotspot = size / 2, .hbmMask = mask, .hbmColor = color };
    return w.CreateIconIndirect(&info) orelse system(w.IDC_HAND);
}

pub fn load(kind: r.Cursor) ?w.HCURSOR {
    return switch (kind) {
        .default, .arrow => system(w.IDC_ARROW),
        .pointer, .grab => system(w.IDC_HAND),
        .grabbing => system(w.IDC_SIZEALL),
        .ibeam => system(w.IDC_IBEAM),
        .ns_resize => system(w.IDC_SIZENS),
        .ew_resize => system(w.IDC_SIZEWE),
        .nwse_resize => system(w.IDC_SIZENWSE),
        .nesw_resize => system(w.IDC_SIZENESW),
        .crosshair => system(w.IDC_CROSS),
        .rotate_nw => rotate(0),
        .rotate_ne => rotate(1),
        .rotate_se => rotate(2),
        .rotate_sw => rotate(3),
    };
}

pub fn release(list: *[count]?w.HCURSOR) void {
    for (list, 0..) |*slot, i| {
        const h = slot.* orelse continue;
        if (custom(@enumFromInt(i))) _ = w.DestroyCursor(h);
        slot.* = null;
    }
}

fn custom(kind: r.Cursor) bool {
    return switch (kind) {
        .rotate_nw, .rotate_ne, .rotate_se, .rotate_sw => true,
        else => false,
    };
}

test "a turned cursor keeps its pixels" {
    var src: [size * size * 4]u8 = [_]u8{0} ** (size * size * 4);
    src[0] = 9;
    var dst: [size * size * 4]u8 = undefined;
    turnInto(&src, &dst, 2);
    try std.testing.expectEqual(@as(u8, 9), dst[(size * size - 1) * 4]);
}
