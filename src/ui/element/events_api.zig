const std = @import("std");
const layout = @import("../../layout.zig");
const style = @import("../style.zig");
const element = @import("../element.zig");
const CanvasPaint = element.CanvasPaint;
const CanvasTextPaint = element.CanvasTextPaint;
const TextSink = element.TextSink;
const HoverCallback = element.HoverCallback;
const PointerMoveCallback = element.PointerMoveCallback;
const WheelCallback = element.WheelCallback;
const NativeGlow = element.NativeGlow;
const DragOptions = element.DragOptions;
const Element = element.Element;

pub fn on_click_fn(self: *Element, f: *const fn (?*anyopaque) void, ctx: ?*anyopaque) *Element {
    self.on_click = f;
    self.click_ctx = ctx;
    return self;
}

pub fn on_hover_fn(self: *Element, f: HoverCallback, ctx: ?*anyopaque) *Element {
    self.on_hover = f;
    self.hover_ctx = ctx;
    return self;
}

pub fn on_pointer_move_fn(self: *Element, f: PointerMoveCallback, ctx: ?*anyopaque) *Element {
    self.on_pointer_move = f;
    self.pointer_move_ctx = ctx;
    return self;
}

pub fn cursorAt(self: *Element, f: element.CursorAt, ctx: ?*anyopaque) *Element {
    self.cursor_at = f;
    self.cursor_at_ctx = ctx;
    return self;
}

pub fn on_wheel_fn(self: *Element, f: WheelCallback, ctx: ?*anyopaque) *Element {
    self.on_wheel = f;
    self.wheel_ctx = ctx;
    return self;
}

pub fn paintCanvas(self: *Element, f: CanvasPaint, ctx: ?*anyopaque, animate: bool) *Element {
    self.paint_canvas = f;
    self.canvas_ctx = ctx;
    self.always_animate = animate;
    if (animate) {
        if (self.parent) |owner| owner.propagateHasImage();
    }
    self.invalidatePaint();
    return self;
}

pub fn paintCanvasText(self: *Element, f: CanvasTextPaint, ctx: ?*anyopaque, animate: bool) *Element {
    self.paint_canvas_text = f;
    return self.paintCanvas(noCanvasPaint, ctx, animate);
}

fn noCanvasPaint(_: *@import("../../renderer.zig").Renderer, _: f32, _: f32, _: f32, _: f32, _: f32, _: ?*anyopaque) void {}

pub fn textSink(self: *Element, sink: TextSink) *Element {
    self.text_sink = sink;
    return self;
}

pub fn keepFocus(self: *Element) *Element {
    self.keep_focus = true;
    return self;
}

pub fn focusTo(self: *Element, target: *Element) *Element {
    self.focus_to = target;
    return self;
}

pub fn passThrough(self: *Element) *Element {
    self.pass_through = true;
    return self;
}

pub fn setNativeGlow(self: *Element, glow: NativeGlow) bool {
    if (std.meta.eql(self.native_glow, glow)) return false;
    self.native_glow = glow;
    self.invalidatePaint();
    return true;
}

pub fn hover_of(self: *Element, styles: []const style.Style) *Element {
    self.hover.appendSlice(self.a, styles) catch {};
    _ = self.restyle(self.hovered, self.pressed);
    return self;
}

pub fn focus_of(self: *Element, styles: []const style.Style) *Element {
    self.focus.appendSlice(self.a, styles) catch {};
    _ = self.restyle(self.hovered, self.pressed);
    return self;
}

pub fn focus_within_of(self: *Element, styles: []const style.Style) *Element {
    self.focus_within.appendSlice(self.a, styles) catch {};
    _ = self.restyle(self.hovered, self.pressed);
    return self;
}

pub fn active_of(self: *Element, styles: []const style.Style) *Element {
    self.active.appendSlice(self.a, styles) catch {};
    _ = self.restyle(self.hovered, self.pressed);
    return self;
}

pub fn solid(self: *Element) *Element {
    self.solid_obstacle = true;
    return self;
}

pub fn draggable(self: *Element, opts: DragOptions) *Element {
    self.is_draggable = true;
    self.drag_bounds = opts.bounds;
    self.drag_axis = opts.axis;
    self.drag_collide = opts.collide;
    self.on_drag = opts.on_drag;
    self.drag_ctx = opts.ctx;
    self.base.append(self.a, .{ .cursor = .grab }) catch {};
    if (opts.pos) |pt| {
        self.drag_pos_set = true;
        self.drag_x = pt.x;
        self.drag_y = pt.y;
        self.base.append(self.a, .{ .pos = pt }) catch {};
    } else {
        if (self.node.style.position != .fixed and self.node.style.position != .absolute) {
            self.base.append(self.a, .{ .position = .absolute }) catch {};
        }
        if (self.node.style.insets.left.ok or self.node.style.insets.top.ok) {
            self.drag_pos_set = true;
            self.drag_x = if (self.node.style.insets.left.ok) self.node.style.insets.left.v else 0;
            self.drag_y = if (self.node.style.insets.top.ok) self.node.style.insets.top.v else 0;
        }
    }
    self.active.append(self.a, .{ .cursor = .grabbing }) catch {};
    if (opts.active.len > 0) self.active.appendSlice(self.a, opts.active) catch {};
    if (opts.on_collide.len > 0) self.collide_styles.appendSlice(self.a, opts.on_collide) catch {};
    _ = self.restyle(self.hovered, self.pressed);
    return self;
}

pub fn moveTo(self: *Element, x: f32, y: f32) bool {
    self.drag_pos_set = true;
    self.drag_x = x;
    self.drag_y = y;
    const st = &self.node.style;
    if ((st.position == .absolute or st.position == .fixed) and
        st.insets.left.ok and st.insets.left.v == x and
        st.insets.top.ok and st.insets.top.v == y and
        !st.insets.right.ok and !st.insets.bottom.ok)
    {
        return false;
    }
    layout.moveAbsolute(self.node, x, y);
    self.invalidatePaint();
    return true;
}
