const std = @import("std");

pub const image_char: u8 = 0x01;

pub const Weight = enum(u2) { regular, bold, black };

pub const Attr = packed struct(u32) {
    weight: Weight = .regular,
    italic: bool = false,
    underline: bool = false,
    pad: u4 = 0,
    size: u8 = 16,
    img: u16 = 0,

    pub fn weightValue(self: Attr) u16 {
        return switch (self.weight) {
            .regular => 400,
            .bold => 700,
            .black => 900,
        };
    }

    pub fn same(self: Attr, other: Attr) bool {
        return @as(u32, @bitCast(self)) == @as(u32, @bitCast(other));
    }
};

pub const Kind = enum { normal, h1, h2, h3 };

pub fn kindAttr(kind: Kind) Attr {
    return switch (kind) {
        .normal => .{},
        .h1 => .{ .weight = .black, .size = 30 },
        .h2 => .{ .weight = .bold, .size = 24 },
        .h3 => .{ .weight = .bold, .size = 19 },
    };
}

pub const Align = enum { left, center, right };

pub const Block = struct {
    kind: Kind = .normal,
    alignment: Align = .left,
    page_break: bool = false,
    text: std.ArrayListUnmanaged(u8) = .{},
    attrs: std.ArrayListUnmanaged(Attr) = .{},

    pub fn deinit(self: *Block, a: std.mem.Allocator) void {
        self.text.deinit(a);
        self.attrs.deinit(a);
    }

    pub fn len(self: *const Block) usize {
        return self.text.items.len;
    }
};

pub const Pos = struct {
    block: usize = 0,
    off: usize = 0,

    pub fn eql(self: Pos, o: Pos) bool {
        return self.block == o.block and self.off == o.off;
    }

    pub fn less(self: Pos, o: Pos) bool {
        return self.block < o.block or (self.block == o.block and self.off < o.off);
    }
};

pub fn ordered(p0: Pos, p1: Pos) [2]Pos {
    return if (p1.less(p0)) .{ p1, p0 } else .{ p0, p1 };
}

pub const Change = union(enum) {
    bold: bool,
    italic: bool,
    underline: bool,
    size: u8,
};

pub fn applyTo(attr: Attr, change: Change) Attr {
    var out = attr;
    switch (change) {
        .bold => |on| out.weight = if (on) (if (attr.weight == .black) .black else .bold) else .regular,
        .italic => |on| out.italic = on,
        .underline => |on| out.underline = on,
        .size => |s| out.size = s,
    }
    return out;
}

pub fn hasFlag(attr: Attr, change: Change) bool {
    return switch (change) {
        .bold => attr.weight != .regular,
        .italic => attr.italic,
        .underline => attr.underline,
        .size => |s| attr.size == s,
    };
}

pub fn utf8Len(lead: u8) usize {
    if (lead < 0x80) return 1;
    if (lead >= 0xF0) return 4;
    if (lead >= 0xE0) return 3;
    if (lead >= 0xC0) return 2;
    return 1;
}

pub fn isCont(b: u8) bool {
    return b & 0xC0 == 0x80;
}

