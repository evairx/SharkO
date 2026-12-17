const std = @import("std");
const layout = @import("../../layout.zig");
const gpu = @import("../../renderer.zig");
const style = @import("../style.zig");
const element = @import("../element.zig");
const DragBounds = element.DragBounds;
const DragAxis = element.DragAxis;
const DragCallback = element.DragCallback;

pub const NativeGlow = struct {
    x: f32 = 0,
    y: f32 = 0,
    hover_strength: f32 = 0,
    angle: f32 = 0,
    typing_strength: f32 = 0,
};

pub const Motion = struct {
    scale: f32 = 1,
    opacity: f32 = 1,
    x: f32 = 0,
    y: f32 = 0,
    move: bool = false,
    /// When set, the element's background follows this color (animated colors).
    bg: ?@import("../color.zig").Rgba = null,
    /// When set, the element's text and `currentColor` follow this color.
    color: ?@import("../color.zig").Rgba = null,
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
