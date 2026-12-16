//! The element tree: div, text and button, chained styles, inherited text
//! color and font size, hover/active restyle, caches and partial layout helpers.
const std = @import("std");
const layout = @import("../layout.zig");
const gpu = @import("../renderer.zig");
const style = @import("style.zig");
const color = @import("color.zig");
const media_elem = @import("media_elem.zig");
const text_input = @import("text_input.zig");

pub const Kind = enum { div, text, button, image, svg, input_text, canvas };

/// Paints a canvas element into the frame recorder each frame. `x`/`y`/`w`/`h`
/// are in device pixels and `scale` is the DPI factor.
pub const CanvasPaint = *const fn (rr: *@import("../renderer.zig").Renderer, x: f32, y: f32, w: f32, h: f32, scale: f32, ctx: ?*anyopaque) void;

pub const DragBounds = enum { parent, none };
pub const DragAxis = enum { both, x, y };
pub const DragCallback = *const fn (x: f32, y: f32, colliding: bool, ctx: ?*anyopaque) void;
pub const HoverCallback = *const fn (hovered: bool, ctx: ?*anyopaque) void;
pub const PointerMoveCallback = *const fn (x: f32, y: f32, ctx: ?*anyopaque) bool;

pub const NativeGlow = struct {
    x: f32 = 0,
    y: f32 = 0,
    hover_strength: f32 = 0,
    angle: f32 = 0,
    typing_strength: f32 = 0,
};

/// Animated transform of an element, driven by a `Store(Motion)` (see `ui.motionStore`).
/// `x`/`y` move an `absolute` element only when `move` is true.
pub const Motion = struct {
    scale: f32 = 1,
    opacity: f32 = 1,
    x: f32 = 0,
    y: f32 = 0,
    move: bool = false,
};

pub const DragOptions = struct {
    pos: ?style.Pos = null,
    bounds: DragBounds = .parent,
    axis: DragAxis = .both,
    collide: bool = true,
    active: []const style.Style = &.{},
    on_collide: []const style.Style = &.{},
    on_drag: ?DragCallback = null,
    ctx: ?*anyopaque = null,
};

pub const Change = packed struct {
    paint: bool = false,
    text: bool = false,
    layout: bool = false,
    z: bool = false,
    moved: bool = false,

    pub fn any(self: Change) bool {
        return self.paint or self.text or self.layout or self.z or self.moved;
    }

    pub fn merge(self: *Change, other: Change) void {
        self.paint = self.paint or other.paint;
        self.text = self.text or other.text;
        self.layout = self.layout or other.layout;
        self.z = self.z or other.z;
        self.moved = self.moved or other.moved;
    }
};

pub const TextKey = struct {
    box: layout.Rect = .{},
    scale: f32 = 0,
    xf_k: f32 = 1,
    xf_tx: f32 = 0,
    xf_ty: f32 = 0,
    atlas: i32 = 0,
    col: gpu.Color = .{},
    /// Opacity the quads were recorded with (`Renderer.alpha_mul`).
    alpha: f32 = 1,

    pub fn eql(a: TextKey, b: TextKey) bool {
        return a.box.x == b.box.x and a.box.y == b.box.y and a.box.w == b.box.w and a.box.h == b.box.h and
            a.scale == b.scale and a.xf_k == b.xf_k and a.xf_tx == b.xf_tx and a.xf_ty == b.xf_ty and
            a.atlas == b.atlas and a.alpha == b.alpha and a.col.r == b.col.r and a.col.g == b.col.g and a.col.b == b.col.b and a.col.a == b.col.a;
    }
};

pub const TextCache = struct {
    ok: bool = false,
    key: TextKey = .{},
    quads: std.ArrayListUnmanaged(f32) = .{},

    pub fn hit(self: *const TextCache, key: TextKey) bool {
        return self.ok and self.key.eql(key);
    }

    pub fn invalidate(self: *TextCache) void {
        self.ok = false;
    }

    pub fn deinit(self: *TextCache, a: std.mem.Allocator) void {
        self.quads.deinit(a);
    }
};

