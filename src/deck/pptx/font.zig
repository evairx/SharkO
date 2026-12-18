const std = @import("std");

pub const Info = struct {
    family: []const u8 = "",
    bold: bool = false,
    italic: bool = false,
    fs_type: u16 = 0,
    panose: [10]u8 = [_]u8{0} ** 10,
    charset: u8 = 1,
    pitch_family: u8 = 0,
};

const NameKind = enum { be, mac };

const NameRef = struct {
    data: []const u8,
    kind: NameKind,
};

const Meta = struct {
    ttf: []const u8,
    name_tbl: ?[]const u8 = null,
    bold: bool = false,
    italic: bool = false,
    weight: u16 = 400,
    fs_type: u16 = 0,
    panose: [10]u8 = [_]u8{0} ** 10,
    unicode_ranges: [4]u32 = .{ 0, 0, 0, 0 },
    code_pages: [2]u32 = .{ 1, 0 },
    checksum_adjustment: u32 = 0,
    fixed_pitch: bool = false,
};

fn rd16(b: []const u8, o: usize) ?u16 {
    if (o > b.len or b.len - o < 2) return null;
    return std.mem.readInt(u16, b[o..][0..2], .big);
}

fn rd32(b: []const u8, o: usize) ?u32 {
    if (o > b.len or b.len - o < 4) return null;
    return std.mem.readInt(u32, b[o..][0..4], .big);
}

fn findTable(ttf: []const u8, tag: *const [4]u8) ?[]const u8 {
    const count = rd16(ttf, 4) orelse return null;
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const base = 12 + i * 16;
        if (base + 16 > ttf.len) return null;
        if (!std.mem.eql(u8, ttf[base..][0..4], tag)) continue;
        const off = rd32(ttf, base + 8) orelse return null;
        const len = rd32(ttf, base + 12) orelse return null;
        if (off > ttf.len or len > ttf.len - off) return null;
        return ttf[off..][0..len];
    }
    return null;
}

fn parse(ttf: []const u8) ?Meta {
    const ver = rd32(ttf, 0) orelse return null;
    if (ver != 0x00010000 and ver != 0x4F54544F and ver != 0x74727565) return null;
    const count = rd16(ttf, 4) orelse return null;
    if (count == 0 or 12 + @as(usize, count) * 16 > ttf.len) return null;
    var m = Meta{ .ttf = ttf };
    var mac_style: u16 = 0;
    if (findTable(ttf, "head")) |head| {
        if (head.len >= 46) {
            m.checksum_adjustment = rd32(head, 8) orelse 0;
            mac_style = rd16(head, 44) orelse 0;
        }
    }
    m.bold = (mac_style & 1) != 0;
    m.italic = (mac_style & 2) != 0;
    if (findTable(ttf, "OS/2")) |os2| {
        if (os2.len >= 68) {
            const os2_version = rd16(os2, 0) orelse 0;
            m.weight = rd16(os2, 4) orelse 400;
            m.fs_type = rd16(os2, 8) orelse 0;
            @memcpy(&m.panose, os2[32..42]);
            for (&m.unicode_ranges, 0..) |*r, i| r.* = rd32(os2, 42 + i * 4) orelse 0;
            const sel = rd16(os2, 62) orelse 0;
            m.bold = m.weight >= 600 or (sel & 0x20) != 0;
            if ((sel & 1) != 0) m.italic = true;
            if (os2_version >= 1 and os2.len >= 86) {
                m.code_pages = .{ rd32(os2, 78) orelse 1, rd32(os2, 82) orelse 0 };
            }
        }
    }
    if (m.bold and m.weight < 600) m.weight = 700;
    if (findTable(ttf, "post")) |post| {
        if (post.len >= 16) m.fixed_pitch = (rd32(post, 12) orelse 0) != 0;
    }
    m.name_tbl = findTable(ttf, "name");
    return m;
}

