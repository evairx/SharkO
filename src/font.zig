const std = @import("std");
const win32 = @import("win32.zig");
const woff = @import("font/woff.zig");
const flatten = @import("font/flatten.zig");
const cmap_impl = @import("font/cmap.zig");
const outline = @import("font/outline.zig");

pub const Error = error{ Malformed, Unsupported, Truncated, OutOfMemory };

pub const Glyph = struct {
    w: u32 = 0,
    h: u32 = 0,
    left: i32 = 0,
    top: i32 = 0,
    alpha: []u8 = &.{},
};

pub const GPoint = struct { x: f32, y: f32, on: bool };

pub const Outline = struct {
    pts: std.ArrayListUnmanaged(GPoint) = .{},
    ends: std.ArrayListUnmanaged(usize) = .{},

    pub fn deinit(self: *Outline, a: std.mem.Allocator) void {
        self.pts.deinit(a);
        self.ends.deinit(a);
    }
};

pub const Font = struct {
    data: []const u8 = &.{},
    upm: i32 = 0,
    loca_long: bool = false,
    num_glyphs: i32 = 0,
    num_h_metrics: i32 = 0,
    ascender: i32 = 0,
    descender: i32 = 0,
    line_gap: i32 = 0,

    hmtx: []const u8 = &.{},
    loca: []const u8 = &.{},
    glyf: []const u8 = &.{},

    cmap: []const u8 = &.{},
    cmap_format: u8 = 0,

    pub fn deinit(self: *Font) void {
        self.* = .{};
    }

    pub fn be16(b: []const u8, off: usize) ?u16 {
        if (off + 2 > b.len) return null;
        return (@as(u16, b[off]) << 8) | @as(u16, b[off + 1]);
    }
    pub fn be32(b: []const u8, off: usize) ?u32 {
        if (off + 4 > b.len) return null;
        return (@as(u32, b[off]) << 24) | (@as(u32, b[off + 1]) << 16) |
            (@as(u32, b[off + 2]) << 8) | @as(u32, b[off + 3]);
    }
    fn tag(s: *const [4]u8) u32 {
        return (@as(u32, s[0]) << 24) | (@as(u32, s[1]) << 16) | (@as(u32, s[2]) << 8) | @as(u32, s[3]);
    }

    pub fn parse(data: []const u8) Error!Font {
        const version = be32(data, 0) orelse return Error.Truncated;
        switch (version) {
            0x00010000, tag("true") => {},
            tag("OTTO") => return Error.Unsupported,
            tag("ttcf") => return Error.Unsupported,
            else => return Error.Unsupported,
        }
        const n16 = be16(data, 4) orelse return Error.Truncated;
        const num_tables: usize = n16;

        var head: ?[]const u8 = null;
        var hhea: ?[]const u8 = null;
        var maxp: ?[]const u8 = null;
        var hmtx: ?[]const u8 = null;
        var loca: ?[]const u8 = null;
        var glyf: ?[]const u8 = null;
        var cmap: ?[]const u8 = null;
        var i: usize = 0;
        while (i < num_tables) : (i += 1) {
            const rec = 12 + i * 16;
            const t = be32(data, rec) orelse return Error.Truncated;
            const off = be32(data, rec + 8) orelse return Error.Truncated;
            const len = be32(data, rec + 12) orelse return Error.Truncated;
            if (@as(u64, off) + @as(u64, len) > @as(u64, data.len)) return Error.Truncated;
            const slice = data[off .. off + len];
            if (t == tag("head")) head = slice;
            if (t == tag("hhea")) hhea = slice;
            if (t == tag("maxp")) maxp = slice;
            if (t == tag("hmtx")) hmtx = slice;
            if (t == tag("loca")) loca = slice;
            if (t == tag("glyf")) glyf = slice;
            if (t == tag("cmap")) cmap = slice;
        }
        const hd = head orelse return Error.Malformed;
        const hh = hhea orelse return Error.Malformed;
        const mp = maxp orelse return Error.Malformed;
        if (hd.len < 54 or hh.len < 36 or mp.len < 6) return Error.Truncated;

        var f = Font{ .data = data };
        const upm = be16(hd, 18) orelse return Error.Truncated;
        if (upm == 0) return Error.Malformed;
        f.upm = upm;
        const loc_fmt = be16(hd, 50) orelse return Error.Truncated;
        switch (loc_fmt) {
            0 => {},
            1 => f.loca_long = true,
            else => return Error.Malformed,
        }
        f.ascender = @as(i16, @bitCast(be16(hh, 4) orelse return Error.Truncated));
        f.descender = @as(i16, @bitCast(be16(hh, 6) orelse return Error.Truncated));
        f.line_gap = @as(i16, @bitCast(be16(hh, 8) orelse return Error.Truncated));
        const nhm = be16(hh, 34) orelse return Error.Truncated;
        f.num_h_metrics = nhm;
        if (nhm == 0) return Error.Malformed;
        f.hmtx = hmtx orelse return Error.Malformed;
        if (f.hmtx.len < @as(usize, @intCast(f.num_h_metrics)) * 4) return Error.Truncated;
        f.loca = loca orelse return Error.Malformed;
        f.glyf = glyf orelse return Error.Malformed;
        const ng = be16(mp, 4) orelse return Error.Truncated;
        f.num_glyphs = ng;
        if (ng == 0) return Error.Malformed;

        try f.selectCmap(cmap orelse return Error.Malformed);
        return f;
    }

    const selectCmap = cmap_impl.selectCmap;
    pub const validCmap12 = cmap_impl.validCmap12;
    pub const validCmap4 = cmap_impl.validCmap4;
    pub const glyphIndex = cmap_impl.glyphIndex;
    pub const lookup12 = cmap_impl.lookup12;
    pub const lookup4 = cmap_impl.lookup4;

    pub fn scale(self: *const Font, size: f32) f32 {
        return size / @as(f32, @floatFromInt(self.upm));
    }

    pub fn advance(self: *const Font, g: u16, size: f32) f32 {
        if (@as(i32, g) >= self.num_glyphs) return 0;
        var i: i32 = g;
        if (i >= self.num_h_metrics) i = self.num_h_metrics - 1;
        const adv = be16(self.hmtx, @as(usize, @intCast(i)) * 4) orelse return 0;
        return @as(f32, @floatFromInt(adv)) * self.scale(size);
    }

    pub fn metrics(self: *const Font, size: f32) struct { ascent: f32, descent: f32, line_gap: f32 } {
        const s = self.scale(size);
        return .{
            .ascent = @as(f32, @floatFromInt(self.ascender)) * s,
            .descent = @as(f32, @floatFromInt(-self.descender)) * s,
            .line_gap = @as(f32, @floatFromInt(self.line_gap)) * s,
        };
    }

    pub const glyphData = outline.glyphData;
    const loadOutline = outline.loadOutline;
    pub const appendGlyph = outline.appendGlyph;
    pub const appendSimple = outline.appendSimple;
    pub const appendComposite = outline.appendComposite;

    pub fn rasterize(self: *const Font, a: std.mem.Allocator, g: u16, size: f32) Error!Glyph {
        return self.rasterizeShifted(a, g, size, 0);
    }

    pub fn rasterizeShifted(self: *const Font, a: std.mem.Allocator, g: u16, size: f32, dx: f32) Error!Glyph {
        if (!(size > 0) or size > 1e4 or @as(i32, g) >= self.num_glyphs) return Glyph{};
        var budget: i32 = 256;
        var o = try self.loadOutline(a, g, &budget);
        defer o.deinit(a);
        if (o.pts.items.len == 0) return Glyph{};

        const s = self.scale(size);
        var segs = std.ArrayListUnmanaged(Vec2){};
        defer segs.deinit(a);
        var start: usize = 0;
        for (o.ends.items) |end| {
            if (end >= start and end < o.pts.items.len) {
                var view = std.ArrayListUnmanaged(GPoint){};
                defer view.deinit(a);
                view.appendSlice(a, o.pts.items[start .. end + 1]) catch return Error.OutOfMemory;
                try flattenContour(a, &segs, view.items, s);
            }
            start = end + 1;
        }
        if (segs.items.len == 0) return Glyph{};
        if (dx != 0) {
            for (segs.items) |*p| p.x += dx;
        }

        var min_x: f32 = std.math.inf(f32);
        var min_y: f32 = std.math.inf(f32);
        var max_x: f32 = -std.math.inf(f32);
        var max_y: f32 = -std.math.inf(f32);
        for (segs.items) |p| {
            if (!(p.x == p.x and p.y == p.y) or p.x > 1e6 or p.x < -1e6 or p.y > 1e6 or p.y < -1e6) return Glyph{};
            min_x = @min(min_x, p.x);
            max_x = @max(max_x, p.x);
            min_y = @min(min_y, p.y);
            max_y = @max(max_y, p.y);
        }
        const left: i32 = @as(i32, @intFromFloat(@floor(min_x))) - 1;
        const top: i32 = @as(i32, @intFromFloat(@floor(min_y))) - 1;
        const right: i32 = @as(i32, @intFromFloat(@ceil(max_x))) + 1;
        const bottom: i32 = @as(i32, @intFromFloat(@ceil(max_y))) + 1;
        const w = right - left;
        const h = bottom - top;
        if (w <= 0 or h <= 0 or @as(i64, w) * @as(i64, h) > 1 << 24) return Glyph{};

        var acc = try Accum.init(a, @intCast(w), @intCast(h));
        defer acc.deinit(a);
        const ox: f32 = @floatFromInt(left);
        const oy: f32 = @floatFromInt(top);
        var i: usize = 0;
        while (i + 1 < segs.items.len) : (i += 2) {
            acc.line(segs.items[i].sub(ox, oy), segs.items[i + 1].sub(ox, oy));
        }
        const alpha = try a.alloc(u8, @as(usize, @intCast(w)) * @as(usize, @intCast(h)));
        acc.coverage(alpha);
        return .{ .w = @intCast(w), .h = @intCast(h), .left = left, .top = top, .alpha = alpha };
    }
};

const Vec2 = flatten.Vec2;
const flattenContour = flatten.flattenContour;
const Accum = flatten.Accum;
const sharpenCoverage = flatten.sharpenCoverage;

test "glyph coverage contrast keeps solid pixels and tightens antialiasing" {
    try std.testing.expectEqual(@as(u8, 0), sharpenCoverage(0));
    try std.testing.expectEqual(@as(u8, 0), sharpenCoverage(24.0 / 255.0));
    try std.testing.expectEqual(@as(u8, 128), sharpenCoverage(128.0 / 255.0));
    try std.testing.expectEqual(@as(u8, 255), sharpenCoverage(231.0 / 255.0));
    try std.testing.expectEqual(@as(u8, 255), sharpenCoverage(1));
    try std.testing.expect(sharpenCoverage(64.0 / 255.0) < 64);
    try std.testing.expect(sharpenCoverage(192.0 / 255.0) > 192);
}

pub const isWoffContainer = woff.isWoffContainer;
pub const unpackWoff = woff.unpackWoff;