pub const Doc = struct {
    a: std.mem.Allocator,
    blocks: std.ArrayListUnmanaged(Block) = .{},
    version: u64 = 1,

    pub fn init(a: std.mem.Allocator) !Doc {
        var d = Doc{ .a = a };
        try d.blocks.append(a, .{});
        return d;
    }

    pub fn deinit(self: *Doc) void {
        for (self.blocks.items) |*b| b.deinit(self.a);
        self.blocks.deinit(self.a);
    }

    pub fn block(self: *Doc, i: usize) *Block {
        return &self.blocks.items[i];
    }

    pub fn endPos(self: *Doc) Pos {
        const last = self.blocks.items.len - 1;
        return .{ .block = last, .off = self.blocks.items[last].len() };
    }

    pub fn attrAt(self: *Doc, pos: Pos) Attr {
        const b = self.block(pos.block);
        var i = pos.off;
        while (i > 0) {
            i -= 1;
            if (!isCont(b.text.items[i]) and b.text.items[i] != image_char) return b.attrs.items[i];
        }
        var j = pos.off;
        while (j < b.len()) : (j += 1) {
            if (!isCont(b.text.items[j]) and b.text.items[j] != image_char) return b.attrs.items[j];
        }
        return kindAttr(b.kind);
    }

    pub fn insert(self: *Doc, pos: Pos, bytes: []const u8, attr: Attr) !Pos {
        const b = self.block(pos.block);
        try b.text.insertSlice(self.a, pos.off, bytes);
        try b.attrs.insertSlice(self.a, pos.off, try self.attrRun(attr, bytes.len));
        self.version += 1;
        return .{ .block = pos.block, .off = pos.off + bytes.len };
    }

    var run_buf: [256]Attr = undefined;

    fn attrRun(self: *Doc, attr: Attr, n: usize) ![]const Attr {
        _ = self;
        if (n > run_buf.len) return error.TooLong;
        @memset(run_buf[0..n], attr);
        return run_buf[0..n];
    }

    pub fn insertImage(self: *Doc, pos: Pos, img: u16) !Pos {
        var attr = self.attrAt(pos);
        attr.img = img;
        return self.insert(pos, &.{image_char}, attr);
    }

    pub fn insertPlain(self: *Doc, pos_in: Pos, text: []const u8, attr: Attr) !Pos {
        var pos = pos_in;
        var buf: [256]u8 = undefined;
        var n: usize = 0;
        var i: usize = 0;
        while (i < text.len) {
            const c = text[i];
            if (c == '\n') {
                if (n > 0) pos = try self.insert(pos, buf[0..n], attr);
                n = 0;
                pos = try self.split(pos);
                i += 1;
                continue;
            }
            if (c < 0x20 and c != '\t') {
                i += 1;
                continue;
            }
            const l = @min(utf8Len(c), text.len - i);
            if (n + l > buf.len) {
                pos = try self.insert(pos, buf[0..n], attr);
                n = 0;
            }
            if (c == '\t') {
                buf[n] = ' ';
                n += 1;
            } else {
                @memcpy(buf[n .. n + l], text[i .. i + l]);
                n += l;
            }
            i += l;
        }
        if (n > 0) pos = try self.insert(pos, buf[0..n], attr);
        return pos;
    }

    pub fn split(self: *Doc, pos: Pos) !Pos {
        const b = self.block(pos.block);
        var nb = Block{ .kind = b.kind, .alignment = b.alignment };
        if (b.kind != .normal and pos.off == b.len()) nb.kind = .normal;
        errdefer nb.deinit(self.a);
        try nb.text.appendSlice(self.a, b.text.items[pos.off..]);
        try nb.attrs.appendSlice(self.a, b.attrs.items[pos.off..]);
        b.text.shrinkRetainingCapacity(pos.off);
        b.attrs.shrinkRetainingCapacity(pos.off);
        try self.blocks.insert(self.a, pos.block + 1, nb);
        self.version += 1;
        return .{ .block = pos.block + 1, .off = 0 };
    }

    pub fn insertPageBreak(self: *Doc, pos: Pos) !Pos {
        const q = try self.split(pos);
        self.block(q.block).page_break = true;
        return q;
    }

    pub fn appendPage(self: *Doc) !Pos {
        try self.blocks.append(self.a, .{ .page_break = true });
        self.version += 1;
        return .{ .block = self.blocks.items.len - 1, .off = 0 };
    }

    pub fn removeBlocks(self: *Doc, b0: usize, b1: usize) void {
        if (b1 < b0 or b1 - b0 + 1 >= self.blocks.items.len) return;
        var i = b0;
        while (i <= b1) : (i += 1) self.blocks.items[i].deinit(self.a);
        self.blocks.replaceRange(self.a, b0, b1 - b0 + 1, &.{}) catch {};
        self.version += 1;
    }

    pub fn remove(self: *Doc, p0_in: Pos, p1_in: Pos) !Pos {
        const r = ordered(p0_in, p1_in);
        const p0 = r[0];
        const p1 = r[1];
        if (p0.eql(p1)) return p0;
        self.version += 1;
        if (p0.block == p1.block) {
            const b = self.block(p0.block);
            try b.text.replaceRange(self.a, p0.off, p1.off - p0.off, &.{});
            try b.attrs.replaceRange(self.a, p0.off, p1.off - p0.off, &.{});
            return p0;
        }
        const first = self.block(p0.block);
        first.text.shrinkRetainingCapacity(p0.off);
        first.attrs.shrinkRetainingCapacity(p0.off);
        const last = self.blocks.items[p1.block];
        try first.text.appendSlice(self.a, last.text.items[p1.off..]);
        try first.attrs.appendSlice(self.a, last.attrs.items[p1.off..]);
        var i = p0.block + 1;
        while (i <= p1.block) : (i += 1) self.blocks.items[i].deinit(self.a);
        try self.blocks.replaceRange(self.a, p0.block + 1, p1.block - p0.block, &.{});
        return p0;
    }

    pub fn applyChange(self: *Doc, p0_in: Pos, p1_in: Pos, change: Change) void {
        const r = ordered(p0_in, p1_in);
        var bi = r[0].block;
        while (bi <= r[1].block) : (bi += 1) {
            const b = self.block(bi);
            const s = if (bi == r[0].block) r[0].off else 0;
            const e = if (bi == r[1].block) r[1].off else b.len();
            for (b.attrs.items[s..e]) |*at| at.* = applyTo(at.*, change);
        }
        self.version += 1;
    }

    pub fn allHave(self: *Doc, p0_in: Pos, p1_in: Pos, change: Change) bool {
        const r = ordered(p0_in, p1_in);
        var bi = r[0].block;
        var any = false;
        while (bi <= r[1].block) : (bi += 1) {
            const b = self.block(bi);
            const s = if (bi == r[0].block) r[0].off else 0;
            const e = if (bi == r[1].block) r[1].off else b.len();
            for (b.text.items[s..e], b.attrs.items[s..e]) |c, at| {
                if (isCont(c) or c == image_char) continue;
                any = true;
                if (!hasFlag(at, change)) return false;
            }
        }
        return any;
    }

    pub fn setKind(self: *Doc, b0: usize, b1: usize, kind: Kind) void {
        const base = kindAttr(kind);
        var bi = b0;
        while (bi <= b1) : (bi += 1) {
            const b = self.block(bi);
            b.kind = kind;
            for (b.attrs.items) |*at| {
                at.weight = base.weight;
                at.size = base.size;
            }
        }
        self.version += 1;
    }

    pub fn setAlign(self: *Doc, b0: usize, b1: usize, al: Align) void {
        var bi = b0;
        while (bi <= b1) : (bi += 1) self.block(bi).alignment = al;
        self.version += 1;
    }

    pub fn plainText(self: *Doc, a: std.mem.Allocator, p0_in: Pos, p1_in: Pos) ![]u8 {
        const r = ordered(p0_in, p1_in);
        var out: std.ArrayListUnmanaged(u8) = .{};
        errdefer out.deinit(a);
        var bi = r[0].block;
        while (bi <= r[1].block) : (bi += 1) {
            const b = self.block(bi);
            const s = if (bi == r[0].block) r[0].off else 0;
            const e = if (bi == r[1].block) r[1].off else b.len();
            for (b.text.items[s..e]) |c| {
                if (c != image_char) try out.append(a, c);
            }
            if (bi != r[1].block) try out.appendSlice(a, "\r\n");
        }
        return out.toOwnedSlice(a);
    }

    pub fn prev(self: *Doc, pos: Pos) Pos {
        if (pos.off == 0) {
            if (pos.block == 0) return pos;
            return .{ .block = pos.block - 1, .off = self.block(pos.block - 1).len() };
        }
        const t = self.block(pos.block).text.items;
        var i = pos.off - 1;
        while (i > 0 and isCont(t[i])) i -= 1;
        return .{ .block = pos.block, .off = i };
    }

    pub fn next(self: *Doc, pos: Pos) Pos {
        const b = self.block(pos.block);
        if (pos.off >= b.len()) {
            if (pos.block + 1 >= self.blocks.items.len) return pos;
            return .{ .block = pos.block + 1, .off = 0 };
        }
        return .{ .block = pos.block, .off = @min(b.len(), pos.off + utf8Len(b.text.items[pos.off])) };
    }

    fn isWordByte(c: u8) bool {
        return c >= 0x80 or std.ascii.isAlphanumeric(c) or c == '_';
    }

    pub fn wordLeft(self: *Doc, pos: Pos) Pos {
        if (pos.off == 0) return self.prev(pos);
        const t = self.block(pos.block).text.items;
        var i = pos.off;
        while (i > 0 and !isWordByte(t[i - 1])) i -= 1;
        while (i > 0 and isWordByte(t[i - 1])) i -= 1;
        return .{ .block = pos.block, .off = i };
    }

    pub fn wordRight(self: *Doc, pos: Pos) Pos {
        const t = self.block(pos.block).text.items;
        if (pos.off >= t.len) return self.next(pos);
        var i = pos.off;
        while (i < t.len and isWordByte(t[i])) i += 1;
        while (i < t.len and !isWordByte(t[i])) i += 1;
        return .{ .block = pos.block, .off = i };
    }

    pub fn wordAt(self: *Doc, pos: Pos) [2]Pos {
        const t = self.block(pos.block).text.items;
        var s = pos.off;
        var e = pos.off;
        const word = (s < t.len and isWordByte(t[s])) or (s > 0 and isWordByte(t[s - 1]));
        while (s > 0 and isWordByte(t[s - 1]) == word and t[s - 1] != image_char) s -= 1;
        while (e < t.len and isWordByte(t[e]) == word and t[e] != image_char) e += 1;
        if (s == e and e < t.len) e += utf8Len(t[e]);
        return .{ .{ .block = pos.block, .off = s }, .{ .block = pos.block, .off = e } };
    }
};

