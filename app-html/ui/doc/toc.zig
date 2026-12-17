const std = @import("std");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const DocState = state_mod.DocState;
const Block = model.Block;

pub const title_text = "Índice";
pub const empty_text = "Agrega títulos (Título 1, 2 o 3) y pulsa Actualizar índice";
pub const no_ref: u32 = std.math.maxInt(u32);
pub const title_attr: model.Attr = .{ .weight = .bold, .size = 20 };
pub const line_size: u8 = 15;

fn level(kind: model.Kind) u2 {
    return switch (kind) {
        .normal => 0,
        .h1 => 1,
        .h2 => 2,
        .h3 => 3,
    };
}

fn isHeading(b: *const Block) bool {
    return b.toc == 0 and b.kind != .normal;
}

pub fn targetBlock(doc: *model.Doc, ref: u32) ?usize {
    if (ref == no_ref) return null;
    var n: u32 = 0;
    for (doc.blocks.items, 0..) |*b, i| {
        if (!isHeading(b)) continue;
        if (n == ref) return i;
        n += 1;
    }
    return null;
}

fn textBlock(a: std.mem.Allocator, text: []const u8, attr: model.Attr) !Block {
    var b = Block{};
    errdefer b.deinit(a);
    for (text) |c| {
        if (c == model.image_char or c == '\n' or c == '\r') continue;
        try b.text.append(a, c);
        try b.attrs.append(a, attr);
    }
    return b;
}

fn freeBlocks(a: std.mem.Allocator, list: *std.ArrayListUnmanaged(Block)) void {
    for (list.items) |*b| b.deinit(a);
    list.deinit(a);
}

pub fn buildLines(a: std.mem.Allocator, doc: *model.Doc) !std.ArrayListUnmanaged(Block) {
    var out: std.ArrayListUnmanaged(Block) = .{};
    errdefer freeBlocks(a, &out);
    var n: u32 = 0;
    for (doc.blocks.items) |*h| {
        if (!isHeading(h)) continue;
        const lv = level(h.kind);
        const attr: model.Attr = .{ .weight = if (lv == 1) .bold else .regular, .size = line_size };
        var b = try textBlock(a, h.text.items, attr);
        if (b.len() == 0) {
            b.deinit(a);
            b = try textBlock(a, "Título sin texto", attr);
        }
        b.toc = lv;
        b.toc_ref = n;
        b.indent = lv - 1;
        out.append(a, b) catch |e| {
            b.deinit(a);
            return e;
        };
        n += 1;
    }
    if (out.items.len == 0) {
        var b = try textBlock(a, empty_text, .{ .size = line_size });
        b.toc = 1;
        b.toc_ref = no_ref;
        out.append(a, b) catch |e| {
            b.deinit(a);
            return e;
        };
    }
    return out;
}

pub fn findRun(doc: *model.Doc) ?[2]usize {
    for (doc.blocks.items, 0..) |*b, i| {
        if (b.toc == 0) continue;
        var e = i + 1;
        while (e < doc.blocks.items.len and doc.blocks.items[e].toc > 0) e += 1;
        return .{ i, e };
    }
    return null;
}

pub fn insertAt(doc: *model.Doc, at: model.Pos) !usize {
    const a = doc.a;
    var idx = at.block;
    if (at.off > 0 and at.off >= doc.block(at.block).len()) {
        idx += 1;
        if (idx == doc.blocks.items.len) {
            try doc.blocks.append(a, .{});
            doc.version += 1;
        }
    } else if (at.off > 0) {
        _ = try doc.split(at);
        idx += 1;
    }
    var lines = try buildLines(a, doc);
    defer lines.deinit(a);
    var title = try textBlock(a, title_text, title_attr);
    if (doc.blocks.items[idx].page_break and at.off == 0) {
        doc.blocks.items[idx].page_break = false;
        title.page_break = true;
    }
    doc.blocks.insert(a, idx, title) catch |e| {
        title.deinit(a);
        for (lines.items) |*b| b.deinit(a);
        return e;
    };
    doc.blocks.insertSlice(a, idx + 1, lines.items) catch |e| {
        for (lines.items) |*b| b.deinit(a);
        return e;
    };
    doc.version += 1;
    return idx + 1 + lines.items.len;
}

pub fn replaceRun(doc: *model.Doc, run: [2]usize) !isize {
    const a = doc.a;
    var lines = try buildLines(a, doc);
    defer lines.deinit(a);
    for (doc.blocks.items[run[0]..run[1]]) |*b| b.deinit(a);
    doc.blocks.replaceRange(a, run[0], run[1] - run[0], lines.items) catch |e| {
        for (lines.items) |*b| b.deinit(a);
        doc.blocks.replaceRange(a, run[0], run[1] - run[0], &.{}) catch {};
        if (doc.blocks.items.len == 0) doc.blocks.append(a, .{}) catch {};
        doc.version += 1;
        return e;
    };
    doc.version += 1;
    return @as(isize, @intCast(lines.items.len)) - @as(isize, @intCast(run[1] - run[0]));
}

