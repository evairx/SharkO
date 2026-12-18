const std = @import("std");
const model = @import("../model.zig");

pub const Err = std.mem.Allocator.Error;

pub const decl = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n";
pub const ns_a = "http://schemas.openxmlformats.org/drawingml/2006/main";
pub const ns_r = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
pub const ns_p = "http://schemas.openxmlformats.org/presentationml/2006/main";
pub const ns_all = "xmlns:a=\"" ++ ns_a ++ "\" xmlns:r=\"" ++ ns_r ++ "\" xmlns:p=\"" ++ ns_p ++ "\"";

pub fn round(v: f64) i64 {
    if (!(v == v)) return 0;
    const lim: f64 = 4.0e12;
    return @intFromFloat(@round(@min(@max(v, -lim), lim)));
}

pub const Buf = struct {
    a: std.mem.Allocator,
    list: std.ArrayListUnmanaged(u8) = .{},

    pub fn init(a: std.mem.Allocator) Buf {
        return .{ .a = a };
    }

    pub fn raw(self: *Buf, s: []const u8) Err!void {
        try self.list.appendSlice(self.a, s);
    }

    pub fn print(self: *Buf, comptime f: []const u8, args: anytype) Err!void {
        try self.list.writer(self.a).print(f, args);
    }

    pub fn esc(self: *Buf, s: []const u8) Err!void {
        var i: usize = 0;
        while (i < s.len) {
            const c = s[i];
            if (c < 0x80) {
                i += 1;
                switch (c) {
                    '&' => try self.raw("&amp;"),
                    '<' => try self.raw("&lt;"),
                    '>' => try self.raw("&gt;"),
                    '"' => try self.raw("&quot;"),
                    '\'' => try self.raw("&apos;"),
                    0x09, 0x0A => try self.list.append(self.a, c),
                    0x00...0x08, 0x0B...0x1F => {},
                    else => try self.list.append(self.a, c),
                }
                continue;
            }
            const n = std.unicode.utf8ByteSequenceLength(c) catch {
                i += 1;
                continue;
            };
            if (i + n > s.len) break;
            const cp = std.unicode.utf8Decode(s[i..][0..n]) catch {
                i += 1;
                continue;
            };
            i += n;
            if (cp == 0xFFFE or cp == 0xFFFF) continue;
            try self.raw(s[i - n .. i]);
        }
    }

    pub fn bytes(self: *const Buf) []const u8 {
        return self.list.items;
    }
};

pub fn alphaVal(c: u32, opacity: f32) i64 {
    const o = if (opacity == opacity) std.math.clamp(opacity, 0, 1) else 1;
    return round(@as(f64, model.alphaOf(c) * o) * 100000);
}

pub fn srgb(b: *Buf, c: u32, opacity: f32) Err!void {
    var hex: [6]u8 = undefined;
    const h = model.argbToRgbHex(c, &hex);
    const av = alphaVal(c, opacity);
    if (av < 99900) {
        try b.print("<a:srgbClr val=\"{s}\"><a:alpha val=\"{d}\"/></a:srgbClr>", .{ h, av });
    } else {
        try b.print("<a:srgbClr val=\"{s}\"/>", .{h});
    }
}

pub fn solidFill(b: *Buf, c: u32, opacity: f32) Err!void {
    try b.raw("<a:solidFill>");
    try srgb(b, c, opacity);
    try b.raw("</a:solidFill>");
}

pub fn sizeHundredths(px: f32) i64 {
    return std.math.clamp(round(@as(f64, px) * 75), 100, 400000);
}
