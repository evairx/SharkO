const std = @import("std");
const layout = @import("../layout.zig");
const gpu = @import("../renderer.zig");
const style = @import("style.zig");
const color = @import("color.zig");
const media_elem = @import("media_elem.zig");
const text_input = @import("text_input.zig");
const restyle_impl = @import("element/restyle.zig");
const zorder = @import("element/zorder.zig");
const layout_dirty_impl = @import("element/layout_dirty.zig");
const style_api = @import("element/style_api.zig");
const content_api = @import("element/content_api.zig");
const events_api = @import("element/events_api.zig");
const types = @import("element/types.zig");

pub const Kind = enum { div, text, button, image, svg, input_text, canvas };

pub const CanvasPaint = *const fn (rr: *@import("../renderer.zig").Renderer, x: f32, y: f32, w: f32, h: f32, scale: f32, ctx: ?*anyopaque) void;
pub const CanvasTextPaint = *const fn (rr: *@import("../renderer.zig").Renderer, ts: *@import("text.zig").Typesetter, x: f32, y: f32, w: f32, h: f32, scale: f32, ctx: ?*anyopaque) void;
pub const TextPointerKind = enum { down, drag, up };
pub const TextSink = struct {
    on_input: *const fn (ev: @import("../window.zig").InputEvent, ctx: ?*anyopaque) void,
    on_pointer: *const fn (kind: TextPointerKind, x: f32, y: f32, shift: bool, clicks: u8, ctx: ?*anyopaque) void,
    on_wheel: *const fn (notches: f32, ctx: ?*anyopaque) void,
    on_focus: *const fn (focused: bool, ctx: ?*anyopaque) void,
    ctx: ?*anyopaque = null,
};

pub const DragBounds = enum { parent, none };
pub const DragAxis = enum { both, x, y };
pub const DragCallback = *const fn (x: f32, y: f32, colliding: bool, ctx: ?*anyopaque) void;
pub const HoverCallback = *const fn (hovered: bool, ctx: ?*anyopaque) void;
pub const PointerMoveCallback = *const fn (x: f32, y: f32, ctx: ?*anyopaque) bool;
pub const CursorAt = *const fn (f32, f32, ?*anyopaque) gpu.Cursor;
pub const WheelCallback = *const fn (delta: f32, ctx: ?*anyopaque) void;

