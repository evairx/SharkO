const std = @import("std");
const deck = @import("../../../deck.zig");

const ops = deck.ops;
const model = deck.model;
const a = std.testing.allocator;

fn order(slide: *const model.Slide, buf: *[16]u32) []const u32 {
    for (slide.elements.items, 0..) |e, i| buf[i] = e.id;
    return buf[0..slide.elements.items.len];
}

fn rects(slide: *model.Slide, n: usize) ![16]u32 {
    var ids: [16]u32 = undefined;
    for (0..n) |i| ids[i] = try ops.addShape(a, slide, .rect, @as(f32, @floatFromInt(i)) * 100, 0, 50, 50, .{ .solid = 0xFF000000 });
    return ids;
}

test "addText sizes the box from the style" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const id = try ops.addText(a, &s, 10, 20, 300, "Hola", .{ .size = 40 });
    const e = s.find(id).?;
    try std.testing.expectEqual(@as(f32, 50), e.h);
    try std.testing.expectEqual(@as(f32, 300), e.w);
    try std.testing.expectEqualStrings("Hola", e.body.text.str());
    try std.testing.expect(e.body.text.auto_height);
}

test "addImage fits in 60 percent and centers" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const id = try ops.addImage(a, &s, "asset1", 2000, 1000, 1280, 720);
    const e = s.find(id).?;
    try std.testing.expectApproxEqAbs(@as(f32, 768), e.w, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 384), e.h, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 256), e.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 168), e.y, 0.01);
    try std.testing.expectEqual(model.Fit.cover, e.body.image.fit);
    try std.testing.expectEqualStrings("asset1", e.body.image.asset.slice());
}

test "addSvg and addTable build owned bodies" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const sv = try ops.addSvg(a, &s, "<svg/>", 0xFF112233, 0, 0, 40, 40);
    try std.testing.expectEqualStrings("<svg/>", s.find(sv).?.body.svg.source.items);
    const tb = try ops.addTable(a, &s, 3, 4, 10, 10, 400, 300);
    const t = &s.find(tb).?.body.table;
    try std.testing.expectEqual(@as(usize, 12), t.cells.items.len);
    try std.testing.expectEqual(@as(f32, 100), t.col_w.items[0]);
    try std.testing.expectEqual(@as(f32, 100), t.row_h.items[2]);
    try std.testing.expectEqual(@as(f32, 18), t.cell(0, 0).text.base.size);
}

test "remove duplicate clone and paste" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const ids = try rects(&s, 4);
    var out: std.ArrayListUnmanaged(u32) = .{};
    defer out.deinit(a);
    try ops.duplicateIds(a, &s, &.{ ids[1], ids[3] }, 5, 6, &out);
    try std.testing.expectEqual(@as(usize, 6), s.elements.items.len);
    try std.testing.expectEqual(@as(usize, 2), out.items.len);
    try std.testing.expectEqual(out.items[0], s.elements.items[2].id);
    try std.testing.expectEqual(out.items[1], s.elements.items[5].id);
    try std.testing.expectEqual(@as(f32, 105), s.elements.items[2].x);
    const copies = try ops.cloneIds(a, &s, &.{ ids[0], ids[3] });
    defer ops.freeElements(a, copies);
    try std.testing.expectEqual(@as(usize, 2), copies.len);
    try std.testing.expectEqual(ids[0], copies[0].id);
    out.clearRetainingCapacity();
    try ops.pasteElements(a, &s, copies, 10, 10, &out);
    try std.testing.expectEqual(@as(usize, 8), s.elements.items.len);
    try std.testing.expectEqual(out.items[1], s.elements.items[7].id);
    try std.testing.expect(out.items[0] != ids[0]);
    ops.removeIds(a, &s, &.{ ids[0], ids[1], 999 });
    try std.testing.expectEqual(@as(usize, 6), s.elements.items.len);
    try std.testing.expect(s.find(ids[0]) == null);
}

fn dupFail(alloc: std.mem.Allocator) !void {
    var s: model.Slide = .{};
    defer s.deinit(alloc);
    _ = try ops.addText(alloc, &s, 0, 0, 100, "uno", .{});
    const tb = try ops.addTable(alloc, &s, 2, 2, 0, 0, 100, 100);
    var out: std.ArrayListUnmanaged(u32) = .{};
    defer out.deinit(alloc);
    try ops.duplicateIds(alloc, &s, &.{ 1, tb }, 1, 1, &out);
    const c = try ops.cloneIds(alloc, &s, &.{1});
    defer ops.freeElements(alloc, c);
    try ops.pasteElements(alloc, &s, c, 0, 0, &out);
}

