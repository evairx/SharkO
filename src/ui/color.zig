//! Color parsing and formatting without pulling in fmt.
//! Accepts #RGB, #RGBA, #RRGGBB, #RRGGBBAA, rgb(r,g,b) and rgba(r,g,b,a).
const std = @import("std");

pub const Rgba = struct {
    r: f32 = 0,
    g: f32 = 0,
    b: f32 = 0,
    a: f32 = 1,

    pub fn premul(self: Rgba) @import("../renderer.zig").Color {
        return .{ .r = self.r * self.a, .g = self.g * self.a, .b = self.b * self.a, .a = self.a };
    }
};

pub fn eql(a: Rgba, b: Rgba) bool {
    return a.r == b.r and a.g == b.g and a.b == b.b and a.a == b.a;
}

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r';
}

fn trim(s: []const u8) []const u8 {
    var i: usize = 0;
    var j: usize = s.len;
    while (i < j and isSpace(s[i])) i += 1;
    while (j > i and isSpace(s[j - 1])) j -= 1;
    return s[i..j];
}

fn lowerChar(c: u8) u8 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}

fn hexVal(c: u8) ?u8 {
    const l = lowerChar(c);
    if (l >= '0' and l <= '9') return l - '0';
    if (l >= 'a' and l <= 'f') return l - 'a' + 10;
    return null;
}

fn parseHex(h_in: []const u8) ?Rgba {
    var buf: [8]u8 = undefined;
    var n: usize = 0;
    var h = h_in;
    if (h.len == 3 or h.len == 4) {
        for (h) |c| {
            buf[n] = c;
            buf[n + 1] = c;
            n += 2;
        }
        h = buf[0..n];
    }
    if (h.len == 6) {
        if (n == 6) {
            // h already aliases buf; extend in place.
            buf[6] = 'f';
            buf[7] = 'f';
            h = buf[0..8];
        } else {
            var tmp: [8]u8 = undefined;
            @memcpy(tmp[0..6], h[0..6]);
            tmp[6] = 'f';
            tmp[7] = 'f';
            buf = tmp;
            h = buf[0..8];
        }
    }
    if (h.len != 8) return null;
    var v: [4]u8 = undefined;
    var i: usize = 0;
    while (i < 4) : (i += 1) {
        const hi = hexVal(h[i * 2]) orelse return null;
        const lo = hexVal(h[i * 2 + 1]) orelse return null;
        v[i] = hi * 16 + lo;
    }
    return .{
        .r = @as(f32, @floatFromInt(v[0])) / 255,
        .g = @as(f32, @floatFromInt(v[1])) / 255,
        .b = @as(f32, @floatFromInt(v[2])) / 255,
        .a = @as(f32, @floatFromInt(v[3])) / 255,
    };
}

fn parseFloat(s_in: []const u8) ?f32 {
    const s = trim(s_in);
    if (s.len == 0) return null;
    var i: usize = 0;
    var neg = false;
    if (s[i] == '-') {
        neg = true;
        i += 1;
    } else if (s[i] == '+') {
        i += 1;
    }
    var val: f64 = 0;
    var has_digit = false;
    while (i < s.len and s[i] >= '0' and s[i] <= '9') : (i += 1) {
        val = val * 10.0 + @as(f64, @floatFromInt(s[i] - '0'));
        has_digit = true;
    }
    if (i < s.len and s[i] == '.') {
        i += 1;
        var scale: f64 = 0.1;
        while (i < s.len and s[i] >= '0' and s[i] <= '9') : (i += 1) {
            val += @as(f64, @floatFromInt(s[i] - '0')) * scale;
            scale *= 0.1;
            has_digit = true;
        }
    }
    if (!has_digit or i != s.len) return null;
    if (neg) val = -val;
    return @floatCast(val);
}

