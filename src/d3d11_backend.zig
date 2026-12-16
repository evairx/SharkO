//! Direct3D 11 backend for the renderer's immutable frame description.
const std = @import("std");
const build_options = @import("build_options");
const w = @import("win32.zig");
const r = @import("renderer.zig");
const devtrace = @import("devtrace.zig");
/// The shaders as bytecode, compiled once by the build (src/tools/hlslpack.zig) and deflated.
/// `compiled` is false only on a build host without d3dcompiler: the source is then compiled at
/// start.
const shaders = @import("d3d11_shaders");

const shader_source = build_options.d3d11_shader_source;
const atlas_size = r.atlas_size;
const initial_quad_capacity: u32 = 96 * 4096;
const dxgi_format_b8g8r8a8_unorm: u32 = 87;
const dxgi_format_r8_unorm: u32 = 61;
const dxgi_format_r32_uint: u32 = 42;
const dxgi_format_d16_unorm: u32 = 55;
const d3d11_bind_index_buffer: u32 = 2;
const d3d11_bind_constant_buffer: u32 = 4;
const d3d11_bind_shader_resource: u32 = 8;
const d3d11_bind_depth_stencil: u32 = 0x40;
const d3d11_clear_depth: u32 = 1;
const d3d11_usage_default: u32 = 0;
const d3d11_misc_buffer_structured: u32 = 0x40;
const d3d11_blend_one: u32 = 2;
const d3d11_blend_inv_src_alpha: u32 = 6;
const d3d11_blend_op_add: u32 = 1;
const d3d11_filter_min_mag_mip_linear: u32 = 0x15;
const d3d11_texture_address_clamp: u32 = 3;
const d3d11_primitive_topology_triangle_list: u32 = 4;
const d3d11_compile_enable_strictness: u32 = 1 << 11;
const d3d11_compile_optimization_level3: u32 = 1 << 15;
const d3d11_sdk_version: u32 = 7;
const dxgi_swap_effect_discard: u32 = 0;
const dxgi_swap_effect_flip_discard: u32 = 4;
const dxgi_scaling_none: u32 = 1;
const dxgi_alpha_mode_ignore: u32 = 1;
const dxgi_mwa_no_alt_enter: u32 = 0x2;
const dxgi_mwa_no_window_changes: u32 = 0x1;
const dxgi_usage_render_target_output: u32 = 0x20;

const Guid = extern struct {
    data1: u32,
    data2: u16,
    data3: u16,
    data4: [8]u8,
};

const Rational = extern struct {
    numerator: u32,
    denominator: u32,
};

const ModeDesc = extern struct {
    width: u32,
    height: u32,
    refresh_rate: Rational,
    format: u32,
    scanline_ordering: u32,
    scaling: u32,
};

const SampleDesc = extern struct { count: u32, quality: u32 };

const SwapChainDesc = extern struct {
    buffer_desc: ModeDesc,
    sample_desc: SampleDesc,
    buffer_usage: u32,
    buffer_count: u32,
    output_window: w.HWND,
    windowed: i32,
    swap_effect: u32,
    flags: u32,
};

const SwapChainDesc1 = extern struct {
    width: u32,
    height: u32,
    format: u32,
    stereo: i32,
    sample_desc: SampleDesc,
    buffer_usage: u32,
    buffer_count: u32,
    scaling: u32,
    swap_effect: u32,
    alpha_mode: u32,
    flags: u32,
};

const Texture2DDesc = extern struct {
    width: u32,
    height: u32,
    mip_levels: u32,
    array_size: u32,
    format: u32,
    sample_desc: SampleDesc,
    usage: u32,
    bind_flags: u32,
    cpu_access_flags: u32,
    misc_flags: u32,
};

const SubresourceData = extern struct {
    data: ?*const anyopaque,
    row_pitch: u32,
    slice_pitch: u32,
};

const BufferDesc = extern struct {
    byte_width: u32,
    usage: u32,
    bind_flags: u32,
    cpu_access_flags: u32,
    misc_flags: u32,
    structure_byte_stride: u32,
};

const BlendTargetDesc = extern struct {
    blend_enable: i32,
    src_blend: u32,
    dest_blend: u32,
    blend_op: u32,
    src_blend_alpha: u32,
    dest_blend_alpha: u32,
    blend_op_alpha: u32,
    write_mask: u8,
    padding: [3]u8 = .{ 0, 0, 0 },
};

const BlendDesc = extern struct {
    alpha_to_coverage_enable: i32,
    independent_blend_enable: i32,
    render_target: [8]BlendTargetDesc,
};

const SamplerDesc = extern struct {
    filter: u32,
    address_u: u32,
    address_v: u32,
    address_w: u32,
    mip_lod_bias: f32,
    max_anisotropy: u32,
    comparison_func: u32,
    border_color: [4]f32,
    min_lod: f32,
    max_lod: f32,
};

const Viewport = extern struct {
    top_left_x: f32,
    top_left_y: f32,
    width: f32,
    height: f32,
    min_depth: f32,
    max_depth: f32,
};

const FrameConstants = extern struct {
    viewport: [2]f32,
    base_quad: u32,
    padding: u32,
};

const DepthStencilOpDesc = extern struct {
    stencil_fail_op: u32 = 1,
    stencil_depth_fail_op: u32 = 1,
    stencil_pass_op: u32 = 1,
    stencil_func: u32 = 8,
};

const DepthStencilDesc = extern struct {
    depth_enable: i32 = 1,
    depth_write_mask: u32 = 1,
    depth_func: u32 = 2,
    stencil_enable: i32 = 0,
    stencil_read_mask: u8 = 0xff,
    stencil_write_mask: u8 = 0xff,
    pad: [2]u8 = .{ 0, 0 },
    front_face: DepthStencilOpDesc = .{},
    back_face: DepthStencilOpDesc = .{},
};

const RasterizerDesc = extern struct {
    fill_mode: u32 = 3,
    cull_mode: u32 = 1,
    front_counter_clockwise: i32 = 1,
    depth_bias: i32 = 0,
    depth_bias_clamp: f32 = 0,
    slope_scaled_depth_bias: f32 = 0,
    depth_clip_enable: i32 = 1,
    scissor_enable: i32 = 0,
    multisample_enable: i32 = 0,
    antialiased_line_enable: i32 = 0,
};

const MeshFrameConstants = extern struct {
    model: [16]f32,
    view_proj: [16]f32,
    light_alpha: [4]f32,
    fog: [4]f32,
    cam_pos: [4]f32,
    water: [4]f32,
    bones: [r.max_mesh_bones][16]f32,
};

const MeshMaterialConstants = extern struct {
    base_color: [4]f32,
    emissive_has_tex: [4]f32,
    params: [4]f32,
};

const Box = extern struct {
    left: u32,
    top: u32,
    front: u32,
    right: u32,
    bottom: u32,
    back: u32,
};

const ComObject = extern struct { vtable: [*]const *const anyopaque };

const CreateDevice = *const fn (
    ?*anyopaque,
    u32,
    ?*anyopaque,
    u32,
    ?[*]const u32,
    u32,
    u32,
    *?*anyopaque,
    *u32,
    *?*anyopaque,
) callconv(.winapi) i32;

const CompileShader = *const fn (
    *const anyopaque,
    usize,
    ?[*:0]const u8,
    ?*const anyopaque,
    ?*anyopaque,
    [*:0]const u8,
    [*:0]const u8,
    u32,
    u32,
    *?*anyopaque,
    *?*anyopaque,
) callconv(.winapi) i32;

const ImageResource = struct {
    source: *r.Image,
    id: u64,
    w: i32,
    h: i32,
    texture: *anyopaque,
    view: *anyopaque,
};

const GpuMaterialTex = struct {
    texture: ?*anyopaque = null,
    view: ?*anyopaque = null,
};

const GpuMesh = struct {
    source: *const r.MeshData,
    id: u64,
    vert_buffer: *anyopaque,
    vert_view: *anyopaque,
    index_buffer: *anyopaque,
    mat_textures: []GpuMaterialTex,
};