fn findName(m: Meta, id: u16) ?NameRef {
    const t = m.name_tbl orelse return null;
    if (t.len < 6) return null;
    const count = rd16(t, 2) orelse return null;
    const storage = rd16(t, 4) orelse return null;
    var best: ?NameRef = null;
    var best_pri: u8 = 0;
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const rec = 6 + i * 12;
        if (rec + 12 > t.len) break;
        const platform = rd16(t, rec) orelse break;
        const encoding = rd16(t, rec + 2) orelse break;
        const lang = rd16(t, rec + 4) orelse break;
        const nid = rd16(t, rec + 6) orelse break;
        if (nid != id) continue;
        const len = rd16(t, rec + 8) orelse break;
        const off = rd16(t, rec + 10) orelse break;
        const start = @as(usize, storage) + off;
        if (start > t.len or len > t.len - start or len == 0) continue;
        const data = t[start..][0..len];
        var kind: NameKind = undefined;
        var pri: u8 = undefined;
        if (platform == 3) {
            kind = .be;
            pri = if (lang == 0x0409) 4 else 3;
        } else if (platform == 0) {
            kind = .be;
            pri = 2;
        } else if (platform == 1 and encoding == 0) {
            kind = .mac;
            pri = 1;
        } else continue;
        if (pri > best_pri) {
            best_pri = pri;
            best = .{ .data = data, .kind = kind };
        }
    }
    return best;
}

fn familyRef(m: Meta) ?NameRef {
    return findName(m, 16) orelse findName(m, 1);
}

fn macRomanCodepoint(c: u8) u21 {
    if (c < 0x80) return c;
    const table = [_]u16{
        0xC4,   0xC5,   0xC7,   0xC9,   0xD1,   0xD6,   0xDC,   0xE1,   0xE0,   0xE2,   0xE4,   0xE3,   0xE5,   0xE7,   0xE9,   0xE8,
        0xEA,   0xEB,   0xED,   0xEC,   0xEE,   0xEF,   0xF1,   0xF3,   0xF2,   0xF4,   0xF6,   0xF5,   0xFA,   0xF9,   0xFB,   0xFC,
        0x2020, 0xB0,   0xA2,   0xA3,   0xA7,   0x2022, 0xB6,   0xDF,   0xAE,   0xA9,   0x2122, 0xB4,   0xA8,   0x2260, 0xC6,   0xD8,
        0x221E, 0xB1,   0x2264, 0x2265, 0xA5,   0xB5,   0x2202, 0x2211, 0x220F, 0x3C0,  0x222B, 0xAA,   0xBA,   0x3A9,  0xE6,   0xF8,
        0xBF,   0xA1,   0xAC,   0x221A, 0x192,  0x2248, 0x2206, 0xAB,   0xBB,   0x2026, 0xA0,   0xC0,   0xC3,   0xD5,   0x152,  0x153,
        0x2013, 0x2014, 0x201C, 0x201D, 0x2018, 0x2019, 0xF7,   0x25CA, 0xFF,   0x178,  0x2044, 0x20AC, 0x2039, 0x203A, 0xFB01, 0xFB02,
        0x2021, 0xB7,   0x201A, 0x201E, 0x2030, 0xC2,   0xCA,   0xC1,   0xCB,   0xC8,   0xCD,   0xCE,   0xCF,   0xCC,   0xD3,   0xD4,
        0xF8FF, 0xD2,   0xDA,   0xDB,   0xD9,   0x131,  0x2C6,  0x2DC,  0xAF,   0x2D8,  0x2D9,  0x2DA,  0xB8,   0x2DD,  0x2DB,  0x2C7,
    };
    return table[c - 0x80];
}

fn nextUnit(r: NameRef, pos: *usize) ?u16 {
    switch (r.kind) {
        .be => {
            if (pos.* + 1 >= r.data.len) return null;
            const u = std.mem.readInt(u16, r.data[pos.*..][0..2], .big);
            pos.* += 2;
            return u;
        },
        .mac => {
            if (pos.* >= r.data.len) return null;
            const c = macRomanCodepoint(r.data[pos.*]);
            pos.* += 1;
            return @intCast(c);
        },
    }
}

