const std = @import("std");
const w = @import("win32.zig");
const r = @import("renderer.zig");
const devtrace = @import("devtrace.zig");
const shaders = @import("d3d11_shaders");
const pipeline = @import("d3d11_backend/pipeline.zig");
const draw_impl = @import("d3d11_backend/draw.zig");
const mesh_impl = @import("d3d11_backend/mesh.zig");
const com_impl = @import("d3d11_backend/com.zig");
const types = @import("d3d11_backend/types.zig");

pub const initial_quad_capacity: u32 = 96 * 4096;
pub const dxgi_format_b8g8r8a8_unorm: u32 = 87;
pub const dxgi_format_r8_unorm: u32 = 61;
pub const dxgi_format_r32_uint: u32 = 42;
pub const dxgi_format_d16_unorm: u32 = 55;
pub const d3d11_bind_index_buffer: u32 = 2;
pub const d3d11_bind_constant_buffer: u32 = 4;
pub const d3d11_bind_shader_resource: u32 = 8;
pub const d3d11_bind_render_target: u32 = 0x20;
pub const d3d11_resource_misc_generate_mips: u32 = 1;
pub const d3d11_bind_depth_stencil: u32 = 0x40;
pub const d3d11_clear_depth: u32 = 1;
pub const d3d11_usage_default: u32 = 0;
pub const d3d11_misc_buffer_structured: u32 = 0x40;
pub const d3d11_blend_one: u32 = 2;
pub const d3d11_blend_inv_src_alpha: u32 = 6;
pub const d3d11_blend_op_add: u32 = 1;
pub const d3d11_filter_min_mag_mip_linear: u32 = 0x15;
pub const d3d11_texture_address_clamp: u32 = 3;
pub const d3d11_primitive_topology_triangle_list: u32 = 4;
pub const d3d11_compile_enable_strictness: u32 = 1 << 11;
pub const d3d11_compile_optimization_level3: u32 = 1 << 15;
const d3d11_sdk_version: u32 = 7;
pub const dxgi_swap_effect_discard: u32 = 0;
pub const dxgi_swap_effect_flip_discard: u32 = 4;
pub const dxgi_scaling_none: u32 = 1;
pub const dxgi_alpha_mode_ignore: u32 = 1;
pub const dxgi_mwa_no_alt_enter: u32 = 0x2;
pub const dxgi_mwa_no_window_changes: u32 = 0x1;
pub const dxgi_usage_render_target_output: u32 = 0x20;

const CreateDevice = types.CreateDevice;
const ImageResource = types.ImageResource;
const GpuMesh = types.GpuMesh;

