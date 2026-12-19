const font = @import("../font.zig");
const fallback = @import("fallback.zig");
const be16 = Font.be16;
const be32 = Font.be32;
const Error = font.Error;
const Font = font.Font;

pub fn selectCmap(self: *Font, cmap: []const u8) Error!void {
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

pub fn validCmap12(sub: []const u8) bool {
    const n = be32(sub, 12) orelse return false;
    return @as(u64, n) * 12 + 16 <= @as(u64, sub.len);
}

pub fn validCmap4(sub: []const u8) bool {
    const sc2 = be16(sub, 6) orelse return false;
    return 16 + 4 * @as(usize, sc2) <= sub.len and sc2 % 2 == 0;
}

pub fn glyphIndex(self: *const Font, r: u21) u16 {
    const g = self.rawGlyph(r);
    if (g != 0) return g;
    switch (fallback.substitute(r)) {
        .none => return 0,
        .hidden => return Font.no_glyph,
        .map => |m| {
            const mg = self.rawGlyph(m);
            return if (mg != 0) mg else 0;
        },
    }
}

pub fn rawGlyph(self: *const Font, r: u21) u16 {
    var g: u32 = 0;
    switch (self.cmap_format) {
        12 => g = self.lookup12(r),
        4 => g = self.lookup4(r),
        else => {},
    }
    if (g >= @as(u32, @intCast(self.num_glyphs))) return 0;
    return @intCast(g);
}

pub fn lookup12(self: *const Font, c: u32) u32 {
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

pub fn lookup4(self: *const Font, c: u32) u32 {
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
