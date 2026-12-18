const std = @import("std");
const deck = @import("../../../deck.zig");

const ops = deck.ops;
const model = deck.model;
const t_alloc = std.testing.allocator;

fn bold() model.RunStyle {
    return .{ .bold = true };
}

fn valid(t: *const model.Text) !void {
    const n: u32 = @intCast(t.text.items.len);
    if (n == 0) {
        try std.testing.expectEqual(@as(usize, 0), t.runs.items.len);
        try std.testing.expectEqual(@as(usize, 0), t.links.items.len);
        return;
    }
    var pos: u32 = 0;
    for (t.runs.items, 0..) |r, i| {
        try std.testing.expectEqual(pos, r.start);
        try std.testing.expect(r.len > 0);
        if (i > 0) try std.testing.expect(!t.runs.items[i - 1].style.same(&r.style));
        pos += r.len;
    }
    try std.testing.expectEqual(n, pos);
    var prev: u32 = 0;
    for (t.links.items) |l| {
        try std.testing.expect(l.len > 0 and l.start >= prev and l.start + l.len <= n);
        prev = l.start + l.len;
    }
}

test "char navigation honors utf8 boundaries" {
    const s = "aé😀b";
    try std.testing.expectEqual(@as(u32, 1), ops.nextChar(s, 0));
    try std.testing.expectEqual(@as(u32, 3), ops.nextChar(s, 1));
    try std.testing.expectEqual(@as(u32, 7), ops.nextChar(s, 3));
    try std.testing.expectEqual(@as(u32, 8), ops.nextChar(s, 7));
    try std.testing.expectEqual(@as(u32, 8), ops.nextChar(s, 8));
    try std.testing.expectEqual(@as(u32, 7), ops.prevChar(s, 8));
    try std.testing.expectEqual(@as(u32, 3), ops.prevChar(s, 7));
    try std.testing.expectEqual(@as(u32, 1), ops.prevChar(s, 3));
    try std.testing.expectEqual(@as(u32, 0), ops.prevChar(s, 1));
    try std.testing.expectEqual(@as(u32, 0), ops.prevChar(s, 0));
    try std.testing.expectEqual(@as(u32, 8), ops.nextChar(s, 100));
}

test "word and paragraph navigation" {
    const s = "hola  mundo, ñandú\nsegunda";
    try std.testing.expectEqual(@as(u32, 4), ops.wordEnd(s, 0));
    try std.testing.expectEqual(@as(u32, 11), ops.wordEnd(s, 4));
    try std.testing.expectEqual(@as(u32, 12), ops.wordEnd(s, 11));
    try std.testing.expectEqual(@as(u32, 6), ops.wordStart(s, 11));
    try std.testing.expectEqual(@as(u32, 0), ops.wordStart(s, 6));
    try std.testing.expectEqual(@as(u32, 0), ops.wordStart(s, 0));
    try std.testing.expectEqual(@as(u32, 20), ops.wordEnd(s, 14));
    try std.testing.expectEqual(@as(u32, s.len), ops.wordEnd(s, s.len));
    try std.testing.expectEqual(@as(u32, 20), ops.paragraphEnd(s, 3));
    try std.testing.expectEqual(@as(u32, 0), ops.paragraphStart(s, 5));
    try std.testing.expectEqual(@as(u32, 21), ops.paragraphStart(s, 25));
    try std.testing.expectEqual(@as(u32, s.len), ops.paragraphEnd(s, 25));
    try std.testing.expectEqual(@as(u32, 20), ops.wordStart(s, 21));
}

test "insert keeps one run and updates base on empty text" {
    var t: model.Text = .{};
    defer t.deinit(t_alloc);
    try ops.insertText(t_alloc, &t, 0, "Hola", bold());
    try std.testing.expect(t.base.bold);
    try std.testing.expectEqual(@as(usize, 1), t.runs.items.len);
    try ops.insertText(t_alloc, &t, 4, " mundo\r\n", null);
    try std.testing.expectEqualStrings("Hola mundo\n", t.str());
    try std.testing.expectEqual(@as(usize, 1), t.runs.items.len);
    try std.testing.expect(t.runs.items[0].style.bold);
    try valid(&t);
}