fn parseU8(s_in: []const u8) ?u8 {
    const s = trim(s_in);
    if (s.len == 0 or s.len > 3) return null;
    var v: u16 = 0;
    for (s) |c| {
        if (c < '0' or c > '9') return null;
        v = v * 10 + (c - '0');
    }
    if (v > 255) return null;
    return @intCast(v);
}

/// Parses a color string. Returns error.InvalidColor on malformed input.
pub fn parse(s_in: []const u8) !Rgba {
    const s = trim(s_in);
    if (s.len > 0 and s[0] == '#') {
        return parseHex(s[1..]) orelse error.InvalidColor;
    }
    if (s.len == 0 or s[s.len - 1] != ')') return error.InvalidColor;
    const open = std.mem.indexOfScalar(u8, s, '(') orelse return error.InvalidColor;
    const fn_name = trim(s[0..open]);
    const args = s[open + 1 .. s.len - 1];
    var parts: [4][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, args, ',');
    while (it.next()) |p| {
        if (n >= 4) return error.InvalidColor;
        parts[n] = p;
        n += 1;
    }
    const wants: usize = if (std.ascii.eqlIgnoreCase(fn_name, "rgb")) 3 else if (std.ascii.eqlIgnoreCase(fn_name, "rgba")) 4 else return error.InvalidColor;
    if (n != wants) return error.InvalidColor;
    var rgb: [3]f32 = undefined;
    for (0..3) |i| {
        const v = parseU8(parts[i]) orelse return error.InvalidColor;
        rgb[i] = @as(f32, @floatFromInt(v)) / 255;
    }
    var a: f32 = 1;
    if (wants == 4) {
        const av = parseFloat(parts[3]) orelse return error.InvalidColor;
        if (!(av >= 0 and av <= 1)) return error.InvalidColor;
        a = av;
    }
    return .{ .r = rgb[0], .g = rgb[1], .b = rgb[2], .a = a };
}

pub fn toHex(alloc: std.mem.Allocator, c: Rgba) ![]u8 {
    const b = struct {
        fn f(v: f32) u8 {
            const x = v * 255 + 0.5;
            if (x <= 0) return 0;
            if (x >= 255) return 255;
            return @intFromFloat(x);
        }
    }.f;
    const digits = "0123456789ABCDEF";
    const is_opaque = c.a >= 1;
    const len: usize = if (is_opaque) 7 else 9;
    const out = try alloc.alloc(u8, len);
    out[0] = '#';
    const comps = [_]u8{ b(c.r), b(c.g), b(c.b), b(c.a) };
    var i: usize = 0;
    const count: usize = if (is_opaque) 3 else 4;
    while (i < count) : (i += 1) {
        out[1 + i * 2] = digits[comps[i] >> 4];
        out[2 + i * 2] = digits[comps[i] & 15];
    }
    return out;
}

test "parse hex and rgb colors" {
    const c1 = try parse("#FFFFFF");
    try std.testing.expect(c1.r == 1 and c1.g == 1 and c1.b == 1 and c1.a == 1);
    const c2 = try parse("#191919");
    try std.testing.expectApproxEqAbs(@as(f32, 25.0 / 255.0), c2.r, 0.001);
    const c3 = try parse("#420600");
    try std.testing.expectApproxEqAbs(@as(f32, 66.0 / 255.0), c3.r, 0.001);
    const c4 = try parse("#C2255CC0");
    try std.testing.expectApproxEqAbs(@as(f32, 192.0 / 255.0), c4.a, 0.001);
    const c5 = try parse("rgba(205, 214, 244, 0.7)");
    try std.testing.expectApproxEqAbs(@as(f32, 205.0 / 255.0), c5.r, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.7), c5.a, 0.001);
    const c6 = try parse("#F00");
    try std.testing.expect(c6.r == 1 and c6.g == 0 and c6.b == 0);
    try std.testing.expectError(error.InvalidColor, parse("#GG"));
    try std.testing.expectError(error.InvalidColor, parse("rgb(1,2)"));
}
