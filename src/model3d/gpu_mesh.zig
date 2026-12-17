const std = @import("std");
const gpu = @import("../renderer.zig");
const model3d = @import("../model3d.zig");
const render = @import("render.zig");
const GpuVertex = gpu.MeshVertex;
const Mat4 = model3d.Mat4;
const PoseAccum = model3d.PoseAccum;
const Model3D = model3d.Model3D;
const toByte = render.toByte;

pub fn allocateScratch(self: *Model3D, a: std.mem.Allocator) void {
    self.pose_accum = a.alloc(PoseAccum, self.nodes.len) catch &.{};
    self.globals = a.alloc(Mat4, self.nodes.len) catch &.{};
    self.skin_mats = a.alloc(Mat4, @max(self.skin_joints.len, 1)) catch &.{};
}

pub fn ensureGpuMesh(self: *Model3D) ?*const gpu.MeshData {
    if (self.gpu_data.primitives.len > 0) return &self.gpu_data;
    if (self.vertices.len == 0 or self.indices.len == 0) return null;
    const a = self.a;

    const verts = self.buildGpuVertices(a) catch return null;
    errdefer a.free(verts);

    const mat_count = @max(self.materials.len, 1);
    const merged_indices = a.alloc(u32, self.indices.len) catch return null;
    errdefer a.free(merged_indices);

    var prim_list = std.ArrayListUnmanaged(gpu.MeshPrimitive){};
    errdefer prim_list.deinit(a);

    var ioff: usize = 0;
    for (0..mat_count) |mi| {
        const batch_start = ioff;
        for (self.primitives) |prim| {
            if (prim.index_count < 3) continue;
            const pm = if (prim.material < mat_count) prim.material else 0;
            if (pm != mi) continue;
            const vbase: u32 = @intCast(prim.vertex_start);
            for (self.indices[prim.index_start .. prim.index_start + prim.index_count]) |idx| {
                merged_indices[ioff] = vbase + idx;
                ioff += 1;
            }
        }
        if (ioff > batch_start) {
            prim_list.append(a, .{
                .index_start = @intCast(batch_start),
                .index_count = @intCast(ioff - batch_start),
                .material = @intCast(mi),
            }) catch return null;
        }
    }
    const merged_prims = prim_list.toOwnedSlice(a) catch return null;
    errdefer a.free(merged_prims);

    const gpu_mats = a.alloc(gpu.MeshMaterial, self.materials.len) catch return null;
    for (self.materials, 0..) |m, mi| {
        gpu_mats[mi] = .{
            .base_color = m.base_color,
            .emissive = m.emissive,
            .roughness = m.roughness,
            .clearcoat = m.clearcoat,
            .tex_w = if (m.has_texture) m.tex_w else 0,
            .tex_h = if (m.has_texture) m.tex_h else 0,
            .tex_bgra = if (m.has_texture) m.owned_bgra else &.{},
        };
    }

    self.gpu_verts = verts;
    self.gpu_indices = merged_indices;
    self.gpu_primitives = merged_prims;
    self.gpu_materials = gpu_mats;
    self.gpu_data = .{
        .id = @intFromPtr(self),
        .vertices = self.gpu_verts,
        .indices = self.gpu_indices[0..ioff],
        .primitives = self.gpu_primitives,
        .materials = self.gpu_materials,
    };
    return &self.gpu_data;
}

pub fn releaseCpuAssets(self: *Model3D) void {
    const a = self.a;
    if (self.vertices.len > 0) {
        a.free(self.vertices);
        self.vertices = &.{};
    }
    if (self.joints.len > 0) {
        a.free(self.joints);
        self.joints = &.{};
    }
    if (self.weights.len > 0) {
        a.free(self.weights);
        self.weights = &.{};
    }
    if (self.indices.len > 0) {
        a.free(self.indices);
        self.indices = &.{};
    }
    if (self.gpu_verts.len > 0) {
        a.free(self.gpu_verts);
        self.gpu_verts = &.{};
    }
    if (self.gpu_indices.len > 0) {
        a.free(self.gpu_indices);
        self.gpu_indices = &.{};
    }
    for (self.materials) |*m| {
        if (m.owned_bgra.len > 0) {
            a.free(m.owned_bgra);
            m.owned_bgra = &.{};
            m.image = .{};
        }
    }
    for (self.gpu_materials) |*gm| {
        gm.tex_bgra = &.{};
    }
    self.gpu_data.vertices = &.{};
    self.gpu_data.indices = &.{};
}

pub fn buildGpuVertices(self: *const Model3D, a: std.mem.Allocator) ![]GpuVertex {
    const out = try a.alloc(GpuVertex, self.vertices.len);
    for (self.vertices, 0..) |v, i| {
        const j_base = i * 4;
        var packed_joints: u32 = 0;
        var packed_weights: u32 = 0;
        if (j_base + 3 < self.joints.len and j_base + 3 < self.weights.len) {
            const j0: u32 = @min(self.joints[j_base], 31);
            const j1: u32 = @min(self.joints[j_base + 1], 31);
            const j2: u32 = @min(self.joints[j_base + 2], 31);
            const j3: u32 = @min(self.joints[j_base + 3], 31);
            packed_joints = j0 | (j1 << 8) | (j2 << 16) | (j3 << 24);
            const w0: u32 = toByte(self.weights[j_base]);
            const w1: u32 = toByte(self.weights[j_base + 1]);
            const w2: u32 = toByte(self.weights[j_base + 2]);
            const w3: u32 = toByte(self.weights[j_base + 3]);
            packed_weights = w0 | (w1 << 8) | (w2 << 16) | (w3 << 24);
        } else {
            packed_weights = 255;
        }
        out[i] = .{
            .pos = v.pos,
            .joints = packed_joints,
            .nrm = v.nrm,
            .weights = packed_weights,
            .uv = v.uv,
        };
    }
    return out;
}