fn decodeUtf8(r: NameRef, buf: []u8) []const u8 {
    var n: usize = 0;
    var pos: usize = 0;
    while (nextUnit(r, &pos)) |u| {
        var cp: u21 = u;
        if (u >= 0xD800 and u < 0xDC00) {
            var p2 = pos;
            if (nextUnit(r, &p2)) |lo| {
                if (lo >= 0xDC00 and lo < 0xE000) {
                    cp = 0x10000 + ((@as(u21, u) - 0xD800) << 10) + (lo - 0xDC00);
                    pos = p2;
                } else cp = 0xFFFD;
            } else cp = 0xFFFD;
        } else if (u >= 0xDC00 and u < 0xE000) cp = 0xFFFD;
        var tmp: [4]u8 = undefined;
        const l = std.unicode.utf8Encode(cp, &tmp) catch continue;
        if (n + l > buf.len) break;
        @memcpy(buf[n..][0..l], tmp[0..l]);
        n += l;
    }
    return buf[0..n];
}

fn charsetOf(cp: u32) u8 {
    const map = [_]struct { bit: u5, cs: u8 }{
        .{ .bit = 0, .cs = 0 },
        .{ .bit = 1, .cs = 238 },
        .{ .bit = 2, .cs = 204 },
        .{ .bit = 3, .cs = 161 },
        .{ .bit = 4, .cs = 162 },
        .{ .bit = 5, .cs = 177 },
        .{ .bit = 6, .cs = 178 },
        .{ .bit = 7, .cs = 186 },
        .{ .bit = 8, .cs = 163 },
        .{ .bit = 16, .cs = 222 },
        .{ .bit = 17, .cs = 128 },
        .{ .bit = 18, .cs = 134 },
        .{ .bit = 19, .cs = 129 },
        .{ .bit = 20, .cs = 136 },
    };
    for (map) |e| {
        if ((cp >> e.bit) & 1 != 0) return e.cs;
    }
    return 1;
}

fn pitchFamilyOf(panose: [10]u8, fixed: bool) u8 {
    const pitch: u8 = if (fixed) 1 else 2;
    const fam: u8 = switch (panose[0]) {
        2 => if (fixed) 0x30 else switch (panose[1]) {
            2...10, 14, 15 => 0x10,
            11...13 => 0x20,
            else => 0x20,
        },
        3 => 0x40,
        4 => 0x50,
        else => if (fixed) 0x30 else 0x20,
    };
    return pitch | fam;
}

pub fn info(ttf: []const u8, family_buf: []u8) ?Info {
    const m = parse(ttf) orelse return null;
    var out = Info{};
    if (familyRef(m)) |r| out.family = decodeUtf8(r, family_buf);
    out.bold = m.bold;
    out.italic = m.italic;
    out.fs_type = m.fs_type;
    out.panose = m.panose;
    out.charset = charsetOf(m.code_pages[0]);
    out.pitch_family = pitchFamilyOf(m.panose, m.fixed_pitch);
    return out;
}

pub fn embeddable(fs_type: u16) bool {
    if (fs_type & 0x0200 != 0) return false;
    if (fs_type & 0x0002 != 0 and fs_type & 0x000C == 0) return false;
    return true;
}

const List = std.ArrayList(u8);

fn putAscii(l: *List, s: []const u8) !void {
    for (s) |c| {
        try l.append(c);
        try l.append(0);
    }
}

fn putName(l: *List, r: NameRef) !void {
    var pos: usize = 0;
    while (nextUnit(r, &pos)) |u| {
        var b: [2]u8 = undefined;
        std.mem.writeInt(u16, &b, u, .little);
        try l.appendSlice(&b);
    }
}

fn putOrAscii(l: *List, r: ?NameRef, fallback: []const u8) !void {
    if (r) |x| try putName(l, x) else try putAscii(l, fallback);
}

