//! Frame recording: quads, atlas uploads and ops.
//!
//! paint queues work here; a backend executes it afterwards. This mirrors
//! CPU and Direct3D 11 backends execute the same recorded frame description.
const std = @import("std");

pub const Color = struct { r: f32 = 0, g: f32 = 0, b: f32 = 0, a: f32 = 0 };

pub const AtlasRegion = struct { x: i32 = 0, y: i32 = 0, w: i32 = 0, h: i32 = 0 };

pub const ClipRect = struct { x0: i32, y0: i32, x1: i32, y1: i32 };

pub const Radii = struct { tl: f32 = 0, tr: f32 = 0, br: f32 = 0, bl: f32 = 0 };

pub const atlas_size = 2048;

/// Floats per quad (32 = 128 bytes):
///   [0..3]   rect   (x0, y0, x1, y1)  screen-space AABB
///   [4..7]   prect  (px0, py0, px1, py1)
///   [8..11]  size   (hw, hh, borderWidth, mode)
///   [12..15] radii  (tl, tr, br, bl)
///   [16..19] fill   (premultiplied rgba)
///   [20..23] border (premultiplied rgba)
///   [24..27] xform  (cos, sin, 0, 0)  rotation around the shape center
///   [28..31] extra  mode payload (gradient axis or radial center/radii)
pub const floats_per_quad = 32;

/// Quad modes understood by both backends.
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

/// Interactive water-refraction inputs for the GPU ocean shader (`mode_ocean`).
pub const OceanParams = struct {
    time: f32 = 0,
    /// Distance in scene units the camera still is behind its resting point. The surface, light
    /// shafts and seafloor of `mode_ocean` are anchored to the water, so they stream past as it shrinks.
    pull: f32 = 0,
    /// How far the camera has moved to the right of its starting place, in scene units. The
    /// water is anchored the same way, so it slides past while the camera pans.
    pan: f32 = 0,
    /// Share of the still water of the CPU stand-in in the GPU picture, 0 to 1. The first GPU
    /// frames start from it and fade into the live water, so the switch from CPU does not jump.
    still: f32 = 0,
    wave_img: ?*Image = null,
};

/// `backdrop` draws one quad that samples the frame painted so far (`mode_glass`, `mode_swipe`).
pub const OpKind = enum { draw, upload, clear_atlas, image, mesh, backdrop };

pub const max_mesh_bones = 32;

/// Compact GPU vertex layout matching `MeshVertex` in `shaders/dx11/d3d11.hlsl`.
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

/// Immutable GPU-uploadable mesh asset (rebased indices, merged by material).
pub const MeshData = struct {
    id: u64 = 0,
    vertices: []const MeshVertex = &.{},
    indices: []const u32 = &.{},
    primitives: []const MeshPrimitive = &.{},
    materials: []const MeshMaterial = &.{},
};

/// Recorded 3D skinned-mesh draw executed directly on the GPU backend.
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

/// Image is a premultiplied BGRA8 bitmap (top-down).
pub const Image = struct {
    id: u64 = 0,
    w: i32 = 0,
    h: i32 = 0,
    bgra: []const u8 = &.{},
};

/// WindowState is the window geometry and modal drag state at frame start.
pub const WindowState = struct {
    size_move: bool = false,
    win_x: i32 = 0,
    win_y: i32 = 0,
    moves: i32 = 0,
    resizes: i32 = 0,
};

/// Pointer state over the client area, in device pixels.
pub const Mouse = struct {
    x: f32 = 0,
    y: f32 = 0,
    inside: bool = false,
    down: bool = false,
    shift: bool = false,
    wheel: f32 = 0,
};

