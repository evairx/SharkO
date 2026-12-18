const std = @import("std");

pub const Hsv = struct { h: f32 = 216, s: f32 = 1, v: f32 = 1 };

pub fn rgbOf(c: u32) [3]u8 {
    return .{ @truncate(c >> 16), @truncate(c >> 8), @truncate(c) };
}

pub fn alphaOf(c: u32) f32 {
    return @as(f32, @floatFromInt(c >> 24)) / 255;
}

pub fn pack(r: u8, g: u8, b: u8, a: f32) u32 {
    const av: u32 = @intFromFloat(@round(std.math.clamp(a, 0, 1) * 255));
    return (av << 24) | (@as(u32, r) << 16) | (@as(u32, g) << 8) | b;
}

pub fn solid(c: u32) u32 {
    return c | 0xFF000000;
}

pub fn toHsv(c: u32) Hsv {
    const rgb = rgbOf(c);
    const r = @as(f32, @floatFromInt(rgb[0])) / 255;
    const g = @as(f32, @floatFromInt(rgb[1])) / 255;
    const b = @as(f32, @floatFromInt(rgb[2])) / 255;
    const max = @max(r, @max(g, b));
    const min = @min(r, @min(g, b));
    const d = max - min;
    var h: f32 = 0;
    if (d > 0) {
        if (max == r) {
            h = 60 * @mod((g - b) / d, 6);
        } else if (max == g) {
            h = 60 * ((b - r) / d + 2);
        } else h = 60 * ((r - g) / d + 4);
    }
    if (h < 0) h += 360;
    return .{ .h = @round(h), .s = if (max == 0) 0 else d / max, .v = max };
}

pub fn fromHsv(hsv: Hsv) [3]u8 {
    const h = @mod(hsv.h, 360);
    const c = hsv.v * hsv.s;
    const x = c * (1 - @abs(@mod(h / 60, 2) - 1));
    const m = hsv.v - c;
    var r: f32 = 0;
    var g: f32 = 0;
    var b: f32 = 0;
    if (h < 60) {
        r = c;
        g = x;
    } else if (h < 120) {
        r = x;
        g = c;
    } else if (h < 180) {
        g = c;
        b = x;
    } else if (h < 240) {
        g = x;
        b = c;
    } else if (h < 300) {
        r = x;
        b = c;
    } else {
        r = c;
        b = x;
    }
    return .{ byte(r + m), byte(g + m), byte(b + m) };
}

fn byte(v: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255));
}

pub fn hsvColor(hsv: Hsv, a: f32) u32 {
    const rgb = fromHsv(hsv);
    return pack(rgb[0], rgb[1], rgb[2], a);
}

pub fn hex(c: u32, out: *[7]u8) []const u8 {
    const digits = "0123456789ABCDEF";
    out[0] = '#';
    var i: usize = 0;
    while (i < 6) : (i += 1) {
        const shift: u5 = @intCast(20 - i * 4);
        out[1 + i] = digits[(c >> shift) & 0xF];
    }
    return out[0..7];
}

fn nibble(ch: u8) ?u8 {
    return switch (ch) {
        '0'...'9' => ch - '0',
        'a'...'f' => ch - 'a' + 10,
        'A'...'F' => ch - 'A' + 10,
        else => null,
    };
}

pub fn parseHex(raw: []const u8) ?u32 {
    var s = std.mem.trim(u8, raw, " \t");
    if (s.len > 0 and s[0] == '#') s = s[1..];
    if (s.len == 3) {
        var out: u32 = 0xFF000000;
        for (s, 0..) |ch, i| {
            const n: u32 = nibble(ch) orelse return null;
            const shift: u5 = @intCast(16 - i * 8);
            out |= (n * 17) << shift;
        }
        return out;
    }
    if (s.len != 6) return null;
    var out: u32 = 0xFF000000;
    for (s, 0..) |ch, i| {
        const n: u32 = nibble(ch) orelse return null;
        const shift: u5 = @intCast(20 - i * 4);
        out |= n << shift;
    }
    return out;
}

pub fn parseNumber(raw: []const u8) ?f32 {
    var buf: [24]u8 = undefined;
    var n: usize = 0;
    for (std.mem.trim(u8, raw, " \t%")) |ch| {
        if (n >= buf.len) break;
        buf[n] = if (ch == ',') '.' else ch;
        n += 1;
    }
    if (n == 0) return null;
    return std.fmt.parseFloat(f32, buf[0..n]) catch null;
}

pub fn mix(a: u32, b: u32, t: f32) u32 {
    var out: u32 = 0;
    var sh: u5 = 0;
    while (true) : (sh += 8) {
        const ca: f32 = @floatFromInt((a >> sh) & 0xFF);
        const cb: f32 = @floatFromInt((b >> sh) & 0xFF);
        const v: u32 = @intFromFloat(@round(ca + (cb - ca) * t));
        out |= v << sh;
        if (sh == 24) break;
    }
    return out;
}

pub fn companion(c: u32) u32 {
    const hsv = toHsv(c);
    return hsvColor(.{ .h = @mod(hsv.h + 32, 360), .s = 0.72, .v = 0.92 }, 1);
}

test "hex round trip and short form" {
    var buf: [7]u8 = undefined;
    try std.testing.expectEqualStrings("#0066FF", hex(0xFF0066FF, &buf));
    try std.testing.expectEqual(@as(?u32, 0xFF0066FF), parseHex("#0066ff"));
    try std.testing.expectEqual(@as(?u32, 0xFFFFAA00), parseHex("fa0"));
    try std.testing.expectEqual(@as(?u32, null), parseHex("#12"));
    try std.testing.expectEqual(@as(?u32, null), parseHex("zzzzzz"));
}

test "hsv conversions match the web picker" {
    const hsv = toHsv(0xFF0066FF);
    try std.testing.expectEqual(@as(f32, 216), hsv.h);
    try std.testing.expectApproxEqAbs(@as(f32, 1), hsv.s, 0.001);
    const rgb = fromHsv(hsv);
    try std.testing.expectEqual(@as(u8, 0), rgb[0]);
    try std.testing.expectEqual(@as(u8, 0x66), rgb[1]);
    try std.testing.expectEqual(@as(u8, 0xFF), rgb[2]);
    const gray = toHsv(0xFF808080);
    try std.testing.expectEqual(@as(f32, 0), gray.s);
}

test "numbers accept commas and percent" {
    try std.testing.expectEqual(@as(?f32, 1.5), parseNumber("1,5"));
    try std.testing.expectEqual(@as(?f32, 40), parseNumber(" 40% "));
    try std.testing.expectEqual(@as(?f32, null), parseNumber(""));
}
