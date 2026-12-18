const std = @import("std");
const model = @import("model.zig");

const A = std.mem.Allocator;
const Element = model.Element;
const Slide = model.Slide;
const Text = model.Text;
const Ids = []const u32;
const IdList = std.ArrayListUnmanaged(u32);

pub const Box = struct {
    x0: f32 = 0,
    y0: f32 = 0,
    x1: f32 = 0,
    y1: f32 = 0,

    pub fn w(b: Box) f32 {
        return b.x1 - b.x0;
    }

    pub fn h(b: Box) f32 {
        return b.y1 - b.y0;
    }

    pub fn join(b: Box, o: Box) Box {
        return .{ .x0 = @min(b.x0, o.x0), .y0 = @min(b.y0, o.y0), .x1 = @max(b.x1, o.x1), .y1 = @max(b.y1, o.y1) };
    }

    pub fn overlaps(b: Box, o: Box) bool {
        return !(o.x0 > b.x1 or o.x1 < b.x0 or o.y0 > b.y1 or o.y1 < b.y0);
    }
};

pub const StyleChange = union(enum) {
    font: model.FontName,
    size: f32,
    bold: bool,
    italic: bool,
    underline: bool,
    strike: bool,
    color: u32,
    spacing: f32,
};

pub const StyleSummary = struct {
    font: ?model.FontName = null,
    size: ?f32 = null,
    bold: ?bool = null,
    italic: ?bool = null,
    underline: ?bool = null,
    strike: ?bool = null,
    color: ?u32 = null,
    spacing: ?f32 = null,
};

pub const Order = enum { front, forward, backward, back };
pub const AlignTo = enum { left, hcenter, right, top, vmiddle, bottom };
pub const CellRef = struct { r: usize, c: usize };

pub fn nextChar(text: []const u8, i: u32) u32 {
    _ = text;
    return i;
}

pub fn prevChar(text: []const u8, i: u32) u32 {
    _ = text;
    return i;
}

pub fn wordStart(text: []const u8, i: u32) u32 {
    _ = text;
    return i;
}

pub fn wordEnd(text: []const u8, i: u32) u32 {
    _ = text;
    return i;
}

pub fn paragraphStart(text: []const u8, i: u32) u32 {
    _ = text;
    return i;
}

pub fn paragraphEnd(text: []const u8, i: u32) u32 {
    _ = text;
    return i;
}

pub fn styleAt(t: *const Text, at: u32) model.RunStyle {
    _ = at;
    return t.base;
}

pub fn insertText(a: A, t: *Text, at: u32, bytes: []const u8, style: ?model.RunStyle) !void {
    _ = a;
    _ = t;
    _ = at;
    _ = bytes;
    _ = style;
}

pub fn deleteText(a: A, t: *Text, start: u32, end: u32) !void {
    _ = a;
    _ = t;
    _ = start;
    _ = end;
}

pub fn applyStyle(a: A, t: *Text, start: u32, end: u32, change: StyleChange) !void {
    _ = a;
    _ = t;
    _ = start;
    _ = end;
    _ = change;
}

pub fn summary(t: *const Text, start: u32, end: u32) StyleSummary {
    _ = t;
    _ = start;
    _ = end;
    return .{};
}

pub fn setPlain(a: A, t: *Text, bytes: []const u8, style: model.RunStyle) !void {
    _ = a;
    _ = t;
    _ = bytes;
    _ = style;
}

pub fn normalize(a: A, t: *Text) void {
    _ = a;
    _ = t;
}

pub fn setLink(a: A, t: *Text, start: u32, end: u32, url: []const u8) !void {
    _ = a;
    _ = t;
    _ = start;
    _ = end;
    _ = url;
}

pub fn linkAt(t: *const Text, at: u32) ?[]const u8 {
    _ = t;
    _ = at;
    return null;
}

pub fn addText(a: A, slide: *Slide, x: f32, y: f32, w: f32, bytes: []const u8, style: model.RunStyle) !u32 {
    _ = a;
    _ = slide;
    _ = x;
    _ = y;
    _ = w;
    _ = bytes;
    _ = style;
    return 0;
}

