const w = @import("../win32.zig");
const r = @import("../renderer.zig");
const devtrace = @import("../devtrace.zig");
const d3d11_backend = @import("../d3d11_backend.zig");
const types = @import("types.zig");
const com = @import("com.zig");
const dxgi_format_b8g8r8a8_unorm = d3d11_backend.dxgi_format_b8g8r8a8_unorm;
const dxgi_format_r32_uint = d3d11_backend.dxgi_format_r32_uint;
const dxgi_format_d16_unorm = d3d11_backend.dxgi_format_d16_unorm;
const d3d11_bind_index_buffer = d3d11_backend.d3d11_bind_index_buffer;
const d3d11_bind_constant_buffer = d3d11_backend.d3d11_bind_constant_buffer;
const d3d11_bind_shader_resource = d3d11_backend.d3d11_bind_shader_resource;
const d3d11_bind_depth_stencil = d3d11_backend.d3d11_bind_depth_stencil;
const d3d11_clear_depth = d3d11_backend.d3d11_clear_depth;
const d3d11_usage_default = d3d11_backend.d3d11_usage_default;
const d3d11_misc_buffer_structured = d3d11_backend.d3d11_misc_buffer_structured;
const Texture2DDesc = types.Texture2DDesc;
const SubresourceData = types.SubresourceData;
const BufferDesc = types.BufferDesc;
const Viewport = types.Viewport;
const DepthStencilDesc = types.DepthStencilDesc;
const RasterizerDesc = types.RasterizerDesc;
const MeshFrameConstants = types.MeshFrameConstants;
const MeshMaterialConstants = types.MeshMaterialConstants;
const Box = types.Box;
const GpuMaterialTex = types.GpuMaterialTex;
const GpuMesh = types.GpuMesh;
const Backend = d3d11_backend.Backend;
const method = com.method;
const release = com.release;

pub fn createDepthSurface(self: *Backend) !void {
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

pub fn ensure3DPipeline(self: *Backend) !void {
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

pub fn getOrUploadMesh(self: *Backend, mesh: *const r.MeshData) !*const GpuMesh {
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

pub fn drawMeshOp(self: *Backend, draw: *const r.MeshDraw, all_bones: []const [16]f32, pipeline_3d: *bool) !void {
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
