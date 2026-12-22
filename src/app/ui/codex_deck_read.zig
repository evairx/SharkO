const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const ops = motor.deck.ops;
const wire = @import("../codex/wire.zig");

const List = std.ArrayListUnmanaged(u8);
const max_text = 500;
const max_svg = 160;

pub fn rounded(v: f32) f32 {
    return @round(v * 10) / 10;
}

pub fn writeColor(out: *List, a: std.mem.Allocator, argb: u32) !void {
    var hex: [6]u8 = undefined;
    try out.appendSlice(a, "\"#");
    try out.appendSlice(a, model.argbToRgbHex(argb, &hex));
    if ((argb >> 24) != 0xFF) try out.writer(a).print("{X:0>2}", .{argb >> 24});
    try out.append(a, '"');
}

fn clip(text: []const u8, max: usize) []const u8 {
    var n = @min(text.len, max);
    while (n > 0 and n < text.len and (text[n] & 0xC0) == 0x80) n -= 1;
    return text[0..n];
}

fn writeFill(out: *List, a: std.mem.Allocator, fill: model.Fill) !void {
    switch (fill) {
        .none => {},
        .solid => |c| {
            try out.appendSlice(a, ",\"fill\":");
            try writeColor(out, a, c);
        },
        .gradient => try out.appendSlice(a, ",\"fill\":\"gradient\""),
    }
}

/// The line thickness an SVG is drawn with: the one set in the editor, or
/// the markup's own (null for a drawing with no lines).
fn svgStroke(a: std.mem.Allocator, sv: *const model.Svg) ?f32 {
    if (sv.strokeSet()) return sv.stroke_width;
    var doc = motor.svg.parse(a, sv.source.items) catch return null;
    defer doc.deinit();
    return motor.svg.strokeWidthOf(&doc);
}

pub fn writeElement(out: *List, a: std.mem.Allocator, e: *const model.Element) !void {
    const w = out.writer(a);
    try w.print("{{\"id\":{d},\"type\":\"{s}\",\"x\":{d},\"y\":{d},\"w\":{d},\"h\":{d}", .{ e.id, @tagName(e.kind()), rounded(e.x), rounded(e.y), rounded(e.w), rounded(e.h) });
    if (e.rot != 0) try w.print(",\"rot\":{d}", .{rounded(e.rot)});
    if (e.opacity < 1) try w.print(",\"opacity\":{d}", .{rounded(e.opacity * 100) / 100});
    if (e.locked) try out.appendSlice(a, ",\"locked\":true");
    if (e.hidden) try out.appendSlice(a, ",\"hidden\":true");
    try writeFill(out, a, e.fill);
    if (e.borders.uniform()) |line| {
        if (line.visible()) {
            try out.appendSlice(a, ",\"stroke_color\":");
            try writeColor(out, a, line.color);
            try w.print(",\"stroke_width\":{d}", .{rounded(line.width)});
        }
    }
    switch (e.body) {
        .text => |*t| {
            const st = ops.styleAt(t, 0);
            try out.appendSlice(a, ",\"text\":");
            try wire.writeJsonString(out, a, clip(t.str(), max_text));
            try out.appendSlice(a, ",\"font\":");
            try wire.writeJsonString(out, a, st.font.slice());
            try w.print(",\"size\":{d},\"bold\":{},\"italic\":{},\"underline\":{},\"align\":\"{s}\",\"anchor\":\"{s}\",\"line_height\":{d},\"color\":", .{ rounded(st.size), st.bold, st.italic, st.underline, @tagName(t.@"align"), @tagName(t.anchor), rounded(t.line_height * 100) / 100 });
            try writeColor(out, a, st.color);
        },
        .shape => |k| try w.print(",\"shape\":\"{s}\"", .{@tagName(k)}),
        .image => |im| try w.print(",\"asset\":\"{s}\",\"fit\":\"{s}\"", .{ im.asset.slice(), @tagName(im.fit) }),
        .svg => |*sv| {
            try out.appendSlice(a, ",\"color\":");
            try writeColor(out, a, sv.color);
            if (svgStroke(a, sv)) |sw| try w.print(",\"svg_stroke_width\":{d}", .{rounded(sw)});
            try out.appendSlice(a, ",\"svg\":");
            try wire.writeJsonString(out, a, clip(sv.source.items, max_svg));
        },
        .table => |*t| try w.print(",\"rows\":{d},\"cols\":{d}", .{ t.rows, t.cols }),
    }
    try out.append(a, '}');
}

