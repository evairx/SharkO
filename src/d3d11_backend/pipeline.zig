const std = @import("std");
const build_options = @import("build_options");
const w = @import("../win32.zig");
const r = @import("../renderer.zig");
const devtrace = @import("../devtrace.zig");
const shaders = @import("d3d11_shaders");
const d3d11_backend = @import("../d3d11_backend.zig");
const types = @import("types.zig");
const com = @import("com.zig");
const shader_source = build_options.d3d11_shader_source;
const atlas_size = r.atlas_size;
const initial_quad_capacity = d3d11_backend.initial_quad_capacity;
const dxgi_format_b8g8r8a8_unorm = d3d11_backend.dxgi_format_b8g8r8a8_unorm;
const dxgi_format_r8_unorm = d3d11_backend.dxgi_format_r8_unorm;
const d3d11_bind_constant_buffer = d3d11_backend.d3d11_bind_constant_buffer;
const d3d11_bind_shader_resource = d3d11_backend.d3d11_bind_shader_resource;
const d3d11_usage_default = d3d11_backend.d3d11_usage_default;
const d3d11_misc_buffer_structured = d3d11_backend.d3d11_misc_buffer_structured;
const d3d11_blend_one = d3d11_backend.d3d11_blend_one;
const d3d11_blend_inv_src_alpha = d3d11_backend.d3d11_blend_inv_src_alpha;
const d3d11_blend_op_add = d3d11_backend.d3d11_blend_op_add;
const d3d11_filter_min_mag_mip_linear = d3d11_backend.d3d11_filter_min_mag_mip_linear;
const d3d11_texture_address_clamp = d3d11_backend.d3d11_texture_address_clamp;
const d3d11_compile_enable_strictness = d3d11_backend.d3d11_compile_enable_strictness;
const d3d11_compile_optimization_level3 = d3d11_backend.d3d11_compile_optimization_level3;
const dxgi_swap_effect_flip_discard = d3d11_backend.dxgi_swap_effect_flip_discard;
const dxgi_scaling_none = d3d11_backend.dxgi_scaling_none;
const dxgi_alpha_mode_ignore = d3d11_backend.dxgi_alpha_mode_ignore;
const dxgi_mwa_no_alt_enter = d3d11_backend.dxgi_mwa_no_alt_enter;
const dxgi_mwa_no_window_changes = d3d11_backend.dxgi_mwa_no_window_changes;
const dxgi_usage_render_target_output = d3d11_backend.dxgi_usage_render_target_output;
const Guid = types.Guid;
const SwapChainDesc = types.SwapChainDesc;
const SwapChainDesc1 = types.SwapChainDesc1;
const Texture2DDesc = types.Texture2DDesc;
const Box = types.Box;
const SubresourceData = types.SubresourceData;
const BufferDesc = types.BufferDesc;
const BlendTargetDesc = types.BlendTargetDesc;
const BlendDesc = types.BlendDesc;
const SamplerDesc = types.SamplerDesc;
const CompileShader = types.CompileShader;
const AdapterDesc = types.AdapterDesc;
const Backend = d3d11_backend.Backend;
const iid_dxgi_device = com.iid_dxgi_device;
const iid_dxgi_factory = com.iid_dxgi_factory;
const iid_dxgi_factory2 = com.iid_dxgi_factory2;
const iid_dxgi_swap_chain2 = com.iid_dxgi_swap_chain2;
const dxgi_swap_chain_flag_frame_latency_waitable: u32 = 0x40;
const queryInterface = com.queryInterface;
const makeSwapChainDesc = com.makeSwapChainDesc;
const compileShader = com.compileShader;
const inflateShader = com.inflateShader;
const blobBytes = com.blobBytes;
const method = com.method;
const release = com.release;

