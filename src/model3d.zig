const std = @import("std");
const gpu = @import("renderer.zig");
const load = @import("model3d/load.zig");
const gpu_mesh = @import("model3d/gpu_mesh.zig");
const animate = @import("model3d/animate.zig");
const render_impl = @import("model3d/render.zig");
const math = @import("model3d/math.zig");

pub const Vec3 = math.Vec3;
pub const Quat = math.Quat;
pub const Mat4 = math.Mat4;

pub const Vertex = extern struct {
    pos: [3]f32,
    nrm: [3]f32,
    uv: [2]f32,
};

pub const GpuVertex = gpu.MeshVertex;

pub const Primitive = struct {
    index_start: usize = 0,
    index_count: usize = 0,
    material: usize = 0,
    vertex_start: usize = 0,
    vertex_count: usize = 0,
};

pub const Material = struct {
    base_color: [4]f32 = .{ 1, 1, 1, 1 },
    emissive: [4]f32 = .{ 0, 0, 0, 1 },
    roughness: f32 = 0.45,
    clearcoat: f32 = 0.0,
    has_texture: bool = false,
    owned_bgra: []u8 = &.{},
    image: gpu.Image = .{},
    tex_w: i32 = 0,
    tex_h: i32 = 0,
};

pub const Joint = struct {
    node: u32 = 0,
    inv_bind: Mat4 = .{},
};

const Path = enum { translation, rotation, scale };

pub const Channel = struct {
    node: u32 = 0,
    path: Path = .translation,
    step: bool = false,
    times: []f32 = &.{},
    values: []f32 = &.{},
    components: usize = 3,
};

pub const AnimationClip = struct {
    name: []u8 = &.{},
    channels: []Channel = &.{},
    duration: f32 = 1.0,
};

pub const ClipWeight = struct {
    clip: usize,
    time: f32,
    weight: f32,
};

pub const SpineBones = struct {
    neck: ?u32 = null,
    spine_1: ?u32 = null,
    spine_2: ?u32 = null,
    spine_3: ?u32 = null,
    spine_4: ?u32 = null,
    tail_1: ?u32 = null,
    tail_2: ?u32 = null,
    head: ?u32 = null,
    jaw: ?u32 = null,
};

pub const PoseAccum = struct {
    t: Vec3 = .{},
    r: Quat = .{ .x = 0, .y = 0, .z = 0, .w = 0 },
    s: Vec3 = .{},
    wt: f32 = 0,
    wr: f32 = 0,
    ws: f32 = 0,
};

pub const Node = struct {
    mesh: ?u32 = null,
    children: []u32 = &.{},
    rest_t: Vec3 = .{},
    rest_r: Quat = .{},
    rest_s: Vec3 = .{ .x = 1, .y = 1, .z = 1 },
    t: Vec3 = .{},
    r: Quat = .{},
    s: Vec3 = .{ .x = 1, .y = 1, .z = 1 },
};

pub const Camera = struct {
    eye: Vec3 = .{ .x = 0, .y = 3.2, .z = 2.6 },
    target: Vec3 = .{},
    up: Vec3 = .{ .x = 0, .y = 1, .z = 0 },
    fov_y: f32 = 0.66,
    ortho_half_h: f32 = 1.8,
    ortho: bool = false,
};

