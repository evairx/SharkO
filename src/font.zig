//! TrueType reader and glyph rasterizer.
//!
//! Ported from golayout's font package: parses cmap (formats 4 and 12), hmtx,
//! loca/glyf (simple and composite outlines), and rasterizes glyphs with the
//! signed-area accumulation method (font-rs / stb_truetype v2 style).
//! Malformed data is reported as an error, never a crash.
const std = @import("std");
const win32 = @import("win32.zig");

pub const Error = error{ Malformed, Unsupported, Truncated, OutOfMemory };

pub const Glyph = struct {
    w: u32 = 0,
    h: u32 = 0,
    left: i32 = 0,
    top: i32 = 0,
    alpha: []u8 = &.{},
};

const GPoint = struct { x: f32, y: f32, on: bool };

const Outline = struct {
    pts: std.ArrayListUnmanaged(GPoint) = .{},
    ends: std.ArrayListUnmanaged(usize) = .{},

    fn deinit(self: *Outline, a: std.mem.Allocator) void {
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

    fn be16(b: []const u8, off: usize) ?u16 {
        if (off + 2 > b.len) return null;
        return (@as(u16, b[off]) << 8) | @as(u16, b[off + 1]);
    }
    fn be32(b: []const u8, off: usize) ?u32 {
        if (off + 4 > b.len) return null;
        return (@as(u32, b[off]) << 24) | (@as(u32, b[off + 1]) << 16) |
            (@as(u32, b[off + 2]) << 8) | @as(u32, b[off + 3]);
    }
    fn tag(s: *const [4]u8) u32 {
        return (@as(u32, s[0]) << 24) | (@as(u32, s[1]) << 16) | (@as(u32, s[2]) << 8) | @as(u32, s[3]);
    }

    /// Reads a TrueType font. The data slice must outlive the Font.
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

        // Locate the tables we need without an allocation.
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

    fn selectCmap(self: *Font, cmap: []const u8) Error!void {
        const n = be16(cmap, 2) orelse return Error.Truncated;
        var best12: ?[]const u8 = null;
        var best4: ?[]const u8 = null;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const rec = 4 + i * 8;
            const plat = be16(cmap, rec) orelse break;
            const enc = be16(cmap, rec + 2) orelse break;
            const off = be32(cmap, rec + 4) orelse break;
            if (@as(u64, off) >= @as(u64, cmap.len)) continue;
            const sub = cmap[off..];
            const format = be16(sub, 0) orelse continue;
            switch (format) {
                12 => {
                    if (best12 == null and ((plat == 3 and enc == 10) or plat == 0)) {
                        if (validCmap12(sub)) best12 = sub;
                    }
                },
                4 => {
                    if (best4 == null and ((plat == 3 and enc == 1) or plat == 0)) {
                        if (validCmap4(sub)) best4 = sub;
                    }
                },
                else => {},
            }
        }
        if (best12) |s| {
            self.cmap = s;
            self.cmap_format = 12;
        } else if (best4) |s| {
            self.cmap = s;
            self.cmap_format = 4;
        } else {
            return Error.Unsupported;
        }
    }

    fn validCmap12(sub: []const u8) bool {
        const n = be32(sub, 12) orelse return false;
        return @as(u64, n) * 12 + 16 <= @as(u64, sub.len);
    }
    fn validCmap4(sub: []const u8) bool {
        const sc2 = be16(sub, 6) orelse return false;
        return 16 + 4 * @as(usize, sc2) <= sub.len and sc2 % 2 == 0;
    }

    /// Returns the glyph for r, or 0 (.notdef).
    pub fn glyphIndex(self: *const Font, r: u21) u16 {
        var g: u32 = 0;
        switch (self.cmap_format) {
            12 => g = self.lookup12(r),
            4 => g = self.lookup4(r),
            else => {},
        }
        if (g >= @as(u32, @intCast(self.num_glyphs))) return 0;
        return @intCast(g);
    }

    fn lookup12(self: *const Font, c: u32) u32 {
        const sub = self.cmap;
        const n = be32(sub, 12) orelse return 0;
        var lo: usize = 0;
        var hi: usize = n;
        while (lo < hi) {
            const mid = (lo + hi) >> 1;
            const rec = 16 + mid * 12;
            const start = be32(sub, rec) orelse return 0;
            const end = be32(sub, rec + 4) orelse return 0;
            const sg = be32(sub, rec + 8) orelse return 0;
            if (c < start) {
                hi = mid;
            } else if (c > end) {
                lo = mid + 1;
            } else {
                const g = @as(u64, sg) + @as(u64, c - start);
                if (g > 0xFFFF) return 0;
                return @intCast(g);
            }
        }
        return 0;
    }

    fn lookup4(self: *const Font, c: u32) u32 {
        if (c > 0xFFFF) return 0;
        const sub = self.cmap;
        const sc2 = be16(sub, 6) orelse return 0;
        const seg_count: usize = @as(usize, sc2) / 2;
        const end_off: usize = 14;
        const start_off = end_off + seg_count * 2 + 2;
        const delta_off = start_off + seg_count * 2;
        const range_off = delta_off + seg_count * 2;

        var lo: usize = 0;
        var hi: usize = seg_count;
        while (lo < hi) {
            const mid = (lo + hi) >> 1;
            const end = be16(sub, end_off + mid * 2) orelse return 0;
            if (@as(u32, end) < c) lo = mid + 1 else hi = mid;
        }
        if (lo >= seg_count) return 0;
        const start = be16(sub, start_off + lo * 2) orelse return 0;
        const delta = be16(sub, delta_off + lo * 2) orelse return 0;
        const ro = be16(sub, range_off + lo * 2) orelse return 0;
        if (@as(u32, start) > c) return 0;
        if (ro == 0) {
            const v: u16 = @truncate(c);
            return @as(u16, v +% delta);
        }
        const addr = range_off + lo * 2 + @as(usize, ro) + 2 * @as(usize, c - start);
        const v = be16(sub, addr) orelse return 0;
        if (v == 0) return 0;
        return @as(u16, v +% delta);
    }

    fn scale(self: *const Font, size: f32) f32 {
        return size / @as(f32, @floatFromInt(self.upm));
    }

    /// Horizontal advance of glyph g at the given pixel size.
    pub fn advance(self: *const Font, g: u16, size: f32) f32 {
        if (@as(i32, g) >= self.num_glyphs) return 0;
        var i: i32 = g;
        if (i >= self.num_h_metrics) i = self.num_h_metrics - 1;
        const adv = be16(self.hmtx, @as(usize, @intCast(i)) * 4) orelse return 0;
        return @as(f32, @floatFromInt(adv)) * self.scale(size);
    }

    /// Ascent (positive), descent (positive) and line gap in pixels.
    pub fn metrics(self: *const Font, size: f32) struct { ascent: f32, descent: f32, line_gap: f32 } {
        const s = self.scale(size);
        return .{
            .ascent = @as(f32, @floatFromInt(self.ascender)) * s,
            .descent = @as(f32, @floatFromInt(-self.descender)) * s,
            .line_gap = @as(f32, @floatFromInt(self.line_gap)) * s,
        };
    }

    fn glyphData(self: *const Font, g: i32) Error!?[]const u8 {
        if (g < 0 or g >= self.num_glyphs) return Error.Malformed;
        var start: u32 = undefined;
        var end: u32 = undefined;
        if (self.loca_long) {
            start = be32(self.loca, @as(usize, @intCast(g)) * 4) orelse return Error.Malformed;
            end = be32(self.loca, @as(usize, @intCast(g)) * 4 + 4) orelse return Error.Malformed;
        } else {
            const s = be16(self.loca, @as(usize, @intCast(g)) * 2) orelse return Error.Malformed;
            const e = be16(self.loca, @as(usize, @intCast(g)) * 2 + 2) orelse return Error.Malformed;
            start = @as(u32, s) * 2;
            end = @as(u32, e) * 2;
        }
        if (end <= start) return null;
        if (@as(u64, end) > @as(u64, self.glyf.len)) return Error.Malformed;
        return self.glyf[start..end];
    }

    fn loadOutline(self: *const Font, a: std.mem.Allocator, g: i32, budget_in: *i32) Error!Outline {
        var o = Outline{};
        errdefer o.deinit(a);
        var budget = budget_in.*;
        try self.appendGlyph(a, &o, g, 0, &budget);
        budget_in.* = budget;
        return o;
    }

    fn appendGlyph(self: *const Font, a: std.mem.Allocator, o: *Outline, g: i32, depth: i32, budget: *i32) Error!void {
        if (depth > 8) return Error.Malformed;
        const d = (try self.glyphData(g)) orelse return;
        const nc = be16(d, 0) orelse return Error.Malformed;
        if (d.len < 10) return Error.Malformed;
        if (@as(i16, @bitCast(nc)) >= 0) {
            try self.appendSimple(a, o, d, nc);
        } else {
            try self.appendComposite(a, o, d, depth, budget);
        }
    }

    fn appendSimple(self: *const Font, a: std.mem.Allocator, o: *Outline, d: []const u8, n_contours_in: u16) Error!void {
        _ = self;
        if (n_contours_in == 0) return;
        const n_contours: usize = n_contours_in;
        var pos: usize = 10;
        var ends = try a.alloc(usize, n_contours);
        defer a.free(ends);
        var prev: i32 = -1;
        for (0..n_contours) |k| {
            const e = be16(d, pos) orelse return Error.Malformed;
            pos += 2;
            if (@as(i32, e) <= prev) return Error.Malformed;
            ends[k] = e;
            prev = e;
        }
        const n_pts: usize = @intCast(prev + 1);
        if (o.pts.items.len + n_pts > 1 << 16) return Error.Malformed;
        const ins_len = be16(d, pos) orelse return Error.Malformed;
        pos += 2 + @as(usize, ins_len);
        if (pos > d.len) return Error.Malformed;

        var flags = try a.alloc(u8, n_pts);
        defer a.free(flags);
        var i: usize = 0;
        while (i < n_pts) {
            if (pos >= d.len) return Error.Malformed;
            const fl = d[pos];
            pos += 1;
            flags[i] = fl;
            i += 1;
            if (fl & 8 != 0) {
                if (pos >= d.len) return Error.Malformed;
                var rep: usize = d[pos];
                pos += 1;
                if (i + rep > n_pts) return Error.Malformed;
                while (rep > 0) : (rep -= 1) {
                    flags[i] = fl;
                    i += 1;
                }
            }
        }

        const xs = try a.alloc(i32, n_pts);
        defer a.free(xs);
        const ys = try a.alloc(i32, n_pts);
        defer a.free(ys);
        for (0..2) |pass| {
            var short: u8 = 2;
            var same: u8 = 16;
            const out: []i32 = if (pass == 0) xs else ys;
            if (pass == 1) {
                short = 4;
                same = 32;
            }
            var v: i32 = 0;
            for (0..n_pts) |k| {
                const fl = flags[k];
                if (fl & short != 0) {
                    if (pos >= d.len) return Error.Malformed;
                    var dv: i32 = d[pos];
                    pos += 1;
                    if (fl & same == 0) dv = -dv;
                    v += dv;
                } else if (fl & same == 0) {
                    const be = be16(d, pos) orelse return Error.Malformed;
                    pos += 2;
                    v += @as(i16, @bitCast(be));
                }
                out[k] = v;
            }
        }

        const base = o.pts.items.len;
        for (0..n_pts) |k| {
            try o.pts.append(a, .{ .x = @floatFromInt(xs[k]), .y = @floatFromInt(ys[k]), .on = flags[k] & 1 != 0 });
        }
        for (ends) |e| try o.ends.append(a, base + e);
    }

    fn appendComposite(self: *const Font, a: std.mem.Allocator, o: *Outline, d: []const u8, depth: i32, budget: *i32) Error!void {
        const ARG_WORDS: u16 = 0x0001;
        const ARG_XY: u16 = 0x0002;
        const HAVE_SCALE: u16 = 0x0008;
        const MORE: u16 = 0x0020;
        const HAVE_XY_SCALE: u16 = 0x0040;
        const HAVE_2X2: u16 = 0x0080;
        const SCALED_OFFSET: u16 = 0x0800;
        const UNSCALED_OFFSET: u16 = 0x1000;
        var pos: usize = 10;
        while (true) {
            budget.* -= 1;
            if (budget.* < 0) return Error.Malformed;
            const flags = be16(d, pos) orelse return Error.Malformed;
            const gi = be16(d, pos + 2) orelse return Error.Malformed;
            pos += 4;

            var a1: i32 = 0;
            var a2: i32 = 0;
            if (flags & ARG_WORDS != 0) {
                const w1 = be16(d, pos) orelse return Error.Malformed;
                const w2 = be16(d, pos + 2) orelse return Error.Malformed;
                pos += 4;
                if (flags & ARG_XY != 0) {
                    a1 = @as(i16, @bitCast(w1));
                    a2 = @as(i16, @bitCast(w2));
                } else {
                    a1 = w1;
                    a2 = w2;
                }
            } else {
                if (pos + 2 > d.len) return Error.Malformed;
                if (flags & ARG_XY != 0) {
                    a1 = @as(i8, @bitCast(d[pos]));
                    a2 = @as(i8, @bitCast(d[pos + 1]));
                } else {
                    a1 = d[pos];
                    a2 = d[pos + 1];
                }
                pos += 2;
            }

            var xx: f32 = 1;
            var yx: f32 = 0;
            var xy: f32 = 0;
            var yy: f32 = 1;
            const F = struct {
                fn read(dd: []const u8, pp: *usize) Error!f32 {
                    const v = Font.be16(dd, pp.*) orelse return Error.Malformed;
                    pp.* += 2;
                    return @as(f32, @floatFromInt(@as(i16, @bitCast(v)))) / 16384;
                }
            };
            if (flags & HAVE_SCALE != 0) {
                xx = try F.read(d, &pos);
                yy = xx;
            } else if (flags & HAVE_XY_SCALE != 0) {
                xx = try F.read(d, &pos);
                yy = try F.read(d, &pos);
            } else if (flags & HAVE_2X2 != 0) {
                xx = try F.read(d, &pos);
                yx = try F.read(d, &pos);
                xy = try F.read(d, &pos);
                yy = try F.read(d, &pos);
            }

            var child = Outline{};
            defer child.deinit(a);
            try self.appendGlyph(a, &child, gi, depth + 1, budget);
            for (child.pts.items) |*p| {
                const px = xx * p.x + xy * p.y;
                const py = yx * p.x + yy * p.y;
                p.x = px;
                p.y = py;
            }
            var dx: f32 = 0;
            var dy: f32 = 0;
            if (flags & ARG_XY != 0) {
                dx = @floatFromInt(a1);
                dy = @floatFromInt(a2);
                if (flags & SCALED_OFFSET != 0 and flags & UNSCALED_OFFSET == 0) {
                    const ndx = xx * dx + xy * dy;
                    const ndy = yx * dx + yy * dy;
                    dx = ndx;
                    dy = ndy;
                }
            } else {
                const ia1: usize = @intCast(a1);
                const ia2: usize = @intCast(a2);
                if (ia1 >= o.pts.items.len or ia2 >= child.pts.items.len) return Error.Malformed;
                dx = o.pts.items[ia1].x - child.pts.items[ia2].x;
                dy = o.pts.items[ia1].y - child.pts.items[ia2].y;
            }
            if (o.pts.items.len + child.pts.items.len > 1 << 16) return Error.Malformed;
            const base = o.pts.items.len;
            for (child.pts.items) |p| try o.pts.append(a, .{ .x = p.x + dx, .y = p.y + dy, .on = p.on });
            for (child.ends.items) |e| try o.ends.append(a, base + e);

            if (flags & MORE == 0) return;
        }
    }

    /// Rasterizes glyph g at size px with anti-aliasing. alloc owns alpha.
    pub fn rasterize(self: *const Font, a: std.mem.Allocator, g: u16, size: f32) Error!Glyph {
        return self.rasterizeShifted(a, g, size, 0);
    }

    /// Rasterizes glyph `g` with its outline moved `dx` px right, for sub-pixel pen positions.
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

const Vec2 = struct {
    x: f32,
    y: f32,
    fn sub(self: Vec2, ox: f32, oy: f32) Vec2 {
        return .{ .x = self.x - ox, .y = self.y - oy };
    }
};

fn flattenContour(a: std.mem.Allocator, segs: *std.ArrayListUnmanaged(Vec2), pts: []const GPoint, s: f32) Error!void {
    const n = pts.len;
    if (n < 2) return;
    const pt = struct {
        fn f(p: GPoint, sc: f32) Vec2 {
            return .{ .x = p.x * sc, .y = -p.y * sc };
        }
    }.f;
    const mid = struct {
        fn f(x: Vec2, y: Vec2) Vec2 {
            return .{ .x = (x.x + y.x) / 2, .y = (x.y + y.y) / 2 };
        }
    }.f;

    var first: Vec2 = undefined;
    var begin: usize = 0;
    var count: usize = 0;
    if (pts[0].on) {
        first = pt(pts[0], s);
        begin = 1;
        count = n - 1;
    } else if (pts[n - 1].on) {
        first = pt(pts[n - 1], s);
        begin = 0;
        count = n - 1;
    } else {
        first = mid(pt(pts[0], s), pt(pts[n - 1], s));
        begin = 0;
        count = n;
    }

    var cur = first;
    var ctrl: Vec2 = undefined;
    var have_ctrl = false;
    var k: usize = 0;
    while (k < count) : (k += 1) {
        var idx = begin + k;
        if (idx >= n) idx -= n;
        const p = pt(pts[idx], s);
        if (pts[idx].on) {
            if (have_ctrl) {
                try flattenQuad(a, segs, cur, ctrl, p);
                cur = p;
                have_ctrl = false;
            } else {
                try segs.append(a, cur);
                try segs.append(a, p);
                cur = p;
            }
            continue;
        }
        if (have_ctrl) {
            const m = mid(ctrl, p);
            try flattenQuad(a, segs, cur, ctrl, m);
            cur = m;
        }
        ctrl = p;
        have_ctrl = true;
    }
    if (have_ctrl) {
        try flattenQuad(a, segs, cur, ctrl, first);
        cur = first;
    }
    if (cur.x != first.x or cur.y != first.y) {
        try segs.append(a, cur);
        try segs.append(a, first);
    }
}

fn flattenQuad(a: std.mem.Allocator, segs: *std.ArrayListUnmanaged(Vec2), p0: Vec2, p1: Vec2, p2: Vec2) Error!void {
    const ddx = p0.x - 2 * p1.x + p2.x;
    const ddy = p0.y - 2 * p1.y + p2.y;
    const dd: f64 = @sqrt(@as(f64, ddx * ddx + ddy * ddy));
    var n: usize = @intFromFloat(@ceil(@sqrt(dd / (4 * 0.05))));
    n = @max(1, @min(n, 64));
    var prev = p0;
    var i: usize = 1;
    while (i <= n) : (i += 1) {
        var p: Vec2 = undefined;
        if (i == n) {
            p = p2;
        } else {
            const t: f32 = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
            const u = 1 - t;
            p = .{
                .x = u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x,
                .y = u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y,
            };
        }
        try segs.append(a, prev);
        try segs.append(a, p);
        prev = p;
    }
}

const Accum = struct {
    w: usize,
    h: usize,
    stride: usize,
    a: []f32,

    fn init(a: std.mem.Allocator, w: usize, h: usize) Error!Accum {
        const stride = w + 2;
        const buf = a.alloc(f32, stride * h + 2) catch return Error.OutOfMemory;
        @memset(buf, 0);
        return .{ .w = w, .h = h, .stride = stride, .a = buf };
    }
    fn deinit(self: *Accum, a: std.mem.Allocator) void {
        a.free(self.a);
    }

    fn line(self: *Accum, p0_in: Vec2, p1_in: Vec2) void {
        var p0 = p0_in;
        var p1 = p1_in;
        if (p0.y == p1.y) return;
        var dir: f32 = 1;
        if (p0.y > p1.y) {
            dir = -1;
            const t = p0;
            p0 = p1;
            p1 = t;
        }
        const dxdy = (p1.x - p0.x) / (p1.y - p0.y);
        var x = p0.x;
        if (p0.y < 0) x -= p0.y * dxdy;
        const y_start: usize = @intCast(@max(0, @as(i32, @intFromFloat(@floor(p0.y)))));
        const y_end: usize = @intCast(@min(@as(i32, @intCast(self.h)), @as(i32, @intFromFloat(@ceil(p1.y)))));
        const maxx: f32 = @floatFromInt(self.w);
        var y = y_start;
        while (y < y_end) : (y += 1) {
            const row = y * self.stride;
            const fy: f32 = @floatFromInt(y);
            const dy = @min(fy + 1, p1.y) - @max(fy, p0.y);
            const xnext = x + dxdy * dy;
            const d = dy * dir;
            var x0 = x;
            var x1 = xnext;
            if (x0 > x1) {
                const t = x0;
                x0 = x1;
                x1 = t;
            }
            x0 = @max(0, @min(x0, maxx));
            x1 = @max(0, @min(x1, maxx));
            const x0floor = @floor(x0);
            const x0i: usize = @intCast(@as(i32, @intFromFloat(x0floor)));
            const x1ceil = @ceil(x1);
            const x1i: usize = @intCast(@as(i32, @intFromFloat(x1ceil)));
            if (x1i <= x0i + 1) {
                const xmf = 0.5 * (x0 + x1) - x0floor;
                self.a[row + x0i] += d - d * xmf;
                self.a[row + x0i + 1] += d * xmf;
            } else {
                const s = 1 / (x1 - x0);
                const x0f = x0 - x0floor;
                const a0 = 0.5 * s * (1 - x0f) * (1 - x0f);
                const x1f = x1 - x1ceil + 1;
                const am = 0.5 * s * x1f * x1f;
                self.a[row + x0i] += d * a0;
                if (x1i == x0i + 2) {
                    self.a[row + x0i + 1] += d * (1 - a0 - am);
                } else {
                    const a1 = s * (1.5 - x0f);
                    self.a[row + x0i + 1] += d * (a1 - a0);
                    var xi = x0i + 2;
                    while (xi < x1i - 1) : (xi += 1) self.a[row + xi] += d * s;
                    const a2 = a1 + @as(f32, @floatFromInt(x1i - x0i - 3)) * s;
                    self.a[row + x1i - 1] += d * (1 - a2 - am);
                }
                self.a[row + x1i] += d * am;
            }
            x = xnext;
        }
    }

    fn coverage(self: *Accum, out: []u8) void {
        var y: usize = 0;
        while (y < self.h) : (y += 1) {
            const row = self.a[y * self.stride .. y * self.stride + self.w];
            const dst = out[y * self.w .. (y + 1) * self.w];
            var acc: f32 = 0;
            for (row, 0..) |v, x| {
                acc += v;
                var c = acc;
                if (c < 0) c = -c;
                if (c > 1) c = 1;
                dst[x] = sharpenCoverage(c);
            }
        }
    }
};

fn sharpenCoverage(coverage: f32) u8 {
    const value: i32 = @intFromFloat(coverage * 255 + 0.5);
    if (value <= 24) return 0;
    if (value >= 231) return 255;
    return @intCast(@divTrunc((value - 24) * 255 + 103, 207));
}

test "glyph coverage contrast keeps solid pixels and tightens antialiasing" {
    try std.testing.expectEqual(@as(u8, 0), sharpenCoverage(0));
    try std.testing.expectEqual(@as(u8, 0), sharpenCoverage(24.0 / 255.0));
    try std.testing.expectEqual(@as(u8, 128), sharpenCoverage(128.0 / 255.0));
    try std.testing.expectEqual(@as(u8, 255), sharpenCoverage(231.0 / 255.0));
    try std.testing.expectEqual(@as(u8, 255), sharpenCoverage(1));
    try std.testing.expect(sharpenCoverage(64.0 / 255.0) < 64);
    try std.testing.expect(sharpenCoverage(192.0 / 255.0) > 192);
}

const ComObj = extern struct { vtable: [*]const *const anyopaque };
const Guid = extern struct { data1: u32, data2: u16, data3: u16, data4: [8]u8 };

const iid_dwrite_factory5 = Guid{
    .data1 = 0x958db99a,
    .data2 = 0xbe2a,
    .data3 = 0x4f09,
    .data4 = .{ 0xaf, 0x7d, 0x65, 0x18, 0x98, 0x03, 0xd1, 0xd3 },
};

fn comMethod(obj: *anyopaque, idx: usize, comptime Fn: type) Fn {
    const c: *const ComObj = @ptrCast(@alignCast(obj));
    return @ptrCast(@alignCast(c.vtable[idx]));
}

fn comRelease(obj: ?*anyopaque) void {
    if (obj) |o| {
        const rel = comMethod(o, 2, *const fn (*anyopaque) callconv(.winapi) u32);
        _ = rel(o);
    }
}

/// Returns true if `data` starts with a WOFF (`wOFF`) or WOFF2 (`wOF2`) header.
pub fn isWoffContainer(data: []const u8) bool {
    if (data.len < 4) return false;
    return std.mem.eql(u8, data[0..4], "wOF2") or std.mem.eql(u8, data[0..4], "wOFF");
}

/// Unpacks a WOFF or WOFF2 font buffer into raw TrueType/OpenType bytes using
/// Windows DirectWrite (`dwrite.dll` from System32, unloaded immediately after).
/// Caller owns the returned slice.
pub fn unpackWoff(a: std.mem.Allocator, data: []const u8) Error![]u8 {
    if (data.len < 4 or data.len > std.math.maxInt(u32)) return Error.Malformed;
    const container_type: u32 = if (std.mem.eql(u8, data[0..4], "wOF2"))
        2 // DWRITE_CONTAINER_TYPE_WOFF2
    else if (std.mem.eql(u8, data[0..4], "wOFF"))
        1 // DWRITE_CONTAINER_TYPE_WOFF
    else
        return Error.Unsupported;

    const dll = win32.LoadLibraryExW(win32.utf16z("dwrite.dll"), null, win32.LOAD_LIBRARY_SEARCH_SYSTEM32) orelse return Error.Unsupported;
    defer _ = win32.FreeLibrary(dll);

    const CreateFactory = *const fn (u32, *const Guid, *?*anyopaque) callconv(.winapi) i32;
    const create_fn: CreateFactory = @ptrCast(win32.GetProcAddress(dll, "DWriteCreateFactory") orelse return Error.Unsupported);
    var factory: ?*anyopaque = null;
    if (create_fn(0, &iid_dwrite_factory5, &factory) < 0 or factory == null) return Error.Unsupported;
    defer comRelease(factory);

    // IDWriteFactory5::UnpackFontFile is at vtable index 47.
    const UnpackFn = *const fn (*anyopaque, u32, *const anyopaque, u32, *?*anyopaque) callconv(.winapi) i32;
    const unpack_fn = comMethod(factory.?, 47, UnpackFn);
    var stream: ?*anyopaque = null;
    if (unpack_fn(factory.?, container_type, data.ptr, @intCast(data.len), &stream) < 0 or stream == null) {
        return Error.Malformed;
    }
    defer comRelease(stream);

    // IDWriteFontFileStream: ReadFileFragment=3, ReleaseFileFragment=4, GetFileSize=5.
    const GetSizeFn = *const fn (*anyopaque, *u64) callconv(.winapi) i32;
    var file_size: u64 = 0;
    if (comMethod(stream.?, 5, GetSizeFn)(stream.?, &file_size) < 0) return Error.Malformed;
    if (file_size < 12 or file_size > (32 << 20)) return Error.Malformed;

    const ReadFragFn = *const fn (*anyopaque, *?*const anyopaque, u64, u64, *?*anyopaque) callconv(.winapi) i32;
    const ReleaseFragFn = *const fn (*anyopaque, ?*anyopaque) callconv(.winapi) void;
    var frag_ptr: ?*const anyopaque = null;
    var frag_ctx: ?*anyopaque = null;
    if (comMethod(stream.?, 3, ReadFragFn)(stream.?, &frag_ptr, 0, file_size, &frag_ctx) < 0 or frag_ptr == null) {
        return Error.Malformed;
    }
    defer comMethod(stream.?, 4, ReleaseFragFn)(stream.?, frag_ctx);

    const out = a.alloc(u8, @intCast(file_size)) catch return Error.OutOfMemory;
    const src: [*]const u8 = @ptrCast(frag_ptr.?);
    @memcpy(out, src[0..out.len]);
    return out;
}