pub fn createSwapChain(self: *Backend, width: i32, height: i32) !void {
    const dxgi_device = queryInterface(self.device.?, &iid_dxgi_device) orelse return error.D3D11NoSwapChain;
    defer release(dxgi_device);
    const get_adapter = method(dxgi_device, 7, *const fn (*anyopaque, *?*anyopaque) callconv(.winapi) i32);
    var adapter: ?*anyopaque = null;
    if (get_adapter(dxgi_device, &adapter) < 0) return error.D3D11NoSwapChain;
    defer release(adapter);
    self.readAdapterName(adapter.?);
    const set_max_latency = method(dxgi_device, 12, *const fn (*anyopaque, u32) callconv(.winapi) i32);
    _ = set_max_latency(dxgi_device, 1);

    const get_parent = method(adapter.?, 6, *const fn (*anyopaque, *const Guid, *?*anyopaque) callconv(.winapi) i32);
    var factory: ?*anyopaque = null;
    if (get_parent(adapter.?, &iid_dxgi_factory2, &factory) < 0) factory = null;
    if (factory == null) {
        if (get_parent(adapter.?, &iid_dxgi_factory, &factory) < 0 or factory == null) return error.D3D11NoSwapChain;
    }
    defer release(factory);

    if (!self.tryFlipSwapChain(factory.?, width, height, dxgi_swap_chain_flag_frame_latency_waitable) and
        !self.tryFlipSwapChain(factory.?, width, height, 0))
    {
        try self.createBitbltSwapChain(factory.?, width, height);
    }
    self.takeFrameLatencyWait();
    const associate = method(factory.?, 8, *const fn (*anyopaque, w.HWND, u32) callconv(.winapi) i32);
    _ = associate(factory.?, self.hwnd, dxgi_mwa_no_window_changes | dxgi_mwa_no_alt_enter);
}

pub fn readAdapterName(self: *Backend, adapter: *anyopaque) void {
    const get_desc = method(adapter, 8, *const fn (*anyopaque, *AdapterDesc) callconv(.winapi) i32);
    var desc: AdapterDesc = undefined;
    self.adapter_name_len = 0;
    if (get_desc(adapter, &desc) < 0) return;
    const len = std.mem.indexOfScalar(u16, &desc.description, 0) orelse desc.description.len;
    const n = std.unicode.utf16LeToUtf8(&self.adapter_name, desc.description[0..len]) catch return;
    self.adapter_name_len = std.mem.trimRight(u8, self.adapter_name[0..n], " ").len;
}

pub fn takeFrameLatencyWait(self: *Backend) void {
    if (self.swap_chain_flags & dxgi_swap_chain_flag_frame_latency_waitable == 0) return;
    const chain2 = queryInterface(self.swap_chain.?, &iid_dxgi_swap_chain2) orelse return;
    defer release(chain2);
    const set_latency = method(chain2, 31, *const fn (*anyopaque, u32) callconv(.winapi) i32);
    if (set_latency(chain2, 1) < 0) return;
    const get_wait = method(chain2, 33, *const fn (*anyopaque) callconv(.winapi) ?w.HANDLE);
    self.frame_wait = get_wait(chain2);
}

pub fn tryFlipSwapChain(self: *Backend, factory: *anyopaque, width: i32, height: i32, flags: u32) bool {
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
        .flags = flags,
    };
    const create = method(factory, 15, *const fn (*anyopaque, *anyopaque, w.HWND, *const SwapChainDesc1, ?*const anyopaque, ?*anyopaque, *?*anyopaque) callconv(.winapi) i32);
    var swap_chain: ?*anyopaque = null;
    if (create(factory, self.device.?, self.hwnd, &desc, null, null, &swap_chain) < 0) return false;
    self.swap_chain = swap_chain orelse return false;
    self.swap_chain_flags = flags;
    return true;
}

pub fn createBitbltSwapChain(self: *Backend, factory: *anyopaque, width: i32, height: i32) !void {
    const desc = makeSwapChainDesc(self.hwnd, width, height);
    const create = method(factory, 10, *const fn (*anyopaque, *anyopaque, *const SwapChainDesc, *?*anyopaque) callconv(.winapi) i32);
    var swap_chain: ?*anyopaque = null;
    if (create(factory, self.device.?, &desc, &swap_chain) < 0) return error.D3D11NoSwapChain;
    self.swap_chain = swap_chain orelse return error.D3D11NoSwapChain;
}