pub const Model3D = struct {
    a: std.mem.Allocator,

    vertices: []Vertex = &.{},
    joints: []u16 = &.{},
    weights: []f32 = &.{},
    indices: []u32 = &.{},
    primitives: []Primitive = &.{},
    materials: []Material = &.{},
    nodes: []Node = &.{},
    roots: []u32 = &.{},
    spine_bones: SpineBones = .{},
    skin_joints: []Joint = &.{},
    animations: []AnimationClip = &.{},
    default_anim: usize = 0,
    channels: []Channel = &.{},
    duration: f32 = 0,

    pose_accum: []PoseAccum = &.{},
    globals: []Mat4 = &.{},
    skin_mats: []Mat4 = &.{},
    world_verts: []Vertex = &.{},
    screen: []ScreenVert = &.{},
    depth: []f32 = &.{},
    out_bgra: []u8 = &.{},
    out_w: i32 = 0,
    out_h: i32 = 0,
    render_image: gpu.Image = .{},
    shadow_bgra: []u8 = &.{},
    shadow_depth: []f32 = &.{},
    shadow_w: i32 = 0,
    shadow_h: i32 = 0,
    shadow_image: gpu.Image = .{},
    frame_serial: u64 = 1,

    gpu_verts: []gpu.MeshVertex = &.{},
    gpu_indices: []u32 = &.{},
    gpu_primitives: []gpu.MeshPrimitive = &.{},
    gpu_materials: []gpu.MeshMaterial = &.{},
    gpu_data: gpu.MeshData = .{},

    pub const ScreenVert = struct {
        x: f32 = 0,
        y: f32 = 0,
        z: f32 = 0,
        inv_w: f32 = 0,
        uv: [2]f32 = .{ 0, 0 },
        nrm: Vec3 = .{},
    };

    pub fn deinit(self: *Model3D) void {
        const a = self.a;
        if (self.vertices.len > 0) a.free(self.vertices);
        if (self.joints.len > 0) a.free(self.joints);
        if (self.weights.len > 0) a.free(self.weights);
        if (self.indices.len > 0) a.free(self.indices);
        if (self.primitives.len > 0) a.free(self.primitives);
        for (self.materials) |*m| {
            if (m.owned_bgra.len > 0) a.free(m.owned_bgra);
        }
        if (self.materials.len > 0) a.free(self.materials);
        for (self.nodes) |n| if (n.children.len > 0) a.free(n.children);
        if (self.nodes.len > 0) a.free(self.nodes);
        if (self.roots.len > 0) a.free(self.roots);
        if (self.skin_joints.len > 0) a.free(self.skin_joints);
        for (self.animations) |clip| {
            if (clip.name.len > 0) a.free(clip.name);
            for (clip.channels) |ch| {
                if (ch.times.len > 0) a.free(ch.times);
                if (ch.values.len > 0) a.free(ch.values);
            }
            if (clip.channels.len > 0) a.free(clip.channels);
        }
        if (self.animations.len > 0) a.free(self.animations);
        if (self.pose_accum.len > 0) a.free(self.pose_accum);
        if (self.globals.len > 0) a.free(self.globals);
        if (self.skin_mats.len > 0) a.free(self.skin_mats);
        if (self.world_verts.len > 0) a.free(self.world_verts);
        if (self.screen.len > 0) a.free(self.screen);
        if (self.depth.len > 0) a.free(self.depth);
        if (self.out_bgra.len > 0) a.free(self.out_bgra);
        if (self.shadow_depth.len > 0) a.free(self.shadow_depth);
        if (self.shadow_bgra.len > 0) a.free(self.shadow_bgra);
        if (self.gpu_verts.len > 0) a.free(self.gpu_verts);
        if (self.gpu_indices.len > 0) a.free(self.gpu_indices);
        if (self.gpu_primitives.len > 0) a.free(self.gpu_primitives);
        if (self.gpu_materials.len > 0) a.free(self.gpu_materials);
        self.* = .{ .a = a };
    }

    pub fn vertexCount(self: *const Model3D) usize {
        return self.vertices.len;
    }

    pub fn triangleCount(self: *const Model3D) usize {
        return self.indices.len / 3;
    }

    pub const loadGlb = load.loadGlb;
    pub const parseNodes = load.parseNodes;
    pub const parseMeshes = load.parseMeshes;
    pub const DecodedTexture = load.DecodedTexture;
    pub const parseMaterials = load.parseMaterials;
    pub const max_model_texture_dim = load.max_model_texture_dim;
    pub const decodeImage = load.decodeImage;
    pub const downsampleHalf = load.downsampleHalf;
    pub const parseSkin = load.parseSkin;
    pub const parseAnimation = load.parseAnimation;

    pub fn findAnimation(self: *const Model3D, name: []const u8) ?usize {
        for (self.animations, 0..) |clip, i| {
            if (std.ascii.eqlIgnoreCase(clip.name, name)) return i;
        }
        return null;
    }

    pub fn clipDuration(self: *const Model3D, clip_idx: usize) f32 {
        if (clip_idx >= self.animations.len) return 1.0;
        return self.animations[clip_idx].duration;
    }

    pub const allocateScratch = gpu_mesh.allocateScratch;
    pub const ensureGpuMesh = gpu_mesh.ensureGpuMesh;
    pub const releaseCpuAssets = gpu_mesh.releaseCpuAssets;
    pub const buildGpuVertices = gpu_mesh.buildGpuVertices;

    pub const sampleBones = animate.sampleBones;
    pub const sampleBlendedBones = animate.sampleBlendedBones;
    pub const sampleBlendedBonesWithBend = animate.sampleBlendedBonesWithBend;
    pub const sampleBlendedBonesWithFlex = animate.sampleBlendedBonesWithFlex;
    pub const spineFlexWeight = animate.spineFlexWeight;
    pub const computeGlobalBent = animate.computeGlobalBent;
    pub const sampleChannelWithDur = animate.sampleChannelWithDur;
    pub const updateNodeGlobals = animate.updateNodeGlobals;
    pub const computeGlobal = animate.computeGlobal;
    pub const computeSkinMats = animate.computeSkinMats;

    pub const RenderMode = enum { color, shadow };

    pub const render = render_impl.render;
    pub const renderMode = render_impl.renderMode;
    pub const ensureOutput = render_impl.ensureOutput;
    pub const skinVertices = render_impl.skinVertices;
    pub const rasterTriangle = render_impl.rasterTriangle;
};

test "mat4 lookAt and perspective produce finite transforms" {
    const view = Mat4.lookAt(.{ .x = 0, .y = 3, .z = 4 }, .{ .x = 0, .y = 0, .z = 0 }, .{ .x = 0, .y = 1, .z = 0 });
    const proj = Mat4.perspective(0.7, 1.5, 0.1, 100);
    const mvp = Mat4.mul(proj, view);
    const p = mvp.transformPoint(.{ .x = 0, .y = 0, .z = 0 });
    for (mvp.m) |value| try std.testing.expect(std.math.isFinite(value));
    try std.testing.expect(std.math.isFinite(p.x) and std.math.isFinite(p.y) and std.math.isFinite(p.z));
}

test "mat4 perspectiveDx11 maps near to 0 and far to 1" {
    const p = Mat4.perspectiveDx11(0.62, 16.0 / 9.0, 0.5, 60.0);
    const zn = p.transformPoint(.{ .x = 0, .y = 0, .z = -0.5 });
    const zf = p.transformPoint(.{ .x = 0, .y = 0, .z = -60.0 });
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), zn.z, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), zf.z, 1e-4);
}

test "mat4 fromTrs translates by position" {
    const m = Mat4.fromTrs(.{ .x = 2, .y = 3, .z = 4 }, .{}, .{ .x = 1, .y = 1, .z = 1 });
    const p = m.transformPoint(.{ .x = 0, .y = 0, .z = 0 });
    try std.testing.expectApproxEqAbs(@as(f32, 2), p.x, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 3), p.y, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 4), p.z, 1e-5);
}
