const std = @import("std");
const layout = @import("../../layout.zig");
const style = @import("../style.zig");
const color = @import("../color.zig");
const element = @import("../element.zig");
const Change = element.Change;
const Element = element.Element;
const bgStyle = element.bgStyle;
const hexColor = element.hexColor;

pub fn with(self: *Element, s: style.Style) *Element {
    self.base.append(self.a, s) catch {};
    _ = self.restyle(self.hovered, self.pressed);
    return self;
}

pub fn setBaseStyle(self: *Element, style_value: style.Style) !Change {
    const tag = std.meta.activeTag(style_value);
    var i = self.base.items.len;
    while (i > 0) {
        i -= 1;
        if (std.meta.activeTag(self.base.items[i]) == tag) {
            self.base.items[i] = style_value;
            return self.restyle(self.hovered, self.pressed);
        }
    }
    try self.base.append(self.a, style_value);
    return self.restyle(self.hovered, self.pressed);
}

pub fn clearBaseStyle(self: *Element, tag: std.meta.Tag(style.Style)) Change {
    var removed = false;
    var i = self.base.items.len;
    while (i > 0) {
        i -= 1;
        if (std.meta.activeTag(self.base.items[i]) == tag) {
            _ = self.base.orderedRemove(i);
            removed = true;
        }
    }
    return if (removed) self.restyle(self.hovered, self.pressed) else .{};
}

pub fn bg(self: *Element, hex: u32) *Element {
    return self.with(bgStyle(hex));
}

pub fn bgColor(self: *Element, c: color.Rgba) *Element {
    return self.with(.{ .bg = c });
}

pub fn colorHex(self: *Element, hex: u32) *Element {
    return self.with(.{ .color = hexColor(hex) });
}

pub fn colorOf(self: *Element, c: color.Rgba) *Element {
    return self.with(.{ .color = c });
}

pub fn fontSize(self: *Element, size_px: f32) *Element {
    return self.with(.{ .font_size = size_px });
}

pub fn fontWeight(self: *Element, weight: u16) *Element {
    return self.with(.{ .font_weight = weight });
}

pub fn lineHeightMul(self: *Element, mul: f32) *Element {
    return self.with(.{ .line_height = .{ .kind = .mult, .v = mul } });
}

pub fn lineHeightPx(self: *Element, lh_px: f32) *Element {
    return self.with(.{ .line_height = .{ .kind = .px, .v = lh_px } });
}

pub fn scrollbarColorHex(self: *Element, hex: u32) *Element {
    return self.with(.{ .scrollbar_color = hexColor(hex) });
}

pub fn scaleBy(self: *Element, f: f32) *Element {
    return self.with(.{ .scale = f });
}

pub fn opacityBy(self: *Element, v: f32) *Element {
    return self.with(.{ .opacity = v });
}

pub fn padding(self: *Element, e: layout.Edges) *Element {
    return self.with(.{ .padding = e });
}

pub fn p4(self: *Element, pt: f32, pr: f32, pb: f32, pl: f32) *Element {
    return self.with(.{ .padding = .{ .top = pt, .right = pr, .bottom = pb, .left = pl } });
}

pub fn p2(self: *Element, vert: f32, horiz: f32) *Element {
    return self.with(.{ .padding = style.edges2(vert, horiz) });
}

pub fn px(self: *Element, v: f32) *Element {
    return self.with(.{ .padding = .{ .top = self.curPaddingTop(), .right = v, .bottom = self.curPaddingBottom(), .left = v } });
}

pub fn py(self: *Element, v: f32) *Element {
    return self.with(.{ .padding = .{ .top = v, .right = self.curPaddingRight(), .bottom = v, .left = self.curPaddingLeft() } });
}

pub fn p(self: *Element, v: f32) *Element {
    return self.with(.{ .padding = style.edges1(v) });
}

pub fn margin(self: *Element, e: layout.Edges) *Element {
    return self.with(.{ .margin = e });
}

pub fn mt(self: *Element, v: f32) *Element {
    return self.with(.{ .margin = .{ .top = v, .right = self.curMarginRight(), .bottom = self.curMarginBottom(), .left = self.curMarginLeft() } });
}

pub fn mb(self: *Element, v: f32) *Element {
    return self.with(.{ .margin = .{ .top = self.curMarginTop(), .right = self.curMarginRight(), .bottom = v, .left = self.curMarginLeft() } });
}

pub fn gap(self: *Element, v: f32) *Element {
    return self.with(.{ .gap = v });
}

pub fn flex(self: *Element) *Element {
    return self.with(.{ .display = .flex });
}

pub fn flexCol(self: *Element) *Element {
    return self.with(.{ .display = .flex }).with(.{ .direction = .column });
}

pub fn flex1(self: *Element) *Element {
    return self.with(.{ .flex_grow = 1 }).with(.{ .flex_shrink = 1 }).with(.{ .flex_basis = .{ .unit = .pct, .v = 0 } });
}

pub fn flexGrow(self: *Element, v: f32) *Element {
    return self.with(.{ .flex_grow = v });
}

pub fn flexShrink(self: *Element, v: f32) *Element {
    return self.with(.{ .flex_shrink = v });
}

pub fn flexBasis(self: *Element, d: style.Dim) *Element {
    return self.with(.{ .flex_basis = d });
}