/// DXGI_ADAPTER_DESC.
const AdapterDesc = extern struct {
    description: [128]u16,
    vendor_id: u32,
    device_id: u32,
    sub_sys_id: u32,
    revision: u32,
    dedicated_video_memory: usize,
    dedicated_system_memory: usize,
    shared_system_memory: usize,
    adapter_luid_low: u32,
    adapter_luid_high: i32,
};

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
    /// Name of the graphics card, as UTF-8.
    adapter_name: [384]u8 = undefined,
    adapter_name_len: usize = 0,
    vsync: bool = true,

    pub fn init(a: std.mem.Allocator, hwnd: w.HWND, width: i32, height: i32) !Backend {
        var self = try initDevice(a);
        errdefer self.deinit();
        try self.attach(hwnd, width, height);
        return self;
    }

    /// Everything that doesn't touch the window: the device, the shaders, the pipeline and the
    /// glyph atlas. Safe on a worker thread while the window still shows CPU frames; `attach`
    /// then makes the swapchain.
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

    /// Makes the swapchain on `hwnd` and its render target. Call it once the window shows.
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
        release(self.render_target);
        self.render_target = null;
        const resize = method(self.swap_chain.?, 13, *const fn (*anyopaque, u32, u32, u32, u32, u32) callconv(.winapi) i32);
        const hr = resize(self.swap_chain.?, 0, @intCast(width), @intCast(height), 0, 0);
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

    pub fn present(self: *Backend, rr: *r.Renderer) !void {
        try self.drawFrame(rr);
        const present_fn = method(self.swap_chain.?, 8, *const fn (*anyopaque, u32, u32) callconv(.winapi) i32);
        // Vsync during a corner drag holds the previous buffer while DWM
        // stretches it across the new client area. Present immediately then.
        const interval: u32 = if (rr.win.size_move or !self.vsync) 0 else 1;
        if (present_fn(self.swap_chain.?, interval, 0) < 0) return error.D3D11PresentFailed;
        rr.damaged_px = self.width * self.height;
    }

    fn drawFrame(self: *Backend, rr: *r.Renderer) !void {
        rr.flush();
        try self.updateQuadBuffer(rr.verts.items);
        self.bindPipeline(rr);
        const clear = [4]f32{ rr.clear.r, rr.clear.g, rr.clear.b, rr.clear.a };
        const clear_target = method(self.context.?, 50, *const fn (*anyopaque, *anyopaque, *const [4]f32) callconv(.winapi) void);
        clear_target(self.context.?, self.render_target.?, &clear);

        var pipeline_3d = false;
        for (rr.ops.items) |op| {
            switch (op.kind) {
                .clear_atlas => {}, // All sampled regions are uploaded before their draw ops.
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
                    const view = try self.imageView(source);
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
                    try self.drawGlassOp(op.a);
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

    fn createSwapChain(self: *Backend, width: i32, height: i32) !void {
        const dxgi_device = queryInterface(self.device.?, &iid_dxgi_device) orelse return error.D3D11NoSwapChain;
        defer release(dxgi_device);
        const get_adapter = method(dxgi_device, 7, *const fn (*anyopaque, *?*anyopaque) callconv(.winapi) i32);
        var adapter: ?*anyopaque = null;
        if (get_adapter(dxgi_device, &adapter) < 0) return error.D3D11NoSwapChain;
        defer release(adapter);
        self.readAdapterName(adapter.?);

        const get_parent = method(adapter.?, 6, *const fn (*anyopaque, *const Guid, *?*anyopaque) callconv(.winapi) i32);
        var factory: ?*anyopaque = null;
        if (get_parent(adapter.?, &iid_dxgi_factory2, &factory) < 0) factory = null;
        if (factory == null) {
            if (get_parent(adapter.?, &iid_dxgi_factory, &factory) < 0 or factory == null) return error.D3D11NoSwapChain;
        }
        defer release(factory);

        if (!self.tryFlipSwapChain(factory.?, width, height)) {
            try self.createBitbltSwapChain(factory.?, width, height);
        }
        const associate = method(factory.?, 8, *const fn (*anyopaque, w.HWND, u32) callconv(.winapi) i32);
        _ = associate(factory.?, self.hwnd, dxgi_mwa_no_window_changes | dxgi_mwa_no_alt_enter);
    }

    fn readAdapterName(self: *Backend, adapter: *anyopaque) void {
        const get_desc = method(adapter, 8, *const fn (*anyopaque, *AdapterDesc) callconv(.winapi) i32);
        var desc: AdapterDesc = undefined;
        self.adapter_name_len = 0;
        if (get_desc(adapter, &desc) < 0) return;
        const len = std.mem.indexOfScalar(u16, &desc.description, 0) orelse desc.description.len;
        const n = std.unicode.utf16LeToUtf8(&self.adapter_name, desc.description[0..len]) catch return;
        self.adapter_name_len = std.mem.trimRight(u8, self.adapter_name[0..n], " ").len;
    }

    fn tryFlipSwapChain(self: *Backend, factory: *anyopaque, width: i32, height: i32) bool {
        const desc = SwapChainDesc1{
            .width = @intCast(width),
            .height = @intCast(height),
            .format = dxgi_format_b8g8r8a8_unorm,
            .stereo = 0,
            .sample_desc = .{ .count = 1, .quality = 0 },
            .buffer_usage = dxgi_usage_render_target_output,
            .buffer_count = 2,
            .scaling = dxgi_scaling_none,
            .swap_effect = dxgi_swap_effect_flip_discard,
            .alpha_mode = dxgi_alpha_mode_ignore,
            .flags = 0,
        };
        const create = method(factory, 15, *const fn (*anyopaque, *anyopaque, w.HWND, *const SwapChainDesc1, ?*const anyopaque, ?*anyopaque, *?*anyopaque) callconv(.winapi) i32);
        var swap_chain: ?*anyopaque = null;
        if (create(factory, self.device.?, self.hwnd, &desc, null, null, &swap_chain) < 0) return false;
        self.swap_chain = swap_chain orelse return false;
        return true;
    }

    fn createBitbltSwapChain(self: *Backend, factory: *anyopaque, width: i32, height: i32) !void {
        const desc = makeSwapChainDesc(self.hwnd, width, height);
        const create = method(factory, 10, *const fn (*anyopaque, *anyopaque, *const SwapChainDesc, *?*anyopaque) callconv(.winapi) i32);
        var swap_chain: ?*anyopaque = null;
        if (create(factory, self.device.?, &desc, &swap_chain) < 0) return error.D3D11NoSwapChain;
        self.swap_chain = swap_chain orelse return error.D3D11NoSwapChain;
    }

    fn createSurface(self: *Backend) !void {
        const get_buffer = method(self.swap_chain.?, 9, *const fn (*anyopaque, u32, *const Guid, *?*anyopaque) callconv(.winapi) i32);
        const iid = Guid{
            .data1 = 0x6f15aaf2,
            .data2 = 0xd208,
            .data3 = 0x4e89,
            .data4 = .{ 0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c },
        };
        var back_buffer: ?*anyopaque = null;
        if (get_buffer(self.swap_chain.?, 0, &iid, &back_buffer) < 0) return error.D3D11BackBufferUnavailable;
        defer release(back_buffer);
        const create_view = method(self.device.?, 9, *const fn (*anyopaque, *anyopaque, ?*const anyopaque, *?*anyopaque) callconv(.winapi) i32);
        var target: ?*anyopaque = null;
        if (create_view(self.device.?, back_buffer.?, null, &target) < 0) return error.D3D11RenderTargetUnavailable;
        self.render_target = target;
    }

    fn createEmbeddedShaders(self: *Backend) !void {
        const vs = try inflateShader(self.a, shaders.vs_main);
        defer self.a.free(vs);
        const ps = try inflateShader(self.a, shaders.ps_main);
        defer self.a.free(ps);
        const mesh_vs_code = try inflateShader(self.a, shaders.vs_mesh);
        defer self.a.free(mesh_vs_code);
        const mesh_ps_code = try inflateShader(self.a, shaders.ps_mesh);
        defer self.a.free(mesh_ps_code);
        try self.createShaderObjects(vs, ps, mesh_vs_code, mesh_ps_code);
    }

    /// Builds without precompiled shaders (a host without d3dcompiler) compile them here.
    fn compileShaders(self: *Backend) !void {
        const t_compiler = w.clockNow();
        const compiler_dll = w.LoadLibraryExW(w.utf16z("d3dcompiler_47.dll"), null, w.LOAD_LIBRARY_SEARCH_SYSTEM32) orelse return error.D3DCompilerUnavailable;
        defer _ = w.FreeLibrary(compiler_dll);
        devtrace.mark("DX11: d3dcompiler_47.dll cargado en {d} ms.", .{devtrace.msSince(t_compiler)});
        const compile = @as(CompileShader, @ptrCast(w.GetProcAddress(compiler_dll, "D3DCompile") orelse return error.D3DCompileUnavailable));
        const flags = d3d11_compile_enable_strictness | d3d11_compile_optimization_level3;
        const source: *const anyopaque = @ptrCast(shader_source.ptr);
        const vs_blob = try compileShader(compile, source, shader_source.len, "vsMain", "vs_5_0", flags);
        defer release(vs_blob);
        const ps_blob = try compileShader(compile, source, shader_source.len, "psMain", "ps_5_0", flags);
        defer release(ps_blob);
        const mesh_vs_blob = try compileShader(compile, source, shader_source.len, "vsMesh", "vs_5_0", flags);
        defer release(mesh_vs_blob);
        const mesh_ps_blob = try compileShader(compile, source, shader_source.len, "psMesh", "ps_5_0", flags);
        defer release(mesh_ps_blob);
        try self.createShaderObjects(blobBytes(vs_blob), blobBytes(ps_blob), blobBytes(mesh_vs_blob), blobBytes(mesh_ps_blob));
    }

    fn createShaderObjects(self: *Backend, vs: []const u8, ps: []const u8, mesh_vs_code: []const u8, mesh_ps_code: []const u8) !void {
        const create_vs = method(self.device.?, 12, *const fn (*anyopaque, *const anyopaque, usize, ?*anyopaque, *?*anyopaque) callconv(.winapi) i32);
        const create_ps = method(self.device.?, 15, *const fn (*anyopaque, *const anyopaque, usize, ?*anyopaque, *?*anyopaque) callconv(.winapi) i32);
        var vertex_shader: ?*anyopaque = null;
        if (create_vs(self.device.?, vs.ptr, vs.len, null, &vertex_shader) < 0) return error.D3D11VertexShaderFailed;
        self.vertex_shader = vertex_shader;
        var pixel_shader: ?*anyopaque = null;
        if (create_ps(self.device.?, ps.ptr, ps.len, null, &pixel_shader) < 0) return error.D3D11PixelShaderFailed;
        self.pixel_shader = pixel_shader;
        var mesh_vs: ?*anyopaque = null;
        if (create_vs(self.device.?, mesh_vs_code.ptr, mesh_vs_code.len, null, &mesh_vs) < 0) return error.D3D11VertexShaderFailed;
        self.mesh_vs = mesh_vs;
        var mesh_ps: ?*anyopaque = null;
        if (create_ps(self.device.?, mesh_ps_code.ptr, mesh_ps_code.len, null, &mesh_ps) < 0) return error.D3D11PixelShaderFailed;
        self.mesh_ps = mesh_ps;
    }

    fn createPipelineResources(self: *Backend) !void {
        const create_buffer = method(self.device.?, 3, *const fn (*anyopaque, *const BufferDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
        var frame_buffer: ?*anyopaque = null;
        const frame_desc = BufferDesc{
            .byte_width = 16,
            .usage = d3d11_usage_default,
            .bind_flags = d3d11_bind_constant_buffer,
            .cpu_access_flags = 0,
            .misc_flags = 0,
            .structure_byte_stride = 0,
        };
        if (create_buffer(self.device.?, &frame_desc, null, &frame_buffer) < 0) return error.D3D11FrameBufferFailed;
        self.frame_buffer = frame_buffer;

        const quad_desc = BufferDesc{
            .byte_width = initial_quad_capacity,
            .usage = d3d11_usage_default,
            .bind_flags = d3d11_bind_shader_resource,
            .cpu_access_flags = 0,
            .misc_flags = d3d11_misc_buffer_structured,
            .structure_byte_stride = r.floats_per_quad * @sizeOf(f32),
        };
        var quad_buffer: ?*anyopaque = null;
        if (create_buffer(self.device.?, &quad_desc, null, &quad_buffer) < 0) return error.D3D11QuadBufferFailed;
        self.quad_buffer = quad_buffer;
        const create_srv = method(self.device.?, 7, *const fn (*anyopaque, *anyopaque, ?*const anyopaque, *?*anyopaque) callconv(.winapi) i32);
        var quad_view: ?*anyopaque = null;
        if (create_srv(self.device.?, quad_buffer.?, null, &quad_view) < 0) return error.D3D11QuadViewFailed;
        self.quad_view = quad_view;
        self.quad_capacity = initial_quad_capacity;

        const target = BlendTargetDesc{
            .blend_enable = 1,
            .src_blend = d3d11_blend_one,
            .dest_blend = d3d11_blend_inv_src_alpha,
            .blend_op = d3d11_blend_op_add,
            .src_blend_alpha = d3d11_blend_one,
            .dest_blend_alpha = d3d11_blend_inv_src_alpha,
            .blend_op_alpha = d3d11_blend_op_add,
            .write_mask = 0x0f,
        };
        const targets = [_]BlendTargetDesc{target} ** 8;
        const blend_desc = BlendDesc{
            .alpha_to_coverage_enable = 0,
            .independent_blend_enable = 0,
            .render_target = targets,
        };
        const create_blend = method(self.device.?, 20, *const fn (*anyopaque, *const BlendDesc, *?*anyopaque) callconv(.winapi) i32);
        var blend_state: ?*anyopaque = null;
        if (create_blend(self.device.?, &blend_desc, &blend_state) < 0) return error.D3D11BlendStateFailed;
        self.blend_state = blend_state;

        const sampler_desc = SamplerDesc{
            .filter = d3d11_filter_min_mag_mip_linear,
            .address_u = d3d11_texture_address_clamp,
            .address_v = d3d11_texture_address_clamp,
            .address_w = d3d11_texture_address_clamp,
            .mip_lod_bias = 0,
            .max_anisotropy = 1,
            .comparison_func = 1,
            .border_color = .{ 0, 0, 0, 0 },
            .min_lod = 0,
            .max_lod = std.math.inf(f32),
        };
        const create_sampler = method(self.device.?, 23, *const fn (*anyopaque, *const SamplerDesc, *?*anyopaque) callconv(.winapi) i32);
        var sampler: ?*anyopaque = null;
        if (create_sampler(self.device.?, &sampler_desc, &sampler) < 0) return error.D3D11SamplerFailed;
        self.image_sampler = sampler;
    }

    fn ensureBackdropSurface(self: *Backend) !void {
        if (self.backdrop_texture != null and self.backdrop_view != null) return;
        const desc = Texture2DDesc{
            .width = @intCast(self.width),
            .height = @intCast(self.height),
            .mip_levels = 1,
            .array_size = 1,
            .format = dxgi_format_b8g8r8a8_unorm,
            .sample_desc = .{ .count = 1, .quality = 0 },
            .usage = d3d11_usage_default,
            .bind_flags = d3d11_bind_shader_resource,
            .cpu_access_flags = 0,
            .misc_flags = 0,
        };
        const create_texture = method(self.device.?, 5, *const fn (*anyopaque, *const Texture2DDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
        var texture: ?*anyopaque = null;
        if (create_texture(self.device.?, &desc, null, &texture) < 0) return error.D3D11ImageTextureFailed;
        errdefer release(texture);
        const create_view = method(self.device.?, 7, *const fn (*anyopaque, *anyopaque, ?*const anyopaque, *?*anyopaque) callconv(.winapi) i32);
        var view: ?*anyopaque = null;
        if (create_view(self.device.?, texture.?, null, &view) < 0) return error.D3D11ImageViewFailed;
        self.backdrop_texture = texture;
        self.backdrop_view = view;
    }

    fn drawGlassOp(self: *Backend, quad_index: u32) !void {
        try self.ensureBackdropSurface();
        const get_buffer = method(self.swap_chain.?, 9, *const fn (*anyopaque, u32, *const Guid, *?*anyopaque) callconv(.winapi) i32);
        const iid = Guid{
            .data1 = 0x6f15aaf2,
            .data2 = 0xd208,
            .data3 = 0x4e89,
            .data4 = .{ 0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c },
        };
        var back_buffer: ?*anyopaque = null;
        if (get_buffer(self.swap_chain.?, 0, &iid, &back_buffer) < 0) return error.D3D11BackBufferUnavailable;
        defer release(back_buffer);

        const set_ps_views = method(self.context.?, 8, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
        const null_view = [1]?*anyopaque{null};
        set_ps_views(self.context.?, 2, 1, &null_view[0]);

        const copy = method(self.context.?, 47, *const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.winapi) void);
        copy(self.context.?, self.backdrop_texture.?, back_buffer.?);

        const views = [1]?*anyopaque{self.backdrop_view.?};
        set_ps_views(self.context.?, 2, 1, &views[0]);
        self.setBaseQuad(quad_index);
        const draw = method(self.context.?, 21, *const fn (*anyopaque, u32, u32, u32, u32) callconv(.winapi) void);
        draw(self.context.?, 6, 1, 0, 0);
        set_ps_views(self.context.?, 2, 1, &null_view[0]);
    }

    fn createGlyphAtlas(self: *Backend) !void {
        const desc = Texture2DDesc{
            .width = atlas_size,
            .height = atlas_size,
            .mip_levels = 1,
            .array_size = 1,
            .format = dxgi_format_r8_unorm,
            .sample_desc = .{ .count = 1, .quality = 0 },
            .usage = d3d11_usage_default,
            .bind_flags = d3d11_bind_shader_resource,
            .cpu_access_flags = 0,
            .misc_flags = 0,
        };
        const create_texture = method(self.device.?, 5, *const fn (*anyopaque, *const Texture2DDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
        var texture: ?*anyopaque = null;
        if (create_texture(self.device.?, &desc, null, &texture) < 0) return error.D3D11GlyphAtlasFailed;
        self.glyph_texture = texture;
        const create_view = method(self.device.?, 7, *const fn (*anyopaque, *anyopaque, ?*const anyopaque, *?*anyopaque) callconv(.winapi) i32);
        var view: ?*anyopaque = null;
        if (create_view(self.device.?, texture.?, null, &view) < 0) return error.D3D11GlyphViewFailed;
        self.glyph_view = view;
    }

    fn updateQuadBuffer(self: *Backend, verts: []const f32) !void {
        const bytes_usize = std.math.mul(usize, verts.len, @sizeOf(f32)) catch return error.D3D11TooManyQuads;
        if (bytes_usize == 0) return;
        if (bytes_usize > std.math.maxInt(u32)) return error.D3D11TooManyQuads;
        const bytes: u32 = @intCast(bytes_usize);
        if (bytes > self.quad_capacity) try self.growQuadBuffer(bytes);
        const box = Box{ .left = 0, .top = 0, .front = 0, .right = bytes, .bottom = 1, .back = 1 };
        const update = method(self.context.?, 48, *const fn (*anyopaque, *anyopaque, u32, ?*const Box, ?*const anyopaque, u32, u32) callconv(.winapi) void);
        update(self.context.?, self.quad_buffer.?, 0, &box, @ptrCast(verts.ptr), 0, 0);
    }

    fn growQuadBuffer(self: *Backend, required: u32) !void {
        var capacity = self.quad_capacity;
        while (capacity < required) {
            if (capacity > std.math.maxInt(u32) / 2) return error.D3D11TooManyQuads;
            capacity *= 2;
        }
        const desc = BufferDesc{
            .byte_width = capacity,
            .usage = d3d11_usage_default,
            .bind_flags = d3d11_bind_shader_resource,
            .cpu_access_flags = 0,
            .misc_flags = d3d11_misc_buffer_structured,
            .structure_byte_stride = r.floats_per_quad * @sizeOf(f32),
        };
        const create_buffer = method(self.device.?, 3, *const fn (*anyopaque, *const BufferDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
        var buffer: ?*anyopaque = null;
        if (create_buffer(self.device.?, &desc, null, &buffer) < 0) return error.D3D11QuadBufferFailed;
        const create_view = method(self.device.?, 7, *const fn (*anyopaque, *anyopaque, ?*const anyopaque, *?*anyopaque) callconv(.winapi) i32);
        var view: ?*anyopaque = null;
        if (create_view(self.device.?, buffer.?, null, &view) < 0) {
            release(buffer);
            return error.D3D11QuadViewFailed;
        }
        release(self.quad_view);
        release(self.quad_buffer);
        self.quad_buffer = buffer;
        self.quad_view = view;
        self.quad_capacity = capacity;
    }

    fn bindPipeline(self: *Backend, rr: *r.Renderer) void {
        const viewport = Viewport{
            .top_left_x = 0,
            .top_left_y = 0,
            .width = @floatFromInt(self.width),
            .height = @floatFromInt(self.height),
            .min_depth = 0,
            .max_depth = 1,
        };
        self.setBaseQuad(0);

        const set_viewport = method(self.context.?, 44, *const fn (*anyopaque, u32, *const Viewport) callconv(.winapi) void);
        set_viewport(self.context.?, 1, &viewport);
        const set_targets = method(self.context.?, 33, *const fn (*anyopaque, u32, *const ?*anyopaque, ?*anyopaque) callconv(.winapi) void);
        const targets = [1]?*anyopaque{self.render_target.?};
        set_targets(self.context.?, 1, &targets[0], null);
        const set_ds = method(self.context.?, 36, *const fn (*anyopaque, ?*anyopaque, u32) callconv(.winapi) void);
        set_ds(self.context.?, null, 0);
        const set_rs = method(self.context.?, 43, *const fn (*anyopaque, ?*anyopaque) callconv(.winapi) void);
        set_rs(self.context.?, null);
        const set_blend = method(self.context.?, 35, *const fn (*anyopaque, ?*anyopaque, ?*const [4]f32, u32) callconv(.winapi) void);
        set_blend(self.context.?, self.blend_state, null, 0xffffffff);
        const topology = method(self.context.?, 24, *const fn (*anyopaque, u32) callconv(.winapi) void);
        topology(self.context.?, d3d11_primitive_topology_triangle_list);
        const set_vs = method(self.context.?, 11, *const fn (*anyopaque, ?*anyopaque, ?*const ?*anyopaque, u32) callconv(.winapi) void);
        set_vs(self.context.?, self.vertex_shader, null, 0);
        const set_ps = method(self.context.?, 9, *const fn (*anyopaque, ?*anyopaque, ?*const ?*anyopaque, u32) callconv(.winapi) void);
        set_ps(self.context.?, self.pixel_shader, null, 0);

        const q_views = [1]?*anyopaque{self.quad_view.?};
        const set_vs_views = method(self.context.?, 25, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
        set_vs_views(self.context.?, 0, 1, &q_views[0]);
        const ps_views = [1]?*anyopaque{self.glyph_view.?};
        const set_ps_views = method(self.context.?, 8, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
        set_ps_views(self.context.?, 1, 1, &ps_views[0]);
        const samplers = [1]?*anyopaque{self.image_sampler.?};
        const set_samplers = method(self.context.?, 10, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
        set_samplers(self.context.?, 0, 1, &samplers[0]);
        const constants_buffer = [1]?*anyopaque{self.frame_buffer.?};
        const set_constants = method(self.context.?, 7, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
        set_constants(self.context.?, 0, 1, &constants_buffer[0]);
        const set_ps_constants = method(self.context.?, 16, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
        set_ps_constants(self.context.?, 0, 1, &constants_buffer[0]);
        _ = rr;
    }

    fn restore2DPipeline(self: *Backend) void {
        const viewport = Viewport{
            .top_left_x = 0,
            .top_left_y = 0,
            .width = @floatFromInt(self.width),
            .height = @floatFromInt(self.height),
            .min_depth = 0,
            .max_depth = 1,
        };
        const set_viewport = method(self.context.?, 44, *const fn (*anyopaque, u32, *const Viewport) callconv(.winapi) void);
        set_viewport(self.context.?, 1, &viewport);
        const set_targets = method(self.context.?, 33, *const fn (*anyopaque, u32, *const ?*anyopaque, ?*anyopaque) callconv(.winapi) void);
        const targets = [1]?*anyopaque{self.render_target.?};
        set_targets(self.context.?, 1, &targets[0], null);
        const set_ds = method(self.context.?, 36, *const fn (*anyopaque, ?*anyopaque, u32) callconv(.winapi) void);
        set_ds(self.context.?, null, 0);
        const set_rs = method(self.context.?, 43, *const fn (*anyopaque, ?*anyopaque) callconv(.winapi) void);
        set_rs(self.context.?, null);
        const set_vs = method(self.context.?, 11, *const fn (*anyopaque, ?*anyopaque, ?*const ?*anyopaque, u32) callconv(.winapi) void);
        set_vs(self.context.?, self.vertex_shader, null, 0);
        const set_ps = method(self.context.?, 9, *const fn (*anyopaque, ?*anyopaque, ?*const ?*anyopaque, u32) callconv(.winapi) void);
        set_ps(self.context.?, self.pixel_shader, null, 0);
    }

    fn setBaseQuad(self: *Backend, base_quad: u32) void {
        const constants = FrameConstants{
            .viewport = .{ @floatFromInt(self.width), @floatFromInt(self.height) },
            .base_quad = base_quad,
            .padding = 0,
        };
        const update = method(self.context.?, 48, *const fn (*anyopaque, *anyopaque, u32, ?*const Box, ?*const anyopaque, u32, u32) callconv(.winapi) void);
        update(self.context.?, self.frame_buffer.?, 0, null, &constants, 0, 0);
    }

    fn uploadGlyphAtlas(self: *Backend, op: r.Op, stage: []const u8) !void {
        const width: usize = op.w;
        const height: usize = op.h;
        const byte_count = std.math.mul(usize, width, height) catch return error.D3D11InvalidAtlasUpload;
        if (width == 0 or height == 0 or op.off > stage.len or byte_count > stage.len - op.off) return error.D3D11InvalidAtlasUpload;
        const box = Box{
            .left = op.x,
            .top = op.y,
            .front = 0,
            .right = op.x + op.w,
            .bottom = op.y + op.h,
            .back = 1,
        };
        const update = method(self.context.?, 48, *const fn (*anyopaque, *anyopaque, u32, ?*const Box, ?*const anyopaque, u32, u32) callconv(.winapi) void);
        update(self.context.?, self.glyph_texture.?, 0, &box, @ptrCast(stage.ptr + op.off), op.w, @intCast(byte_count));
    }

    fn imageView(self: *Backend, image: *r.Image) !*anyopaque {
        if (image.w <= 0 or image.h <= 0) return error.D3D11InvalidImage;
        const row_bytes = std.math.mul(usize, @intCast(image.w), 4) catch return error.D3D11InvalidImage;
        const required = std.math.mul(usize, row_bytes, @intCast(image.h)) catch return error.D3D11InvalidImage;
        if (image.bgra.len < required) return error.D3D11InvalidImage;

        var stale: ?usize = null;
        for (self.images.items, 0..) |*cached, i| {
            if (cached.source == image) {
                if (cached.id == image.id) return cached.view;
                if (cached.w == image.w and cached.h == image.h) {
                    const update = method(self.context.?, 48, *const fn (*anyopaque, *anyopaque, u32, ?*const Box, ?*const anyopaque, u32, u32) callconv(.winapi) void);
                    update(self.context.?, cached.texture, 0, null, image.bgra.ptr, @intCast(row_bytes), @intCast(required));
                    cached.id = image.id;
                    return cached.view;
                }
                stale = i;
                break;
            }
        }
        if (stale) |i| {
            release(self.images.items[i].view);
            release(self.images.items[i].texture);
            _ = self.images.swapRemove(i);
        }
        const desc = Texture2DDesc{
            .width = @intCast(image.w),
            .height = @intCast(image.h),
            .mip_levels = 1,
            .array_size = 1,
            .format = dxgi_format_b8g8r8a8_unorm,
            .sample_desc = .{ .count = 1, .quality = 0 },
            .usage = d3d11_usage_default,
            .bind_flags = d3d11_bind_shader_resource,
            .cpu_access_flags = 0,
            .misc_flags = 0,
        };
        const initial = SubresourceData{
            .data = image.bgra.ptr,
            .row_pitch = @intCast(row_bytes),
            .slice_pitch = @intCast(required),
        };
        const create_texture = method(self.device.?, 5, *const fn (*anyopaque, *const Texture2DDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
        var texture: ?*anyopaque = null;
        if (create_texture(self.device.?, &desc, &initial, &texture) < 0) return error.D3D11ImageTextureFailed;
        errdefer release(texture);
        const create_view = method(self.device.?, 7, *const fn (*anyopaque, *anyopaque, ?*const anyopaque, *?*anyopaque) callconv(.winapi) i32);
        var view: ?*anyopaque = null;
        if (create_view(self.device.?, texture.?, null, &view) < 0) return error.D3D11ImageViewFailed;
        errdefer release(view);
        try self.images.append(self.a, .{
            .source = image,
            .id = image.id,
            .w = image.w,
            .h = image.h,
            .texture = texture.?,
            .view = view.?,
        });
        return view.?;
    }

    fn createDepthSurface(self: *Backend) !void {
        const desc = Texture2DDesc{
            .width = @intCast(self.width),
            .height = @intCast(self.height),
            .mip_levels = 1,
            .array_size = 1,
            .format = dxgi_format_d16_unorm,
            .sample_desc = .{ .count = 1, .quality = 0 },
            .usage = d3d11_usage_default,
            .bind_flags = d3d11_bind_depth_stencil,
            .cpu_access_flags = 0,
            .misc_flags = 0,
        };
        const create_tex = method(self.device.?, 5, *const fn (*anyopaque, *const Texture2DDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
        var tex: ?*anyopaque = null;
        if (create_tex(self.device.?, &desc, null, &tex) < 0) return error.D3D11DepthBufferFailed;
        errdefer release(tex);
        const create_dsv = method(self.device.?, 10, *const fn (*anyopaque, *anyopaque, ?*const anyopaque, *?*anyopaque) callconv(.winapi) i32);
        var dsv: ?*anyopaque = null;
        if (create_dsv(self.device.?, tex.?, null, &dsv) < 0) return error.D3D11DepthViewFailed;
        self.depth_texture = tex;
        self.depth_view = dsv;
    }

    fn ensure3DPipeline(self: *Backend) !void {
        if (self.depth_view == null) try self.createDepthSurface();
        if (self.depth_state == null) {
            const ds_desc = DepthStencilDesc{};
            const create_ds = method(self.device.?, 21, *const fn (*anyopaque, *const DepthStencilDesc, *?*anyopaque) callconv(.winapi) i32);
            var ds: ?*anyopaque = null;
            if (create_ds(self.device.?, &ds_desc, &ds) < 0) return error.D3D11DepthStateFailed;
            self.depth_state = ds;
        }
        if (self.raster_state_3d == null) {
            const rs_desc = RasterizerDesc{};
            const create_rs = method(self.device.?, 22, *const fn (*anyopaque, *const RasterizerDesc, *?*anyopaque) callconv(.winapi) i32);
            var rs: ?*anyopaque = null;
            if (create_rs(self.device.?, &rs_desc, &rs) < 0) return error.D3D11RasterStateFailed;
            self.raster_state_3d = rs;
        }
        const create_buffer = method(self.device.?, 3, *const fn (*anyopaque, *const BufferDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
        if (self.mesh_frame_cb == null) {
            const desc = BufferDesc{
                .byte_width = @sizeOf(MeshFrameConstants),
                .usage = d3d11_usage_default,
                .bind_flags = d3d11_bind_constant_buffer,
                .cpu_access_flags = 0,
                .misc_flags = 0,
                .structure_byte_stride = 0,
            };
            var buf: ?*anyopaque = null;
            if (create_buffer(self.device.?, &desc, null, &buf) < 0) return error.D3D11MeshBufferFailed;
            self.mesh_frame_cb = buf;
        }
        if (self.mesh_mat_cb == null) {
            const desc = BufferDesc{
                .byte_width = @sizeOf(MeshMaterialConstants),
                .usage = d3d11_usage_default,
                .bind_flags = d3d11_bind_constant_buffer,
                .cpu_access_flags = 0,
                .misc_flags = 0,
                .structure_byte_stride = 0,
            };
            var buf: ?*anyopaque = null;
            if (create_buffer(self.device.?, &desc, null, &buf) < 0) return error.D3D11MeshBufferFailed;
            self.mesh_mat_cb = buf;
        }
    }

    fn getOrUploadMesh(self: *Backend, mesh: *const r.MeshData) !*const GpuMesh {
        for (self.meshes.items) |*cached| {
            if (cached.source == mesh and cached.id == mesh.id) return cached;
        }
        if (mesh.vertices.len == 0 or mesh.indices.len == 0) return error.D3D11InvalidMesh;
        const t_upload = w.clockNow();
        defer devtrace.mark("DX11: modelo subido a la GPU en {d} ms ({d} vértices).", .{ devtrace.msSince(t_upload), mesh.vertices.len });

        const create_buffer = method(self.device.?, 3, *const fn (*anyopaque, *const BufferDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
        const create_srv = method(self.device.?, 7, *const fn (*anyopaque, *anyopaque, ?*const anyopaque, *?*anyopaque) callconv(.winapi) i32);
        const create_tex = method(self.device.?, 5, *const fn (*anyopaque, *const Texture2DDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);

        const v_bytes: u32 = @intCast(mesh.vertices.len * @sizeOf(r.MeshVertex));
        const vb_desc = BufferDesc{
            .byte_width = v_bytes,
            .usage = d3d11_usage_default,
            .bind_flags = d3d11_bind_shader_resource,
            .cpu_access_flags = 0,
            .misc_flags = d3d11_misc_buffer_structured,
            .structure_byte_stride = @sizeOf(r.MeshVertex),
        };
        const vb_init = SubresourceData{ .data = mesh.vertices.ptr, .row_pitch = 0, .slice_pitch = 0 };
        var vb: ?*anyopaque = null;
        if (create_buffer(self.device.?, &vb_desc, &vb_init, &vb) < 0) return error.D3D11MeshBufferFailed;
        errdefer release(vb);

        var v_srv: ?*anyopaque = null;
        if (create_srv(self.device.?, vb.?, null, &v_srv) < 0) return error.D3D11MeshViewFailed;
        errdefer release(v_srv);

        const i_bytes: u32 = @intCast(mesh.indices.len * @sizeOf(u32));
        const ib_desc = BufferDesc{
            .byte_width = i_bytes,
            .usage = d3d11_usage_default,
            .bind_flags = d3d11_bind_index_buffer,
            .cpu_access_flags = 0,
            .misc_flags = 0,
            .structure_byte_stride = 0,
        };
        const ib_init = SubresourceData{ .data = mesh.indices.ptr, .row_pitch = 0, .slice_pitch = 0 };
        var ib: ?*anyopaque = null;
        if (create_buffer(self.device.?, &ib_desc, &ib_init, &ib) < 0) return error.D3D11MeshBufferFailed;
        errdefer release(ib);

        const mat_textures = try self.a.alloc(GpuMaterialTex, mesh.materials.len);
        for (mat_textures) |*mt| mt.* = .{};
        errdefer {
            for (mat_textures) |mt| {
                release(mt.view);
                release(mt.texture);
            }
            self.a.free(mat_textures);
        }

        for (mesh.materials, 0..) |mat, mi| {
            if (mat.tex_w <= 0 or mat.tex_h <= 0 or mat.tex_bgra.len == 0) continue;
            const row_bytes: usize = @as(usize, @intCast(mat.tex_w)) * 4;
            const total_bytes = row_bytes * @as(usize, @intCast(mat.tex_h));
            if (mat.tex_bgra.len < total_bytes) continue;
            const tdesc = Texture2DDesc{
                .width = @intCast(mat.tex_w),
                .height = @intCast(mat.tex_h),
                .mip_levels = 1,
                .array_size = 1,
                .format = dxgi_format_b8g8r8a8_unorm,
                .sample_desc = .{ .count = 1, .quality = 0 },
                .usage = d3d11_usage_default,
                .bind_flags = d3d11_bind_shader_resource,
                .cpu_access_flags = 0,
                .misc_flags = 0,
            };
            const tinit = SubresourceData{
                .data = mat.tex_bgra.ptr,
                .row_pitch = @intCast(row_bytes),
                .slice_pitch = @intCast(total_bytes),
            };
            var tex: ?*anyopaque = null;
            if (create_tex(self.device.?, &tdesc, &tinit, &tex) < 0) return error.D3D11ImageTextureFailed;
            errdefer release(tex);
            var srv: ?*anyopaque = null;
            if (create_srv(self.device.?, tex.?, null, &srv) < 0) return error.D3D11ImageViewFailed;
            mat_textures[mi] = .{ .texture = tex, .view = srv };
        }

        try self.meshes.append(self.a, .{
            .source = mesh,
            .id = mesh.id,
            .vert_buffer = vb.?,
            .vert_view = v_srv.?,
            .index_buffer = ib.?,
            .mat_textures = mat_textures,
        });
        return &self.meshes.items[self.meshes.items.len - 1];
    }

    fn drawMeshOp(self: *Backend, draw: *const r.MeshDraw, all_bones: []const [16]f32, pipeline_3d: *bool) !void {
        const mesh = draw.mesh;
        if (mesh.primitives.len == 0) return;

        try self.ensure3DPipeline();
        const gpu_mesh = self.getOrUploadMesh(mesh) catch return;
        if (draw.uploaded_flag) |flag| flag.* = true;

        if (!pipeline_3d.*) {
            const set_targets = method(self.context.?, 33, *const fn (*anyopaque, u32, *const ?*anyopaque, ?*anyopaque) callconv(.winapi) void);
            const targets = [1]?*anyopaque{self.render_target.?};
            set_targets(self.context.?, 1, &targets[0], self.depth_view.?);

            const set_ds = method(self.context.?, 36, *const fn (*anyopaque, ?*anyopaque, u32) callconv(.winapi) void);
            set_ds(self.context.?, self.depth_state, 0);

            const set_rs = method(self.context.?, 43, *const fn (*anyopaque, ?*anyopaque) callconv(.winapi) void);
            set_rs(self.context.?, self.raster_state_3d);

            const set_vs = method(self.context.?, 11, *const fn (*anyopaque, ?*anyopaque, ?*const ?*anyopaque, u32) callconv(.winapi) void);
            set_vs(self.context.?, self.mesh_vs, null, 0);

            const set_ps = method(self.context.?, 9, *const fn (*anyopaque, ?*anyopaque, ?*const ?*anyopaque, u32) callconv(.winapi) void);
            set_ps(self.context.?, self.mesh_ps, null, 0);

            const vs_cbs = [1]?*anyopaque{self.mesh_frame_cb.?};
            const set_vs_cb = method(self.context.?, 7, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
            set_vs_cb(self.context.?, 1, 1, &vs_cbs[0]);

            const ps_cbs = [2]?*anyopaque{ self.mesh_frame_cb.?, self.mesh_mat_cb.? };
            const set_ps_cb = method(self.context.?, 16, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
            set_ps_cb(self.context.?, 1, 2, &ps_cbs[0]);

            pipeline_3d.* = true;
        }

        if (draw.clear_depth) {
            const clear_dsv = method(self.context.?, 53, *const fn (*anyopaque, *anyopaque, u32, f32, u8) callconv(.winapi) void);
            clear_dsv(self.context.?, self.depth_view.?, d3d11_clear_depth, 1.0, 0);
        }

        const vp = Viewport{
            .top_left_x = draw.viewport_x,
            .top_left_y = draw.viewport_y,
            .width = if (draw.viewport_w > 0) draw.viewport_w else @floatFromInt(self.width),
            .height = if (draw.viewport_h > 0) draw.viewport_h else @floatFromInt(self.height),
            .min_depth = 0,
            .max_depth = 1,
        };
        const set_viewport = method(self.context.?, 44, *const fn (*anyopaque, u32, *const Viewport) callconv(.winapi) void);
        set_viewport(self.context.?, 1, &vp);

        const v_srvs = [1]?*anyopaque{gpu_mesh.vert_view};
        const set_vs_views = method(self.context.?, 25, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
        set_vs_views(self.context.?, 3, 1, &v_srvs[0]);

        const set_ib = method(self.context.?, 19, *const fn (*anyopaque, ?*anyopaque, u32, u32) callconv(.winapi) void);
        set_ib(self.context.?, gpu_mesh.index_buffer, dxgi_format_r32_uint, 0);

        const bone_count = @min(@as(usize, draw.bone_count), r.max_mesh_bones);
        const water_enable: f32 = if (draw.time > 0.0 or draw.fog_amount > 0.0) 1.0 else 0.0;
        var frame_cb = MeshFrameConstants{
            .model = draw.model_mat,
            .view_proj = draw.view_proj,
            .light_alpha = .{ draw.light_dir[0], draw.light_dir[1], draw.light_dir[2], draw.alpha },
            .fog = .{ draw.fog_rgb[0], draw.fog_rgb[1], draw.fog_rgb[2], draw.fog_amount },
            .cam_pos = .{ draw.cam_pos[0], draw.cam_pos[1], draw.cam_pos[2], if (bone_count > 0) 1.0 else 0.0 },
            .water = .{ draw.time, draw.viewport_y, vp.height, water_enable },
            .bones = undefined,
        };
        const ident = [16]f32{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };
        for (0..r.max_mesh_bones) |bi| {
            if (bi < bone_count and @as(usize, draw.bone_offset) + bi < all_bones.len) {
                frame_cb.bones[bi] = all_bones[@as(usize, draw.bone_offset) + bi];
            } else {
                frame_cb.bones[bi] = ident;
            }
        }
        const update = method(self.context.?, 48, *const fn (*anyopaque, *anyopaque, u32, ?*const Box, ?*const anyopaque, u32, u32) callconv(.winapi) void);
        update(self.context.?, self.mesh_frame_cb.?, 0, null, &frame_cb, 0, 0);

        const set_ps_views = method(self.context.?, 8, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
        const draw_indexed = method(self.context.?, 12, *const fn (*anyopaque, u32, u32, i32) callconv(.winapi) void);

        for (mesh.primitives) |prim| {
            if (prim.index_count < 3) continue;
            const mat = if (prim.material < mesh.materials.len) mesh.materials[prim.material] else r.MeshMaterial{};
            const tex_view: ?*anyopaque = if (prim.material < gpu_mesh.mat_textures.len) gpu_mesh.mat_textures[prim.material].view else null;
            const has_tex: f32 = if (tex_view != null) 1.0 else 0.0;
            const is_emissive = (mat.emissive[0] + mat.emissive[1] + mat.emissive[2]) > 0.2;
            const spec_strength: f32 = if (is_emissive) 0.0 else if (mat.clearcoat > 0.5) 0.72 else 0.34;
            const spec_power: f32 = if (mat.clearcoat > 0.5) 96.0 else 36.0;
            const rim_strength: f32 = if (is_emissive or mat.clearcoat > 0.5) 0.0 else 0.32;
            const mat_cb = MeshMaterialConstants{
                .base_color = mat.base_color,
                .emissive_has_tex = .{ mat.emissive[0], mat.emissive[1], mat.emissive[2], has_tex },
                .params = .{ spec_strength, spec_power, rim_strength, 0 },
            };
            update(self.context.?, self.mesh_mat_cb.?, 0, null, &mat_cb, 0, 0);
            if (tex_view != null) {
                const ps_views = [1]?*anyopaque{tex_view};
                set_ps_views(self.context.?, 2, 1, &ps_views[0]);
            }
            draw_indexed(self.context.?, prim.index_count, prim.index_start, 0);
        }
    }
};

const iid_dxgi_device = Guid{
    .data1 = 0x77db970f,
    .data2 = 0x6276,
    .data3 = 0x48ba,
    .data4 = .{ 0xba, 0x28, 0x07, 0x01, 0x43, 0xb4, 0x39, 0x2c },
};

const iid_dxgi_factory = Guid{
    .data1 = 0x7b7166ec,
    .data2 = 0x21c7,
    .data3 = 0x44ae,
    .data4 = .{ 0xb2, 0x1a, 0xc9, 0xae, 0x32, 0x1a, 0xe3, 0x69 },
};

const iid_dxgi_factory2 = Guid{
    .data1 = 0x50c83a1c,
    .data2 = 0xe072,
    .data3 = 0x4c48,
    .data4 = .{ 0x87, 0xb0, 0x36, 0x30, 0xfa, 0x36, 0xa6, 0xd0 },
};

fn queryInterface(object: *anyopaque, iid: *const Guid) ?*anyopaque {
    const query = method(object, 0, *const fn (*anyopaque, *const Guid, *?*anyopaque) callconv(.winapi) i32);
    var out: ?*anyopaque = null;
    if (query(object, iid, &out) < 0) return null;
    return out;
}

fn makeSwapChainDesc(hwnd: w.HWND, width: i32, height: i32) SwapChainDesc {
    return .{
        .buffer_desc = .{
            .width = @intCast(width),
            .height = @intCast(height),
            .refresh_rate = .{ .numerator = 0, .denominator = 1 },
            .format = dxgi_format_b8g8r8a8_unorm,
            .scanline_ordering = 0,
            .scaling = 0,
        },
        .sample_desc = .{ .count = 1, .quality = 0 },
        .buffer_usage = dxgi_usage_render_target_output,
        .buffer_count = 2,
        .output_window = hwnd,
        .windowed = 1,
        .swap_effect = dxgi_swap_effect_discard,
        .flags = 0,
    };
}

fn compileShader(compile: CompileShader, source: *const anyopaque, source_len: usize, entry: [*:0]const u8, target: [*:0]const u8, flags: u32) !*anyopaque {
    var code: ?*anyopaque = null;
    var errors: ?*anyopaque = null;
    const t0 = w.clockNow();
    const hr = compile(source, source_len, null, null, null, entry, target, flags, 0, &code, &errors);
    devtrace.mark("DX11: shader {s} compilado en {d} ms.", .{ entry, devtrace.msSince(t0) });
    defer release(errors);
    if (hr < 0) {
        release(code);
        return error.D3DShaderCompilationFailed;
    }
    return code orelse error.D3DShaderCompilationFailed;
}

/// One embedded shader's bytecode; the caller frees it with `a`.
fn inflateShader(a: std.mem.Allocator, s: shaders.Shader) ![]u8 {
    const out = try a.alloc(u8, s.size);
    errdefer a.free(out);
    var in = std.io.fixedBufferStream(s.deflated);
    var sink = std.io.fixedBufferStream(out);
    std.compress.flate.decompress(in.reader(), sink.writer()) catch return error.D3D11ShaderBytecodeDamaged;
    if (sink.pos != s.size) return error.D3D11ShaderBytecodeDamaged;
    return out;
}

fn blobBytes(blob: *anyopaque) []const u8 {
    const get_pointer = method(blob, 3, *const fn (*anyopaque) callconv(.winapi) [*]const u8);
    const get_size = method(blob, 4, *const fn (*anyopaque) callconv(.winapi) usize);
    return get_pointer(blob)[0..get_size(blob)];
}

fn method(object: *anyopaque, index: usize, comptime Fn: type) Fn {
    const com: *const ComObject = @ptrCast(@alignCast(object));
    return @ptrCast(@alignCast(com.vtable[index]));
}

fn release(object: ?*anyopaque) void {
    if (object) |com| {
        const release_method = method(com, 2, *const fn (*anyopaque) callconv(.winapi) u32);
        _ = release_method(com);
    }
}

fn featureLevelName(level: u32) []const u8 {
    return switch (level) {
        0xb100 => "Direct3D 11.1",
        0xb000 => "Direct3D 11.0",
        0xa100 => "Direct3D 10.1",
        0xa000 => "Direct3D 10.0",
        else => "Direct3D 11",
    };
}

test "DX11 HLSL vertex and pixel shaders compile" {
    const compiler = w.LoadLibraryExW(w.utf16z("d3dcompiler_47.dll"), null, w.LOAD_LIBRARY_SEARCH_SYSTEM32) orelse return error.SkipZigTest;
    defer _ = w.FreeLibrary(compiler);
    const compile = @as(CompileShader, @ptrCast(w.GetProcAddress(compiler, "D3DCompile") orelse return error.SkipZigTest));
    const source: *const anyopaque = @ptrCast(shader_source.ptr);
    const flags = d3d11_compile_enable_strictness | d3d11_compile_optimization_level3;
    const vertex = try compileShader(compile, source, shader_source.len, "vsMain", "vs_5_0", flags);
    defer release(vertex);
    const pixel = try compileShader(compile, source, shader_source.len, "psMain", "ps_5_0", flags);
    defer release(pixel);
    const mesh_vertex = try compileShader(compile, source, shader_source.len, "vsMesh", "vs_5_0", flags);
    defer release(mesh_vertex);
    const mesh_pixel = try compileShader(compile, source, shader_source.len, "psMesh", "ps_5_0", flags);
    defer release(mesh_pixel);
    // The bytecode the build embedded is exactly what the source compiles to now.
    if (shaders.compiled) {
        const a = std.testing.allocator;
        inline for (.{ .{ vertex, shaders.vs_main }, .{ pixel, shaders.ps_main }, .{ mesh_vertex, shaders.vs_mesh }, .{ mesh_pixel, shaders.ps_mesh } }) |pair| {
            const embedded = try inflateShader(a, pair[1]);
            defer a.free(embedded);
            try std.testing.expectEqualSlices(u8, blobBytes(pair[0]), embedded);
        }
    }
}

fn smokeWindowProc(hwnd: w.HWND, message: u32, wparam: w.WPARAM, lparam: w.LPARAM) callconv(.winapi) w.LRESULT {
    return w.DefWindowProcW(hwnd, message, wparam, lparam);
}

test "DX11 draws quad and image ops from separate ranges" {
    const instance = w.GetModuleHandleW(null) orelse return error.ModuleUnavailable;
    const class_name = w.utf16z("GolayoutDx11DrawSmoke");
    const wnd_class = w.WNDCLASSEXW{
        .cbSize = @sizeOf(w.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = smokeWindowProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = instance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = class_name,
        .hIconSm = null,
    };
    if (w.RegisterClassExW(&wnd_class) == 0) return error.WindowClassRegistrationFailed;
    defer _ = w.UnregisterClassW(class_name, instance);

    const hwnd = w.CreateWindowExW(0, class_name, class_name, 0, 0, 0, 128, 64, null, null, instance, null) orelse return error.WindowCreationFailed;
    defer _ = w.DestroyWindow(hwnd);

    var backend = try Backend.init(std.testing.allocator, hwnd, 128, 64);
    defer backend.deinit();
    var renderer = r.Renderer.init(std.testing.allocator);
    defer renderer.deinit();

    renderer.begin(128, 64, 1);
    renderer.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });
    renderer.rect(8, 8, 32, 32, 0, 0, .{ .r = 1, .g = 0, .b = 0, .a = 1 }, .{});
    renderer.flush();
    var image = r.Image{ .w = 1, .h = 1, .bgra = &.{ 0, 255, 0, 255 } };
    renderer.drawImage(48, 8, 16, 16, &image);
    renderer.rect(80, 8, 32, 32, 0, 0, .{ .r = 0, .g = 0, .b = 1, .a = 1 }, .{});
    try backend.drawFrame(&renderer);

    const get_buffer = method(backend.swap_chain.?, 9, *const fn (*anyopaque, u32, *const Guid, *?*anyopaque) callconv(.winapi) i32);
    const texture_iid = Guid{
        .data1 = 0x6f15aaf2,
        .data2 = 0xd208,
        .data3 = 0x4e89,
        .data4 = .{ 0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c },
    };
    var back_buffer: ?*anyopaque = null;
    if (get_buffer(backend.swap_chain.?, 0, &texture_iid, &back_buffer) < 0) return error.D3D11BackBufferUnavailable;
    defer release(back_buffer);

    const staging_desc = Texture2DDesc{
        .width = 128,
        .height = 64,
        .mip_levels = 1,
        .array_size = 1,
        .format = dxgi_format_b8g8r8a8_unorm,
        .sample_desc = .{ .count = 1, .quality = 0 },
        .usage = 3,
        .bind_flags = 0,
        .cpu_access_flags = 0x20000,
        .misc_flags = 0,
    };
    const create_texture = method(backend.device.?, 5, *const fn (*anyopaque, *const Texture2DDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
    var staging: ?*anyopaque = null;
    if (create_texture(backend.device.?, &staging_desc, null, &staging) < 0) return error.D3D11ReadbackTextureFailed;
    defer release(staging);

    const unbind_targets = method(backend.context.?, 33, *const fn (*anyopaque, u32, ?*const ?*anyopaque, ?*anyopaque) callconv(.winapi) void);
    unbind_targets(backend.context.?, 0, null, null);
    const copy = method(backend.context.?, 47, *const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.winapi) void);
    copy(backend.context.?, staging.?, back_buffer.?);

    const MappedSubresource = extern struct {
        data: ?*anyopaque,
        row_pitch: u32,
        depth_pitch: u32,
    };
    var mapped: MappedSubresource = undefined;
    const map = method(backend.context.?, 14, *const fn (*anyopaque, *anyopaque, u32, u32, u32, *MappedSubresource) callconv(.winapi) i32);
    if (map(backend.context.?, staging.?, 0, 1, 0, &mapped) < 0) return error.D3D11ReadbackMapFailed;
    defer {
        const unmap = method(backend.context.?, 15, *const fn (*anyopaque, *anyopaque, u32) callconv(.winapi) void);
        unmap(backend.context.?, staging.?, 0);
    }

    const pixels: [*]const u8 = @ptrCast(mapped.data orelse return error.D3D11ReadbackEmpty);
    const red = pixels[16 * mapped.row_pitch + 16 * 4 ..][0..4];
    const green = pixels[16 * mapped.row_pitch + 56 * 4 ..][0..4];
    const blue = pixels[16 * mapped.row_pitch + 96 * 4 ..][0..4];
    try std.testing.expect(red[2] > 200 and red[1] < 40 and red[0] < 40);
    try std.testing.expect(green[1] > 200 and green[2] < 40 and green[0] < 40);
    try std.testing.expect(blue[0] > 200 and blue[1] < 40 and blue[2] < 40);
}

test "DX11 draws 3D mesh with depth buffer and restores 2D pipeline" {
    const instance = w.GetModuleHandleW(null) orelse return error.ModuleUnavailable;
    const class_name = w.utf16z("GolayoutDx11MeshSmoke");
    const wnd_class = w.WNDCLASSEXW{
        .cbSize = @sizeOf(w.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = smokeWindowProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = instance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = class_name,
        .hIconSm = null,
    };
    if (w.RegisterClassExW(&wnd_class) == 0) return error.WindowClassRegistrationFailed;
    defer _ = w.UnregisterClassW(class_name, instance);

    const hwnd = w.CreateWindowExW(0, class_name, class_name, 0, 0, 0, 128, 64, null, null, instance, null) orelse return error.WindowCreationFailed;
    defer _ = w.DestroyWindow(hwnd);

    var backend = try Backend.init(std.testing.allocator, hwnd, 128, 64);
    defer backend.deinit();
    var renderer = r.Renderer.init(std.testing.allocator);
    defer renderer.deinit();

    const verts = [_]r.MeshVertex{
        .{ .pos = .{ -0.6, -0.6, 0.5 }, .joints = 0, .nrm = .{ 0, 0, 1 }, .weights = 255, .uv = .{ 0, 0 } },
        .{ .pos = .{ 0.6, -0.6, 0.5 }, .joints = 0, .nrm = .{ 0, 0, 1 }, .weights = 255, .uv = .{ 1, 0 } },
        .{ .pos = .{ 0.0, 0.6, 0.5 }, .joints = 0, .nrm = .{ 0, 0, 1 }, .weights = 255, .uv = .{ 0.5, 1 } },
    };
    const idxs = [_]u32{ 0, 1, 2 };
    const prims = [_]r.MeshPrimitive{.{ .index_start = 0, .index_count = 3, .material = 0 }};
    const mats = [_]r.MeshMaterial{.{ .base_color = .{ 0.1, 0.85, 0.95, 1.0 }, .emissive = .{ 0.1, 0.4, 0.5, 1 } }};
    const mesh_data = r.MeshData{
        .id = 42,
        .vertices = &verts,
        .indices = &idxs,
        .primitives = &prims,
        .materials = &mats,
    };
    const ident = [16]f32{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };

    renderer.begin(128, 64, 1);
    renderer.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });
    renderer.drawMesh(.{
        .mesh = &mesh_data,
        .model_mat = ident,
        .view_proj = ident,
        .cam_pos = .{ 0, 0, 2 },
        .light_dir = .{ 0, 0, 1 },
        .clear_depth = true,
    }, &.{});
    renderer.rect(4, 4, 16, 16, 0, 0, .{ .r = 1, .g = 0, .b = 0, .a = 1 }, .{});
    try backend.drawFrame(&renderer);

    const get_buffer = method(backend.swap_chain.?, 9, *const fn (*anyopaque, u32, *const Guid, *?*anyopaque) callconv(.winapi) i32);
    const texture_iid = Guid{
        .data1 = 0x6f15aaf2,
        .data2 = 0xd208,
        .data3 = 0x4e89,
        .data4 = .{ 0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c },
    };
    var back_buffer: ?*anyopaque = null;
    if (get_buffer(backend.swap_chain.?, 0, &texture_iid, &back_buffer) < 0) return error.D3D11BackBufferUnavailable;
    defer release(back_buffer);

    const staging_desc = Texture2DDesc{
        .width = 128,
        .height = 64,
        .mip_levels = 1,
        .array_size = 1,
        .format = dxgi_format_b8g8r8a8_unorm,
        .sample_desc = .{ .count = 1, .quality = 0 },
        .usage = 3,
        .bind_flags = 0,
        .cpu_access_flags = 0x20000,
        .misc_flags = 0,
    };
    const create_texture = method(backend.device.?, 5, *const fn (*anyopaque, *const Texture2DDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
    var staging: ?*anyopaque = null;
    if (create_texture(backend.device.?, &staging_desc, null, &staging) < 0) return error.D3D11ReadbackTextureFailed;
    defer release(staging);

    const unbind_targets = method(backend.context.?, 33, *const fn (*anyopaque, u32, ?*const ?*anyopaque, ?*anyopaque) callconv(.winapi) void);
    unbind_targets(backend.context.?, 0, null, null);
    const copy = method(backend.context.?, 47, *const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.winapi) void);
    copy(backend.context.?, staging.?, back_buffer.?);

    const MappedSubresource = extern struct {
        data: ?*anyopaque,
        row_pitch: u32,
        depth_pitch: u32,
    };
    var mapped: MappedSubresource = undefined;
    const map = method(backend.context.?, 14, *const fn (*anyopaque, *anyopaque, u32, u32, u32, *MappedSubresource) callconv(.winapi) i32);
    if (map(backend.context.?, staging.?, 0, 1, 0, &mapped) < 0) return error.D3D11ReadbackMapFailed;
    defer {
        const unmap = method(backend.context.?, 15, *const fn (*anyopaque, *anyopaque, u32) callconv(.winapi) void);
        unmap(backend.context.?, staging.?, 0);
    }

    const pixels: [*]const u8 = @ptrCast(mapped.data orelse return error.D3D11ReadbackEmpty);
    const tri_center = pixels[32 * mapped.row_pitch + 64 * 4 ..][0..4];
    const red_2d = pixels[10 * mapped.row_pitch + 10 * 4 ..][0..4];
    // 3D cyan triangle rendered in center, 2D red rect rendered on top afterwards.
    try std.testing.expect(tri_center[0] > 120 and tri_center[1] > 100);
    try std.testing.expect(red_2d[2] > 200 and red_2d[1] < 40 and red_2d[0] < 40);
}

test "DX11 draws frosted glass card with backdrop blur" {
    const instance = w.GetModuleHandleW(null) orelse return error.ModuleUnavailable;
    const class_name = w.utf16z("GolayoutDx11GlassSmoke");
    const wnd_class = w.WNDCLASSEXW{
        .cbSize = @sizeOf(w.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = smokeWindowProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = instance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = class_name,
        .hIconSm = null,
    };
    if (w.RegisterClassExW(&wnd_class) == 0) return error.WindowClassRegistrationFailed;
    defer _ = w.UnregisterClassW(class_name, instance);

    const hwnd = w.CreateWindowExW(0, class_name, class_name, 0, 0, 0, 128, 64, null, null, instance, null) orelse return error.WindowCreationFailed;
    defer _ = w.DestroyWindow(hwnd);

    var backend = try Backend.init(std.testing.allocator, hwnd, 128, 64);
    defer backend.deinit();
    var renderer = r.Renderer.init(std.testing.allocator);
    defer renderer.deinit();

    renderer.begin(128, 64, 1);
    renderer.clearColor(.{ .r = 0.02, .g = 0.12, .b = 0.24, .a = 1 });
    // Bright cyan stripe on left half behind the glass card to verify live blur transmission.
    renderer.rect(0, 0, 64, 64, 0, 0, .{ .r = 0.1, .g = 0.85, .b = 1.0, .a = 1 }, .{});
    renderer.glassCard(
        24,
        12,
        80,
        40,
        .{ .tl = 10, .tr = 10, .br = 10, .bl = 10 },
        1.5,
        .{ .r = 0.02 * 0.6, .g = 0.10 * 0.6, .b = 0.20 * 0.6, .a = 0.6 },
        .{ .r = 0.35 * 0.8, .g = 0.70 * 0.8, .b = 0.95 * 0.8, .a = 0.8 },
        12,
        1.0,
    );
    try backend.drawFrame(&renderer);

    const pixels = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(pixels);
    // Left interior of glass sits over bright cyan; right interior sits over dark ocean -> left must be brighter.
    const left_glass = pixels[(32 * 128 + 40) * 4 ..][0..4];
    const right_glass = pixels[(32 * 128 + 88) * 4 ..][0..4];
    try std.testing.expect(left_glass[0] > right_glass[0] + 25);
    try std.testing.expect(left_glass[1] > right_glass[1] + 25);
}

test "DX11 typed-letter ripple shows a ring, fades at the cut edge and ends clean" {
    const instance = w.GetModuleHandleW(null) orelse return error.ModuleUnavailable;
    const class_name = w.utf16z("GolayoutDx11RippleSmoke");
    const wnd_class = w.WNDCLASSEXW{
        .cbSize = @sizeOf(w.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = smokeWindowProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = instance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = class_name,
        .hIconSm = null,
    };
    if (w.RegisterClassExW(&wnd_class) == 0) return error.WindowClassRegistrationFailed;
    defer _ = w.UnregisterClassW(class_name, instance);

    const hwnd = w.CreateWindowExW(0, class_name, class_name, 0, 0, 0, 128, 64, null, null, instance, null) orelse return error.WindowCreationFailed;
    defer _ = w.DestroyWindow(hwnd);

    var backend = try Backend.init(std.testing.allocator, hwnd, 128, 64);
    defer backend.deinit();
    var renderer = r.Renderer.init(std.testing.allocator);
    defer renderer.deinit();
    renderer.gpu_active = true;

    const background = r.Color{ .r = 0.02, .g = 0.12, .b = 0.24, .a = 1 };
    const blue = 0;
    const at = struct {
        fn px(pixels: []const u8, x: usize, y: usize) u8 {
            return pixels[(y * 128 + x) * 4 + blue];
        }
    }.px;

    // The letter sits 10 px right of the text box's left edge; the ring reaches 24 px.
    renderer.begin(128, 64, 1);
    renderer.clearColor(background);
    try backend.drawFrame(&renderer);
    const bare = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(bare);

    renderer.begin(128, 64, 1);
    renderer.clearColor(background);
    renderer.waterLetterPulse(64, 32, 24, 0.35, 1.3, 54, 0, 128, 64);
    try backend.drawFrame(&renderer);
    const mid = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(mid);

    // A third into its life the ring is about 15 px out along the line.
    var ring: u8 = 0;
    for (74..86) |x| ring = @max(ring, at(mid, x, 32));
    try std.testing.expect(ring > at(bare, 80, 32) + 15);
    // Where the quad was cut, the ripple has faded out: no straight edge.
    for (0..64) |y| try std.testing.expect(at(mid, 54, y) <= at(bare, 54, y) + 3);

    renderer.begin(128, 64, 1);
    renderer.clearColor(background);
    renderer.waterLetterPulse(64, 32, 24, 1.0, 1.3, 54, 0, 128, 64);
    try backend.drawFrame(&renderer);
    const done = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(done);
    for (0..64) |y| {
        for (40..90) |x| try std.testing.expect(at(done, x, y) <= at(bare, x, y) + 1);
    }
}

test "DX11 pan swipe smears the picture drawn before it along the pan" {
    const instance = w.GetModuleHandleW(null) orelse return error.ModuleUnavailable;
    const class_name = w.utf16z("GolayoutDx11SwipeSmoke");
    const wnd_class = w.WNDCLASSEXW{
        .cbSize = @sizeOf(w.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = smokeWindowProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = instance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = class_name,
        .hIconSm = null,
    };
    if (w.RegisterClassExW(&wnd_class) == 0) return error.WindowClassRegistrationFailed;
    defer _ = w.UnregisterClassW(class_name, instance);

    const hwnd = w.CreateWindowExW(0, class_name, class_name, 0, 0, 0, 128, 64, null, null, instance, null) orelse return error.WindowCreationFailed;
    defer _ = w.DestroyWindow(hwnd);

    var backend = try Backend.init(std.testing.allocator, hwnd, 128, 64);
    defer backend.deinit();
    var renderer = r.Renderer.init(std.testing.allocator);
    defer renderer.deinit();
    renderer.gpu_active = true;

    const background = r.Color{ .r = 0.02, .g = 0.12, .b = 0.24, .a = 1 };
    const stripe = r.Color{ .r = 0.1, .g = 0.85, .b = 1.0, .a = 1 };
    // A still frame: the stripe ends sharply.
    renderer.begin(128, 64, 1);
    renderer.clearColor(background);
    renderer.rect(60, 0, 8, 64, 0, 0, stripe, .{});
    renderer.panSwipe(0, 0, 128, 64, 32, 0, 0, 0);
    try backend.drawFrame(&renderer);
    const still = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(still);

    // At full pan speed the stripe smears 16 px to each side; far from it the water stays dark.
    renderer.begin(128, 64, 1);
    renderer.clearColor(background);
    renderer.rect(60, 0, 8, 64, 0, 0, stripe, .{});
    renderer.panSwipe(0, 0, 128, 64, 32, 1, 0, 0);
    try backend.drawFrame(&renderer);
    const moving = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(moving);

    const green = 1;
    const at = struct {
        fn px(pixels: []const u8, x: usize) u8 {
            return pixels[(32 * 128 + x) * 4 + green];
        }
    }.px;
    try std.testing.expect(at(still, 74) < 40);
    try std.testing.expect(at(moving, 74) > at(still, 74) + 25);
    try std.testing.expect(at(moving, 54) > at(still, 54) + 25);
    try std.testing.expect(at(moving, 64) < at(still, 64));
    try std.testing.expect(at(moving, 20) < 50);

    // Half way through the pan the blade of light crosses the middle; the sides stay dark.
    renderer.begin(128, 64, 1);
    renderer.clearColor(background);
    renderer.panSwipeLight(0, 0, 128, 64, 32, 1, 0.5, 0);
    try backend.drawFrame(&renderer);
    const lit = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(lit);
    try std.testing.expect(at(lit, 64) > at(still, 20) + 40);
    try std.testing.expect(at(lit, 10) < at(still, 20) + 15);
}

/// Copies the back buffer into a new BGRA8 array of `width` x `height` pixels, rows packed.
fn readBackBuffer(backend: *Backend, a: std.mem.Allocator, width: u32, height: u32) ![]u8 {
    const get_buffer = method(backend.swap_chain.?, 9, *const fn (*anyopaque, u32, *const Guid, *?*anyopaque) callconv(.winapi) i32);
    const texture_iid = Guid{
        .data1 = 0x6f15aaf2,
        .data2 = 0xd208,
        .data3 = 0x4e89,
        .data4 = .{ 0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c },
    };
    var back_buffer: ?*anyopaque = null;
    if (get_buffer(backend.swap_chain.?, 0, &texture_iid, &back_buffer) < 0) return error.D3D11BackBufferUnavailable;
    defer release(back_buffer);

    const staging_desc = Texture2DDesc{
        .width = width,
        .height = height,
        .mip_levels = 1,
        .array_size = 1,
        .format = dxgi_format_b8g8r8a8_unorm,
        .sample_desc = .{ .count = 1, .quality = 0 },
        .usage = 3,
        .bind_flags = 0,
        .cpu_access_flags = 0x20000,
        .misc_flags = 0,
    };
    const create_texture = method(backend.device.?, 5, *const fn (*anyopaque, *const Texture2DDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
    var staging: ?*anyopaque = null;
    if (create_texture(backend.device.?, &staging_desc, null, &staging) < 0) return error.D3D11ReadbackTextureFailed;
    defer release(staging);

    const unbind_targets = method(backend.context.?, 33, *const fn (*anyopaque, u32, ?*const ?*anyopaque, ?*anyopaque) callconv(.winapi) void);
    unbind_targets(backend.context.?, 0, null, null);
    const copy = method(backend.context.?, 47, *const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.winapi) void);
    copy(backend.context.?, staging.?, back_buffer.?);

    const MappedSubresource = extern struct {
        data: ?*anyopaque,
        row_pitch: u32,
        depth_pitch: u32,
    };
    var mapped: MappedSubresource = undefined;
    const map = method(backend.context.?, 14, *const fn (*anyopaque, *anyopaque, u32, u32, u32, *MappedSubresource) callconv(.winapi) i32);
    if (map(backend.context.?, staging.?, 0, 1, 0, &mapped) < 0) return error.D3D11ReadbackMapFailed;
    defer {
        const unmap = method(backend.context.?, 15, *const fn (*anyopaque, *anyopaque, u32) callconv(.winapi) void);
        unmap(backend.context.?, staging.?, 0);
    }

    const src: [*]const u8 = @ptrCast(mapped.data orelse return error.D3D11ReadbackEmpty);
    const row_bytes = @as(usize, width) * 4;
    const out = try a.alloc(u8, row_bytes * height);
    for (0..height) |y| @memcpy(out[y * row_bytes ..][0..row_bytes], src[y * mapped.row_pitch ..][0..row_bytes]);
    return out;
}