pub const Cursor = enum(u8) { default, pointer, grab, grabbing, ibeam };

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
    /// Opacity applied to every quad recorded now: the product of the opacities of the
    /// elements being painted. Reset to 1 each frame.
    alpha_mul: f32 = 1,

    clear: Color = .{ .a = 1 },

    verts: std.ArrayListUnmanaged(f32) = .{},
    draw_start: usize = 0,
    ops: std.ArrayListUnmanaged(Op) = .{},
    stage: std.ArrayListUnmanaged(u8) = .{},
    imgs: std.ArrayListUnmanaged(*Image) = .{},
    meshes: std.ArrayListUnmanaged(MeshDraw) = .{},
    bone_mats: std.ArrayListUnmanaged([16]f32) = .{},
    gpu_active: bool = false,
    /// True once the window has settled on its final backend: DX11 is presenting, or DX11
    /// failed and the CPU path stays. Scenes use it to end a CPU-only loading screen.
    backend_settled: bool = false,
    /// When the window presented its first frame, on the `clockNow` clock; 0 until then.
    first_present_ns: i64 = 0,
    /// When the window switched from the CPU path to Direct3D 11, on the `clockNow` clock; 0 if it has not.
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
    on_toggle_vsync: ?*const fn (?*anyopaque) bool = null,
    toggle_vsync_ctx: ?*anyopaque = null,

    pub fn init(a: std.mem.Allocator) Renderer {
        return .{ .a = a };
    }

    pub fn deinit(self: *Renderer) void {
        self.verts.deinit(self.a);
        self.ops.deinit(self.a);
        self.stage.deinit(self.a);
        self.imgs.deinit(self.a);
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
        self.stage.clearRetainingCapacity();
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

    pub fn toggleVSync(self: *Renderer) void {
        if (self.on_toggle_vsync) |f| {
            self.vsync_on = f(self.toggle_vsync_ctx);
        }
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

    pub fn clearColor(self: *Renderer, c: Color) void {
        self.dropDraws();
        self.clear = c;
    }

    fn dropDraws(self: *Renderer) void {
        self.verts.clearRetainingCapacity();
        self.draw_start = 0;
        self.imgs.clearRetainingCapacity();
        self.meshes.clearRetainingCapacity();
        self.bone_mats.clearRetainingCapacity();
        // Keep atlas uploads and clears.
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

    fn quad(self: *Renderer, x0: f32, y0: f32, x1: f32, y1: f32, px0: f32, py0: f32, px1: f32, py1: f32, size: [4]f32, radii: [4]f32, fill: Color, border: Color) void {
        self.quadEx(x0, y0, x1, y1, px0, py0, px1, py1, size, radii, fill, border, .{ 1, 0, 0, 0 }, .{ 0, 0, 0, 0 });
    }

    fn quadEx(
        self: *Renderer,
        x0: f32,
        y0: f32,
        x1: f32,
        y1: f32,
        px0: f32,
        py0: f32,
        px1: f32,
        py1: f32,
        size: [4]f32,
        radii: [4]f32,
        fill_in: Color,
        border_in: Color,
        xform: [4]f32,
        extra: [4]f32,
    ) void {
        var fill = fill_in;
        var border = border_in;
        if (self.alpha_mul != 1) {
            // Premultiplied colors fade by scaling every channel. Only rects and gradients
            // carry a color in `border`: images keep their id there (and fade by `fill.a`),
            // the radial, edge and ring lights keep their centre and strength.
            const k = self.alpha_mul;
            fill = .{ .r = fill.r * k, .g = fill.g * k, .b = fill.b * k, .a = fill.a * k };
            const mode = size[3];
            if (mode == mode_rect or mode == mode_linear_gradient or mode == mode_radial_gradient) {
                border = .{ .r = border.r * k, .g = border.g * k, .b = border.b * k, .a = border.a * k };
            }
        }
        self.verts.appendSlice(self.a, &.{
            x0,       y0,       x1,       y1,
            px0,      py0,      px1,      py1,
            size[0],  size[1],  size[2],  size[3],
            radii[0], radii[1], radii[2], radii[3],
            fill.r,   fill.g,   fill.b,   fill.a,
            border.r, border.g, border.b, border.a,
            xform[0], xform[1], xform[2], xform[3],
            extra[0], extra[1], extra[2], extra[3],
        }) catch {};
    }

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

    fn clampRadii(r: Radii, hw: f32, hh: f32) [4]f32 {
        const lim = @min(hw, hh);
        return .{
            @min(@max(r.tl, 0), lim),
            @min(@max(r.tr, 0), lim),
            @min(@max(r.br, 0), lim),
            @min(@max(r.bl, 0), lim),
        };
    }

    pub fn rect(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radius: f32, border_width: f32, fill: Color, border: Color) void {
        self.rectRounded(x, y, w, h, .{ .tl = radius, .tr = radius, .br = radius, .bl = radius }, border_width, fill, border);
    }

    pub fn rectRounded(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, border_width: f32, fill: Color, border: Color) void {
        if (!(w > 0 and h > 0)) return;
        const hw = w / 2;
        const hh = h / 2;
        const cr = clampRadii(radii, hw, hh);
        const bw = @min(@max(border_width, 0), @min(hw, hh));
        const pad: f32 = 1;
        self.quad(x - pad, y - pad, x + w + pad, y + h + pad, -hw - pad, -hh - pad, hw + pad, hh + pad, .{ hw, hh, bw, 0 }, cr, fill, border);
    }

    /// Draws an analytical 2D Gaussian-blurred rounded-rectangle shadow in a
    /// single quad (both Direct3D 11 and CPU rasterizer). `blur` is the full
    /// 3-sigma outer falloff radius so the shadow stays strictly within
    /// `blur + spread` damage bounds.
    pub fn boxShadow(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, blur: f32, color: Color) void {
        if (!(w > 0 and h > 0 and color.a > 0)) return;
        const hw = w / 2;
        const hh = h / 2;
        const cr = clampRadii(radii, hw, hh);
        const sigma = @max(blur / 3.0, 0.5);
        const pad = @max(blur, 1.0) + 1.0;
        self.quadEx(
            x - pad,
            y - pad,
            x + w + pad,
            y + h + pad,
            -hw - pad,
            -hh - pad,
            hw + pad,
            hh + pad,
            .{ hw, hh, 0, mode_shadow },
            cr,
            color,
            .{},
            .{ 1, 0, 0, 0 },
            .{ sigma, 0, 0, 0 },
        );
    }

    /// Draws the water ripple of a newly typed letter at (`cx`, `cy`): a drop of light, a flat
    /// ring spreading `radius` device px along the line and a bubble or two. `age_norm` runs 0 to
    /// 1 over its life. The quad is cut to the clip box, and the shader fades it out near the cut
    /// so no straight edge shows. GPU only.
    pub fn waterLetterPulse(
        self: *Renderer,
        cx: f32,
        cy: f32,
        radius: f32,
        age_norm: f32,
        seed: f32,
        clip_x0: f32,
        clip_y0: f32,
        clip_x1: f32,
        clip_y1: f32,
    ) void {
        if (!(radius > 0 and age_norm >= 0 and age_norm <= 1)) return;
        const rx0 = cx - radius;
        const ry0 = cy - radius;
        const rx1 = cx + radius;
        const ry1 = cy + radius;
        const x0 = @max(rx0, clip_x0);
        const y0 = @max(ry0, clip_y0);
        const x1 = @min(rx1, clip_x1);
        const y1 = @min(ry1, clip_y1);
        if (!(x1 > x0 and y1 > y0)) return;
        const px0 = x0 - cx;
        const py0 = y0 - cy;
        const px1 = x1 - cx;
        const py1 = y1 - cy;
        self.quadEx(
            x0,
            y0,
            x1,
            y1,
            px0,
            py0,
            px1,
            py1,
            .{ radius, radius, 0, mode_water_letter },
            .{ px0, py0, px1, py1 },
            .{ .r = 0.25, .g = 0.78, .b = 0.98, .a = 1.0 },
            .{},
            .{ 1, 0, 0, 0 },
            .{ age_norm, seed, 0, 0 },
        );
    }

    /// Draws a frosted-glass rounded card with hardware backdrop blur and
    /// directional specular rim on D3D11 (falls back to a translucent rounded
    /// box on CPU frame 0).
    pub fn glassCard(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, border_width: f32, fill: Color, border: Color, blur_px: f32, specular: f32) void {
        if (!(w > 0 and h > 0)) return;
        self.flush();
        const qidx: u32 = @intCast(self.verts.items.len / floats_per_quad);
        const hw = w / 2;
        const hh = h / 2;
        const cr = clampRadii(radii, hw, hh);
        const bw = @min(@max(border_width, 0), @min(hw, hh));
        const pad: f32 = 1;
        self.quadEx(
            x - pad,
            y - pad,
            x + w + pad,
            y + h + pad,
            -hw - pad,
            -hh - pad,
            hw + pad,
            hh + pad,
            .{ hw, hh, bw, mode_glass },
            cr,
            fill,
            border,
            .{ 1, 0, 0, 0 },
            .{ @max(blur_px, 0), @max(specular, 0), 0, 0 },
        );
        self.ops.append(self.a, .{ .kind = .backdrop, .a = qidx, .b = 1 }) catch {};
        self.draw_start = self.verts.items.len / floats_per_quad;
    }

    pub fn radialGlow(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, center_x: f32, center_y: f32, radius: f32, strength: f32, edge_only: bool) void {
        if (!(w > 0 and h > 0 and radius > 0 and strength > 0)) return;
        const hw = w / 2;
        const hh = h / 2;
        const pad: f32 = 1;
        const cr = clampRadii(radii, hw, hh);
        self.quad(
            x - pad,
            y - pad,
            x + w + pad,
            y + h + pad,
            -hw - pad,
            -hh - pad,
            hw + pad,
            hh + pad,
            .{ hw, hh, 0, if (edge_only) 5 else 3 },
            cr,
            .{ .r = strength, .g = strength, .b = strength, .a = strength },
            .{ .r = center_x - hw, .g = center_y - hh, .b = radius, .a = 0 },
        );
    }

    pub fn edgeGlow(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, angle: f32, ring_width: f32, strength: f32) void {
        if (!(w > 0 and h > 0 and strength > 0)) return;
        const hw = w / 2;
        const hh = h / 2;
        const pad: f32 = 1;
        const cr = clampRadii(radii, hw, hh);
        self.quad(
            x - pad,
            y - pad,
            x + w + pad,
            y + h + pad,
            -hw - pad,
            -hh - pad,
            hw + pad,
            hh + pad,
            .{ hw, hh, ring_width, 4 },
            cr,
            .{ .r = 1, .g = 1, .b = 1, .a = 0.95 },
            .{ .r = @cos(angle), .g = @sin(angle), .b = @cos(0.42), .a = strength },
        );
    }

    /// Linear gradient clipped to a rounded box. `angle` follows CSS: 0 = to
    /// right, PI/2 = to bottom. Colours must already be premultiplied.
    pub fn linearGradient(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, from: Color, to: Color, angle: f32) void {
        if (!(w > 0 and h > 0)) return;
        const hw = w / 2;
        const hh = h / 2;
        const pad: f32 = 1;
        const cr = clampRadii(radii, hw, hh);
        const dx = @cos(angle);
        const dy = @sin(angle);
        // Half the projection of the box onto the gradient axis.
        const extent = @abs(dx) * hw + @abs(dy) * hh;
        self.quadEx(
            x - pad,
            y - pad,
            x + w + pad,
            y + h + pad,
            -hw - pad,
            -hh - pad,
            hw + pad,
            hh + pad,
            .{ hw, hh, 0, mode_linear_gradient },
            cr,
            from,
            to,
            .{ 1, 0, 0, 0 },
            .{ dx, dy, @max(extent, 0.0001), 0 },
        );
    }

    /// Radial gradient clipped to a rounded box. Colour stops at `radius` px
    /// from (cx, cy) in local (box-centered) coordinates.
    pub fn radialGradient(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, from: Color, to: Color, cx: f32, cy: f32, radius: f32) void {
        self.radialGradientEx(x, y, w, h, radii, from, to, cx, cy, radius, radius, 0);
    }

    /// Elliptical radial gradient: stops at `rx` along the local X axis and
    /// `ry` along Y, rotated by `angle` (radians) around (cx, cy).
    pub fn radialGradientEx(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, from: Color, to: Color, cx: f32, cy: f32, rx: f32, ry: f32, angle: f32) void {
        if (!(w > 0 and h > 0 and rx > 0)) return;
        const hw = w / 2;
        const hh = h / 2;
        const pad: f32 = 1;
        const cr = clampRadii(radii, hw, hh);
        self.quadEx(
            x - pad,
            y - pad,
            x + w + pad,
            y + h + pad,
            -hw - pad,
            -hh - pad,
            hw + pad,
            hh + pad,
            .{ hw, hh, 0, mode_radial_gradient },
            cr,
            from,
            to,
            .{ @cos(angle), @sin(angle), 0, 0 },
            .{ cx, cy, rx, if (ry > 0) ry else rx },
        );
    }

    /// Filled, anti-aliased ellipse centered at the box center, with axis
    /// radii `rx`/`ry` and rotation `angle` (radians).
    pub fn ellipse(self: *Renderer, x: f32, y: f32, w: f32, h: f32, rx: f32, ry: f32, angle: f32, color: Color) void {
        if (!(w > 0 and h > 0 and rx > 0 and ry > 0)) return;
        const hw = w / 2;
        const hh = h / 2;
        const c = @cos(angle);
        const s = @sin(angle);
        // Tight rotated bounding box so angled ellipses are never clipped.
        const ex = @max(hw, @sqrt(rx * rx * c * c + ry * ry * s * s));
        const ey = @max(hh, @sqrt(rx * rx * s * s + ry * ry * c * c));
        const cx = x + hw;
        const cy = y + hh;
        const pad: f32 = 1.5;
        self.quadEx(
            cx - ex - pad,
            cy - ey - pad,
            cx + ex + pad,
            cy + ey + pad,
            -ex - pad,
            -ey - pad,
            ex + pad,
            ey + pad,
            .{ ex, ey, 0, mode_ellipse },
            .{ 0, 0, 0, 0 },
            color,
            Color{},
            .{ c, s, 0, 0 },
            .{ 0, 0, rx, ry },
        );
    }

    /// Full-viewport GPU underwater ocean shader (animated surface waves,
    /// volumetric sunbeams, caustics and real-time 2D wave-map refraction).
    pub fn oceanBackdrop(self: *Renderer, x: f32, y: f32, w: f32, h: f32, params: OceanParams) void {
        if (!(w > 0 and h > 0)) return;
        const hw = w * 0.5;
        const hh = h * 0.5;
        // The CPU stand-in for this shader (`Raster.oceanFallback`) is still. Recording the same
        // quad every CPU frame lets the CPU damage diff repaint only what moves over the water.
        const time = if (self.gpu_active) params.time else 0;
        const pull = if (self.gpu_active) params.pull else 0;
        const still = if (self.gpu_active) params.still else 0;
        const pan = if (self.gpu_active) params.pan else 0;
        if (params.wave_img) |img| {
            if (img.w > 0 and img.h > 0) {
                self.flush();
                const qidx: u32 = @intCast(self.verts.items.len / floats_per_quad);
                const iidx: u32 = @intCast(self.imgs.items.len);
                self.imgs.append(self.a, img) catch {};
                self.quadEx(
                    x,
                    y,
                    x + w,
                    y + h,
                    -hw,
                    -hh,
                    hw,
                    hh,
                    .{ hw, hh, pan, mode_ocean },
                    .{ 0, 0, 0, 0 },
                    Color{ .r = 1, .g = 1, .b = 1, .a = 1 },
                    Color{},
                    .{ 1, 0, 0, 0 },
                    .{ time, 1.0, pull, still },
                );
                self.ops.append(self.a, .{ .kind = .image, .a = qidx, .b = iidx }) catch {};
                self.draw_start = @as(usize, qidx) + 1;
                return;
            }
        }
        self.quadEx(
            x,
            y,
            x + w,
            y + h,
            -hw,
            -hh,
            hw,
            hh,
            .{ hw, hh, pan, mode_ocean },
            .{ 0, 0, 0, 0 },
            Color{ .r = 1, .g = 1, .b = 1, .a = 1 },
            Color{},
            .{ 1, 0, 0, 0 },
            .{ time, 0.0, pull, still },
        );
    }

    /// Full-viewport GPU mist and edge vignette (`mode_wake`) that swell while a giant passes
    /// close in front of the camera; `progress` runs 0 to 1 over the pass. GPU only.
    pub fn transitionWave(self: *Renderer, x: f32, y: f32, w: f32, h: f32, time: f32, progress: f32) void {
        if (!(w > 0 and h > 0)) return;
        const hw = w * 0.5;
        const hh = h * 0.5;
        self.quadEx(
            x,
            y,
            x + w,
            y + h,
            -hw,
            -hh,
            hw,
            hh,
            .{ hw, hh, progress, mode_wake },
            .{ 0, 0, 0, 0 },
            Color{ .r = 1, .g = 1, .b = 1, .a = 1 },
            Color{},
            .{ 1, 0, 0, 0 },
            .{ time, 0, 0, 0 },
        );
    }

    /// Full-viewport GPU post effect (`mode_swipe`) over everything drawn before it while the camera
    /// pans: the picture smeared `blur_px` device px along the pan (signed, + when the scene moves
    /// right on screen), bent by passing water and split into colour fringes toward the sides.
    /// `strength` (0 to 1) follows the pan's speed; `time` is in seconds since the pan set off.
    /// GPU only: the CPU cannot sample its own frame.
    pub fn panSwipe(self: *Renderer, x: f32, y: f32, w: f32, h: f32, blur_px: f32, strength: f32, progress: f32, time: f32) void {
        if (!self.gpu_active or !(w > 0 and h > 0) or !(strength > 0)) return;
        self.flush();
        const qidx: u32 = @intCast(self.verts.items.len / floats_per_quad);
        self.swipeQuad(x, y, w, h, blur_px, strength, progress, time, 0);
        self.ops.append(self.a, .{ .kind = .backdrop, .a = qidx, .b = 1 }) catch {};
        self.draw_start = self.verts.items.len / floats_per_quad;
    }

    /// The light of the swipe, added over what is drawn before it: threads of plankton light
    /// drawn out along the pan and a blade of sunlight slicing across at `progress` (0 to 1) of
    /// the pan. Takes the same values as `panSwipe`. GPU only.
    pub fn panSwipeLight(self: *Renderer, x: f32, y: f32, w: f32, h: f32, blur_px: f32, strength: f32, progress: f32, time: f32) void {
        if (!self.gpu_active or !(w > 0 and h > 0) or !(strength > 0)) return;
        self.swipeQuad(x, y, w, h, blur_px, strength, progress, time, 1);
    }

    fn swipeQuad(self: *Renderer, x: f32, y: f32, w: f32, h: f32, blur_px: f32, strength: f32, progress: f32, time: f32, pass: f32) void {
        const hw = w * 0.5;
        const hh = h * 0.5;
        self.quadEx(
            x,
            y,
            x + w,
            y + h,
            -hw,
            -hh,
            hw,
            hh,
            .{ hw, hh, blur_px, mode_swipe },
            .{ 0, 0, 0, 0 },
            Color{ .r = 1, .g = 1, .b = 1, .a = 1 },
            Color{},
            .{ 1, 0, 0, 0 },
            .{ time, @min(strength, 1), progress, pass },
        );
    }

    /// Queues a GPU-rendered 3D skinned mesh draw into the current layer order.
    pub fn drawMesh(self: *Renderer, draw: MeshDraw, bones: []const [16]f32) void {
        if (draw.alpha <= 0) return;
        self.flush();
        var item = draw;
        const count = @min(bones.len, max_mesh_bones);
        item.bone_offset = @intCast(self.bone_mats.items.len);
        item.bone_count = @intCast(count);
        if (count > 0) {
            self.bone_mats.appendSlice(self.a, bones[0..count]) catch return;
        }
        const midx: u32 = @intCast(self.meshes.items.len);
        self.meshes.append(self.a, item) catch return;
        self.ops.append(self.a, .{ .kind = .mesh, .a = midx }) catch {};
    }

    /// Anti-aliased circular ring of `thickness` px centered at local `cx/cy`.
    pub fn circleRing(self: *Renderer, x: f32, y: f32, w: f32, h: f32, cx: f32, cy: f32, radius: f32, thickness: f32, color: Color) void {
        if (!(w > 0 and h > 0 and radius > 0 and thickness > 0)) return;
        const hw = w / 2;
        const hh = h / 2;
        const pad: f32 = 1;
        self.quadEx(
            x - pad,
            y - pad,
            x + w + pad,
            y + h + pad,
            -hw - pad,
            -hh - pad,
            hw + pad,
            hh + pad,
            .{ hw, hh, thickness, mode_circle },
            .{ 0, 0, 0, 0 },
            color,
            Color{},
            .{ 1, 0, 0, 0 },
            .{ cx, cy, radius, 0 },
        );
    }

    /// Draws `img` rotated by `angle` (radians) around its center.
    pub fn drawImageRotated(self: *Renderer, x: f32, y: f32, w: f32, h: f32, img: *Image, angle: f32) void {
        self.drawImageRotatedAlpha(x, y, w, h, img, angle, 1);
    }

    /// Draws `img` rotated and uniformly faded by `alpha` (0..1).
    pub fn drawImageRotatedAlpha(self: *Renderer, x: f32, y: f32, w: f32, h: f32, img: *Image, angle: f32, alpha: f32) void {
        if (img.w <= 0 or img.h <= 0 or !(w > 0 and h > 0) or alpha <= 0) return;
        self.flush();
        const hw = w / 2;
        const hh = h / 2;
        const c = @cos(angle);
        const s = @sin(angle);
        const ex = @abs(c) * hw + @abs(s) * hh;
        const ey = @abs(s) * hw + @abs(c) * hh;
        const cx = x + hw;
        const cy = y + hh;
        const pad: f32 = 2;
        const qidx: u32 = @intCast(self.verts.items.len / floats_per_quad);
        const iidx: u32 = @intCast(self.imgs.items.len);
        self.imgs.append(self.a, img) catch {};
        self.quadEx(
            cx - ex - pad,
            cy - ey - pad,
            cx + ex + pad,
            cy + ey + pad,
            -ex - pad,
            -ey - pad,
            ex + pad,
            ey + pad,
            .{ hw, hh, 0, mode_image_rotated },
            .{ 0, 0, 0, 0 },
            Color{ .r = 1, .g = 1, .b = 1, .a = @min(alpha, 1) },
            Color{},
            .{ c, s, 0, 0 },
            .{ 0, 0, 0, 0 },
        );
        self.ops.append(self.a, .{ .kind = .image, .a = qidx, .b = iidx }) catch {};
        self.draw_start = @as(usize, qidx) + 1;
    }

    /// Upload copies a w×h 8-bit coverage bitmap into the glyph atlas.
    pub fn upload(self: *Renderer, w: i32, h: i32, alpha: []const u8) ?AtlasRegion {
        if (w < 0 or h < 0 or alpha.len < @as(usize, @intCast(w * h))) return null;
        if (w == 0 or h == 0) return AtlasRegion{};
        const cw = w + 1;
        const ch = h + 1;
        if (cw > atlas_size or ch > atlas_size) return null;
        var slot = self.pack(cw, ch);
        if (slot == null) {
            self.flush();
            self.ops.append(self.a, .{ .kind = .clear_atlas }) catch {};
            self.shelves.clearRetainingCapacity();
            self.next_y = 0;
            self.gen += 1;
            slot = self.pack(cw, ch);
            if (slot == null) return null;
        }
        const pos = slot.?;
        const off = (self.stage.items.len + 3) & ~@as(usize, 3);
        while (self.stage.items.len < off) self.stage.append(self.a, 0) catch {};
        self.stage.appendSlice(self.a, alpha[0..@intCast(w * h)]) catch {};
        self.ops.append(self.a, .{
            .kind = .upload,
            .x = @intCast(pos.x),
            .y = @intCast(pos.y),
            .w = @intCast(w),
            .h = @intCast(h),
            .off = @intCast(off),
        }) catch {};
        return .{ .x = pos.x, .y = pos.y, .w = w, .h = h };
    }

    fn pack(self: *Renderer, cw: i32, ch: i32) ?struct { x: i32, y: i32 } {
        var best: isize = -1;
        for (self.shelves.items, 0..) |s, i| {
            if (s.h >= ch and s.x + cw <= atlas_size and (best < 0 or s.h < self.shelves.items[@intCast(best)].h)) {
                best = @intCast(i);
            }
        }
        if (best >= 0) {
            const s = &self.shelves.items[@intCast(best)];
            const x = s.x;
            const y = s.y;
            s.x += cw;
            return .{ .x = x, .y = y };
        }
        if (self.next_y + ch > atlas_size) return null;
        const y = self.next_y;
        self.shelves.append(self.a, .{ .y = y, .h = ch, .x = cw }) catch return null;
        self.next_y += ch;
        return .{ .x = 0, .y = y };
    }

    pub fn atlasGeneration(self: *const Renderer) i32 {
        return self.gen;
    }

    /// Queues a glyph quad: atlas coverage in region tinted with color.
    pub fn glyph(self: *Renderer, x: f32, y: f32, region: AtlasRegion, color: Color) void {
        if (region.w <= 0 or region.h <= 0) return;
        const w: f32 = @floatFromInt(region.w);
        const h: f32 = @floatFromInt(region.h);
        self.quad(x, y, x + w, y + h, @floatFromInt(region.x), @floatFromInt(region.y), @floatFromInt(region.x + region.w), @floatFromInt(region.y + region.h), .{ 0, 0, 0, 1 }, .{ 0, 0, 0, 0 }, color, Color{});
    }

    /// Queues a glyph quad clipped to device rect `[cx0, cy0, cx1, cy1]` with exact UV sub-rect.
    pub fn glyphClipped(self: *Renderer, x: f32, y: f32, region: AtlasRegion, color: Color, cx0: f32, cy0: f32, cx1: f32, cy1: f32) void {
        if (region.w <= 0 or region.h <= 0) return;
        const gw: f32 = @floatFromInt(region.w);
        const gh: f32 = @floatFromInt(region.h);
        const x0 = @max(x, cx0);
        const y0 = @max(y, cy0);
        const x1 = @min(x + gw, cx1);
        const y1 = @min(y + gh, cy1);
        if (!(x1 > x0 and y1 > y0)) return;
        const tu0 = @as(f32, @floatFromInt(region.x)) + (x0 - x);
        const tv0 = @as(f32, @floatFromInt(region.y)) + (y0 - y);
        const tu1 = @as(f32, @floatFromInt(region.x)) + (x1 - x);
        const tv1 = @as(f32, @floatFromInt(region.y)) + (y1 - y);
        self.quad(x0, y0, x1, y1, tu0, tv0, tu1, tv1, .{ 0, 0, 0, 1 }, .{ 0, 0, 0, 0 }, color, Color{});
    }

    pub fn drawImage(self: *Renderer, x: f32, y: f32, w: f32, h: f32, img: *Image) void {
        self.drawImageRounded(x, y, w, h, img, .{});
    }

    pub fn drawImageRounded(self: *Renderer, x: f32, y: f32, w: f32, h: f32, img: *Image, radii: Radii) void {
        if (img.w <= 0 or img.h <= 0 or !(w > 0 and h > 0)) return;
        self.flush();
        const qidx: u32 = @intCast(self.verts.items.len / floats_per_quad);
        const iidx: u32 = @intCast(self.imgs.items.len);
        self.imgs.append(self.a, img) catch {};
        const hw = w / 2;
        const hh = h / 2;
        const cr = clampRadii(radii, hw, hh);
        const idlo: u32 = @truncate(img.id);
        const idhi: u32 = @truncate(img.id >> 32);
        self.quad(x, y, x + w, y + h, 0, 0, 1, 1, .{ hw, hh, 0, 2 }, cr, Color{ .r = 1, .g = 1, .b = 1, .a = 1 }, .{ .r = @bitCast(idlo), .g = @bitCast(idhi), .b = 0, .a = 0 });
        self.ops.append(self.a, .{ .kind = .image, .a = qidx, .b = iidx }) catch {};
        self.draw_start = @as(usize, qidx) + 1;
    }

    pub fn resetAtlas(self: *Renderer) void {
        self.shelves.clearRetainingCapacity();
        self.next_y = 0;
        self.gen += 1;
        self.requestFullFrame();
    }
};

test "full-frame request survives begin and is consumed once" {
    var renderer = Renderer.init(std.testing.allocator);
    defer renderer.deinit();

    renderer.requestFullFrame();
    renderer.begin(64, 64, 1);
    try std.testing.expect(renderer.takeFullFrameRequest());
    try std.testing.expect(!renderer.takeFullFrameRequest());
}