pub fn createSurface(self: *Backend) !void {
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

pub fn createEmbeddedShaders(self: *Backend) !void {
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

pub fn compileShaders(self: *Backend) !void {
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

pub fn createShaderObjects(self: *Backend, vs: []const u8, ps: []const u8, mesh_vs_code: []const u8, mesh_ps_code: []const u8) !void {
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

pub fn createPipelineResources(self: *Backend) !void {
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

pub fn ensureBackdropSurface(self: *Backend) !void {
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

/// Frosted glass's backdrop: a full mip chain, so it can blur smoothly at
/// any radius (`GenerateMips` after each copy). Kept apart from the plain
/// backdrop, whose other users sample it with derivatives.
pub fn ensureFrostSurface(self: *Backend) !void {
    if (self.frost_texture != null and self.frost_view != null) return;
    const desc = Texture2DDesc{
        .width = @intCast(self.width),
        .height = @intCast(self.height),
        .mip_levels = 0,
        .array_size = 1,
        .format = dxgi_format_b8g8r8a8_unorm,
        .sample_desc = .{ .count = 1, .quality = 0 },
        .usage = d3d11_usage_default,
        .bind_flags = d3d11_bind_shader_resource | d3d11_backend.d3d11_bind_render_target,
        .cpu_access_flags = 0,
        .misc_flags = d3d11_backend.d3d11_resource_misc_generate_mips,
    };
    const create_texture = method(self.device.?, 5, *const fn (*anyopaque, *const Texture2DDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
    var texture: ?*anyopaque = null;
    if (create_texture(self.device.?, &desc, null, &texture) < 0) return error.D3D11ImageTextureFailed;
    errdefer release(texture);
    const create_view = method(self.device.?, 7, *const fn (*anyopaque, *anyopaque, ?*const anyopaque, *?*anyopaque) callconv(.winapi) i32);
    var view: ?*anyopaque = null;
    if (create_view(self.device.?, texture.?, null, &view) < 0) return error.D3D11ImageViewFailed;
    self.frost_texture = texture;
    self.frost_view = view;
}

pub fn backdropBox(self: *const Backend, verts: []const f32, quad_index: u32) ?Box {
    const at = @as(usize, quad_index) * r.floats_per_quad;
    if (at + r.floats_per_quad > verts.len) return null;
    const q = verts[at .. at + r.floats_per_quad];
    var mx: f32 = 4;
    var my: f32 = 4;
    if (q[11] == r.mode_swipe) {
        mx += @abs(q[10]) * 0.6 + 26;
    } else {
        mx += @max(q[28], 1) + 3;
        my += @max(q[28], 1) + 3;
    }
    const vw: f32 = @floatFromInt(self.width);
    const vh: f32 = @floatFromInt(self.height);
    const left = std.math.clamp(@floor(@min(q[0], q[2]) - mx), 0, vw);
    const top = std.math.clamp(@floor(@min(q[1], q[3]) - my), 0, vh);
    const right = std.math.clamp(@ceil(@max(q[0], q[2]) + mx), 0, vw);
    const bottom = std.math.clamp(@ceil(@max(q[1], q[3]) + my), 0, vh);
    if (!(right > left and bottom > top)) return null;
    return .{
        .left = @intFromFloat(left),
        .top = @intFromFloat(top),
        .front = 0,
        .right = @intFromFloat(right),
        .bottom = @intFromFloat(bottom),
        .back = 1,
    };
}

/// The glass quad asks for the frosted blur (its `extra.z`).
pub fn isFrost(verts: []const f32, quad_index: u32) bool {
    const at = @as(usize, quad_index) * r.floats_per_quad;
    if (at + r.floats_per_quad > verts.len) return false;
    const q = verts[at .. at + r.floats_per_quad];
    return q[11] == r.mode_glass and q[30] > 0.5;
}

pub fn drawGlassOp(self: *Backend, quad_index: u32, verts: []const f32) !void {
    const box = backdropBox(self, verts, quad_index) orelse return;
    const frost = isFrost(verts, quad_index);
    if (frost) try self.ensureFrostSurface() else try self.ensureBackdropSurface();
    const target = if (frost) self.frost_texture.? else self.backdrop_texture.?;
    const target_view = if (frost) self.frost_view.? else self.backdrop_view.?;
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

    const copy = method(self.context.?, 46, *const fn (*anyopaque, *anyopaque, u32, u32, u32, u32, *anyopaque, u32, *const Box) callconv(.winapi) void);
    copy(self.context.?, target, 0, box.left, box.top, 0, back_buffer.?, 0, &box);
    // Frosted glass samples the smaller mips: rebuild them from the copy.
    if (frost) {
        const generate_mips = method(self.context.?, 54, *const fn (*anyopaque, *anyopaque) callconv(.winapi) void);
        generate_mips(self.context.?, target_view);
    }

    const views = [1]?*anyopaque{target_view};
    set_ps_views(self.context.?, 2, 1, &views[0]);
    self.setBaseQuad(quad_index);
    const draw = method(self.context.?, 21, *const fn (*anyopaque, u32, u32, u32, u32) callconv(.winapi) void);
    draw(self.context.?, 6, 1, 0, 0);
    set_ps_views(self.context.?, 2, 1, &null_view[0]);
}

pub fn createGlyphAtlas(self: *Backend) !void {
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