pub fn addShape(a: A, slide: *Slide, kind: model.ShapeKind, x: f32, y: f32, w: f32, h: f32, fill: model.Fill) !u32 {
    _ = a;
    _ = slide;
    _ = kind;
    _ = x;
    _ = y;
    _ = w;
    _ = h;
    _ = fill;
    return 0;
}

pub fn addImage(a: A, slide: *Slide, asset: []const u8, natural_w: f32, natural_h: f32, canvas_w: f32, canvas_h: f32) !u32 {
    _ = a;
    _ = slide;
    _ = asset;
    _ = natural_w;
    _ = natural_h;
    _ = canvas_w;
    _ = canvas_h;
    return 0;
}

pub fn addSvg(a: A, slide: *Slide, source: []const u8, color: u32, x: f32, y: f32, w: f32, h: f32) !u32 {
    _ = a;
    _ = slide;
    _ = source;
    _ = color;
    _ = x;
    _ = y;
    _ = w;
    _ = h;
    return 0;
}

pub fn addTable(a: A, slide: *Slide, rows: u16, cols: u16, x: f32, y: f32, w: f32, h: f32) !u32 {
    _ = a;
    _ = slide;
    _ = rows;
    _ = cols;
    _ = x;
    _ = y;
    _ = w;
    _ = h;
    return 0;
}

pub fn removeIds(a: A, slide: *Slide, ids: Ids) void {
    _ = a;
    _ = slide;
    _ = ids;
}

pub fn duplicateIds(a: A, slide: *Slide, ids: Ids, dx: f32, dy: f32, out: *IdList) !void {
    _ = a;
    _ = slide;
    _ = ids;
    _ = dx;
    _ = dy;
    _ = out;
}

pub fn cloneIds(a: A, slide: *const Slide, ids: Ids) ![]Element {
    _ = slide;
    _ = ids;
    return a.alloc(Element, 0);
}

pub fn freeElements(a: A, elems: []Element) void {
    for (elems) |*e| e.deinit(a);
    a.free(elems);
}

pub fn pasteElements(a: A, slide: *Slide, elems: []const Element, dx: f32, dy: f32, out: *IdList) !void {
    _ = a;
    _ = slide;
    _ = elems;
    _ = dx;
    _ = dy;
    _ = out;
}

pub fn reorder(slide: *Slide, ids: Ids, order: Order) void {
    _ = slide;
    _ = ids;
    _ = order;
}

pub fn alignIds(slide: *Slide, ids: Ids, how: AlignTo, to_slide: bool, canvas_w: f32, canvas_h: f32) void {
    _ = slide;
    _ = ids;
    _ = how;
    _ = to_slide;
    _ = canvas_w;
    _ = canvas_h;
}

pub fn distribute(slide: *Slide, ids: Ids, horizontal: bool) void {
    _ = slide;
    _ = ids;
    _ = horizontal;
}

pub fn moveIds(slide: *Slide, ids: Ids, dx: f32, dy: f32) void {
    _ = slide;
    _ = ids;
    _ = dx;
    _ = dy;
}

pub fn elementBox(e: *const Element) Box {
    return .{ .x0 = e.x, .y0 = e.y, .x1 = e.x + e.w, .y1 = e.y + e.h };
}

pub fn bounds(slide: *const Slide, ids: Ids) ?Box {
    _ = slide;
    _ = ids;
    return null;
}

pub fn contains(e: *const Element, x: f32, y: f32) bool {
    _ = e;
    _ = x;
    _ = y;
    return false;
}

pub fn hitTest(slide: *const Slide, x: f32, y: f32) ?u32 {
    _ = slide;
    _ = x;
    _ = y;
    return null;
}

pub fn idsInBox(a: A, slide: *const Slide, box: Box, out: *IdList) !void {
    _ = a;
    _ = slide;
    _ = box;
    _ = out;
}