pub const NativeGlow = types.NativeGlow;
pub const Motion = types.Motion;
pub const DragOptions = types.DragOptions;
pub const Change = types.Change;
pub const TextKey = types.TextKey;
pub const TextCache = types.TextCache;
pub const PaintKey = types.PaintKey;
pub const PaintCache = types.PaintCache;
pub const ElemProf = types.ElemProf;
pub const BindingCleanup = types.BindingCleanup;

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
    on_wheel: ?WheelCallback = null,
    wheel_ctx: ?*anyopaque = null,
    native_glow: NativeGlow = .{},
    paint_canvas: ?CanvasPaint = null,
    paint_canvas_text: ?CanvasTextPaint = null,
    text_sink: ?TextSink = null,
    keep_focus: bool = false,
    /// A click inside this element that lands on no text field gives the
    /// keyboard to this target, so shortcuts work right after a button press.
    focus_to: ?*Element = null,
    /// The element's own box takes no clicks; its children still do. For a
    /// full-width overlay row whose empty middle must let clicks through.
    pass_through: bool = false,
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
    opacity: f32 = 1,
    cursor: gpu.Cursor = .default,
    /// Asked for the cursor at a point (local, logical px) when `cursor` is
    /// not set: lets a painted canvas show the hand over its painted buttons.
    cursor_at: ?CursorAt = null,
    cursor_at_ctx: ?*anyopaque = null,
    hidden: bool = false,
    has_z: bool = false,
    z_index: i32 = 0,
    has_z_subtree: bool = false,
    z_dirty: bool = false,
    z_neg: std.ArrayListUnmanaged(*Element) = .{},
    z_pos: std.ArrayListUnmanaged(*Element) = .{},
    used_color: color.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 1 },
    used_size: f32 = 0,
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

    pub const on_click_fn = events_api.on_click_fn;
    pub const on_hover_fn = events_api.on_hover_fn;
    pub const on_pointer_move_fn = events_api.on_pointer_move_fn;
    pub const on_wheel_fn = events_api.on_wheel_fn;
    pub const cursorAt = events_api.cursorAt;
    pub const paintCanvas = events_api.paintCanvas;
    pub const paintCanvasText = events_api.paintCanvasText;
    pub const textSink = events_api.textSink;
    pub const keepFocus = events_api.keepFocus;
    pub const focusTo = events_api.focusTo;
    pub const passThrough = events_api.passThrough;
    pub const setNativeGlow = events_api.setNativeGlow;
    pub const hover_of = events_api.hover_of;
    pub const focus_of = events_api.focus_of;
    pub const focus_within_of = events_api.focus_within_of;
    pub const active_of = events_api.active_of;
    pub const solid = events_api.solid;
    pub const draggable = events_api.draggable;
    pub const moveTo = events_api.moveTo;

    pub const with = style_api.with;
    pub const setBaseStyle = style_api.setBaseStyle;
    pub const clearBaseStyle = style_api.clearBaseStyle;
    pub const bg = style_api.bg;
    pub const bgColor = style_api.bgColor;
    pub const colorHex = style_api.colorHex;
    pub const colorOf = style_api.colorOf;
    pub const fontSize = style_api.fontSize;
    pub const fontWeight = style_api.fontWeight;
    pub const lineHeightMul = style_api.lineHeightMul;
    pub const lineHeightPx = style_api.lineHeightPx;
    pub const scrollbarColorHex = style_api.scrollbarColorHex;
    pub const scaleBy = style_api.scaleBy;
    pub const opacityBy = style_api.opacityBy;
    pub const padding = style_api.padding;
    pub const p4 = style_api.p4;
    pub const p2 = style_api.p2;
    pub const px = style_api.px;
    pub const py = style_api.py;
    pub const p = style_api.p;
    pub const margin = style_api.margin;
    pub const mt = style_api.mt;
    pub const mb = style_api.mb;
    pub const gap = style_api.gap;
    pub const flex = style_api.flex;
    pub const flexCol = style_api.flexCol;
    pub const flex1 = style_api.flex1;
    pub const flexGrow = style_api.flexGrow;
    pub const flexShrink = style_api.flexShrink;
    pub const flexBasis = style_api.flexBasis;
    pub const minW = style_api.minW;
    pub const minH = style_api.minH;
    pub const maxW = style_api.maxW;
    pub const maxH = style_api.maxH;
    pub const aspectRatio = style_api.aspectRatio;
    pub const justifyCenter = style_api.justifyCenter;
    pub const itemsCenter = style_api.itemsCenter;
    pub const itemsStart = style_api.itemsStart;
    pub const w = style_api.w;
    pub const h = style_api.h;
    pub const wFull = style_api.wFull;
    pub const hFull = style_api.hFull;
    pub const hScreen = style_api.hScreen;
    pub const cursorPointer = style_api.cursorPointer;
    pub const cursorGrab = style_api.cursorGrab;
    pub const cursorGrabbing = style_api.cursorGrabbing;
    pub const cursorIbeam = style_api.cursorIbeam;
    pub const cursorArrow = style_api.cursorArrow;
    pub const pos = style_api.pos;
    pub const static = style_api.static;
    pub const relative = style_api.relative;
    pub const absolute = style_api.absolute;
    pub const fixed = style_api.fixed;
    pub const sticky = style_api.sticky;
    pub const top = style_api.top;
    pub const right = style_api.right;
    pub const bottom = style_api.bottom;
    pub const left = style_api.left;
    pub const inset = style_api.inset;
    pub const insetX = style_api.insetX;
    pub const insetY = style_api.insetY;
    pub const z = style_api.z;
    pub const zAuto = style_api.zAuto;
    pub const border = style_api.border;
    pub const borderColor = style_api.borderColor;
    pub const borderLeft = style_api.borderLeft;
    pub const outline = style_api.outline;
    pub const rounded = style_api.rounded;
    pub const roundedMd = style_api.roundedMd;
    pub const display = style_api.display;
    pub const hiddenOf = style_api.hiddenOf;

    pub const placeholder = content_api.placeholder;
    pub const placeholderColorHex = content_api.placeholderColorHex;
    pub const placeholderColor = content_api.placeholderColor;
    pub const multiline = content_api.multiline;
    pub const rows = content_api.rows;
    pub const submitOnEnter = content_api.submitOnEnter;
    pub const value = content_api.value;
    pub const getValue = content_api.getValue;
    pub const atoms = content_api.atoms;
    pub const insertText = content_api.insertText;
    pub const caretOffset = content_api.caretOffset;
    pub const setImageSource = content_api.setImageSource;
    pub const setImageThumbnail = content_api.setImageThumbnail;
    pub const setImagePrepared = content_api.setImagePrepared;
    pub const moveImageFrom = content_api.moveImageFrom;
    pub const on_change_fn = content_api.on_change_fn;
    pub const on_submit_fn = content_api.on_submit_fn;
    pub const on_paste_fn = content_api.on_paste_fn;

    pub const curPaddingTop = restyle_impl.curPaddingTop;
    pub const curPaddingRight = restyle_impl.curPaddingRight;
    pub const curPaddingBottom = restyle_impl.curPaddingBottom;
    pub const curPaddingLeft = restyle_impl.curPaddingLeft;
    pub const curMarginTop = restyle_impl.curMarginTop;
    pub const curMarginRight = restyle_impl.curMarginRight;
    pub const curMarginBottom = restyle_impl.curMarginBottom;
    pub const curMarginLeft = restyle_impl.curMarginLeft;
    pub const pendingEdges = restyle_impl.pendingEdges;
    pub const pendingMargin = restyle_impl.pendingMargin;
    pub const computedProps = restyle_impl.computedProps;
    pub const restyle = restyle_impl.restyle;

    pub const isStackingContext = zorder.isStackingContext;
    pub const propagateHasZ = zorder.propagateHasZ;
    pub const markZDirty = zorder.markZDirty;
    pub const syncZLayers = zorder.syncZLayers;
    pub const collectZChildren = zorder.collectZChildren;

    pub fn invalidatePaint(self: *Element) void {
        var cur: ?*Element = self;
        while (cur) |e| : (cur = e.parent) {
            e.paint_cache.ok = false;
        }
    }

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

    pub const hasDefiniteWidth = layout_dirty_impl.hasDefiniteWidth;
    pub const hasDefiniteHeight = layout_dirty_impl.hasDefiniteHeight;
    pub const isRelayoutBoundary = layout_dirty_impl.isRelayoutBoundary;
    pub const markLayoutDirty = layout_dirty_impl.markLayoutDirty;
    pub const relayoutRoot = layout_dirty_impl.relayoutRoot;
    pub const isFlexTailCandidate = layout_dirty_impl.isFlexTailCandidate;
    pub const flexTailTarget = layout_dirty_impl.flexTailTarget;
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

const radiiEql = restyle_impl.radiiEql;
const shadowOptEql = restyle_impl.shadowOptEql;

pub var viewW: f32 = 800;
pub var viewH: f32 = 600;

pub fn syncViewport(e: *Element) void {
    _ = e.restyle(e.hovered, e.pressed);
    for (e.kids.items) |c| syncViewport(c);
}