test "insert with another style splits and merges runs" {
    var t: model.Text = .{};
    defer t.deinit(t_alloc);
    try ops.setPlain(t_alloc, &t, "abcdef", .{});
    try ops.insertText(t_alloc, &t, 3, "XY", bold());
    try std.testing.expectEqualStrings("abcXYdef", t.str());
    try std.testing.expectEqual(@as(usize, 3), t.runs.items.len);
    try std.testing.expectEqual(@as(u32, 3), t.runs.items[1].start);
    try std.testing.expectEqual(@as(u32, 2), t.runs.items[1].len);
    try valid(&t);
    try ops.insertText(t_alloc, &t, 0, "Z", bold());
    try std.testing.expectEqual(@as(usize, 4), t.runs.items.len);
    try ops.insertText(t_alloc, &t, 4, "q", .{});
    try valid(&t);
    try std.testing.expectEqualStrings("ZabcqXYdef", t.str());
}

test "insert with accents snaps to boundaries" {
    var t: model.Text = .{};
    defer t.deinit(t_alloc);
    try ops.setPlain(t_alloc, &t, "año", .{});
    try ops.insertText(t_alloc, &t, 2, "-", null);
    try std.testing.expectEqualStrings("a-ño", t.str());
    try ops.insertText(t_alloc, &t, 500, "😀", null);
    try std.testing.expectEqualStrings("a-ño😀", t.str());
    try valid(&t);
}

test "delete merges runs and keeps base when empty" {
    var t: model.Text = .{};
    defer t.deinit(t_alloc);
    try ops.setPlain(t_alloc, &t, "aaabbbccc", .{});
    try ops.applyStyle(t_alloc, &t, 3, 6, .{ .bold = true });
    try std.testing.expectEqual(@as(usize, 3), t.runs.items.len);
    try ops.deleteText(t_alloc, &t, 3, 6);
    try std.testing.expectEqualStrings("aaaccc", t.str());
    try std.testing.expectEqual(@as(usize, 1), t.runs.items.len);
    try ops.deleteText(t_alloc, &t, 1, 2);
    try ops.deleteText(t_alloc, &t, 0, 100);
    try std.testing.expectEqual(@as(usize, 0), t.text.items.len);
    try valid(&t);
    var u: model.Text = .{};
    defer u.deinit(t_alloc);
    try ops.setPlain(t_alloc, &u, "xy", bold());
    try ops.deleteText(t_alloc, &u, 0, 2);
    try std.testing.expect(u.base.bold);
    try ops.insertText(t_alloc, &u, 0, "n", null);
    try std.testing.expect(u.runs.items[0].style.bold);
}

test "delete never splits a character" {
    var t: model.Text = .{};
    defer t.deinit(t_alloc);
    try ops.setPlain(t_alloc, &t, "aéb", .{});
    try ops.deleteText(t_alloc, &t, 2, 3);
    try std.testing.expectEqualStrings("ab", t.str());
    try valid(&t);
}

test "applyStyle splits at boundaries and empty range is a no-op" {
    var t: model.Text = .{};
    defer t.deinit(t_alloc);
    try ops.setPlain(t_alloc, &t, "hello world", .{});
    try ops.applyStyle(t_alloc, &t, 3, 3, .{ .bold = true });
    try std.testing.expectEqual(@as(usize, 1), t.runs.items.len);
    try ops.applyStyle(t_alloc, &t, 2, 7, .{ .size = 40 });
    try std.testing.expectEqual(@as(usize, 3), t.runs.items.len);
    try std.testing.expectEqual(@as(f32, 40), t.runs.items[1].style.size);
    try ops.applyStyle(t_alloc, &t, 0, 100, .{ .size = 40 });
    try std.testing.expectEqual(@as(usize, 1), t.runs.items.len);
    try valid(&t);
    var e: model.Text = .{};
    defer e.deinit(t_alloc);
    try ops.applyStyle(t_alloc, &e, 0, 0, .{ .color = 0xFF112233 });
    try std.testing.expectEqual(@as(u32, 0xFF112233), e.base.color);
}

test "summary is null for mixed fields and set for uniform ones" {
    var t: model.Text = .{};
    defer t.deinit(t_alloc);
    try ops.setPlain(t_alloc, &t, "abcdef", .{});
    try ops.applyStyle(t_alloc, &t, 3, 6, .{ .bold = true });
    const all = ops.summary(&t, 0, 6);
    try std.testing.expect(all.bold == null);
    try std.testing.expectEqual(@as(?f32, 24), all.size);
    const left = ops.summary(&t, 0, 3);
    try std.testing.expectEqual(@as(?bool, false), left.bold);
    const right = ops.summary(&t, 4, 5);
    try std.testing.expectEqual(@as(?bool, true), right.bold);
    const caret = ops.summary(&t, 3, 3);
    try std.testing.expectEqual(@as(?bool, false), caret.bold);
    try std.testing.expect(all.font.?.eqlText("Lato"));
    const empty: model.Text = .{};
    try std.testing.expectEqual(@as(?bool, false), ops.summary(&empty, 0, 0).bold);
}