pub fn setFill(slide: *Slide, ids: Ids, fill: model.Fill) void {
    _ = slide;
    _ = ids;
    _ = fill;
}

pub fn setBorder(slide: *Slide, ids: Ids, side: ?model.Side, line: model.Line) void {
    _ = slide;
    _ = ids;
    _ = side;
    _ = line;
}

pub fn setRadii(slide: *Slide, ids: Ids, radii: model.Radii) void {
    _ = slide;
    _ = ids;
    _ = radii;
}

pub fn setShadow(slide: *Slide, ids: Ids, shadow: model.Shadow) void {
    _ = slide;
    _ = ids;
    _ = shadow;
}

pub fn setOpacity(slide: *Slide, ids: Ids, opacity: f32) void {
    _ = slide;
    _ = ids;
    _ = opacity;
}

pub fn setRotation(slide: *Slide, ids: Ids, deg: f32) void {
    _ = slide;
    _ = ids;
    _ = deg;
}

pub fn applyTextStyle(a: A, slide: *Slide, ids: Ids, change: StyleChange) !void {
    _ = a;
    _ = slide;
    _ = ids;
    _ = change;
}

pub fn textSummary(slide: *const Slide, ids: Ids) StyleSummary {
    _ = slide;
    _ = ids;
    return .{};
}

pub fn setAlign(slide: *Slide, ids: Ids, value: model.Align) void {
    _ = slide;
    _ = ids;
    _ = value;
}

pub fn setAnchor(slide: *Slide, ids: Ids, value: model.Anchor) void {
    _ = slide;
    _ = ids;
    _ = value;
}

pub fn setLineHeight(slide: *Slide, ids: Ids, value: f32) void {
    _ = slide;
    _ = ids;
    _ = value;
}

pub fn setList(slide: *Slide, ids: Ids, value: model.ListKind) void {
    _ = slide;
    _ = ids;
    _ = value;
}

pub fn setSvgColor(slide: *Slide, ids: Ids, color: u32) void {
    _ = slide;
    _ = ids;
    _ = color;
}

pub fn setImageFit(slide: *Slide, ids: Ids, fit: model.Fit) void {
    _ = slide;
    _ = ids;
    _ = fit;
}

pub fn tableInsertRows(a: A, t: *model.Table, at: usize, count: usize) !void {
    _ = a;
    _ = t;
    _ = at;
    _ = count;
}

pub fn tableDeleteRow(a: A, t: *model.Table, at: usize) void {
    _ = a;
    _ = t;
    _ = at;
}

pub fn tableInsertCols(a: A, t: *model.Table, at: usize, count: usize) !void {
    _ = a;
    _ = t;
    _ = at;
    _ = count;
}

pub fn tableDeleteCol(a: A, t: *model.Table, at: usize) void {
    _ = a;
    _ = t;
    _ = at;
}

pub fn tableCellAt(e: *const Element, x: f32, y: f32) ?CellRef {
    _ = e;
    _ = x;
    _ = y;
    return null;
}

pub fn tableCellBox(e: *const Element, r: usize, c: usize) Box {
    _ = r;
    _ = c;
    return elementBox(e);
}

pub fn newDeck(a: A, id: []const u8, title: []const u8) !model.Deck {
    var d = model.Deck.init(a);
    errdefer d.deinit();
    d.id.set(id);
    try d.setTitle(title);
    return d;
}

pub fn addSlide(a: A, deck: *model.Deck, after: ?usize) !usize {
    _ = a;
    _ = deck;
    _ = after;
    return 0;
}

pub fn duplicateSlide(a: A, deck: *model.Deck, index: usize) !usize {
    _ = a;
    _ = deck;
    return index;
}

pub fn deleteSlide(a: A, deck: *model.Deck, index: usize) void {
    _ = a;
    _ = deck;
    _ = index;
}

pub fn moveSlide(deck: *model.Deck, from: usize, to: usize) void {
    _ = deck;
    _ = from;
    _ = to;
}