pub const PaintKey = struct {
    scale: f32 = 0,
    xf_k: f32 = 1,
    xf_tx: f32 = 0,
    xf_ty: f32 = 0,
    atlas: i32 = 0,
    /// Opacity the quads were recorded with (`Renderer.alpha_mul`).
    alpha: f32 = 1,

    pub fn eql(a: PaintKey, b: PaintKey) bool {
        return a.scale == b.scale and a.xf_k == b.xf_k and a.xf_tx == b.xf_tx and a.xf_ty == b.xf_ty and a.atlas == b.atlas and a.alpha == b.alpha;
    }
};

pub const PaintCache = struct {
    ok: bool = false,
    key: PaintKey = .{},
    quads: std.ArrayListUnmanaged(f32) = .{},

    pub fn hit(self: *const PaintCache, key: PaintKey) bool {
        return self.ok and self.key.eql(key);
    }

    pub fn deinit(self: *PaintCache, a: std.mem.Allocator) void {
        self.quads.deinit(a);
    }
};

pub const ElemProf = struct {
    renders: i32 = 0,
    computes: i32 = 0,
    paints: i32 = 0,
    sync_frame: i32 = 0,
    flash_at: i64 = 0,
    flash_kind: u8 = 0,
};

pub const BindingCleanup = struct {
    ptr: *anyopaque,
    destroy: *const fn (*anyopaque, std.mem.Allocator) void,
};

