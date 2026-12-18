const std = @import("std");
const model = @import("model.zig");
const Doc = model.Doc;
const Pos = model.Pos;
const ordered = model.ordered;
const isCont = model.isCont;
const utf8Len = model.utf8Len;
const image_char = model.image_char;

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

pub fn isWordByte(c: u8) bool {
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
