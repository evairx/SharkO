const std = @import("std");
const layout = @import("../../layout.zig");
const style = @import("../style.zig");
const color = @import("../color.zig");
const element = @import("../element.zig");
const Change = element.Change;
const Element = element.Element;
const gpu = @import("../../renderer.zig");

pub fn curPaddingTop(self: *Element) f32 {
    return self.pendingEdges().top;
}

pub fn curPaddingRight(self: *Element) f32 {
    return self.pendingEdges().right;
}

pub fn curPaddingBottom(self: *Element) f32 {
    return self.pendingEdges().bottom;
}

pub fn curPaddingLeft(self: *Element) f32 {
    return self.pendingEdges().left;
}

pub fn curMarginTop(self: *Element) f32 {
    return self.pendingMargin().top;
}

pub fn curMarginRight(self: *Element) f32 {
    return self.pendingMargin().right;
}

pub fn curMarginBottom(self: *Element) f32 {
    return self.pendingMargin().bottom;
}

pub fn curMarginLeft(self: *Element) f32 {
    return self.pendingMargin().left;
}

pub fn pendingEdges(self: *Element) layout.Edges {
    var e = layout.Edges{};
    for (self.base.items) |s| {
        if (s == .padding) e = s.padding;
    }
    return e;
}

pub fn pendingMargin(self: *Element) layout.Edges {
    var e = layout.Edges{};
    for (self.base.items) |s| {
        if (s == .margin) e = s.margin;
    }
    return e;
}

pub fn computedProps(self: *Element) style.Props {
    var pr = style.Props{ .justify = .start, .align_items = .stretch, .scale = 1, .opacity = 1 };
    for (self.base.items) |s| style.apply(&pr, s);
    if (self.hovered) for (self.hover.items) |s| style.apply(&pr, s);
    if (self.focused) for (self.focus.items) |s| style.apply(&pr, s);
    if (self.has_focus_within) for (self.focus_within.items) |s| style.apply(&pr, s);
    if (self.pressed or self.dragging) for (self.active.items) |s| style.apply(&pr, s);
    if (self.colliding) for (self.collide_styles.items) |s| style.apply(&pr, s);
    return pr;
}