fn shift(p: model.Pos, run: [2]usize, delta: isize) model.Pos {
    if (p.block < run[0]) return p;
    if (p.block < run[1]) return .{ .block = run[0], .off = 0 };
    const b: isize = @as(isize, @intCast(p.block)) + delta;
    return .{ .block = @intCast(@max(0, b)), .off = p.off };
}

pub fn insert(s: *DocState) void {
    s.record(.other);
    const at = s.sel()[0];
    const after = insertAt(&s.doc, at) catch return;
    s.moveTo(s.doc.clamp(.{ .block = after, .off = 0 }), false);
    s.goal_x = null;
    s.syncToolbar();
}

pub fn update(s: *DocState) void {
    const run = findRun(&s.doc) orelse return insert(s);
    s.record(.other);
    const delta = replaceRun(&s.doc, run) catch 0;
    s.caret = s.doc.clamp(shift(s.caret, run, delta));
    s.anchor = s.doc.clamp(shift(s.anchor, run, delta));
    s.typing = null;
    s.goal_x = null;
    s.clearPending();
    s.touch();
    s.syncToolbar();
}

pub fn jump(s: *DocState, block_index: usize) bool {
    if (block_index >= s.doc.blocks.items.len) return false;
    const b = s.doc.block(block_index);
    if (b.toc == 0) return false;
    const t = targetBlock(&s.doc, b.toc_ref) orelse return false;
    s.moveTo(.{ .block = t, .off = 0 }, false);
    s.goal_x = null;
    s.syncToolbar();
    s.ensureLayout();
    if (firstLine(s, t)) |li| s.scroll = @max(0, s.lay.lines.items[li].y - 40);
    return true;
}

fn firstLine(s: *DocState, block: usize) ?usize {
    const lines = s.lay.lines.items;
    var lo: usize = 0;
    var hi: usize = lines.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (lines[mid].block < block) lo = mid + 1 else hi = mid;
    }
    if (lo < lines.len and lines[lo].block == block) return lo;
    return null;
}

pub fn pageOf(s: *DocState, block: usize) ?u32 {
    const li = firstLine(s, block) orelse return null;
    return s.lay.lines.items[li].page;
}

pub fn targetPage(s: *DocState, block_index: usize) ?u32 {
    if (block_index >= s.doc.blocks.items.len) return null;
    const b = s.doc.block(block_index);
    if (b.toc == 0) return null;
    const t = targetBlock(&s.doc, b.toc_ref) orelse return null;
    return pageOf(s, t);
}

test "insert and update index" {
    const a = std.testing.allocator;
    var d = try model.Doc.init(a);
    defer d.deinit();
    _ = try d.insertPlain(.{}, "Intro\nCapítulo\nParte\nfin", .{});
    d.setKind(1, 1, .h1);
    d.setKind(2, 2, .h2);
    const after = try insertAt(&d, .{ .block = 0, .off = 5 });
    try std.testing.expectEqual(@as(usize, 7), d.blocks.items.len);
    try std.testing.expectEqualStrings("Índice", d.block(1).text.items);
    try std.testing.expectEqual(@as(u2, 1), d.block(2).toc);
    try std.testing.expectEqual(@as(u32, 0), d.block(2).toc_ref);
    try std.testing.expectEqualStrings("Capítulo", d.block(2).text.items);
    try std.testing.expectEqual(@as(u2, 2), d.block(3).toc);
    try std.testing.expectEqual(@as(u3, 1), d.block(3).indent);
    try std.testing.expectEqual(@as(usize, 4), after);
    try std.testing.expectEqual(@as(usize, 4), targetBlock(&d, 0).?);
    try std.testing.expectEqual(@as(usize, 5), targetBlock(&d, 1).?);
    d.setKind(6, 6, .h3);
    const run = findRun(&d).?;
    try std.testing.expectEqual(@as(usize, 2), run[0]);
    try std.testing.expectEqual(@as(usize, 4), run[1]);
    const delta = try replaceRun(&d, run);
    try std.testing.expectEqual(@as(isize, 1), delta);
    try std.testing.expectEqual(@as(u2, 3), d.block(4).toc);
    try std.testing.expectEqual(@as(u32, 2), d.block(4).toc_ref);
    try std.testing.expectEqual(@as(usize, 8), d.blocks.items.len);
    try std.testing.expectEqual(@as(usize, 7), targetBlock(&d, 2).?);
    const mid = try insertAt(&d, .{ .block = 7, .off = 1 });
    try std.testing.expectEqual(@as(usize, 13), mid);
    try std.testing.expectEqualStrings("f", d.block(7).text.items);
    try std.testing.expectEqualStrings("in", d.block(13).text.items);
}

test "empty index has hint line" {
    const a = std.testing.allocator;
    var d = try model.Doc.init(a);
    defer d.deinit();
    const after = try insertAt(&d, .{});
    try std.testing.expectEqual(@as(usize, 2), after);
    try std.testing.expectEqual(@as(usize, 3), d.blocks.items.len);
    try std.testing.expectEqual(no_ref, d.block(1).toc_ref);
    try std.testing.expectEqualStrings(empty_text, d.block(1).text.items);
    try std.testing.expect(targetBlock(&d, d.block(1).toc_ref) == null);
}