pub fn minW(self: *Element, d: style.Dim) *Element {
    return self.with(.{ .min_width = d });
}

pub fn minH(self: *Element, d: style.Dim) *Element {
    return self.with(.{ .min_height = d });
}

pub fn maxW(self: *Element, d: style.Dim) *Element {
    return self.with(.{ .max_width = d });
}

pub fn maxH(self: *Element, d: style.Dim) *Element {
    return self.with(.{ .max_height = d });
}

pub fn aspectRatio(self: *Element, ratio: f32) *Element {
    return self.with(.{ .aspect_ratio = ratio });
}

pub fn justifyCenter(self: *Element) *Element {
    return self.with(.{ .justify = .center });
}

pub fn itemsCenter(self: *Element) *Element {
    return self.with(.{ .align_items = .center });
}

pub fn itemsStart(self: *Element) *Element {
    return self.with(.{ .align_items = .start });
}

pub fn w(self: *Element, d: style.Dim) *Element {
    return self.with(.{ .width = d });
}

pub fn h(self: *Element, d: style.Dim) *Element {
    return self.with(.{ .height = d });
}

pub fn wFull(self: *Element) *Element {
    return self.with(.{ .width = .{ .unit = .pct, .v = 100 } });
}

pub fn hFull(self: *Element) *Element {
    return self.with(.{ .height = .{ .unit = .pct, .v = 100 } });
}

pub fn hScreen(self: *Element) *Element {
    return self.with(.{ .height = .{ .unit = .vh, .v = 100 } });
}

pub fn cursorPointer(self: *Element) *Element {
    return self.with(.{ .cursor = .pointer });
}

pub fn cursorGrab(self: *Element) *Element {
    return self.with(.{ .cursor = .grab });
}

pub fn cursorGrabbing(self: *Element) *Element {
    return self.with(.{ .cursor = .grabbing });
}

pub fn cursorIbeam(self: *Element) *Element {
    return self.with(.{ .cursor = .ibeam });
}

/// Keeps the plain arrow over a clickable element that is not a button (a
/// container that only swallows or forwards clicks).
pub fn cursorArrow(self: *Element) *Element {
    return self.with(.{ .cursor = .arrow });
}

pub fn pos(self: *Element, x: f32, y: f32) *Element {
    return self.with(.{ .pos = .{ .x = x, .y = y } });
}

pub fn static(self: *Element) *Element {
    return self.with(.{ .position = .static });
}

pub fn relative(self: *Element) *Element {
    return self.with(.{ .position = .relative });
}

pub fn absolute(self: *Element) *Element {
    return self.with(.{ .position = .absolute });
}

pub fn fixed(self: *Element) *Element {
    return self.with(.{ .position = .fixed });
}

pub fn sticky(self: *Element) *Element {
    return self.with(.{ .position = .sticky });
}

pub fn top(self: *Element, v: f32) *Element {
    return self.with(.{ .top = v });
}

pub fn right(self: *Element, v: f32) *Element {
    return self.with(.{ .right = v });
}

pub fn bottom(self: *Element, v: f32) *Element {
    return self.with(.{ .bottom = v });
}

pub fn left(self: *Element, v: f32) *Element {
    return self.with(.{ .left = v });
}

pub fn inset(self: *Element, v: f32) *Element {
    return self.with(.{ .inset = v });
}

pub fn insetX(self: *Element, v: f32) *Element {
    _ = self.with(.{ .left = v });
    return self.with(.{ .right = v });
}

pub fn insetY(self: *Element, v: f32) *Element {
    _ = self.with(.{ .top = v });
    return self.with(.{ .bottom = v });
}

pub fn z(self: *Element, n: i32) *Element {
    return self.with(.{ .z = n });
}

pub fn zAuto(self: *Element) *Element {
    return self.with(.{ .z = null });
}

pub fn border(self: *Element, width: f32, hex: u32) *Element {
    return self.with(.{ .border = .{ .width = width, .color = hexColor(hex) } });
}

pub fn borderColor(self: *Element, width: f32, c: color.Rgba) *Element {
    return self.with(.{ .border = .{ .width = width, .color = c } });
}

pub fn borderLeft(self: *Element, width: f32, hex: u32) *Element {
    return self.with(.{ .border_left = .{ .width = width, .color = hexColor(hex) } });
}

pub fn outline(self: *Element, width: f32, hex: u32) *Element {
    return self.with(.{ .outline = .{ .width = width, .color = hexColor(hex) } });
}

pub fn rounded(self: *Element, r: f32) *Element {
    return self.with(.{ .radius = .{ .tl = r, .tr = r, .br = r, .bl = r } });
}

pub fn roundedMd(self: *Element) *Element {
    return self.rounded(6);
}

pub fn display(self: *Element, display_value: layout.Display) *Element {
    var i = self.base.items.len;
    while (i > 0) {
        i -= 1;
        if (self.base.items[i] == .display) {
            self.base.items[i].display = display_value;
            _ = self.restyle(self.hovered, self.pressed);
            return self;
        }
    }
    self.base.append(self.a, .{ .display = display_value }) catch {};
    _ = self.restyle(self.hovered, self.pressed);
    return self;
}

pub fn hiddenOf(self: *Element) *Element {
    return self.display(.none);
}