pub fn restyle(self: *Element, hovered: bool, pressed: bool) Change {
    self.hovered = hovered;
    self.pressed = pressed;
    const pr = self.computedProps();
    var c = Change{};

    const z_changed = pr.has_z != self.has_z or pr.z != self.z_index;
    const stack_changed = z_changed or (pr.scale != 1) != (self.scale != 1) or (pr.opacity != 1) != (self.opacity != 1) or (pr.display == .none) != self.hidden;
    const border_changed = pr.border.width != self.border_width or !color.eql(pr.border.color, self.border_color) or
        pr.border_left.width != self.border_left_width or !color.eql(pr.border_left.color, self.border_left_color);
    const shadow_changed = !shadowOptEql(pr.shadow, self.shadow);
    const glass_changed = !std.meta.eql(pr.glass, self.glass);
    const outline_changed = pr.outline.width != self.outline_width or !color.eql(pr.outline.color, self.outline_color);
    const ph_changed = !optColorEql(pr.placeholder_color, self.placeholder_color);
    const sb_changed = !optColorEql(pr.scrollbar_color, self.scrollbar_color);
    const lh_changed = !style.LineHeight.eql(pr.line_height, self.line_height);
    if (!color.eql(pr.bg, self.bg_color) or pr.scale != self.scale or pr.opacity != self.opacity or !radiiEql(pr.radius, self.radius) or border_changed or shadow_changed or glass_changed or outline_changed or ph_changed or sb_changed or lh_changed or z_changed) c.paint = true;
    if (z_changed) c.z = true;
    if (!optColorEql(pr.color, self.user_color) or pr.font_size != self.font_size_user or pr.font_weight != self.font_weight_user) c.text = true;

    const wd = pr.width.resolve(element.viewW, element.viewH);
    const ht = pr.height.resolve(element.viewW, element.viewH);
    const min_wd = pr.min_width.resolve(element.viewW, element.viewH);
    const min_ht = pr.min_height.resolve(element.viewW, element.viewH);
    const max_wd = pr.max_width.resolve(element.viewW, element.viewH);
    const max_ht = pr.max_height.resolve(element.viewW, element.viewH);
    const basis_d = pr.flex_basis.resolve(element.viewW, element.viewH);
    const border_edges = layout.Edges{
        .top = pr.border.width,
        .right = pr.border.width,
        .bottom = pr.border.width,
        .left = if (pr.border_left.width > 0) pr.border_left.width else pr.border.width,
    };
    var pos_mode = pr.position;
    var insets = pr.insets;
    if (self.drag_pos_set) {
        if (pos_mode != .fixed) pos_mode = .absolute;
        insets = .{ .left = layout.Opt.some(self.drag_x), .top = layout.Opt.some(self.drag_y) };
    }
    const st = &self.node.style;
    if (st.display != pr.display or st.position != pos_mode or !insetsEql(st.insets, insets) or
        st.direction != pr.direction or st.wrap != pr.wrap or st.justify != pr.justify or st.align_items != pr.align_items or st.align_self != pr.align_self or
        st.grow != pr.flex_grow or st.shrink != pr.flex_shrink or !dimEql(st.basis, basis_d) or
        pr.font_size != self.font_size_user or pr.font_weight != self.font_weight_user or lh_changed or
        !dimEql(st.width, wd) or !dimEql(st.height, ht) or
        !dimEql(st.min_width, min_wd) or !dimEql(st.min_height, min_ht) or
        !dimEql(st.max_width, max_wd) or !dimEql(st.max_height, max_ht) or
        st.aspect_ratio != pr.aspect_ratio or
        !edgesEql(st.padding, pr.padding) or !edgesEql(st.border, border_edges) or !edgesEql(st.margin, pr.margin) or st.gap.w != pr.gap)
    {
        c.layout = true;
    }

    self.bg_color = pr.bg;
    self.radius = pr.radius;
    self.border_width = pr.border.width;
    self.border_color = pr.border.color;
    self.border_left_width = pr.border_left.width;
    self.border_left_color = pr.border_left.color;
    self.shadow = pr.shadow;
    self.glass = pr.glass;
    if (pr.glass != null and !self.has_image_subtree) {
        var cur: ?*Element = self;
        while (cur) |el| : (cur = el.parent) {
            if (el.has_image_subtree) break;
            el.has_image_subtree = true;
        }
    }
    self.outline_width = pr.outline.width;
    self.outline_color = pr.outline.color;
    self.user_color = pr.color;
    self.placeholder_color = pr.placeholder_color;
    self.scrollbar_color = pr.scrollbar_color;
    self.font_size_user = pr.font_size;
    self.font_weight_user = pr.font_weight;
    self.line_height = pr.line_height;
    self.scale = pr.scale;
    self.opacity = pr.opacity;
    self.hidden = pr.display == .none;
    self.has_z = pr.has_z;
    self.z_index = pr.z;
    self.cursor = pr.cursor;
    st.display = pr.display;
    st.position = pos_mode;
    st.insets = insets;
    st.direction = pr.direction;
    st.wrap = pr.wrap;
    st.justify = pr.justify;
    st.align_items = pr.align_items;
    st.align_self = pr.align_self;
    st.grow = pr.flex_grow;
    st.shrink = pr.flex_shrink;
    st.basis = basis_d;
    st.width = wd;
    st.height = ht;
    st.min_width = min_wd;
    st.min_height = min_ht;
    st.max_width = max_wd;
    st.max_height = max_ht;
    st.aspect_ratio = pr.aspect_ratio;
    st.padding = pr.padding;
    st.border = border_edges;
    st.margin = pr.margin;
    st.gap = .{ .w = pr.gap, .h = pr.gap };

    if (stack_changed) {
        if (self.has_z) {
            self.propagateHasZ();
        } else if (self.has_z_subtree or z_changed) {
            self.markZDirty();
        }
    }
    if (c.any()) self.invalidatePaint();
    if (c.layout) self.markLayoutDirty();
    return c;
}

pub fn radiiEql(a: gpu.Radii, b: gpu.Radii) bool {
    return a.tl == b.tl and a.tr == b.tr and a.br == b.br and a.bl == b.bl;
}

fn dimEql(a: layout.Dim, b: layout.Dim) bool {
    return a.unit == b.unit and a.v == b.v;
}

fn edgesEql(a: layout.Edges, b: layout.Edges) bool {
    return a.top == b.top and a.right == b.right and a.bottom == b.bottom and a.left == b.left;
}

fn optEql(a: layout.Opt, b: layout.Opt) bool {
    return a.ok == b.ok and (!a.ok or a.v == b.v);
}

fn insetsEql(a: layout.Insets, b: layout.Insets) bool {
    return optEql(a.top, b.top) and optEql(a.right, b.right) and optEql(a.bottom, b.bottom) and optEql(a.left, b.left);
}

fn optColorEql(a: ?color.Rgba, b: ?color.Rgba) bool {
    if (a == null or b == null) return a == null and b == null;
    return color.eql(a.?, b.?);
}

pub fn shadowOptEql(a: ?style.Shadow, b: ?style.Shadow) bool {
    if (a == null or b == null) return a == null and b == null;
    const x = a.?;
    const y = b.?;
    return x.offset_x == y.offset_x and x.offset_y == y.offset_y and x.blur == y.blur and
        x.spread == y.spread and color.eql(x.color, y.color);
}
