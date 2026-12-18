const std = @import("std");
const deck = @import("../../deck.zig");

const model = deck.model;
const History = deck.history.History;
const a = std.testing.allocator;

fn make(title: []const u8) !model.Deck {
    var d = try deck.ops.newDeck(a, "d", title);
    errdefer d.deinit();
    _ = try deck.ops.addSlide(a, &d, null);
    return d;
}

test "record then undo and redo restore decks without leaks" {
    var d = try make("uno");
    defer d.deinit();
    var h = History.init(a);
    defer h.deinit();
    var cur: usize = 0;
    try h.record(&d, cur, 0, 0);
    try d.setTitle("dos");
    cur = 3;
    try std.testing.expect(h.canUndo());
    try std.testing.expect(!h.canRedo());
    try std.testing.expect(h.undo(&d, &cur));
    try std.testing.expectEqualStrings("uno", d.title.items);
    try std.testing.expectEqual(@as(usize, 0), cur);
    try std.testing.expect(h.canRedo());
    try std.testing.expect(h.redo(&d, &cur));
    try std.testing.expectEqualStrings("dos", d.title.items);
    try std.testing.expectEqual(@as(usize, 3), cur);
    try std.testing.expect(!h.redo(&d, &cur));
}

test "undo with nothing recorded does nothing" {
    var d = try make("x");
    defer d.deinit();
    var h = History.init(a);
    defer h.deinit();
    var cur: usize = 0;
    try std.testing.expect(!h.undo(&d, &cur));
}

test "same key within the window coalesces" {
    var d = try make("a");
    defer d.deinit();
    var h = History.init(a);
    defer h.deinit();
    const ms = std.time.ns_per_ms;
    try h.record(&d, 0, 7, 0);
    try h.record(&d, 0, 7, 100 * ms);
    try h.record(&d, 0, 7, 900 * ms);
    try std.testing.expectEqual(@as(usize, 1), h.undo_stack.items.len);
    try h.record(&d, 0, 7, 900 * ms + 1000 * ms);
    try std.testing.expectEqual(@as(usize, 2), h.undo_stack.items.len);
    try h.record(&d, 0, 8, 1900 * ms + 1);
    try std.testing.expectEqual(@as(usize, 3), h.undo_stack.items.len);
    try h.record(&d, 0, 0, 1900 * ms + 2);
    try h.record(&d, 0, 0, 1900 * ms + 3);
    try std.testing.expectEqual(@as(usize, 5), h.undo_stack.items.len);
}

test "record clears redo" {
    var d = try make("a");
    defer d.deinit();
    var h = History.init(a);
    defer h.deinit();
    var cur: usize = 0;
    try h.record(&d, 0, 0, 0);
    try std.testing.expect(h.undo(&d, &cur));
    try std.testing.expect(h.canRedo());
    try h.record(&d, 0, 0, 1);
    try std.testing.expect(!h.canRedo());
}

test "coalescing key does not hide a pending redo" {
    var d = try make("a");
    defer d.deinit();
    var h = History.init(a);
    defer h.deinit();
    var cur: usize = 0;
    try h.record(&d, 0, 5, 0);
    try h.record(&d, 0, 9, 1);
    try std.testing.expect(h.undo(&d, &cur));
    try h.record(&d, 0, 5, 2);
    try std.testing.expect(!h.canRedo());
}

test "limit drops the oldest entry" {
    var d = try make("0");
    defer d.deinit();
    var h = History.init(a);
    defer h.deinit();
    h.limit = 3;
    var cur: usize = 0;
    for (0..6) |i| {
        var buf: [4]u8 = undefined;
        const s = try std.fmt.bufPrint(&buf, "{d}", .{i});
        try d.setTitle(s);
        try h.record(&d, 0, 0, @intCast(i));
    }
    try std.testing.expectEqual(@as(usize, 3), h.undo_stack.items.len);
    try std.testing.expect(h.undo(&d, &cur));
    try std.testing.expectEqualStrings("5", d.title.items);
    try std.testing.expect(h.undo(&d, &cur));
    try std.testing.expect(h.undo(&d, &cur));
    try std.testing.expectEqualStrings("3", d.title.items);
    try std.testing.expect(!h.undo(&d, &cur));
}

test "clear frees all snapshots" {
    var d = try make("a");
    defer d.deinit();
    var h = History.init(a);
    defer h.deinit();
    var cur: usize = 0;
    try h.record(&d, 0, 0, 0);
    try h.record(&d, 0, 0, 1);
    try std.testing.expect(h.undo(&d, &cur));
    h.clear();
    try std.testing.expect(!h.canUndo() and !h.canRedo());
}

fn recordFail(alloc: std.mem.Allocator) !void {
    var d = try make2(alloc);
    defer d.deinit();
    var h = History.init(alloc);
    defer h.deinit();
    var cur: usize = 0;
    try h.record(&d, 0, 0, 0);
    try h.record(&d, 0, 0, 1);
    if (!h.undo(&d, &cur)) return error.OutOfMemory;
    if (!h.redo(&d, &cur)) return error.OutOfMemory;
}

fn make2(alloc: std.mem.Allocator) !model.Deck {
    var d = try deck.ops.newDeck(alloc, "d", "t");
    errdefer d.deinit();
    _ = try deck.ops.addSlide(alloc, &d, null);
    _ = try deck.ops.addText(alloc, &d.slides.items[0], 0, 0, 100, "hola", .{});
    return d;
}

test "history survives every allocation failure" {
    try std.testing.checkAllAllocationFailures(a, recordFail, .{});
}