test "element ops survive every allocation failure" {
    try std.testing.checkAllAllocationFailures(a, dupFail, .{});
}

test "reorder moves groups keeping relative order" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const ids = try rects(&s, 5);
    var buf: [16]u32 = undefined;
    ops.reorder(&s, &.{ ids[1], ids[3] }, .front);
    try std.testing.expectEqualSlices(u32, &.{ ids[0], ids[2], ids[4], ids[1], ids[3] }, order(&s, &buf));
    ops.reorder(&s, &.{ ids[1], ids[3] }, .back);
    try std.testing.expectEqualSlices(u32, &.{ ids[1], ids[3], ids[0], ids[2], ids[4] }, order(&s, &buf));
    ops.reorder(&s, &.{ ids[1], ids[3] }, .forward);
    try std.testing.expectEqualSlices(u32, &.{ ids[0], ids[1], ids[3], ids[2], ids[4] }, order(&s, &buf));
    ops.reorder(&s, &.{ids[4]}, .forward);
    try std.testing.expectEqualSlices(u32, &.{ ids[0], ids[1], ids[3], ids[2], ids[4] }, order(&s, &buf));
    ops.reorder(&s, &.{ ids[1], ids[3] }, .backward);
    try std.testing.expectEqualSlices(u32, &.{ ids[1], ids[3], ids[0], ids[2], ids[4] }, order(&s, &buf));
    ops.reorder(&s, &.{ids[1]}, .backward);
    try std.testing.expectEqual(ids[1], s.elements.items[0].id);
    ops.reorder(&s, &.{ ids[0], ids[4] }, .forward);
    try std.testing.expectEqualSlices(u32, &.{ ids[1], ids[3], ids[2], ids[0], ids[4] }, order(&s, &buf));
}

test "align to slide and to selection" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const p = try ops.addShape(a, &s, .rect, 100, 50, 40, 20, .none);
    const q = try ops.addShape(a, &s, .rect, 300, 200, 60, 80, .none);
    ops.alignIds(&s, &.{p}, .hcenter, false, 1280, 720);
    try std.testing.expectEqual(@as(f32, 620), s.find(p).?.x);
    ops.alignIds(&s, &.{ p, q }, .left, false, 1280, 720);
    try std.testing.expectEqual(s.find(p).?.x, s.find(q).?.x);
    ops.alignIds(&s, &.{ p, q }, .bottom, true, 1280, 720);
    try std.testing.expectEqual(@as(f32, 700), s.find(p).?.y);
    try std.testing.expectEqual(@as(f32, 640), s.find(q).?.y);
    s.find(q).?.rot = 90;
    ops.alignIds(&s, &.{ p, q }, .top, true, 1280, 720);
    try std.testing.expectApproxEqAbs(@as(f32, 0), ops.bounds(&s, &.{q}).?.y0, 0.01);
}

test "distribute equalizes gaps" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const x = try ops.addShape(a, &s, .rect, 300, 0, 100, 10, .none);
    const y = try ops.addShape(a, &s, .rect, 0, 0, 50, 10, .none);
    const z = try ops.addShape(a, &s, .rect, 100, 0, 50, 10, .none);
    const w = try ops.addShape(a, &s, .rect, 700, 0, 100, 10, .none);
    ops.distribute(&s, &.{ x, y, z, w }, true);
    try std.testing.expectEqual(@as(f32, 0), s.find(y).?.x);
    try std.testing.expectApproxEqAbs(@as(f32, 800), s.find(w).?.x + 100, 0.01);
    const gap1 = s.find(z).?.x - 50;
    const gap2 = s.find(x).?.x - (s.find(z).?.x + 50);
    const gap3 = s.find(w).?.x - (s.find(x).?.x + 100);
    try std.testing.expectApproxEqAbs(gap1, gap2, 0.01);
    try std.testing.expectApproxEqAbs(gap2, gap3, 0.01);
    ops.distribute(&s, &.{ x, y }, true);
    ops.moveIds(&s, &.{y}, 5, 7);
    try std.testing.expectEqual(@as(f32, 7), s.find(y).?.y);
}

