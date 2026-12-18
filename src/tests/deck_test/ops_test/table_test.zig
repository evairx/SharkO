const std = @import("std");
const deck = @import("../../../deck.zig");

const ops = deck.ops;
const model = deck.model;
const a = std.testing.allocator;

fn sumOf(v: []const f32) f32 {
    var s: f32 = 0;
    for (v) |x| s += x;
    return s;
}

fn setup(s: *model.Slide, rows: u16, cols: u16) !*model.Table {
    const id = try ops.addTable(a, s, rows, cols, 100, 50, 400, 300);
    return &s.find(id).?.body.table;
}

test "insert rows copy neighbor height and style" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const t = try setup(&s, 2, 2);
    t.row_h.items[0] = 40;
    try ops.applyStyle(a, &t.cell(0, 1).text, 0, 0, .{ .bold = true });
    try ops.tableInsertRows(a, t, 1, 2);
    try std.testing.expectEqual(@as(u16, 4), t.rows);
    try std.testing.expectEqual(@as(f32, 40), t.row_h.items[1]);
    try std.testing.expectEqual(@as(f32, 40), t.row_h.items[2]);
    try std.testing.expect(t.cell(1, 1).text.base.bold);
    try std.testing.expect(t.cell(2, 1).text.base.bold);
    try std.testing.expect(!t.cell(3, 1).text.base.bold);
    try ops.tableInsertRows(a, t, 0, 1);
    try std.testing.expectEqual(@as(f32, 40), t.row_h.items[0]);
    try std.testing.expect(t.cell(0, 1).text.base.bold);
    try ops.tableInsertRows(a, t, 99, 1);
    try std.testing.expectEqual(@as(u16, 6), t.rows);
    try std.testing.expectEqual(@as(usize, 12), t.cells.items.len);
}

test "insert cols keep total width" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const t = try setup(&s, 2, 3);
    try ops.tableInsertCols(a, t, 1, 1);
    try std.testing.expectEqual(@as(u16, 4), t.cols);
    try std.testing.expectApproxEqAbs(@as(f32, 400), sumOf(t.col_w.items), 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 100), t.col_w.items[1], 0.01);
    try ops.tableInsertCols(a, t, 4, 2);
    try std.testing.expectEqual(@as(u16, 6), t.cols);
    try std.testing.expectEqual(@as(usize, 12), t.cells.items.len);
    try std.testing.expectApproxEqAbs(@as(f32, 400), sumOf(t.col_w.items), 0.01);
}

test "spans grow when inserting inside a merged cell" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const t = try setup(&s, 3, 3);
    t.cell(0, 0).col_span = 2;
    t.cell(0, 1).merged = true;
    t.cell(0, 0).row_span = 2;
    t.cell(1, 0).merged = true;
    t.cell(1, 1).merged = true;
    try ops.tableInsertCols(a, t, 1, 1);
    try std.testing.expectEqual(@as(u8, 3), t.cell(0, 0).col_span);
    try std.testing.expect(t.cell(0, 1).merged);
    try std.testing.expect(t.cell(1, 1).merged);
    try std.testing.expect(!t.cell(2, 1).merged);
    try ops.tableInsertRows(a, t, 1, 1);
    try std.testing.expectEqual(@as(u8, 3), t.cell(0, 0).row_span);
    try std.testing.expect(t.cell(1, 0).merged and t.cell(1, 1).merged and t.cell(1, 2).merged);
    try std.testing.expect(!t.cell(1, 3).merged);
}

test "delete row and col fix spans and keep one cell" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const t = try setup(&s, 3, 3);
    t.cell(0, 0).row_span = 2;
    t.cell(1, 0).merged = true;
    try ops.setPlain(a, &t.cell(0, 0).text, "origen", .{});
    ops.tableDeleteRow(a, t, 0);
    try std.testing.expectEqual(@as(u16, 2), t.rows);
    try std.testing.expect(!t.cell(0, 0).merged);
    try std.testing.expectEqual(@as(u8, 1), t.cell(0, 0).row_span);
    try std.testing.expectEqualStrings("origen", t.cell(0, 0).text.str());
    t.cell(0, 0).col_span = 2;
    t.cell(0, 1).merged = true;
    ops.tableDeleteCol(a, t, 1);
    try std.testing.expectEqual(@as(u16, 2), t.cols);
    try std.testing.expectEqual(@as(u8, 1), t.cell(0, 0).col_span);
    try std.testing.expectApproxEqAbs(@as(f32, 400), sumOf(t.col_w.items), 0.01);
    ops.tableDeleteCol(a, t, 0);
    ops.tableDeleteCol(a, t, 0);
    ops.tableDeleteRow(a, t, 0);
    ops.tableDeleteRow(a, t, 0);
    try std.testing.expectEqual(@as(u16, 1), t.cols);
    try std.testing.expectEqual(@as(u16, 1), t.rows);
    try std.testing.expectEqual(@as(usize, 1), t.cells.items.len);
}

test "delete the span origin column moves the origin" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const t = try setup(&s, 2, 3);
    t.cell(0, 1).col_span = 2;
    t.cell(0, 2).merged = true;
    try ops.setPlain(a, &t.cell(0, 1).text, "x", .{});
    ops.tableDeleteCol(a, t, 1);
    try std.testing.expect(!t.cell(0, 1).merged);
    try std.testing.expectEqual(@as(u8, 1), t.cell(0, 1).col_span);
    try std.testing.expectEqualStrings("x", t.cell(0, 1).text.str());
}

test "cell lookup honors rotation and spans" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const id = try ops.addTable(a, &s, 2, 2, 100, 100, 200, 100);
    const e = s.find(id).?;
    const t = &e.body.table;
    try std.testing.expectEqual(@as(usize, 1), ops.tableCellAt(e, 250, 100 + 75).?.c);
    try std.testing.expectEqual(@as(usize, 0), ops.tableCellAt(e, 110, 110).?.r);
    try std.testing.expect(ops.tableCellAt(e, 10, 10) == null);
    const b = ops.tableCellBox(e, 1, 1);
    try std.testing.expectEqual(@as(f32, 200), b.x0);
    try std.testing.expectEqual(@as(f32, 300), b.x1);
    try std.testing.expectEqual(@as(f32, 150), b.y0);
    t.cell(0, 0).col_span = 2;
    t.cell(0, 1).merged = true;
    try std.testing.expectEqual(@as(f32, 300), ops.tableCellBox(e, 0, 0).x1);
    try std.testing.expectEqual(@as(usize, 0), ops.tableCellAt(e, 250, 110).?.c);
    e.rot = 90;
    try std.testing.expectEqual(@as(usize, 0), ops.tableCellAt(e, 200, 60).?.c);
    try std.testing.expectEqual(@as(usize, 1), ops.tableCellAt(e, 175, 100).?.r);
    try std.testing.expect(ops.tableCellAt(e, 110, 110) == null);
}

fn tableFail(alloc: std.mem.Allocator) !void {
    var s: model.Slide = .{};
    defer s.deinit(alloc);
    const id = try ops.addTable(alloc, &s, 2, 2, 0, 0, 100, 100);
    const t = &s.find(id).?.body.table;
    try ops.tableInsertRows(alloc, t, 1, 2);
    try ops.tableInsertCols(alloc, t, 1, 2);
    ops.tableDeleteRow(alloc, t, 0);
    ops.tableDeleteCol(alloc, t, 0);
}

test "table ops survive every allocation failure" {
    try std.testing.checkAllAllocationFailures(a, tableFail, .{});
}
