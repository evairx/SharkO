const std = @import("std");
const font = @import("../font.zig");
const be16 = font.Font.be16;
const be32 = font.Font.be32;

pub const Names = struct {
    family: []const u8,
    style: []const u8,
    weight: u16,
    italic: bool,
};

pub fn tag(s: *const [4]u8) u32 {
    return (@as(u32, s[0]) << 24) | (@as(u32, s[1]) << 16) | (@as(u32, s[2]) << 8) | @as(u32, s[3]);
}

pub fn collectionCount(data: []const u8) u32 {
    const version = be32(data, 0) orelse return 0;
    if (version != tag("ttcf")) return 1;
    return be32(data, 8) orelse 0;
}

pub fn faceOffset(data: []const u8, index: u32) ?u32 {
    const version = be32(data, 0) orelse return null;
    if (version != tag("ttcf")) return if (index == 0) 0 else null;
    const n = be32(data, 8) orelse return null;
    if (index >= n) return null;
    const off = be32(data, 12 + @as(usize, index) * 4) orelse return null;
    if (@as(u64, off) + 12 > data.len) return null;
    return off;
}

pub fn findTable(data: []const u8, base: u32, t: u32) ?[]const u8 {
    const n = be16(data, @as(usize, base) + 4) orelse return null;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const rec = @as(usize, base) + 12 + i * 16;
        const rt = be32(data, rec) orelse return null;
        if (rt != t) continue;
        const off = be32(data, rec + 8) orelse return null;
        const len = be32(data, rec + 12) orelse return null;
        if (@as(u64, off) + @as(u64, len) > @as(u64, data.len)) return null;
        return data[off .. off + len];
    }
    return null;
}

const Pick = struct { off: usize = 0, len: usize = 0, utf16: bool = false, score: u8 = 0 };

fn score(plat: u16, enc: u16, lang: u16) struct { s: u8, utf16: bool } {
    if (plat == 3 and (enc == 1 or enc == 10)) return .{ .s = if (lang == 0x0409) 4 else 3, .utf16 = true };
    if (plat == 0) return .{ .s = 2, .utf16 = true };
    if (plat == 1 and enc == 0 and lang == 0) return .{ .s = 1, .utf16 = false };
    return .{ .s = 0, .utf16 = false };
}

fn decode(src: []const u8, utf16: bool, buf: []u8) []const u8 {
    var n: usize = 0;
    if (!utf16) {
        for (src) |c| {
            if (c >= 0x80 or c < 0x20 or n >= buf.len) continue;
            buf[n] = c;
            n += 1;
        }
        return buf[0..n];
    }
    var i: usize = 0;
    while (i + 1 < src.len) : (i += 2) {
        var cp: u21 = (@as(u21, src[i]) << 8) | src[i + 1];
        if (cp >= 0xD800 and cp < 0xDC00 and i + 3 < src.len) {
            const lo: u21 = (@as(u21, src[i + 2]) << 8) | src[i + 3];
            if (lo >= 0xDC00 and lo < 0xE000) {
                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                i += 2;
            }
        }
        if (cp < 0x20 or (cp >= 0xD800 and cp < 0xE000)) continue;
        var tmp: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(cp, &tmp) catch continue;
        if (n + len > buf.len) break;
        @memcpy(buf[n .. n + len], tmp[0..len]);
        n += len;
    }
    return buf[0..n];
}

fn nameString(name: []const u8, want: u16, buf: []u8) ?[]const u8 {
    const count = be16(name, 2) orelse return null;
    const storage = be16(name, 4) orelse return null;
    var best = Pick{};
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const rec = 6 + i * 12;
        const plat = be16(name, rec) orelse break;
        const enc = be16(name, rec + 2) orelse break;
        const lang = be16(name, rec + 4) orelse break;
        const id = be16(name, rec + 6) orelse break;
        const len = be16(name, rec + 8) orelse break;
        const off = be16(name, rec + 10) orelse break;
        if (id != want) continue;
        const sc = score(plat, enc, lang);
        if (sc.s <= best.score) continue;
        const start = @as(usize, storage) + off;
        if (start + len > name.len or len == 0) continue;
        best = .{ .off = start, .len = len, .utf16 = sc.utf16, .score = sc.s };
    }
    if (best.score == 0) return null;
    const s = decode(name[best.off .. best.off + best.len], best.utf16, buf);
    return if (s.len == 0) null else s;
}

