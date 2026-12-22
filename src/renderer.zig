const std = @import("std");
const shapes = @import("renderer/shapes.zig");
const effects = @import("renderer/effects.zig");
const images = @import("renderer/images.zig");

pub const Color = struct { r: f32 = 0, g: f32 = 0, b: f32 = 0, a: f32 = 0 };

pub const window_background = Color{ .r = 3.0 / 255.0, .g = 21.0 / 255.0, .b = 40.0 / 255.0, .a = 1 };

pub const AtlasRegion = struct { x: i32 = 0, y: i32 = 0, w: i32 = 0, h: i32 = 0 };

pub const ClipRect = struct { x0: i32, y0: i32, x1: i32, y1: i32 };

pub const Radii = struct { tl: f32 = 0, tr: f32 = 0, br: f32 = 0, bl: f32 = 0 };

pub const atlas_size = 2048;

pub const floats_per_quad = 32;

pub const mode_rect: f32 = 0;
pub const mode_glyph: f32 = 1;
pub const mode_image: f32 = 2;
pub const mode_radial: f32 = 3;
pub const mode_edge: f32 = 4;
pub const mode_ring: f32 = 5;
pub const mode_linear_gradient: f32 = 6;
pub const mode_radial_gradient: f32 = 7;
pub const mode_circle: f32 = 8;
pub const mode_image_rotated: f32 = 9;
pub const mode_ellipse: f32 = 10;
pub const mode_ocean: f32 = 11;
pub const mode_wake: f32 = 12;
pub const mode_glass: f32 = 13;
pub const mode_shadow: f32 = 14;
pub const mode_water_letter: f32 = 15;
pub const mode_swipe: f32 = 16;
pub const mode_segment: f32 = 17;
pub const mode_rhombus: f32 = 18;
pub const mode_ellipse_ring: f32 = 19;
/// A rounded box with a border, turned by xform (cos, sin).
pub const mode_rect_rotated: f32 = 20;

pub const OceanParams = struct {
    time: f32 = 0,
    pull: f32 = 0,
    pan: f32 = 0,
    still: f32 = 0,
    wave_img: ?*Image = null,
};

pub const OpKind = enum { draw, upload, clear_atlas, image, mesh, backdrop };

pub const max_mesh_bones = 32;

pub const MeshVertex = extern struct {
    pos: [3]f32,
    joints: u32,
    nrm: [3]f32,
    weights: u32,
    uv: [2]f32,
};

pub const MeshPrimitive = struct {
    index_start: u32 = 0,
    index_count: u32 = 0,
    material: u32 = 0,
};

pub const MeshMaterial = struct {
    base_color: [4]f32 = .{ 1, 1, 1, 1 },
    emissive: [4]f32 = .{ 0, 0, 0, 1 },
    roughness: f32 = 0.45,
    clearcoat: f32 = 0.0,
    tex_w: i32 = 0,
    tex_h: i32 = 0,
    tex_bgra: []const u8 = &.{},
};

pub const MeshData = struct {
    id: u64 = 0,
    vertices: []const MeshVertex = &.{},
    indices: []const u32 = &.{},
    primitives: []const MeshPrimitive = &.{},
    materials: []const MeshMaterial = &.{},
};

pub const MeshDraw = struct {
    mesh: *const MeshData,
    model_mat: [16]f32,
    view_proj: [16]f32,
    cam_pos: [3]f32 = .{ 0, 0, 12 },
    light_dir: [3]f32 = .{ -0.35, 0.85, 0.40 },
    fog_rgb: [3]f32 = .{ 0.024, 0.145, 0.255 },
    fog_amount: f32 = 0.0,
    alpha: f32 = 1.0,
    time: f32 = 0.0,
    viewport_x: f32 = 0,
    viewport_y: f32 = 0,
    viewport_w: f32 = 0,
    viewport_h: f32 = 0,
    bone_offset: u32 = 0,
    bone_count: u32 = 0,
    clear_depth: bool = false,
    uploaded_flag: ?*bool = null,
};