test "styleAt uses the char before the caret" {
    var t: model.Text = .{};
    defer t.deinit(t_alloc);
    try ops.setPlain(t_alloc, &t, "ab", .{});
    try ops.applyStyle(t_alloc, &t, 1, 2, .{ .bold = true });
    try std.testing.expect(!ops.styleAt(&t, 0).bold);
    try std.testing.expect(!ops.styleAt(&t, 1).bold);
    try std.testing.expect(ops.styleAt(&t, 2).bold);
}

test "links shift, shrink and disappear with edits" {
    var t: model.Text = .{};
    defer t.deinit(t_alloc);
    try ops.setPlain(t_alloc, &t, "0123456789", .{});
    try ops.setLink(t_alloc, &t, 4, 8, "https://a.test");
    try std.testing.expectEqualStrings("https://a.test", ops.linkAt(&t, 4).?);
    try std.testing.expect(ops.linkAt(&t, 8) == null);
    try ops.insertText(t_alloc, &t, 0, "ab", null);
    try std.testing.expectEqual(@as(u32, 6), t.links.items[0].start);
    try ops.insertText(t_alloc, &t, 8, "zz", null);
    try std.testing.expectEqual(@as(u32, 6), t.links.items[0].start);
    try std.testing.expectEqual(@as(u32, 6), t.links.items[0].len);
    try ops.deleteText(t_alloc, &t, 5, 9);
    try std.testing.expectEqual(@as(u32, 5), t.links.items[0].start);
    try std.testing.expectEqual(@as(u32, 3), t.links.items[0].len);
    try ops.deleteText(t_alloc, &t, 0, 20);
    try std.testing.expectEqual(@as(usize, 0), t.links.items.len);
}

test "setLink replaces overlaps and empty url removes" {
    var t: model.Text = .{};
    defer t.deinit(t_alloc);
    try ops.setPlain(t_alloc, &t, "0123456789", .{});
    try ops.setLink(t_alloc, &t, 0, 10, "one");
    try ops.setLink(t_alloc, &t, 3, 6, "two");
    try std.testing.expectEqual(@as(usize, 3), t.links.items.len);
    try std.testing.expectEqualStrings("one", ops.linkAt(&t, 1).?);
    try std.testing.expectEqualStrings("two", ops.linkAt(&t, 4).?);
    try std.testing.expectEqualStrings("one", ops.linkAt(&t, 8).?);
    try ops.setLink(t_alloc, &t, 2, 9, "");
    try std.testing.expectEqual(@as(usize, 2), t.links.items.len);
    try std.testing.expect(ops.linkAt(&t, 4) == null);
    try valid(&t);
}

test "setPlain strips CR and resets runs" {
    var t: model.Text = .{};
    defer t.deinit(t_alloc);
    try ops.setPlain(t_alloc, &t, "a\r\nb", bold());
    try std.testing.expectEqualStrings("a\nb", t.str());
    try ops.setPlain(t_alloc, &t, "", .{});
    try std.testing.expectEqual(@as(usize, 0), t.runs.items.len);
}

fn insertFail(a: std.mem.Allocator) !void {
    var t: model.Text = .{};
    defer t.deinit(a);
    try ops.insertText(a, &t, 0, "hello", null);
    try ops.insertText(a, &t, 2, "XY", bold());
    try ops.insertText(a, &t, 3, "q", null);
}

fn styleFail(a: std.mem.Allocator) !void {
    var t: model.Text = .{};
    defer t.deinit(a);
    try ops.setPlain(a, &t, "hello world", .{});
    try ops.applyStyle(a, &t, 2, 8, .{ .bold = true });
    try ops.applyStyle(a, &t, 4, 5, .{ .italic = true });
    try ops.setLink(a, &t, 1, 3, "u");
    try ops.deleteText(a, &t, 1, 6);
}

test "text ops survive every allocation failure" {
    try std.testing.checkAllAllocationFailures(t_alloc, insertFail, .{});
    try std.testing.checkAllAllocationFailures(t_alloc, styleFail, .{});
}