fn writeSlide(out: *List, a: std.mem.Allocator, deck: *const model.Deck, index: usize) !void {
    const sl = &deck.slides.items[index];
    try out.writer(a).print("{{\"slide\":{d},\"background\":", .{index + 1});
    switch (deck.background(sl)) {
        .solid => |c| try writeColor(out, a, c),
        .gradient => try out.appendSlice(a, "\"gradient\""),
        .image => try out.appendSlice(a, "\"image\""),
        .theme => try out.appendSlice(a, "\"theme\""),
    }
    try out.appendSlice(a, ",\"elements\":[");
    for (sl.elements.items, 0..) |*e, i| {
        if (i > 0) try out.append(a, ',');
        try writeElement(out, a, e);
    }
    try out.appendSlice(a, "]}");
}

pub fn writeDeck(out: *List, a: std.mem.Allocator, deck: *const model.Deck, current: usize, only: ?usize) !void {
    try out.appendSlice(a, ",\"title\":");
    try wire.writeJsonString(out, a, deck.title.items);
    try out.writer(a).print(",\"canvas\":{{\"w\":{d},\"h\":{d},\"origin\":\"top-left\",\"x\":\"0 at the left edge to {d} at the right edge\",\"y\":\"0 at the top edge to {d} at the bottom edge\",\"center\":[{d},{d}]}},\"current_slide\":{d},\"slide_count\":{d},\"slides\":[", .{ deck.canvas_w, deck.canvas_h, deck.canvas_w, deck.canvas_h, deck.canvas_w / 2, deck.canvas_h / 2, current + 1, deck.slides.items.len });
    const first = only orelse 0;
    const last = if (only) |i| i + 1 else deck.slides.items.len;
    for (first..last) |i| {
        if (i > first) try out.append(a, ',');
        try writeSlide(out, a, deck, i);
    }
    try out.append(a, ']');
}

test "get_deck output is valid json with ids, boxes and colors" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    try deck.setTitle("Demo \"uno\"");
    var sl: model.Slide = .{ .id = deck.newSlideId() };
    _ = try ops.addText(a, &sl, 80, 60.04, 600, "Hola\nmundo", .{ .size = 40, .bold = true, .color = 0xFF1E88C8 });
    _ = try ops.addShape(a, &sl, .star, 10, 20, 100, 100, .{ .solid = 0x80FF0000 });
    try deck.slides.append(a, sl);
    var out = List{};
    defer out.deinit(a);
    try out.appendSlice(a, "{\"ok\":true");
    try writeDeck(&out, a, &deck, 0, null);
    try out.append(a, '}');
    const parsed = try std.json.parseFromSlice(std.json.Value, a, out.items, .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    try std.testing.expectEqual(@as(i64, 1), root.get("slide_count").?.integer);
    const elements = root.get("slides").?.array.items[0].object.get("elements").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), elements.len);
    const text = elements[0].object;
    try std.testing.expectEqualStrings("text", text.get("type").?.string);
    try std.testing.expectEqualStrings("Hola\nmundo", text.get("text").?.string);
    try std.testing.expectEqualStrings("#1E88C8", text.get("color").?.string);
    try std.testing.expectEqual(@as(i64, 60), text.get("y").?.integer);
    try std.testing.expectEqualStrings("#FF000080", elements[1].object.get("fill").?.string);
    try std.testing.expectEqualStrings("star", elements[1].object.get("shape").?.string);
}