pub const Op = struct {
    kind: OpKind,
    a: u32 = 0,
    b: u32 = 0,
    x: u32 = 0,
    y: u32 = 0,
    w: u32 = 0,
    h: u32 = 0,
    off: u32 = 0,
};

const Shelf = struct { y: i32, h: i32, x: i32 };

pub const Image = struct {
    id: u64 = 0,
    w: i32 = 0,
    h: i32 = 0,
    bgra: []const u8 = &.{},
    uploaded: bool = false,
};

pub const WindowState = struct {
    size_move: bool = false,
    win_x: i32 = 0,
    win_y: i32 = 0,
    moves: i32 = 0,
    resizes: i32 = 0,
};

pub const Mouse = struct {
    x: f32 = 0,
    y: f32 = 0,
    inside: bool = false,
    down: bool = false,
    shift: bool = false,
    wheel: f32 = 0,
};

/// `default` means "not set": a clickable element then gets the hand on hover.
/// `arrow` forces the plain arrow, for clickable areas that are not buttons.
pub const Cursor = enum(u8) { default, pointer, grab, grabbing, ibeam, arrow, ns_resize, ew_resize, nwse_resize, nesw_resize, crosshair, rotate_nw, rotate_ne, rotate_se, rotate_sw };

pub const Info = struct {
    api: []const u8 = "CPU (GDI)",
    device_api: []const u8 = "",
    device: []const u8 = "CPU (no GPU)",
    driver: []const u8 = "",
};

pub const FrameStats = struct {
    start_ns: i64 = 0,
    quads: i32 = 0,
    uploads: i32 = 0,
    damaged_px: i32 = 0,
    swapchain_ns: i64 = 0,
    submit_ns: i64 = 0,
    wait_ns: i64 = 0,
    surfaces: i32 = 0,
    size_move: bool = false,
};