pub const Element = struct {
    a: std.mem.Allocator,
    kind: Kind = .div,
    node: *layout.Node = undefined,
    free_measure_ctx: ?*const fn (?*anyopaque, std.mem.Allocator) void = null,

    parent: ?*Element = null,
    kids: std.ArrayListUnmanaged(*Element) = .{},
    attached: bool = false,

    text: []const u8 = "",
    text_owned: bool = false,
    media_state: ?*media_elem.MediaState = null,
    input_state: ?*text_input.InputState = null,
    has_image_subtree: bool = false,
    bindings: std.ArrayListUnmanaged(BindingCleanup) = .{},
    on_click: ?*const fn (?*anyopaque) void = null,
    click_ctx: ?*anyopaque = null,
    on_hover: ?HoverCallback = null,
    hover_ctx: ?*anyopaque = null,
    on_pointer_move: ?PointerMoveCallback = null,
    pointer_move_ctx: ?*anyopaque = null,
    native_glow: NativeGlow = .{},
    paint_canvas: ?CanvasPaint = null,
    canvas_ctx: ?*anyopaque = null,
    always_animate: bool = false,

    base: std.ArrayListUnmanaged(style.Style) = .{},
    hover: std.ArrayListUnmanaged(style.Style) = .{},
    focus: std.ArrayListUnmanaged(style.Style) = .{},
    focus_within: std.ArrayListUnmanaged(style.Style) = .{},
    active: std.ArrayListUnmanaged(style.Style) = .{},
    collide_styles: std.ArrayListUnmanaged(style.Style) = .{},
    hovered: bool = false,
    focused: bool = false,
    has_focus_within: bool = false,
    pressed: bool = false,
    dragging: bool = false,
    colliding: bool = false,

    is_draggable: bool = false,
    drag_bounds: DragBounds = .parent,
    drag_axis: DragAxis = .both,
    drag_collide: bool = true,
    drag_pos_set: bool = false,
    drag_x: f32 = 0,
    drag_y: f32 = 0,
    on_drag: ?DragCallback = null,
    drag_ctx: ?*anyopaque = null,
    solid_obstacle: bool = false,

    bg_color: color.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
    radius: gpu.Radii = .{},
    border_width: f32 = 0,
    border_color: color.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
    border_left_width: f32 = 0,
    border_left_color: color.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
    shadow: ?style.Shadow = null,
    glass: ?style.Glass = null,
    outline_width: f32 = 0,
    outline_color: color.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
    user_color: ?color.Rgba = null,
    placeholder_color: ?color.Rgba = null,
    scrollbar_color: ?color.Rgba = null,
    font_size_user: f32 = 0,
    font_weight_user: u16 = 0,
    line_height: style.LineHeight = .{},
    scale: f32 = 1,
    /// Opacity of this element and its subtree, 0..1.
    opacity: f32 = 1,
    cursor: gpu.Cursor = .default,
    hidden: bool = false,
    has_z: bool = false,
    z_index: i32 = 0,
    has_z_subtree: bool = false,
    z_dirty: bool = false,
    z_neg: std.ArrayListUnmanaged(*Element) = .{},
    z_pos: std.ArrayListUnmanaged(*Element) = .{},
    used_color: color.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 1 },
    used_size: f32 = 0,
    /// Inherited font weight the text is set in: 400, 700 or 900.
    used_weight: u16 = 400,

    words: std.ArrayListUnmanaged(Word) = .{},
    space_w: f32 = 0,
    min_w: f32 = 0,
    nat_w: f32 = 0,
    prev_nat_w: f32 = 0,
    nat_h: f32 = 0,
    has_break: bool = false,
    single_word: bool = false,
    measured: bool = false,

    text_cache: TextCache = .{},
    paint_cache: PaintCache = .{},

    layout_dirty: bool = false,
    last_rect: layout.Rect = .{},
    vis_bounds: layout.Rect = .{},
    prev_vis_bounds: layout.Rect = .{},

    paint_runs: i32 = 0,
    last_painted_bg: color.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
    last_painted_radius: gpu.Radii = .{},
    last_painted_border_w: f32 = 0,
    last_painted_border_color: color.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
    last_painted_border_left_w: f32 = 0,
    last_painted_border_left_color: color.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
    last_painted_shadow: ?style.Shadow = null,
    last_painted_outline_w: f32 = 0,
    last_painted_outline_color: color.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
    last_painted_box: layout.Rect = .{},
    last_painted_scale: f32 = 1,
    has_painted: bool = false,

    prof: ElemProf = .{},

    pub const Word = struct { s: []const u8, w: f32, para: bool };

    pub fn create(a: std.mem.Allocator, kind: Kind) !*Element {
        const e = try a.create(Element);
        e.* = .{ .a = a, .kind = kind };
        const n = try a.create(layout.Node);
        n.* = .{};
        e.node = n;
        _ = e.restyle(false, false);
        return e;
    }

    pub fn deinit(self: *Element) void {
        for (self.kids.items) |c| {
            c.deinit();
            self.a.destroy(c);
        }
        for (self.bindings.items) |b| b.destroy(b.ptr, self.a);
        self.bindings.deinit(self.a);
        if (self.media_state) |ms| {
            ms.deinit();
            self.a.destroy(ms);
        }
        if (self.input_state) |is| {
            is.deinit();
            self.a.destroy(is);
        }
        if (self.text_owned) self.a.free(self.text);
        for (self.words.items) |wd| self.a.free(wd.s);
        self.words.deinit(self.a);
        self.text_cache.deinit(self.a);
        self.paint_cache.deinit(self.a);
        self.kids.deinit(self.a);
        self.base.deinit(self.a);
        self.hover.deinit(self.a);
        self.focus.deinit(self.a);
        self.focus_within.deinit(self.a);
        self.active.deinit(self.a);
        self.collide_styles.deinit(self.a);
        self.z_neg.deinit(self.a);
        self.z_pos.deinit(self.a);
        if (self.free_measure_ctx) |f| f(self.node.measure_ctx, self.a);
        self.node.children.deinit(self.a);
        self.a.destroy(self.node);
        self.* = undefined;
    }

    pub fn setInitialOwnedText(self: *Element, owned: []u8) void {
        if (self.text_owned) self.a.free(self.text);
        self.text = owned;
        self.text_owned = true;
    }

    pub fn replaceTextSlice(self: *Element, owned: []u8) void {
        if (self.text_owned) self.a.free(self.text);
        self.text = owned;
        self.text_owned = true;
    }

    pub fn attachBindingCleanup(self: *Element, cleanup: BindingCleanup) !void {
        try self.bindings.append(self.a, cleanup);
    }

    pub fn add(self: *Element, c: *Element) void {
        std.debug.assert(!c.attached);
        c.attached = true;
        c.parent = self;
        self.kids.append(self.a, c) catch @panic("ui: oom");
        self.node.addChild(self.a, c.node);
        if (c.has_z or c.has_z_subtree) {
            self.propagateHasZ();
        } else if (self.has_z_subtree) {
            self.markZDirty();
        }
        // A canvas that animates draws something new every frame, so no parent may replay a
        // recorded copy of it; this flag also keeps those parents out of the paint cache.
        if (c.kind == .image or c.kind == .svg or c.kind == .input_text or c.has_image_subtree or
            (c.kind == .canvas and c.always_animate))
        {
            self.propagateHasImage();
        }
    }

    pub fn propagateHasImage(self: *Element) void {
        var cur: ?*Element = self;
        while (cur) |e| : (cur = e.parent) {
            if (e.has_image_subtree) break;
            e.has_image_subtree = true;
        }
    }

    pub fn children(self: *Element, cs: []const *Element) *Element {
        for (cs) |c| self.add(c);
        return self;
    }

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

    /// Attaches a per-frame paint callback to a `.canvas` element. Set
    /// `animate` to keep the run loop redrawing every frame.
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

    // Chainable style methods.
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

    /// Font weight of this text and its children: 400, 700 or 900.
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
    /// Fades the element and everything inside it (0 transparent, 1 opaque).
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
    pub fn placeholder(self: *Element, s: []const u8) *Element {
        if (self.input_state) |is| {
            is.placeholder = s;
            self.invalidatePaint();
        }
        return self;
    }
    pub fn placeholderColorHex(self: *Element, hex: u32) *Element {
        return self.with(.{ .placeholder_color = hexColor(hex) });
    }
    pub fn placeholderColor(self: *Element, c: color.Rgba) *Element {
        return self.with(.{ .placeholder_color = c });
    }
    pub fn multiline(self: *Element, on: bool) *Element {
        if (self.input_state) |is| {
            is.multiline = on;
            self.markLayoutDirty();
            self.invalidatePaint();
        }
        return self;
    }
    pub fn rows(self: *Element, n: u16) *Element {
        if (self.input_state) |is| {
            is.min_rows = @max(1, n);
            self.markLayoutDirty();
            self.invalidatePaint();
        }
        return self;
    }
    pub fn submitOnEnter(self: *Element, on: bool) *Element {
        if (self.input_state) |is| {
            is.submit_on_enter = on;
        }
        return self;
    }
    pub fn value(self: *Element, s: []const u8) *Element {
        if (self.input_state) |is| {
            is.setValue(s);
            self.markLayoutDirty();
            self.invalidatePaint();
        }
        return self;
    }
    pub fn getValue(self: *const Element) []const u8 {
        if (self.input_state) |is| return is.getValue();
        return self.text;
    }
    pub fn setImageSource(self: *Element, source: []const u8) !void {
        const state = self.media_state orelse return error.NotMediaElement;
        const size_changed = try state.setSource(source);
        if (size_changed) self.markLayoutDirty();
        self.invalidatePaint();
    }

    /// Shows `source` as a square thumbnail `side` device pixels wide. A raster image is
    /// decoded straight to that size (centre crop), so no full-size copy stays in memory.
    pub fn setImageThumbnail(self: *Element, source: []const u8, side: u32) !void {
        const state = self.media_state orelse return error.NotMediaElement;
        const size_changed = try state.setThumbnail(source, side);
        if (size_changed) self.markLayoutDirty();
        self.invalidatePaint();
    }

    /// Shows media decoded off the UI thread by `ui.prepareImageThumbnail`, taking over its
    /// memory. Call it on the UI thread, like every other element change.
    pub fn setImagePrepared(self: *Element, prepared: *media_elem.Prepared) !void {
        const state = self.media_state orelse return error.NotMediaElement;
        if (state.adopt(prepared)) self.markLayoutDirty();
        self.invalidatePaint();
    }
    /// Takes over the picture `src` shows, without copying it; `src` is left empty. Both must
    /// be image or SVG elements. Call it on the UI thread, like every other element change.
    pub fn moveImageFrom(self: *Element, src: *Element) !void {
        const state = self.media_state orelse return error.NotMediaElement;
        const from = src.media_state orelse return error.NotMediaElement;
        if (state == from) return;
        if (state.takeFrom(from)) self.markLayoutDirty();
        self.invalidatePaint();
        src.markLayoutDirty();
        src.invalidatePaint();
    }
    pub fn on_change_fn(self: *Element, f: text_input.TextCallback, ctx: ?*anyopaque) *Element {
        if (self.input_state) |is| {
            is.on_change = f;
            is.change_ctx = ctx;
        }
        return self;
    }
    pub fn on_submit_fn(self: *Element, f: text_input.TextCallback, ctx: ?*anyopaque) *Element {
        if (self.input_state) |is| {
            is.on_submit = f;
            is.submit_ctx = ctx;
        }
        return self;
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
    /// Sets CSS z-index and creates a stacking context (Tailwind `z-*`).
    pub fn z(self: *Element, n: i32) *Element {
        return self.with(.{ .z = n });
    }
    /// Resets z-index to auto (Tailwind `z-auto`).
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
    /// Moves an absolute or fixed element without recomputing parent layout.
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

    fn curPaddingTop(self: *Element) f32 {
        return self.pendingEdges().top;
    }
    fn curPaddingRight(self: *Element) f32 {
        return self.pendingEdges().right;
    }
    fn curPaddingBottom(self: *Element) f32 {
        return self.pendingEdges().bottom;
    }
    fn curPaddingLeft(self: *Element) f32 {
        return self.pendingEdges().left;
    }
    fn curMarginTop(self: *Element) f32 {
        return self.pendingMargin().top;
    }
    fn curMarginRight(self: *Element) f32 {
        return self.pendingMargin().right;
    }
    fn curMarginBottom(self: *Element) f32 {
        return self.pendingMargin().bottom;
    }
    fn curMarginLeft(self: *Element) f32 {
        return self.pendingMargin().left;
    }
    fn pendingEdges(self: *Element) layout.Edges {
        var e = layout.Edges{};
        for (self.base.items) |s| {
            if (s == .padding) e = s.padding;
        }
        return e;
    }
    fn pendingMargin(self: *Element) layout.Edges {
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

        const wd = pr.width.resolve(viewW, viewH);
        const ht = pr.height.resolve(viewW, viewH);
        const min_wd = pr.min_width.resolve(viewW, viewH);
        const min_ht = pr.min_height.resolve(viewW, viewH);
        const max_wd = pr.max_width.resolve(viewW, viewH);
        const max_ht = pr.max_height.resolve(viewW, viewH);
        const basis_d = pr.flex_basis.resolve(viewW, viewH);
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

    pub fn isStackingContext(self: *const Element) bool {
        return self.parent == null or self.has_z or self.scale != 1 or self.opacity != 1;
    }

    pub fn propagateHasZ(self: *Element) void {
        var cur: ?*Element = self;
        while (cur) |e| : (cur = e.parent) {
            e.has_z_subtree = true;
            e.z_dirty = true;
        }
    }

    pub fn markZDirty(self: *Element) void {
        var cur: ?*Element = self;
        while (cur) |e| : (cur = e.parent) {
            e.z_dirty = true;
            if (e != self and e.isStackingContext()) break;
        }
    }

    /// Rebuilds the cached negative and non-negative z-index lists for stacking
    /// context `self` only when `z_dirty` is set.
    pub fn syncZLayers(self: *Element) void {
        if (!self.z_dirty) return;
        self.z_dirty = false;
        self.z_neg.clearRetainingCapacity();
        self.z_pos.clearRetainingCapacity();
        if (!self.has_z_subtree) return;
        self.collectZChildren(self);
        if (self.z_neg.items.len > 1) sortZStable(self.z_neg.items);
        if (self.z_pos.items.len > 1) sortZStable(self.z_pos.items);
    }

    fn collectZChildren(root_sc: *Element, parent: *Element) void {
        for (parent.kids.items) |c| {
            if (c.hidden) continue;
            if (c.has_z) {
                if (c.z_index < 0) {
                    root_sc.z_neg.append(root_sc.a, c) catch {};
                } else {
                    root_sc.z_pos.append(root_sc.a, c) catch {};
                }
                continue;
            }
            if (c.scale != 1 or c.opacity != 1) continue;
            if (c.has_z_subtree) root_sc.collectZChildren(c);
        }
    }

    pub fn invalidatePaint(self: *Element) void {
        var cur: ?*Element = self;
        while (cur) |e| : (cur = e.parent) {
            e.paint_cache.ok = false;
        }
    }

    /// True when this subtree contains a canvas that needs a frame every tick.
    pub fn wantsAnimation(self: *const Element) bool {
        if (self.always_animate) return true;
        for (self.kids.items) |c| {
            if (c.wantsAnimation()) return true;
        }
        return false;
    }

    pub fn recordDraw(self: *Element, b: layout.Rect, bg_c: color.Rgba, rad: gpu.Radii, sc: f32, bor_w: f32, bor_c: color.Rgba, left_bor_w: f32, left_bor_c: color.Rgba, out_w: f32, out_c: color.Rgba) void {
        if (!self.has_painted or
            !color.eql(self.last_painted_bg, bg_c) or
            !radiiEql(self.last_painted_radius, rad) or
            self.last_painted_border_w != bor_w or
            !color.eql(self.last_painted_border_color, bor_c) or
            self.last_painted_border_left_w != left_bor_w or
            !color.eql(self.last_painted_border_left_color, left_bor_c) or
            !shadowOptEql(self.last_painted_shadow, self.shadow) or
            self.last_painted_outline_w != out_w or
            !color.eql(self.last_painted_outline_color, out_c) or
            !rectEql(self.last_painted_box, b) or
            self.last_painted_scale != sc)
        {
            self.has_painted = true;
            self.last_painted_bg = bg_c;
            self.last_painted_radius = rad;
            self.last_painted_border_w = bor_w;
            self.last_painted_border_color = bor_c;
            self.last_painted_border_left_w = left_bor_w;
            self.last_painted_border_left_color = left_bor_c;
            self.last_painted_shadow = self.shadow;
            self.last_painted_outline_w = out_w;
            self.last_painted_outline_color = out_c;
            self.last_painted_box = b;
            self.last_painted_scale = sc;
            self.paint_runs += 1;
        }
    }

    pub fn hasDefiniteWidth(self: *const Element) bool {
        if (self.parent == null) return true;
        const st = &self.node.style;
        if (st.width.unit == .px) return true;
        if (st.width.unit == .percent) return self.parent.?.hasDefiniteWidth();
        return self.parent.?.node.style.display == .block and self.parent.?.hasDefiniteWidth();
    }

    pub fn hasDefiniteHeight(self: *const Element) bool {
        if (self.parent == null) return true;
        const st = &self.node.style;
        if (st.height.unit == .px) return true;
        if (st.height.unit == .percent) return self.parent.?.hasDefiniteHeight();
        return false;
    }

    pub fn isRelayoutBoundary(self: *const Element) bool {
        if (self.parent == null) return true;
        if (!self.node.hasLayout()) return false;
        if (!self.hasDefiniteWidth() or !self.hasDefiniteHeight()) return false;
        const pst = &self.parent.?.node.style;
        if (pst.display == .flex) {
            const st = &self.node.style;
            const sz = self.node.getSize();
            if (pst.direction == .row and st.width.unit == .px and sz.w < st.width.v) return false;
            if (pst.direction == .column and st.height.unit == .px and sz.h < st.height.v) return false;
        }
        return true;
    }

    pub fn markLayoutDirty(self: *Element) void {
        self.layout_dirty = true;
        var cur: ?*Element = self;
        while (cur) |e| : (cur = e.parent) {
            e.node.markDirty();
            if (e != self and e.isRelayoutBoundary()) return;
        }
    }

    pub fn relayoutRoot(self: *Element) *Element {
        var cur: *Element = self;
        while (true) {
            if (cur != self and cur.isRelayoutBoundary()) return cur;
            if (cur.parent) |p_el| {
                cur = p_el;
            } else {
                return cur;
            }
        }
    }

    pub fn isFlexTailCandidate(self: *const Element) bool {
        const p_el = self.parent orelse return false;
        if (!p_el.isRelayoutBoundary()) return false;
        const pst = &p_el.node.style;
        if (pst.display != .flex or pst.wrap) return false;
        if (pst.justify != .default and pst.justify != .start) return false;
        return p_el.kids.items.len > 0 and p_el.kids.items[p_el.kids.items.len - 1] == self;
    }

    pub fn flexTailTarget(self: *Element, root: *Element) ?*Element {
        var cur: ?*Element = self;
        while (cur) |e| : (cur = e.parent) {
            if (e == root) break;
            if (e != self and e.isRelayoutBoundary()) return null;
            if (e.isFlexTailCandidate()) return e;
        }
        return null;
    }
};

pub fn bgStyle(hex: u32) style.Style {
    return .{ .bg = hexColor(hex) };
}

pub fn hexColor(hex: u32) color.Rgba {
    const has_alpha = (hex >> 24) != 0;
    return .{
        .r = @as(f32, @floatFromInt((hex >> 16) & 0xFF)) / 255,
        .g = @as(f32, @floatFromInt((hex >> 8) & 0xFF)) / 255,
        .b = @as(f32, @floatFromInt(hex & 0xFF)) / 255,
        .a = if (has_alpha) @as(f32, @floatFromInt((hex >> 24) & 0xFF)) / 255 else 1,
    };
}

pub fn rectEql(a: layout.Rect, b: layout.Rect) bool {
    return a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h;
}
fn radiiEql(a: gpu.Radii, b: gpu.Radii) bool {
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
fn sortZStable(items: []*Element) void {
    var i: usize = 1;
    while (i < items.len) : (i += 1) {
        const key = items[i];
        var j = i;
        while (j > 0 and items[j - 1].z_index > key.z_index) : (j -= 1) {
            items[j] = items[j - 1];
        }
        items[j] = key;
    }
}
fn optColorEql(a: ?color.Rgba, b: ?color.Rgba) bool {
    if (a == null or b == null) return a == null and b == null;
    return color.eql(a.?, b.?);
}
fn shadowOptEql(a: ?style.Shadow, b: ?style.Shadow) bool {
    if (a == null or b == null) return a == null and b == null;
    const x = a.?;
    const y = b.?;
    return x.offset_x == y.offset_x and x.offset_y == y.offset_y and x.blur == y.blur and
        x.spread == y.spread and color.eql(x.color, y.color);
}

// The window's logical size, used by viewport units. run.zig sets them.
pub var viewW: f32 = 800;
pub var viewH: f32 = 600;

pub fn syncViewport(e: *Element) void {
    _ = e.restyle(e.hovered, e.pressed);
    for (e.kids.items) |c| syncViewport(c);
}