test "insert split remove" {
    const a = std.testing.allocator;
    var d = try Doc.init(a);
    defer d.deinit();
    var p = try d.insertPlain(.{}, "Hola mundo\nSegunda línea", .{});
    try std.testing.expectEqual(@as(usize, 2), d.blocks.items.len);
    try std.testing.expectEqual(@as(usize, 1), p.block);
    p = try d.remove(.{ .block = 0, .off = 4 }, .{ .block = 1, .off = 7 });
    try std.testing.expectEqual(@as(usize, 1), d.blocks.items.len);
    try std.testing.expectEqualStrings("Hola línea", d.block(0).text.items);
    try std.testing.expectEqual(d.block(0).text.items.len, d.block(0).attrs.items.len);
    d.applyChange(.{ .block = 0, .off = 0 }, .{ .block = 0, .off = 4 }, .{ .bold = true });
    try std.testing.expect(d.allHave(.{}, .{ .block = 0, .off = 4 }, .{ .bold = true }));
    try std.testing.expect(!d.allHave(.{}, .{ .block = 0, .off = 6 }, .{ .bold = true }));
    const txt = try d.plainText(a, .{}, d.endPos());
    defer a.free(txt);
    try std.testing.expectEqualStrings("Hola línea", txt);
    const q = d.prev(.{ .block = 0, .off = 7 });
    try std.testing.expectEqual(@as(usize, 6), q.off);
    const wd = d.wordAt(.{ .block = 0, .off = 7 });
    try std.testing.expectEqual(@as(usize, 5), wd[0].off);
    try std.testing.expectEqual(@as(usize, 11), wd[1].off);
}

test "heading split makes normal paragraph" {
    const a = std.testing.allocator;
    var d = try Doc.init(a);
    defer d.deinit();
    const p = try d.insertPlain(.{}, "Título", kindAttr(.h1));
    d.setKind(0, 0, .h1);
    const q = try d.split(p);
    try std.testing.expectEqual(Kind.normal, d.block(q.block).kind);
}

test "page break and remove blocks" {
    const a = std.testing.allocator;
    var d = try Doc.init(a);
    defer d.deinit();
    const p = try d.insertPlain(.{}, "uno", .{});
    const q = try d.insertPageBreak(p);
    try std.testing.expect(d.block(q.block).page_break);
    const r = try d.appendPage();
    try std.testing.expectEqual(@as(usize, 2), r.block);
    d.removeBlocks(1, 2);
    try std.testing.expectEqual(@as(usize, 1), d.blocks.items.len);
    d.removeBlocks(0, 0);
    try std.testing.expectEqual(@as(usize, 1), d.blocks.items.len);
}