pub const Renderer = struct {
    a: std.mem.Allocator,

    w: i32 = 0,
    h: i32 = 0,
    scale: f32 = 1,
    alpha_mul: f32 = 1,

    clear: Color = .{ .a = 1 },

    verts: std.ArrayListUnmanaged(f32) = .{},
    draw_start: usize = 0,
    ops: std.ArrayListUnmanaged(Op) = .{},
    stage: std.ArrayListUnmanaged(u8) = .{},
    imgs: std.ArrayListUnmanaged(*Image) = .{},
    freed: std.ArrayListUnmanaged(*Image) = .{},
    meshes: std.ArrayListUnmanaged(MeshDraw) = .{},
    bone_mats: std.ArrayListUnmanaged([16]f32) = .{},
    gpu_active: bool = false,
    backend_settled: bool = false,
    first_present_ns: i64 = 0,
    gpu_since_ns: i64 = 0,

    shelves: std.ArrayListUnmanaged(Shelf) = .{},
    next_y: i32 = 0,
    gen: i32 = 0,

    partial: bool = false,
    partial_clips: std.ArrayListUnmanaged(ClipRect) = .{},
    force_full_frame: bool = false,

    damaged_px: i32 = 0,
    want_redraw: bool = false,
    win: WindowState = .{},
    mouse: Mouse = .{},
    cursor: Cursor = .default,
    on_cursor: ?*const fn (Cursor, ?*anyopaque) void = null,
    cursor_ctx: ?*anyopaque = null,

    frame_start: i64 = 0,
    wait_ns: i64 = 0,
    stats: FrameStats = .{},
    be_info: Info = .{},
    vsync_on: bool = true,
    on_wake: ?*const fn (?*anyopaque) void = null,
    wake_ctx: ?*anyopaque = null,
    can_partial_fn: ?*const fn (?*anyopaque) bool = null,
    can_partial_ctx: ?*anyopaque = null,

    pub fn init(a: std.mem.Allocator) Renderer {
        return .{ .a = a };
    }

    pub fn deinit(self: *Renderer) void {
        self.verts.deinit(self.a);
        self.ops.deinit(self.a);
        self.stage.deinit(self.a);
        self.imgs.deinit(self.a);
        self.freed.deinit(self.a);
        self.meshes.deinit(self.a);
        self.bone_mats.deinit(self.a);
        self.shelves.deinit(self.a);
        self.partial_clips.deinit(self.a);
    }

    pub fn begin(self: *Renderer, w: i32, h: i32, scale: f32) void {
        self.w = w;
        self.h = h;
        self.scale = scale;
        self.alpha_mul = 1;
        self.clear = .{ .a = 1 };
        self.verts.clearRetainingCapacity();
        self.draw_start = 0;
        self.ops.clearRetainingCapacity();
        if (self.stage.capacity > 1 << 20) self.stage.clearAndFree(self.a) else self.stage.clearRetainingCapacity();
        self.imgs.clearRetainingCapacity();
        self.meshes.clearRetainingCapacity();
        self.bone_mats.clearRetainingCapacity();
        self.want_redraw = false;
        self.partial = false;
        self.partial_clips.clearRetainingCapacity();
        self.damaged_px = 0;
    }

    pub fn deinitAtlasState(self: *Renderer) void {
        self.shelves.clearRetainingCapacity();
        self.next_y = 0;
    }

    pub fn getSize(self: *const Renderer) struct { w: i32, h: i32 } {
        return .{ .w = self.w, .h = self.h };
    }

    pub fn setCursor(self: *Renderer, cur: Cursor) void {
        if (cur == self.cursor) return;
        self.cursor = cur;
        if (self.on_cursor) |f| f(cur, self.cursor_ctx);
    }

    pub fn setCursorPointer(self: *Renderer, on: bool) void {
        self.setCursor(if (on) .pointer else .default);
    }

    pub fn getMouse(self: *const Renderer) Mouse {
        return self.mouse;
    }

    pub fn redraw(self: *Renderer) void {
        self.want_redraw = true;
    }

    pub fn requestFullFrame(self: *Renderer) void {
        self.force_full_frame = true;
    }

    pub fn takeFullFrameRequest(self: *Renderer) bool {
        const requested = self.force_full_frame;
        self.force_full_frame = false;
        return requested;
    }

    pub fn wake(self: *Renderer) void {
        if (self.on_wake) |f| f(self.wake_ctx);
    }

    pub fn frameStart(self: *const Renderer) i64 {
        return self.frame_start;
    }

    pub fn getStats(self: *const Renderer) FrameStats {
        return self.stats;
    }

    pub fn getInfo(self: *const Renderer) Info {
        return self.be_info;
    }

    pub fn isVSync(self: *const Renderer) bool {
        return self.vsync_on;
    }

    pub fn canPartial(self: *const Renderer) bool {
        if (self.can_partial_fn) |f| return f(self.can_partial_ctx);
        return false;
    }

    pub fn getCounts(self: *const Renderer) struct { quads: i32, uploads: i32 } {
        var ups: i32 = 0;
        for (self.ops.items) |o| {
            if (o.kind == .upload) ups += 1;
        }
        return .{ .quads = @intCast(self.verts.items.len / floats_per_quad), .uploads = ups };
    }

    pub fn setPartial(self: *Renderer, clips: []const ClipRect) void {
        self.partial = true;
        self.partial_clips.clearRetainingCapacity();
        self.partial_clips.appendSlice(self.a, clips) catch {};
    }

    pub fn freeImage(self: *Renderer, img: *Image) void {
        img.uploaded = false;
        if (!self.gpu_active) {
            self.freed.clearRetainingCapacity();
            return;
        }
        self.freed.append(self.a, img) catch {};
    }

    pub fn clearColor(self: *Renderer, c: Color) void {
        self.dropDraws();
        self.clear = c;
    }

    pub fn dropDraws(self: *Renderer) void {
        self.verts.clearRetainingCapacity();
        self.draw_start = 0;
        self.imgs.clearRetainingCapacity();
        self.meshes.clearRetainingCapacity();
        self.bone_mats.clearRetainingCapacity();
        var kept: usize = 0;
        for (self.ops.items) |o| {
            if (o.kind != .draw and o.kind != .image and o.kind != .mesh and o.kind != .backdrop) {
                self.ops.items[kept] = o;
                kept += 1;
            }
        }
        self.ops.shrinkRetainingCapacity(kept);
    }

    pub fn flush(self: *Renderer) void {
        const n = self.verts.items.len / floats_per_quad;
        if (n > self.draw_start) {
            self.ops.append(self.a, .{
                .kind = .draw,
                .a = @intCast(self.draw_start),
                .b = @intCast(n - self.draw_start),
            }) catch {};
            self.draw_start = n;
        }
    }

    pub const quad = shapes.quad;
    pub const quadEx = shapes.quadEx;
    pub const clampRadii = shapes.clampRadii;
    pub const rect = shapes.rect;
    pub const rectRounded = shapes.rectRounded;
    pub const boxShadow = shapes.boxShadow;
    pub const waterLetterPulse = shapes.waterLetterPulse;
    pub const glassCard = shapes.glassCard;
    pub const glassCardEx = shapes.glassCardEx;
    pub const frostedSlime = shapes.frostedSlime;
    pub const radialGlow = shapes.radialGlow;
    pub const edgeGlow = shapes.edgeGlow;
    pub const linearGradient = shapes.linearGradient;
    pub const radialGradient = shapes.radialGradient;
    pub const radialGradientEx = shapes.radialGradientEx;
    pub const ellipse = shapes.ellipse;

    pub fn quads(self: *const Renderer) usize {
        return self.verts.items.len / floats_per_quad;
    }

    pub fn mark(self: *const Renderer) usize {
        return self.verts.items.len;
    }

    pub fn since(self: *Renderer, m: usize, dst: *std.ArrayListUnmanaged(f32)) void {
        dst.clearRetainingCapacity();
        dst.appendSlice(self.a, self.verts.items[m..]) catch {};
    }

    pub fn replay(self: *Renderer, quads_slice: []const f32) void {
        self.verts.appendSlice(self.a, quads_slice) catch {};
    }

    pub const oceanBackdrop = effects.oceanBackdrop;
    pub const transitionWave = effects.transitionWave;
    pub const panSwipe = effects.panSwipe;
    pub const panSwipeLight = effects.panSwipeLight;
    pub const swipeQuad = effects.swipeQuad;
    pub const drawMesh = effects.drawMesh;
    pub const circleRing = effects.circleRing;

    pub const drawImageRotated = images.drawImageRotated;
    pub const drawImageRotatedAlpha = images.drawImageRotatedAlpha;
    pub const upload = images.upload;
    pub const pack = images.pack;
    pub const atlasGeneration = images.atlasGeneration;
    pub const glyph = images.glyph;
    pub const glyphClipped = images.glyphClipped;
    pub const drawImage = images.drawImage;
    pub const drawImageRounded = images.drawImageRounded;
    pub const drawImageClippedAlpha = images.drawImageClippedAlpha;
    pub const drawImageClipped = images.drawImageClipped;
    pub const drawImageRotatedClipped = images.drawImageRotatedClipped;
    pub const resetAtlas = images.resetAtlas;
};

test "full-frame request survives begin and is consumed once" {
    var renderer = Renderer.init(std.testing.allocator);
    defer renderer.deinit();

    renderer.requestFullFrame();
    renderer.begin(64, 64, 1);
    try std.testing.expect(renderer.takeFullFrameRequest());
    try std.testing.expect(!renderer.takeFullFrameRequest());
}