fn put16(buf: []u8, o: usize, v: u16) void {
    std.mem.writeInt(u16, buf[o..][0..2], v, .little);
}

fn put32(buf: []u8, o: usize, v: u32) void {
    std.mem.writeInt(u32, buf[o..][0..4], v, .little);
}

pub fn eotFromTtf(a: std.mem.Allocator, ttf: []const u8) !?[]u8 {
    const m = parse(ttf) orelse return null;
    if (!embeddable(m.fs_type)) return null;

    var family = List.init(a);
    defer family.deinit();
    var style = List.init(a);
    defer style.deinit();
    var version = List.init(a);
    defer version.deinit();
    var full = List.init(a);
    defer full.deinit();

    const fam_ref = familyRef(m);
    try putOrAscii(&family, fam_ref, "CustomFont");
    const default_style: []const u8 = if (m.italic)
        (if (m.weight >= 600) "Bold Italic" else "Italic")
    else if (m.weight >= 600) "Bold" else "Regular";
    const style_ref = findName(m, 17) orelse findName(m, 2);
    try putOrAscii(&style, style_ref, default_style);
    try putOrAscii(&version, findName(m, 5), "Version 1.0");
    if (findName(m, 4)) |r| {
        try putName(&full, r);
    } else {
        try putOrAscii(&full, fam_ref, "CustomFont");
        try putAscii(&full, " ");
        try putOrAscii(&full, style_ref, default_style);
    }

    const fields = [_]*List{ &family, &style, &version, &full };
    var header: usize = 82 + 2;
    for (fields) |f| {
        if (f.items.len > 0xFFFE) f.shrinkRetainingCapacity(0xFFFE);
        header += 2 + f.items.len + 2;
    }
    const total = header + ttf.len;
    if (total > std.math.maxInt(u32)) return error.FontTooLarge;
    const eot = try a.alloc(u8, total);
    errdefer a.free(eot);
    @memset(eot[0..header], 0);
    put32(eot, 0, @intCast(total));
    put32(eot, 4, @intCast(ttf.len));
    put32(eot, 8, 0x00020001);
    @memcpy(eot[16..26], &m.panose);
    eot[26] = 1;
    eot[27] = if (m.italic) 1 else 0;
    put32(eot, 28, m.weight);
    put16(eot, 32, m.fs_type);
    put16(eot, 34, 0x504C);
    for (m.unicode_ranges, 0..) |r, i| put32(eot, 36 + i * 4, r);
    put32(eot, 52, m.code_pages[0]);
    put32(eot, 56, m.code_pages[1]);
    put32(eot, 60, m.checksum_adjustment);
    var cur: usize = 82;
    for (fields) |f| {
        put16(eot, cur, @intCast(f.items.len));
        cur += 2;
        @memcpy(eot[cur..][0..f.items.len], f.items);
        cur += f.items.len + 2;
    }
    cur += 2;
    @memcpy(eot[cur..], ttf);
    return eot;
}

const office_fonts = [_][]const u8{
    "arial",          "arial black",            "calibri",           "calibri light", "cambria",
    "candara",        "comic sans ms",          "consolas",          "constantia",    "corbel",
    "courier new",    "franklin gothic medium", "gabriola",          "georgia",       "impact",
    "lucida console", "lucida sans unicode",    "palatino linotype", "segoe print",   "segoe script",
    "sitka",          "sylfaen",                "symbol",            "tahoma",        "times new roman",
    "trebuchet ms",   "verdana",                "webdings",          "wingdings",     "aptos",
    "bahnschrift",
};

pub fn officeHasFont(family: []const u8) bool {
    const f = std.mem.trim(u8, family, " \t\"'");
    if (f.len == 0) return false;
    if (std.ascii.startsWithIgnoreCase(f, "segoe ui")) return true;
    for (office_fonts) |n| {
        if (std.ascii.eqlIgnoreCase(f, n)) return true;
    }
    return false;
}

test {
    _ = @import("../../tests/deck_test/font_test.zig");
}