test "rotated bounds and hit tests" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const r = try ops.addShape(a, &s, .rect, 100, 100, 200, 20, .none);
    s.find(r).?.rot = 90;
    const b = ops.bounds(&s, &.{r}).?;
    try std.testing.expectApproxEqAbs(@as(f32, 190), b.x0, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 210), b.x1, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 10), b.y0, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 210), b.y1, 0.01);
    try std.testing.expect(ops.hitTest(&s, 200, 40) == r);
    try std.testing.expect(ops.hitTest(&s, 120, 110) == null);
    try std.testing.expect(ops.bounds(&s, &.{999}) == null);
    var out: std.ArrayListUnmanaged(u32) = .{};
    defer out.deinit(a);
    try ops.idsInBox(a, &s, .{ .x0 = 195, .y0 = 30, .x1 = 205, .y1 = 40 }, &out);
    try std.testing.expectEqual(@as(usize, 1), out.items.len);
    out.clearRetainingCapacity();
    try ops.idsInBox(a, &s, .{ .x0 = 0, .y0 = 0, .x1 = 50, .y1 = 50 }, &out);
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
}

test "a hidden layer lets clicks and marquees through until it is shown again" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const back = try ops.addShape(a, &s, .rect, 0, 0, 100, 100, .none);
    const front = try ops.addShape(a, &s, .rect, 0, 0, 100, 100, .none);
    ops.setHidden(&s, &.{front}, true);
    try std.testing.expect(ops.hitTest(&s, 50, 50) == back);
    var out: std.ArrayListUnmanaged(u32) = .{};
    defer out.deinit(a);
    try ops.idsInBox(a, &s, .{ .x0 = 0, .y0 = 0, .x1 = 50, .y1 = 50 }, &out);
    try std.testing.expectEqualSlices(u32, &.{back}, out.items);
    ops.setHidden(&s, &.{front}, false);
    try std.testing.expect(ops.hitTest(&s, 50, 50) == front);
}

test "ellipse and line hit tests" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const el = try ops.addShape(a, &s, .ellipse, 0, 0, 100, 100, .none);
    try std.testing.expect(!ops.contains(s.find(el).?, 5, 5));
    try std.testing.expect(ops.contains(s.find(el).?, 50, 50));
    const ln = try ops.addShape(a, &s, .line, 200, 200, 100, 0, .none);
    try std.testing.expect(ops.contains(s.find(ln).?, 250, 205));
    try std.testing.expect(!ops.contains(s.find(ln).?, 250, 210));
    s.find(ln).?.borders = model.Borders.all(.{ .width = 20 });
    try std.testing.expect(ops.contains(s.find(ln).?, 250, 215));
    try std.testing.expect(ops.hitTest(&s, 250, 205) == ln);
}

test "setters change only the requested ids" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const p = try ops.addShape(a, &s, .rect, 0, 0, 10, 10, .none);
    const q = try ops.addShape(a, &s, .rect, 0, 0, 10, 10, .none);
    ops.setFill(&s, &.{p}, .{ .solid = 0xFFFF0000 });
    try std.testing.expectEqual(model.Fill.none, s.find(q).?.fill);
    ops.setBorder(&s, &.{p}, .left, .{ .width = 3 });
    try std.testing.expectEqual(@as(f32, 3), s.find(p).?.borders.side(.left).width);
    try std.testing.expectEqual(@as(f32, 0), s.find(p).?.borders.side(.top).width);
    ops.setBorder(&s, &.{p}, null, .{ .width = 2 });
    try std.testing.expect(s.find(p).?.borders.uniform() != null);
    ops.setOpacity(&s, &.{p}, 3);
    try std.testing.expectEqual(@as(f32, 1), s.find(p).?.opacity);
    ops.setOpacity(&s, &.{p}, -1);
    try std.testing.expectEqual(@as(f32, 0), s.find(p).?.opacity);
    ops.setRotation(&s, &.{p}, 190);
    try std.testing.expectEqual(@as(f32, -170), s.find(p).?.rot);
    ops.setRotation(&s, &.{p}, -180);
    try std.testing.expectEqual(@as(f32, 180), s.find(p).?.rot);
    ops.setRotation(&s, &.{p}, 725);
    try std.testing.expectEqual(@as(f32, 5), s.find(p).?.rot);
    ops.setRadii(&s, &.{p}, model.Radii.all(4));
    ops.setShadow(&s, &.{p}, .{ .blur = 3, .color = 0x80000000 });
    try std.testing.expect(s.find(p).?.shadow.visible());
    try std.testing.expect(!s.find(q).?.shadow.visible());
}

