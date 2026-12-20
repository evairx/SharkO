const std = @import("std");
const svg = @import("../../svg.zig");

pub const Mime = enum { png, jpeg, gif, bmp, unknown };

const max_side: u32 = 8192;

pub fn mimeOf(bytes: []const u8) Mime {
    if (bytes.len >= 8 and std.mem.eql(u8, bytes[0..8], "\x89PNG\r\n\x1a\n")) return .png;
    if (bytes.len >= 3 and bytes[0] == 0xFF and bytes[1] == 0xD8 and bytes[2] == 0xFF) return .jpeg;
    if (bytes.len >= 6 and (std.mem.eql(u8, bytes[0..6], "GIF87a") or std.mem.eql(u8, bytes[0..6], "GIF89a"))) return .gif;
    if (bytes.len >= 2 and bytes[0] == 'B' and bytes[1] == 'M') return .bmp;
    return .unknown;
}

pub fn mimeText(m: Mime) []const u8 {
    return switch (m) {
        .png => "image/png",
        .jpeg => "image/jpeg",
        .gif => "image/gif",
        .bmp => "image/bmp",
        .unknown => "application/octet-stream",
    };
}

pub fn extOf(m: Mime) []const u8 {
    return switch (m) {
        .png => "png",
        .jpeg => "jpeg",
        .gif => "gif",
        .bmp => "bmp",
        .unknown => "bin",
    };
}

fn be16(b: []const u8, o: usize) u32 {
    return std.mem.readInt(u16, b[o..][0..2], .big);
}

fn jpegSize(b: []const u8) ?[2]u32 {
    var i: usize = 2;
    while (i + 4 <= b.len) {
        if (b[i] != 0xFF) {
            i += 1;
            continue;
        }
        const m = b[i + 1];
        if (m == 0xFF) {
            i += 1;
            continue;
        }
        if (m == 0xD8 or m == 0x01 or (m >= 0xD0 and m <= 0xD7)) {
            i += 2;
            continue;
        }
        if (m == 0xD9 or m == 0xDA) return null;
        const len = be16(b, i + 2);
        if (len < 2) return null;
        if (m == 0xC0 or m == 0xC1 or m == 0xC2) {
            if (i + 9 > b.len) return null;
            return .{ be16(b, i + 7), be16(b, i + 5) };
        }
        i += 2 + len;
    }
    return null;
}

pub fn imageSize(bytes: []const u8) ?[2]u32 {
    switch (mimeOf(bytes)) {
        .png => {
            if (bytes.len < 24 or !std.mem.eql(u8, bytes[12..16], "IHDR")) return null;
            return .{
                std.mem.readInt(u32, bytes[16..20], .big),
                std.mem.readInt(u32, bytes[20..24], .big),
            };
        },
        .jpeg => return jpegSize(bytes),
        .gif => {
            if (bytes.len < 10) return null;
            return .{
                std.mem.readInt(u16, bytes[6..8], .little),
                std.mem.readInt(u16, bytes[8..10], .little),
            };
        },
        .bmp => {
            if (bytes.len < 26) return null;
            const hdr = std.mem.readInt(u32, bytes[14..18], .little);
            if (hdr == 12) {
                return .{
                    std.mem.readInt(u16, bytes[18..20], .little),
                    std.mem.readInt(u16, bytes[20..22], .little),
                };
            }
            const w = std.mem.readInt(i32, bytes[18..22], .little);
            const h = std.mem.readInt(i32, bytes[22..26], .little);
            if (w <= 0 or h == 0) return null;
            return .{ @intCast(w), @intCast(@abs(h)) };
        },
        .unknown => return null,
    }
}

fn chunk(out: *std.ArrayList(u8), kind: *const [4]u8, data: []const u8) !void {
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(data.len), .big);
    try out.appendSlice(&len);
    try out.appendSlice(kind);
    try out.appendSlice(data);
    var crc = std.hash.Crc32.init();
    crc.update(kind);
    crc.update(data);
    var c: [4]u8 = undefined;
    std.mem.writeInt(u32, &c, crc.final(), .big);
    try out.appendSlice(&c);
}

fn absSum(row: []const u8) usize {
    var s: usize = 0;
    for (row) |v| {
        const sv: i8 = @bitCast(v);
        s += @abs(@as(i16, sv));
    }
    return s;
}