pub fn readNames(data: []const u8, index: u32, family_buf: []u8, style_buf: []u8) ?Names {
    const base = faceOffset(data, index) orelse return null;
    const version = be32(data, base) orelse return null;
    if (version != 0x00010000 and version != tag("true")) return null;
    if (findTable(data, base, tag("glyf")) == null) return null;
    const name = findTable(data, base, tag("name")) orelse return null;
    const family = nameString(name, 16, family_buf) orelse nameString(name, 1, family_buf) orelse return null;
    const style = nameString(name, 17, style_buf) orelse nameString(name, 2, style_buf) orelse style_buf[0..0];
    var weight: u16 = 400;
    var italic = false;
    if (findTable(data, base, tag("OS/2"))) |os2| {
        if (be16(os2, 4)) |w| weight = if (w > 0 and w < 10) w * 100 else w;
        if (be16(os2, 62)) |sel| italic = sel & 1 != 0;
    } else if (findTable(data, base, tag("head"))) |head| {
        if (be16(head, 44)) |mac| {
            if (mac & 1 != 0) weight = 700;
            italic = mac & 2 != 0;
        }
    }
    if (weight == 0) weight = 400;
    return .{ .family = family, .style = style, .weight = weight, .italic = italic };
}

fn wrapTtc(a: std.mem.Allocator, fonts: []const []const u8) ![]u8 {
    const head_len = 12 + 4 * fonts.len;
    var total = head_len;
    for (fonts) |f| total += (f.len + 3) & ~@as(usize, 3);
    const out = try a.alloc(u8, total);
    @memset(out, 0);
    @memcpy(out[0..4], "ttcf");
    std.mem.writeInt(u32, out[4..8], 0x00010000, .big);
    std.mem.writeInt(u32, out[8..12], @intCast(fonts.len), .big);
    var at = head_len;
    for (fonts, 0..) |f, k| {
        std.mem.writeInt(u32, out[12 + k * 4 ..][0..4], @intCast(at), .big);
        @memcpy(out[at .. at + f.len], f);
        const n = be16(f, 4).?;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const p = out[at + 12 + i * 16 + 8 ..][0..4];
            std.mem.writeInt(u32, p, std.mem.readInt(u32, p, .big) + @as(u32, @intCast(at)), .big);
        }
        at += (f.len + 3) & ~@as(usize, 3);
    }
    return out;
}

fn readTestFont(a: std.mem.Allocator, path: []const u8) ![]u8 {
    return std.fs.cwd().readFileAlloc(a, path, 40 << 20) catch error.SkipZigTest;
}

test "readNames reads family, style, weight and italic" {
    const a = std.testing.allocator;
    const data = try readTestFont(a, "/usr/share/fonts/truetype/liberation/LiberationSans-BoldItalic.ttf");
    defer a.free(data);
    var fb: [128]u8 = undefined;
    var sb: [128]u8 = undefined;
    const n = readNames(data, 0, &fb, &sb) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("Liberation Sans", n.family);
    try std.testing.expectEqualStrings("Bold Italic", n.style);
    try std.testing.expect(n.weight >= 700);
    try std.testing.expect(n.italic);
    try std.testing.expectEqual(@as(u32, 1), collectionCount(data));
    try std.testing.expect(readNames(data, 1, &fb, &sb) == null);
}

test "collections parse every face by index" {
    const a = std.testing.allocator;
    const r = try readTestFont(a, "/usr/share/fonts/truetype/liberation/LiberationSerif-Regular.ttf");
    defer a.free(r);
    const b = try readTestFont(a, "/usr/share/fonts/truetype/liberation/LiberationMono-Bold.ttf");
    defer a.free(b);
    const ttc = try wrapTtc(a, &.{ r, b });
    defer a.free(ttc);
    try std.testing.expectEqual(@as(u32, 2), collectionCount(ttc));
    var fb: [128]u8 = undefined;
    var sb: [128]u8 = undefined;
    const n1 = readNames(ttc, 1, &fb, &sb) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("Liberation Mono", n1.family);
    try std.testing.expect(n1.weight >= 600 and !n1.italic);
    const n0 = readNames(ttc, 0, &fb, &sb) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("Liberation Serif", n0.family);
    var f1 = try font.Font.parseIndex(ttc, 1);
    defer f1.deinit();
    const g = f1.glyphIndex('A');
    try std.testing.expect(g != 0);
    const gl = try f1.rasterize(a, g, 20);
    defer if (gl.alpha.len > 0) a.free(gl.alpha);
    try std.testing.expect(gl.w > 0);
    try std.testing.expectError(font.Error.Unsupported, font.Font.parseIndex(ttc, 2));
}

test "Lato from the repo reads as Lato" {
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    try latoReadsAsLato();
}

fn latoReadsAsLato() !void {
    const a = std.testing.allocator;
    const woff2 = std.fs.cwd().readFileAlloc(a, "app-html/fonts/Lato-Regular.woff2", 4 << 20) catch return error.SkipZigTest;
    defer a.free(woff2);
    const ttf = font.unpackWoff(a, woff2) catch return error.SkipZigTest;
    defer a.free(ttf);
    var fb: [128]u8 = undefined;
    var sb: [128]u8 = undefined;
    const n = readNames(ttf, 0, &fb, &sb) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("Lato", n.family);
    var f = try font.Font.parseIndex(ttf, 0);
    defer f.deinit();
    try std.testing.expect(f.num_glyphs > 100);
}