test "text style setters reach texts and table cells" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    const t = try ops.addText(a, &s, 0, 0, 100, "abc", .{});
    const tb = try ops.addTable(a, &s, 2, 2, 0, 0, 100, 100);
    const sh = try ops.addShape(a, &s, .rect, 0, 0, 10, 10, .none);
    const all = [_]u32{ t, tb, sh };
    try ops.applyTextStyle(a, &s, &all, .{ .bold = true });
    try std.testing.expect(s.find(t).?.body.text.runs.items[0].style.bold);
    try std.testing.expect(s.find(tb).?.body.table.cell(1, 1).text.base.bold);
    var sum = ops.textSummary(&s, &all);
    try std.testing.expectEqual(@as(?bool, true), sum.bold);
    try std.testing.expect(sum.size == null);
    sum = ops.textSummary(&s, &.{sh});
    try std.testing.expect(sum.bold == null);
    ops.setAlign(&s, &all, .center);
    ops.setAnchor(&s, &all, .bottom);
    ops.setLineHeight(&s, &all, 2);
    ops.setList(&s, &all, .bullet);
    try std.testing.expectEqual(model.Align.center, s.find(tb).?.body.table.cell(0, 1).text.@"align");
    try std.testing.expectEqual(model.Anchor.bottom, s.find(tb).?.body.table.cell(0, 1).valign);
    try std.testing.expectEqual(model.Anchor.bottom, s.find(t).?.body.text.anchor);
    try std.testing.expectEqual(@as(f32, 2), s.find(t).?.body.text.line_height);
    try std.testing.expectEqual(model.ListKind.bullet, s.find(t).?.body.text.list);
    const sv = try ops.addSvg(a, &s, "<svg/>", 1, 0, 0, 1, 1);
    const im = try ops.addImage(a, &s, "x", 10, 10, 100, 100);
    ops.setSvgColor(&s, &.{ sv, im }, 0xFF00FF00);
    ops.setImageFit(&s, &.{ sv, im }, .contain);
    try std.testing.expectEqual(@as(u32, 0xFF00FF00), s.find(sv).?.body.svg.color);
    try std.testing.expectEqual(model.Fit.contain, s.find(im).?.body.image.fit);
}

test "slide operations" {
    var d = try ops.newDeck(a, "deck", "Titulo");
    defer d.deinit();
    const first = try ops.addSlide(a, &d, null);
    const second = try ops.addSlide(a, &d, null);
    const mid = try ops.addSlide(a, &d, 0);
    try std.testing.expectEqual(@as(usize, 0), first);
    try std.testing.expectEqual(@as(usize, 1), second);
    try std.testing.expectEqual(@as(usize, 1), mid);
    try std.testing.expectEqual(@as(usize, 3), d.slides.items.len);
    try std.testing.expectEqualStrings("s3", d.slides.items[1].id.slice());
    const text_id = try ops.addText(a, &d.slides.items[0], 0, 0, 10, "hi", .{});
    const dup = try ops.duplicateSlide(a, &d, 0);
    try std.testing.expectEqual(@as(usize, 1), dup);
    try std.testing.expect(!d.slides.items[1].id.eql(&d.slides.items[0].id));
    try std.testing.expect(d.slides.items[1].find(text_id) != null);
    ops.moveSlide(&d, 0, 3);
    try std.testing.expectEqualStrings("s1", d.slides.items[3].id.slice());
    try std.testing.expectEqualStrings("s4", d.slides.items[0].id.slice());
    ops.moveSlide(&d, 3, 0);
    try std.testing.expectEqualStrings("s1", d.slides.items[0].id.slice());
    ops.deleteSlide(a, &d, 1);
    try std.testing.expectEqual(@as(usize, 3), d.slides.items.len);
    while (d.slides.items.len > 1) ops.deleteSlide(a, &d, 0);
    _ = try ops.addText(a, &d.slides.items[0], 0, 0, 10, "x", .{});
    ops.deleteSlide(a, &d, 0);
    try std.testing.expectEqual(@as(usize, 1), d.slides.items.len);
    try std.testing.expectEqual(@as(usize, 0), d.slides.items[0].elements.items.len);
}