fn filterRows(a: std.mem.Allocator, rgba: []const u8, w: u32, h: u32) ![]u8 {
    const stride: usize = @as(usize, w) * 4;
    const raw = try a.alloc(u8, (stride + 1) * h);
    errdefer a.free(raw);
    const scratch = try a.alloc(u8, stride * 2);
    defer a.free(scratch);
    const sub = scratch[0..stride];
    const up = scratch[stride..];
    var y: usize = 0;
    while (y < h) : (y += 1) {
        const row = rgba[y * stride ..][0..stride];
        for (row, 0..) |v, i| {
            const left: u8 = if (i >= 4) row[i - 4] else 0;
            sub[i] = v -% left;
            const above: u8 = if (y > 0) rgba[(y - 1) * stride + i] else 0;
            up[i] = v -% above;
        }
        const s_none = absSum(row);
        const s_sub = absSum(sub);
        const s_up = absSum(up);
        const dst = raw[y * (stride + 1) ..][0 .. stride + 1];
        if (s_none <= s_sub and s_none <= s_up) {
            dst[0] = 0;
            @memcpy(dst[1..], row);
        } else if (s_sub <= s_up) {
            dst[0] = 1;
            @memcpy(dst[1..], sub);
        } else {
            dst[0] = 2;
            @memcpy(dst[1..], up);
        }
    }
    return raw;
}

pub fn encodePng(a: std.mem.Allocator, rgba: []const u8, w: u32, h: u32) ![]u8 {
    if (w == 0 or h == 0 or w > max_side or h > max_side) return error.InvalidSize;
    if (rgba.len < @as(usize, w) * h * 4) return error.InvalidSize;
    const raw = try filterRows(a, rgba, w, h);
    defer a.free(raw);
    var z = std.ArrayList(u8).init(a);
    defer z.deinit();
    var stream = std.io.fixedBufferStream(raw);
    try std.compress.zlib.compress(stream.reader(), z.writer(), .{});
    var out = std.ArrayList(u8).init(a);
    errdefer out.deinit();
    try out.appendSlice("\x89PNG\r\n\x1a\n");
    var ihdr: [13]u8 = .{0} ** 13;
    std.mem.writeInt(u32, ihdr[0..4], w, .big);
    std.mem.writeInt(u32, ihdr[4..8], h, .big);
    ihdr[8] = 8;
    ihdr[9] = 6;
    try chunk(&out, "IHDR", &ihdr);
    try chunk(&out, "IDAT", z.items);
    try chunk(&out, "IEND", "");
    return out.toOwnedSlice();
}

fn channel(v: u32) f32 {
    return @as(f32, @floatFromInt(v & 0xFF)) / 255.0;
}

pub fn svgToPng(a: std.mem.Allocator, source: []const u8, color: u32, w: u32, h: u32) ![]u8 {
    return svgToPngStroke(a, source, color, -1, w, h);
}

/// `svgToPng` with the drawing's lines `stroke_width` thick (viewBox units);
/// negative keeps the markup's.
pub fn svgToPngStroke(a: std.mem.Allocator, source: []const u8, color: u32, stroke_width: f32, w: u32, h: u32) ![]u8 {
    if (w == 0 or h == 0 or w > max_side or h > max_side) return error.InvalidSize;
    var doc = try svg.parse(a, source);
    defer doc.deinit();
    if (stroke_width >= 0) svg.overrideStroke(&doc, stroke_width);
    const n: usize = @as(usize, w) * h * 4;
    const buf = try a.alloc(u8, n);
    defer a.free(buf);
    const cc = svg.Rgba{ .r = channel(color >> 16), .g = channel(color >> 8), .b = channel(color), .a = channel(color >> 24) };
    svg.rasterizeInto(&doc, buf, @intCast(w), @intCast(h), cc, 0);
    var i: usize = 0;
    while (i < n) : (i += 4) {
        const al: u32 = buf[i + 3];
        const b: u32 = buf[i];
        const r: u32 = buf[i + 2];
        const g: u32 = buf[i + 1];
        if (al != 0 and al != 255) {
            buf[i] = @intCast(@min(255, (r * 255 + al / 2) / al));
            buf[i + 1] = @intCast(@min(255, (g * 255 + al / 2) / al));
            buf[i + 2] = @intCast(@min(255, (b * 255 + al / 2) / al));
        } else {
            buf[i] = @intCast(r);
            buf[i + 2] = @intCast(b);
        }
    }
    return encodePng(a, buf, w, h);
}

test {
    _ = @import("../../tests/deck_test/raster_test.zig");
}