pub const Backend = struct {
    a: std.mem.Allocator,
    hwnd: w.HWND,
    d3d_dll: ?w.HINSTANCE = null,
    swap_chain: ?*anyopaque = null,
    device: ?*anyopaque = null,
    context: ?*anyopaque = null,
    render_target: ?*anyopaque = null,
    vertex_shader: ?*anyopaque = null,
    pixel_shader: ?*anyopaque = null,
    mesh_vs: ?*anyopaque = null,
    mesh_ps: ?*anyopaque = null,
    blend_state: ?*anyopaque = null,
    image_sampler: ?*anyopaque = null,
    quad_buffer: ?*anyopaque = null,
    quad_view: ?*anyopaque = null,
    frame_buffer: ?*anyopaque = null,
    glyph_texture: ?*anyopaque = null,
    glyph_view: ?*anyopaque = null,
    backdrop_texture: ?*anyopaque = null,
    backdrop_view: ?*anyopaque = null,
    /// Frosted glass's own copy of the backdrop, with a mip chain.
    frost_texture: ?*anyopaque = null,
    frost_view: ?*anyopaque = null,
    depth_texture: ?*anyopaque = null,
    depth_view: ?*anyopaque = null,
    depth_state: ?*anyopaque = null,
    raster_state_3d: ?*anyopaque = null,
    mesh_frame_cb: ?*anyopaque = null,
    mesh_mat_cb: ?*anyopaque = null,
    images: std.ArrayListUnmanaged(ImageResource) = .{},
    meshes: std.ArrayListUnmanaged(GpuMesh) = .{},
    quad_capacity: u32 = 0,
    width: i32 = 0,
    height: i32 = 0,
    feature_level: u32 = 0,
    adapter_name: [384]u8 = undefined,
    adapter_name_len: usize = 0,
    vsync: bool = true,
    swap_chain_flags: u32 = 0,
    frame_wait: ?w.HANDLE = null,
    frame_token: bool = false,

    pub fn init(a: std.mem.Allocator, hwnd: w.HWND, width: i32, height: i32) !Backend {
        var self = try initDevice(a);
        errdefer self.deinit();
        try self.attach(hwnd, width, height);
        return self;
    }

    pub fn initDevice(a: std.mem.Allocator) !Backend {
        var self = Backend{ .a = a, .hwnd = undefined };
        errdefer self.deinit();
        const t0 = w.clockNow();
        devtrace.mark("DX11: creo el dispositivo...", .{});

        self.d3d_dll = w.LoadLibraryExW(w.utf16z("d3d11.dll"), null, w.LOAD_LIBRARY_SEARCH_SYSTEM32) orelse return error.D3D11Unavailable;
        const create = @as(CreateDevice, @ptrCast(w.GetProcAddress(self.d3d_dll.?, "D3D11CreateDevice") orelse return error.D3D11Unavailable));
        var device: ?*anyopaque = null;
        var context: ?*anyopaque = null;
        var feature_level: u32 = 0;
        const hr = create(null, 1, null, 0x20, null, 0, d3d11_sdk_version, &device, &feature_level, &context);
        if (hr < 0) return error.D3D11DeviceCreationFailed;
        self.device = device orelse return error.D3D11NoDevice;
        self.context = context orelse return error.D3D11NoContext;
        self.feature_level = feature_level;
        devtrace.mark("DX11: dispositivo listo en {d} ms.", .{devtrace.msSince(t0)});
        const t_shaders = w.clockNow();
        if (comptime shaders.compiled) {
            try self.createEmbeddedShaders();
            devtrace.mark("DX11: shaders ya compilados, creados en {d} ms.", .{devtrace.msSince(t_shaders)});
        } else {
            try self.compileShaders();
        }
        try self.createPipelineResources();
        try self.createGlyphAtlas();
        devtrace.mark("DX11: dispositivo, shaders y recursos listos en {d} ms.", .{devtrace.msSince(t0)});
        return self;
    }

    pub fn attach(self: *Backend, hwnd: w.HWND, width: i32, height: i32) !void {
        const t0 = w.clockNow();
        self.hwnd = hwnd;
        self.width = width;
        self.height = height;
        try self.createSwapChain(width, height);
        try self.createSurface();
        devtrace.mark("DX11: swapchain lista en {d} ms.", .{devtrace.msSince(t0)});
    }

    pub fn deinit(self: *Backend) void {
        for (self.meshes.items) |mesh| {
            for (mesh.mat_textures) |mt| {
                release(mt.view);
                release(mt.texture);
            }
            if (mesh.mat_textures.len > 0) self.a.free(mesh.mat_textures);
            release(mesh.index_buffer);
            release(mesh.vert_view);
            release(mesh.vert_buffer);
        }
        self.meshes.deinit(self.a);
        for (self.images.items) |image| {
            release(image.view);
            release(image.texture);
        }
        self.images.deinit(self.a);
        release(self.mesh_mat_cb);
        release(self.mesh_frame_cb);
        release(self.raster_state_3d);
        release(self.depth_state);
        release(self.depth_view);
        release(self.depth_texture);
        release(self.backdrop_view);
        release(self.backdrop_texture);
        release(self.frost_view);
        release(self.frost_texture);
        release(self.glyph_view);
        release(self.glyph_texture);
        release(self.frame_buffer);
        release(self.quad_view);
        release(self.quad_buffer);
        release(self.image_sampler);
        release(self.blend_state);
        release(self.mesh_ps);
        release(self.mesh_vs);
        release(self.pixel_shader);
        release(self.vertex_shader);
        release(self.render_target);
        release(self.context);
        release(self.device);
        if (self.frame_wait) |h| _ = w.CloseHandle(h);
        release(self.swap_chain);
        if (self.d3d_dll) |dll| _ = w.FreeLibrary(dll);
        self.* = undefined;
    }

    pub fn info(self: *const Backend) struct { api: []const u8, device: []const u8, driver: []const u8 } {
        return .{
            .api = featureLevelName(self.feature_level),
            .device = if (self.adapter_name_len > 0) self.adapter_name[0..self.adapter_name_len] else "GPU",
            .driver = "Hardware",
        };
    }

    pub fn prepare(self: *Backend, width: i32, height: i32) !bool {
        if (width <= 0 or height <= 0) return false;
        if (width == self.width and height == self.height) return true;

        const had_depth = self.depth_texture != null;
        const unbind = method(self.context.?, 33, *const fn (*anyopaque, u32, ?*?*anyopaque, ?*anyopaque) callconv(.winapi) void);
        unbind(self.context.?, 0, null, null);
        release(self.depth_view);
        self.depth_view = null;
        release(self.depth_texture);
        self.depth_texture = null;
        release(self.backdrop_view);
        self.backdrop_view = null;
        release(self.backdrop_texture);
        self.backdrop_texture = null;
        release(self.frost_view);
        self.frost_view = null;
        release(self.frost_texture);
        self.frost_texture = null;
        release(self.render_target);
        self.render_target = null;
        const resize = method(self.swap_chain.?, 13, *const fn (*anyopaque, u32, u32, u32, u32, u32) callconv(.winapi) i32);
        const hr = resize(self.swap_chain.?, 0, @intCast(width), @intCast(height), 0, self.swap_chain_flags);
        if (hr < 0) return error.D3D11ResizeFailed;
        self.width = width;
        self.height = height;
        try self.createSurface();
        if (had_depth) try self.createDepthSurface();
        return true;
    }

    pub fn canPartial(_: *const Backend) bool {
        return false;
    }

    pub fn setVSync(self: *Backend, on: bool) void {
        self.vsync = on;
    }

    pub fn isVSync(self: *const Backend) bool {
        return self.vsync;
    }

    pub fn hasFrameWait(self: *const Backend) bool {
        return self.frame_wait != null;
    }

    pub fn waitForFrame(self: *Backend, timeout_ms: u32) void {
        if (self.frame_token) return;
        const h = self.frame_wait orelse return;
        if (w.WaitForSingleObject(h, timeout_ms) == 0) self.frame_token = true;
    }

    pub fn present(self: *Backend, rr: *r.Renderer) !void {
        try self.drawFrame(rr);
        const present_fn = method(self.swap_chain.?, 8, *const fn (*anyopaque, u32, u32) callconv(.winapi) i32);
        const interval: u32 = if (rr.win.size_move or !self.vsync) 0 else 1;
        self.frame_token = false;
        if (present_fn(self.swap_chain.?, interval, 0) < 0) return error.D3D11PresentFailed;
        rr.damaged_px = self.width * self.height;
    }

    pub fn drawFrame(self: *Backend, rr: *r.Renderer) !void {
        rr.flush();
        try self.updateQuadBuffer(rr.verts.items);
        self.bindPipeline(rr);
        const clear = [4]f32{ rr.clear.r, rr.clear.g, rr.clear.b, rr.clear.a };
        const clear_target = method(self.context.?, 50, *const fn (*anyopaque, *anyopaque, *const [4]f32) callconv(.winapi) void);
        clear_target(self.context.?, self.render_target.?, &clear);

        self.releaseImages(rr);
        var pipeline_3d = false;
        for (rr.ops.items) |op| {
            switch (op.kind) {
                .clear_atlas => {},
                .upload => try self.uploadGlyphAtlas(op, rr.stage.items),
                .draw => {
                    if (op.b == 0) continue;
                    if (pipeline_3d) {
                        self.restore2DPipeline();
                        pipeline_3d = false;
                    }
                    self.setBaseQuad(op.a);
                    const draw = method(self.context.?, 21, *const fn (*anyopaque, u32, u32, u32, u32) callconv(.winapi) void);
                    draw(self.context.?, 6, op.b, 0, 0);
                },
                .image => {
                    if (op.b >= rr.imgs.items.len) continue;
                    if (pipeline_3d) {
                        self.restore2DPipeline();
                        pipeline_3d = false;
                    }
                    const source = rr.imgs.items[op.b];
                    const view = (try self.imageView(source)) orelse continue;
                    const views = [1]?*anyopaque{view};
                    const set_views = method(self.context.?, 8, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
                    set_views(self.context.?, 2, 1, &views[0]);
                    self.setBaseQuad(op.a);
                    const draw = method(self.context.?, 21, *const fn (*anyopaque, u32, u32, u32, u32) callconv(.winapi) void);
                    draw(self.context.?, 6, 1, 0, 0);
                },
                .mesh => {
                    if (op.a >= rr.meshes.items.len) continue;
                    try self.drawMeshOp(&rr.meshes.items[op.a], rr.bone_mats.items, &pipeline_3d);
                },
                .backdrop => {
                    if (pipeline_3d) {
                        self.restore2DPipeline();
                        pipeline_3d = false;
                    }
                    try self.drawGlassOp(op.a, rr.verts.items);
                },
            }
        }
        if (pipeline_3d) {
            self.restore2DPipeline();
        }
    }

    pub fn surfaces(_: *const Backend) i32 {
        return 2;
    }

    pub const createSwapChain = pipeline.createSwapChain;
    pub const readAdapterName = pipeline.readAdapterName;
    pub const tryFlipSwapChain = pipeline.tryFlipSwapChain;
    pub const takeFrameLatencyWait = pipeline.takeFrameLatencyWait;
    pub const createBitbltSwapChain = pipeline.createBitbltSwapChain;
    pub const createSurface = pipeline.createSurface;
    pub const createEmbeddedShaders = pipeline.createEmbeddedShaders;
    pub const compileShaders = pipeline.compileShaders;
    pub const createShaderObjects = pipeline.createShaderObjects;
    pub const createPipelineResources = pipeline.createPipelineResources;
    pub const ensureBackdropSurface = pipeline.ensureBackdropSurface;
    pub const ensureFrostSurface = pipeline.ensureFrostSurface;
    pub const drawGlassOp = pipeline.drawGlassOp;
    pub const createGlyphAtlas = pipeline.createGlyphAtlas;
    pub const updateQuadBuffer = draw_impl.updateQuadBuffer;
    pub const growQuadBuffer = draw_impl.growQuadBuffer;
    pub const bindPipeline = draw_impl.bindPipeline;
    pub const restore2DPipeline = draw_impl.restore2DPipeline;
    pub const setBaseQuad = draw_impl.setBaseQuad;
    pub const uploadGlyphAtlas = draw_impl.uploadGlyphAtlas;
    pub const imageView = draw_impl.imageView;
    pub const releaseImages = draw_impl.releaseImages;

    pub const createDepthSurface = mesh_impl.createDepthSurface;
    pub const ensure3DPipeline = mesh_impl.ensure3DPipeline;
    pub const getOrUploadMesh = mesh_impl.getOrUploadMesh;
    pub const drawMeshOp = mesh_impl.drawMeshOp;
};

const method = com_impl.method;
const release = com_impl.release;
const featureLevelName = com_impl.featureLevelName;
