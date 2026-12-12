//! Native glTF 2.0 (GLB) skinned-model loader and software renderer.
//!
//! Parses a binary glTF once, samples the built-in skin animation on the CPU and
//! rasterizes a lit, textured, z-buffered frame into a premultiplied BGRA image
//! that the existing 2D pipeline can draw like any other `renderer.Image`.
//! Zero allocations per rendered frame: vertex, matrix and output buffers are
//! owned by the model and reused.
const std = @import("std");
const gpu = @import("renderer.zig");
const media = @import("media.zig");

pub const Vec3 = struct { x: f32 = 0, y: f32 = 0, z: f32 = 0 };
pub const Quat = struct { x: f32 = 0, y: f32 = 0, z: f32 = 0, w: f32 = 1 };

/// Column-major 4x4 matrix (matches HLSL `mul(M, v)` and glTF).
pub const Mat4 = struct {
    m: [16]f32 = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 },

    pub fn identity() Mat4 {
        return .{};
    }

    pub fn mul(a: Mat4, b: Mat4) Mat4 {
        var out = Mat4{ .m = undefined };
        var c: usize = 0;
        while (c < 4) : (c += 1) {
            var r: usize = 0;
            while (r < 4) : (r += 1) {
                var s: f32 = 0;
                var k: usize = 0;
                while (k < 4) : (k += 1) s += a.m[k * 4 + r] * b.m[c * 4 + k];
                out.m[c * 4 + r] = s;
            }
        }
        return out;
    }

    pub fn transformPoint(self: Mat4, p: Vec3) Vec3 {
        const x = self.m[0] * p.x + self.m[4] * p.y + self.m[8] * p.z + self.m[12];
        const y = self.m[1] * p.x + self.m[5] * p.y + self.m[9] * p.z + self.m[13];
        const z = self.m[2] * p.x + self.m[6] * p.y + self.m[10] * p.z + self.m[14];
        const w = self.m[3] * p.x + self.m[7] * p.y + self.m[11] * p.z + self.m[15];
        if (w != 0 and w != 1) return .{ .x = x / w, .y = y / w, .z = z / w };
        return .{ .x = x, .y = y, .z = z };
    }

    pub fn transformDir(self: Mat4, d: Vec3) Vec3 {
        return .{
            .x = self.m[0] * d.x + self.m[4] * d.y + self.m[8] * d.z,
            .y = self.m[1] * d.x + self.m[5] * d.y + self.m[9] * d.z,
            .z = self.m[2] * d.x + self.m[6] * d.y + self.m[10] * d.z,
        };
    }

    pub fn fromTrs(t: Vec3, q: Quat, s: Vec3) Mat4 {
        const xx = q.x * q.x;
        const yy = q.y * q.y;
        const zz = q.z * q.z;
        const xy = q.x * q.y;
        const xz = q.x * q.z;
        const yz = q.y * q.z;
        const wx = q.w * q.x;
        const wy = q.w * q.y;
        const wz = q.w * q.z;
        return .{ .m = .{
            (1 - 2 * (yy + zz)) * s.x, 2 * (xy + wz) * s.x,       2 * (xz - wy) * s.x,       0,
            2 * (xy - wz) * s.y,       (1 - 2 * (xx + zz)) * s.y, 2 * (yz + wx) * s.y,       0,
            2 * (xz + wy) * s.z,       2 * (yz - wx) * s.z,       (1 - 2 * (xx + yy)) * s.z, 0,
            t.x,                       t.y,                       t.z,                       1,
        } };
    }

    pub fn translate(t: Vec3) Mat4 {
        var out = Mat4{};
        out.m[12] = t.x;
        out.m[13] = t.y;
        out.m[14] = t.z;
        return out;
    }

    pub fn scaleUniform(s: f32) Mat4 {
        var out = Mat4{};
        out.m[0] = s;
        out.m[5] = s;
        out.m[10] = s;
        return out;
    }

    pub fn rotateX(rad: f32) Mat4 {
        const c = @cos(rad);
        const s = @sin(rad);
        return .{ .m = .{ 1, 0, 0, 0, 0, c, s, 0, 0, -s, c, 0, 0, 0, 0, 1 } };
    }

    pub fn rotateY(rad: f32) Mat4 {
        const c = @cos(rad);
        const s = @sin(rad);
        return .{ .m = .{ c, 0, -s, 0, 0, 1, 0, 0, s, 0, c, 0, 0, 0, 0, 1 } };
    }

    pub fn rotateZ(rad: f32) Mat4 {
        const c = @cos(rad);
        const s = @sin(rad);
        return .{ .m = .{ c, s, 0, 0, -s, c, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 } };
    }

    pub fn perspective(fov_y: f32, aspect: f32, near: f32, far: f32) Mat4 {
        const f = 1.0 / @tan(fov_y * 0.5);
        const nf = 1.0 / (near - far);
        return .{ .m = .{
            f / aspect, 0, 0,                   0,
            0,          f, 0,                   0,
            0,          0, (far + near) * nf,   -1,
            0,          0, 2 * far * near * nf, 0,
        } };
    }

    /// Right-handed perspective matrix mapping eye-space z in [-near, -far] to
    /// Direct3D 11 clip depth [0, 1].
    pub fn perspectiveDx11(fov_y: f32, aspect: f32, near: f32, far: f32) Mat4 {
        const f = 1.0 / @tan(fov_y * 0.5);
        const nf = 1.0 / (near - far);
        return .{ .m = .{
            f / aspect, 0, 0,               0,
            0,          f, 0,               0,
            0,          0, far * nf,        -1,
            0,          0, far * near * nf, 0,
        } };
    }

    pub fn ortho(half_h: f32, aspect: f32, near: f32, far: f32) Mat4 {
        const half_w = half_h * aspect;
        const rl = 1.0 / half_w;
        const tb = 1.0 / half_h;
        const fn_ = 1.0 / (near - far);
        return .{ .m = .{
            rl, 0,  0,                        0,
            0,  tb, 0,                        0,
            0,  0,  fn_,                      0,
            0,  0,  (near + far) * 0.5 * fn_, 1,
        } };
    }

    pub fn lookAt(eye: Vec3, target: Vec3, up: Vec3) Mat4 {
        const f = normalize(.{ .x = target.x - eye.x, .y = target.y - eye.y, .z = target.z - eye.z });
        var s = cross(f, up);
        s = normalize(s);
        const u = cross(s, f);
        return .{ .m = .{
            s.x,          u.x,          -f.x,        0,
            s.y,          u.y,          -f.y,        0,
            s.z,          u.z,          -f.z,        0,
            -dot(s, eye), -dot(u, eye), dot(f, eye), 1,
        } };
    }
};

fn dot(a: Vec3, b: Vec3) f32 {
    return a.x * b.x + a.y * b.y + a.z * b.z;
}
fn cross(a: Vec3, b: Vec3) Vec3 {
    return .{ .x = a.y * b.z - a.z * b.y, .y = a.z * b.x - a.x * b.z, .z = a.x * b.y - a.y * b.x };
}
fn normalize(v: Vec3) Vec3 {
    const len = @sqrt(dot(v, v));
    if (len <= 1e-8) return .{ .x = 0, .y = 1, .z = 0 };
    return .{ .x = v.x / len, .y = v.y / len, .z = v.z / len };
}

// ---------------------------------------------------------------------------
// Loaded model
// ---------------------------------------------------------------------------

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

const Channel = struct {
    node: u32 = 0,
    path: Path = .translation,
    step: bool = false,
    times: []f32 = &.{},
    values: []f32 = &.{}, // 3 per key (t/s) or 4 per key (rotation)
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

/// Cached node indices for real-time procedural C-curve turning along the
/// articulated spine (matched once at glTF load, zero per-frame lookups).
pub const SpineBones = struct {
    neck: ?u32 = null,
    spine_1: ?u32 = null,
    spine_2: ?u32 = null,
    spine_3: ?u32 = null,
    spine_4: ?u32 = null,
    tail_1: ?u32 = null,
    tail_2: ?u32 = null,
    /// Head and jaw let the app pose the basking shark's mouth; flex never reads them.
    head: ?u32 = null,
    jaw: ?u32 = null,
};

const PoseAccum = struct {
    t: Vec3 = .{},
    r: Quat = .{ .x = 0, .y = 0, .z = 0, .w = 0 },
    s: Vec3 = .{},
    wt: f32 = 0,
    wr: f32 = 0,
    ws: f32 = 0,
};

const Node = struct {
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
    joints: []u16 = &.{}, // 4 per vertex
    weights: []f32 = &.{}, // 4 per vertex
    indices: []u32 = &.{},
    primitives: []Primitive = &.{},
    materials: []Material = &.{},
    nodes: []Node = &.{},
    roots: []u32 = &.{},
    spine_bones: SpineBones = .{},
    skin_joints: []Joint = &.{},
    animations: []AnimationClip = &.{},
    default_anim: usize = 0,
    /// Alias to `animations[default_anim].channels` (non-owning).
    channels: []Channel = &.{},
    duration: f32 = 0,

    // Per-frame scratch, sized once.
    pose_accum: []PoseAccum = &.{},
    globals: []Mat4 = &.{},
    skin_mats: []Mat4 = &.{},
    world_verts: []Vertex = &.{},
    screen: []ScreenVert = &.{},
    depth: []f32 = &.{},
    out_bgra: []u8 = &.{},
    out_w: i32 = 0,
    out_h: i32 = 0,
    /// Stable image handle reused each frame (points at `out_bgra`).
    render_image: gpu.Image = .{},
    /// Separate silhouette buffer so a shadow pass never clobbers the colour
    /// frame (they are drawn in the same frame).
    shadow_bgra: []u8 = &.{},
    shadow_depth: []f32 = &.{},
    shadow_w: i32 = 0,
    shadow_h: i32 = 0,
    shadow_image: gpu.Image = .{},
    /// Bumped every render so backends re-upload the fresh pixels.
    frame_serial: u64 = 1,

    // Cached material-merged GPU representation (allocated lazily on first GPU draw).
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

    // ---- loading ---------------------------------------------------------

    pub fn loadGlb(a: std.mem.Allocator, bytes: []const u8) !Model3D {
        if (bytes.len < 20 or !std.mem.eql(u8, bytes[0..4], "glTF")) return error.NotGlb;
        const json_len = std.mem.readInt(u32, bytes[12..16], .little);
        if (20 + json_len > bytes.len) return error.TruncatedGlb;
        const json_bytes = bytes[20 .. 20 + json_len];
        const bin_header = 20 + json_len;
        if (bin_header + 8 > bytes.len) return error.TruncatedGlb;
        const bin_len = std.mem.readInt(u32, bytes[bin_header..][0..4], .little);
        const bin_start = bin_header + 8;
        if (bin_start + bin_len > bytes.len) return error.TruncatedGlb;
        const bin = bytes[bin_start .. bin_start + bin_len];

        var parsed = try std.json.parseFromSlice(std.json.Value, a, json_bytes, .{});
        defer parsed.deinit();
        const root = parsed.value;
        if (root != .object) return error.BadGlb;

        var model = Model3D{ .a = a };
        errdefer model.deinit();

        try model.parseNodes(a, root);
        try model.parseMeshes(a, root, bin);
        try model.parseMaterials(a, root, bin);
        try model.parseSkin(a, root, bin);
        try model.parseAnimation(a, root, bin);
        model.allocateScratch(a);
        return model;
    }

    fn parseNodes(self: *Model3D, a: std.mem.Allocator, root: std.json.Value) !void {
        const nodes_val = getField(root, "nodes") orelse return;
        const arr = nodes_val.array.items;
        const nodes = try a.alloc(Node, arr.len);
        for (nodes) |*n| n.* = .{};
        var idx: usize = 0;
        while (idx < arr.len) : (idx += 1) {
            const obj = arr[idx];
            var node = Node{};
            if (getField(obj, "name")) |nv| {
                if (nv == .string) {
                    const ni: u32 = @intCast(idx);
                    if (std.mem.eql(u8, nv.string, "neck")) self.spine_bones.neck = ni else if (std.mem.eql(u8, nv.string, "spine_1")) self.spine_bones.spine_1 = ni else if (std.mem.eql(u8, nv.string, "spine_2")) self.spine_bones.spine_2 = ni else if (std.mem.eql(u8, nv.string, "spine_3")) self.spine_bones.spine_3 = ni else if (std.mem.eql(u8, nv.string, "spine_4")) self.spine_bones.spine_4 = ni else if (std.mem.eql(u8, nv.string, "tail_1")) self.spine_bones.tail_1 = ni else if (std.mem.eql(u8, nv.string, "tail_2")) self.spine_bones.tail_2 = ni else if (std.mem.eql(u8, nv.string, "head")) self.spine_bones.head = ni else if (std.mem.eql(u8, nv.string, "jaw")) self.spine_bones.jaw = ni;
                }
            }
            if (getField(obj, "mesh")) |mv| {
                if (mv == .integer) node.mesh = @intCast(mv.integer);
            }
            if (getField(obj, "translation")) |tv| {
                node.rest_t = vec3From(tv);
                node.t = node.rest_t;
            }
            if (getField(obj, "rotation")) |rv| {
                node.rest_r = quatFrom(rv);
                node.r = node.rest_r;
            }
            if (getField(obj, "scale")) |sv| {
                node.rest_s = vec3From(sv);
                node.s = node.rest_s;
            }
            if (getField(obj, "children")) |cv| {
                const kids = cv.array.items;
                const out = try a.alloc(u32, kids.len);
                for (kids, 0..) |k, i| out[i] = @intCast(k.integer);
                node.children = out;
            }
            nodes[idx] = node;
        }
        self.nodes = nodes;

        // Scene roots.
        if (getField(root, "scenes")) |scenes| {
            if (scenes == .array and scenes.array.items.len > 0) {
                const scene = scenes.array.items[0];
                if (getField(scene, "nodes")) |rv| {
                    const items = rv.array.items;
                    const roots = try a.alloc(u32, items.len);
                    for (items, 0..) |v, i| roots[i] = @intCast(v.integer);
                    self.roots = roots;
                    return;
                }
            }
        }
        const roots = try a.alloc(u32, 1);
        roots[0] = 0;
        self.roots = roots;
    }

    fn parseMeshes(self: *Model3D, a: std.mem.Allocator, root: std.json.Value, bin: []const u8) !void {
        const meshes_val = getField(root, "meshes") orelse return;
        const meshes = meshes_val.array.items;

        var total_verts: usize = 0;
        var total_idx: usize = 0;
        var prim_count: usize = 0;
        for (meshes) |m| {
            if (getField(m, "primitives")) |pv| {
                prim_count += pv.array.items.len;
                for (pv.array.items) |prim| {
                    const attrs = getField(prim, "attributes").?;
                    const pos_id: usize = @intCast(getField(attrs, "POSITION").?.integer);
                    total_verts += accessorCount(root, pos_id);
                    if (getField(prim, "indices")) |iv| total_idx += accessorCount(root, @intCast(iv.integer));
                }
            }
        }

        const verts = try a.alloc(Vertex, total_verts);
        const joints = try a.alloc(u16, total_verts * 4);
        const weights = try a.alloc(f32, total_verts * 4);
        const idxs = try a.alloc(u32, total_idx);
        const prims = try a.alloc(Primitive, prim_count);
        @memset(joints, 0);
        @memset(weights, 0);

        var voff: usize = 0;
        var ioff: usize = 0;
        var pidx: usize = 0;

        for (meshes) |m| {
            const pv_opt = getField(m, "primitives") orelse continue;
            for (pv_opt.array.items) |prim| {
                const attrs = getField(prim, "attributes").?;
                const pos_id: usize = @intCast(intField(attrs, "POSITION").?);
                const count = accessorCount(root, pos_id);
                try readAccessorVec3(root, bin, pos_id, verts[voff..][0..count], .pos);
                if (intField(attrs, "NORMAL")) |nv| {
                    try readAccessorVec3(root, bin, @intCast(nv), verts[voff..][0..count], .nrm);
                } else {
                    for (verts[voff..][0..count]) |*v| v.nrm = .{ 0, 1, 0 };
                }
                if (intField(attrs, "TEXCOORD_0")) |uvv| {
                    try readAccessorVec2(root, bin, @intCast(uvv), verts[voff..][0..count]);
                } else {
                    for (verts[voff..][0..count]) |*v| v.uv = .{ 0, 0 };
                }
                if (intField(attrs, "JOINTS_0")) |jv| {
                    try readAccessorJoints(root, bin, @intCast(jv), joints[voff * 4 ..][0 .. count * 4]);
                }
                if (intField(attrs, "WEIGHTS_0")) |wv| {
                    try readAccessorFloats(root, bin, @intCast(wv), weights[voff * 4 ..][0 .. count * 4]);
                } else {
                    for (0..count) |k| weights[(voff + k) * 4] = 1;
                }

                var prim_out = Primitive{ .vertex_start = voff, .vertex_count = count };
                if (intField(prim, "material")) |mv| prim_out.material = @intCast(mv);
                if (intField(prim, "indices")) |iv| {
                    const icount = accessorCount(root, @intCast(iv));
                    try readAccessorIndices(root, bin, @intCast(iv), idxs[ioff..][0..icount]);
                    prim_out.index_start = ioff;
                    prim_out.index_count = icount;
                    ioff += icount;
                } else {
                    prim_out.index_start = 0;
                    prim_out.index_count = 0;
                }
                prims[pidx] = prim_out;
                pidx += 1;
                voff += count;
            }
        }

        self.vertices = verts;
        self.joints = joints;
        self.weights = weights;
        self.indices = idxs;
        self.primitives = prims;
    }

    const DecodedTexture = struct { data: []u8, w: i32, h: i32 };

    fn parseMaterials(self: *Model3D, a: std.mem.Allocator, root: std.json.Value, bin: []const u8) !void {
        const mats_val = getField(root, "materials") orelse {
            self.materials = try a.alloc(Material, 0);
            return;
        };
        const mats = mats_val.array.items;
        const out = try a.alloc(Material, mats.len);
        for (out) |*m| m.* = .{};

        // Resolve the first texture image once (all primitives share it here).
        var texture_image: ?DecodedTexture = null;
        if (getField(root, "textures")) |tv| {
            if (tv == .array and tv.array.items.len > 0) {
                const tex = tv.array.items[0];
                if (getField(tex, "source")) |sv| {
                    const image_idx: usize = @intCast(sv.integer);
                    if (try decodeImage(a, root, bin, image_idx)) |img| texture_image = img;
                }
            }
        }
        errdefer if (texture_image) |img| a.free(img.data);

        var ti: usize = 0;
        while (ti < mats.len) : (ti += 1) {
            const obj = mats[ti];
            var mat = Material{};
            if (getField(obj, "pbrMetallicRoughness")) |pbr| {
                if (getField(pbr, "baseColorFactor")) |bc| mat.base_color = vec4From(bc);
                if (getField(pbr, "roughnessFactor")) |rf| mat.roughness = asF32(rf);
                if (getField(pbr, "baseColorTexture") != null) {
                    if (texture_image) |img| {
                        mat.has_texture = true;
                        mat.owned_bgra = img.data;
                        mat.tex_w = img.w;
                        mat.tex_h = img.h;
                        mat.image = .{ .id = @intCast(ti + 1), .w = img.w, .h = img.h, .bgra = img.data };
                        texture_image = null; // ownership moved
                    }
                }
            }
            if (getField(obj, "extensions")) |exts| {
                if (getField(exts, "KHR_materials_clearcoat")) |cc| {
                    if (getField(cc, "clearcoatFactor")) |cf| mat.clearcoat = asF32(cf);
                }
            }
            if (getField(obj, "emissiveFactor")) |ef| {
                const e = vec3From(ef);
                mat.emissive = .{ e.x, e.y, e.z, 1 };
            }
            out[ti] = mat;
        }
        self.materials = out;
    }

    const max_model_texture_dim: i32 = 512;

    fn decodeImage(a: std.mem.Allocator, root: std.json.Value, bin: []const u8, index: usize) !?DecodedTexture {
        const images_val = getField(root, "images") orelse return null;
        if (index >= images_val.array.items.len) return null;
        const img_obj = images_val.array.items[index];
        const bv_idx: usize = @intCast(getField(img_obj, "bufferView").?.integer);
        const bytes = bufferViewBytes(root, bin, bv_idx) orelse return null;
        var decoded = media.decodeRasterImage(a, bytes) catch return null;
        // Halve oversized textures (e.g. 2048x2048 -> 512x512) with a 2x2 box
        // filter to cut RAM and VRAM by 16x while keeping smooth shading.
        while (decoded.w > max_model_texture_dim or decoded.h > max_model_texture_dim) {
            const nw = @max(1, @divTrunc(decoded.w, 2));
            const nh = @max(1, @divTrunc(decoded.h, 2));
            const next = downsampleHalf(a, decoded.bgra, decoded.w, decoded.h, nw, nh) catch break;
            a.free(decoded.bgra);
            decoded = .{ .w = nw, .h = nh, .bgra = next };
        }
        return .{ .data = decoded.bgra, .w = decoded.w, .h = decoded.h };
    }

    fn downsampleHalf(a: std.mem.Allocator, src: []const u8, sw: i32, sh: i32, dw: i32, dh: i32) ![]u8 {
        const out = try a.alloc(u8, @as(usize, @intCast(dw)) * @as(usize, @intCast(dh)) * 4);
        const s_stride: usize = @intCast(sw * 4);
        const d_stride: usize = @intCast(dw * 4);
        var y: i32 = 0;
        while (y < dh) : (y += 1) {
            const sy0: usize = @intCast(@min(y * 2, sh - 1));
            const sy1: usize = @intCast(@min(y * 2 + 1, sh - 1));
            const row0 = src[sy0 * s_stride ..];
            const row1 = src[sy1 * s_stride ..];
            const dst = out[@as(usize, @intCast(y)) * d_stride ..];
            var x: i32 = 0;
            while (x < dw) : (x += 1) {
                const sx0: usize = @intCast(@min(x * 2, sw - 1) * 4);
                const sx1: usize = @intCast(@min(x * 2 + 1, sw - 1) * 4);
                const doff: usize = @intCast(x * 4);
                inline for (0..4) |ch| {
                    const sum: u32 = @as(u32, row0[sx0 + ch]) + @as(u32, row0[sx1 + ch]) +
                        @as(u32, row1[sx0 + ch]) + @as(u32, row1[sx1 + ch]) + 2;
                    dst[doff + ch] = @intCast(sum >> 2);
                }
            }
        }
        return out;
    }

    fn parseSkin(self: *Model3D, a: std.mem.Allocator, root: std.json.Value, bin: []const u8) !void {
        const skins_val = getField(root, "skins") orelse return;
        if (skins_val.array.items.len == 0) return;
        const skin = skins_val.array.items[0];
        const joints_val = getField(skin, "joints").?;
        const items = joints_val.array.items;
        const joints = try a.alloc(Joint, items.len);
        for (joints, 0..) |*j, i| j.* = .{ .node = @intCast(items[i].integer) };
        if (getField(skin, "inverseBindMatrices")) |ibm| {
            const ibm_idx: usize = @intCast(ibm.integer);
            try readAccessorMat4(root, bin, ibm_idx, joints);
        }
        self.skin_joints = joints;
    }

    fn parseAnimation(self: *Model3D, a: std.mem.Allocator, root: std.json.Value, bin: []const u8) !void {
        const anims_val = getField(root, "animations") orelse return;
        const anim_items = anims_val.array.items;
        if (anim_items.len == 0) return;

        const clips = try a.alloc(AnimationClip, anim_items.len);
        for (clips) |*c| c.* = .{};
        self.animations = clips;

        var preferred: usize = 0;
        var found_swim = false;

        for (anim_items, 0..) |anim, ai| {
            const name_str = if (getField(anim, "name")) |nv| (if (nv == .string) nv.string else "") else "";
            clips[ai].name = if (name_str.len > 0) try a.dupe(u8, name_str) else &.{};
            if (!found_swim and std.ascii.eqlIgnoreCase(name_str, "Swim")) {
                preferred = ai;
                found_swim = true;
            }

            const samplers = getField(anim, "samplers").?.array.items;
            const channels_val = getField(anim, "channels").?.array.items;
            const out = try a.alloc(Channel, channels_val.len);
            for (out) |*ch| ch.* = .{};
            clips[ai].channels = out;

            var n: usize = 0;
            var max_time: f32 = 0;
            for (channels_val) |ch| {
                const s_idx: usize = @intCast(getField(ch, "sampler").?.integer);
                const target = getField(ch, "target").?;
                const node_field = getField(target, "node") orelse continue;
                const path_str = getField(target, "path").?.string;
                const sampler = samplers[s_idx];
                const in_idx: usize = @intCast(getField(sampler, "input").?.integer);
                const out_idx: usize = @intCast(getField(sampler, "output").?.integer);
                const interp = if (getField(sampler, "interpolation")) |iv| iv.string else "LINEAR";

                const key_count = accessorCount(root, in_idx);
                const times = try a.alloc(f32, key_count);
                errdefer a.free(times);
                try readAccessorFloats(root, bin, in_idx, times);
                if (key_count > 0) max_time = @max(max_time, times[key_count - 1]);

                const comps: usize = if (std.mem.eql(u8, path_str, "rotation")) 4 else 3;
                const values = try a.alloc(f32, key_count * comps);
                errdefer a.free(values);
                try readAccessorFloats(root, bin, out_idx, values);

                out[n] = .{
                    .node = @intCast(node_field.integer),
                    .path = if (std.mem.eql(u8, path_str, "rotation")) .rotation else if (std.mem.eql(u8, path_str, "scale")) .scale else .translation,
                    .step = std.mem.eql(u8, interp, "STEP"),
                    .times = times,
                    .values = values,
                    .components = comps,
                };
                n += 1;
            }
            clips[ai].duration = if (max_time > 0) max_time else 1;
        }

        self.default_anim = preferred;
        self.channels = self.animations[preferred].channels;
        self.duration = self.animations[preferred].duration;
    }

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

    fn allocateScratch(self: *Model3D, a: std.mem.Allocator) void {
        self.pose_accum = a.alloc(PoseAccum, self.nodes.len) catch &.{};
        self.globals = a.alloc(Mat4, self.nodes.len) catch &.{};
        self.skin_mats = a.alloc(Mat4, @max(self.skin_joints.len, 1)) catch &.{};
        // `world_verts` and `screen` are only needed by the CPU software rasterizer;
        // allocate them lazily in `renderMode` so GPU rendering pays zero extra RAM.
    }

    /// Builds (once) and returns the GPU-ready mesh descriptor with indices
    /// rebased and primitives merged by material to minimize draw calls.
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

    /// Releases CPU-side vertex, index and texture copies once the GPU backend
    /// has uploaded them to VRAM, keeping only the lightweight skeleton and
    /// animation channels (~40 KB) needed to animate bones each frame.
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

    /// Packs static vertices + skinning attributes into the compact GPU layout.
    /// Caller owns the returned slice and typically frees it right after GPU upload.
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

    /// Samples the default animation clip's bone skinning matrices at `time` into
    /// `out` with zero allocations.
    pub fn sampleBones(self: *Model3D, time: f32, out: [][16]f32) usize {
        if (self.skin_joints.len == 0) return 0;
        self.updateNodeGlobals(time);
        self.computeSkinMats();
        const count = @min(self.skin_joints.len, out.len);
        for (0..count) |i| out[i] = self.skin_mats[i].m;
        return count;
    }

    /// Blends multiple animation clips in local bone TRS space using shortest-arc
    /// quaternion interpolation, then writes skinning matrices into `out` with
    /// zero per-frame allocations.
    pub fn sampleBlendedBones(self: *Model3D, inputs: []const ClipWeight, out: [][16]f32) usize {
        return self.sampleBlendedBonesWithBend(inputs, 0.0, out);
    }

    /// Same as `sampleBlendedBones`, plus an optional real-time procedural C-curve
    /// bend (`spine_bend` in [-1, 1]: +1 curves left, -1 curves right) applied in
    /// model space around each spine joint pivot so eyes and hammerhead stay rigid.
    pub fn sampleBlendedBonesWithBend(self: *Model3D, inputs: []const ClipWeight, spine_bend: f32, out: [][16]f32) usize {
        return self.sampleBlendedBonesWithFlex(inputs, spine_bend, 0.0, out);
    }

    /// Blends clips and applies both horizontal C-curve yaw flex (`yaw_bend`)
    /// and vertical climb/dive pitch arch (`pitch_bend`) around each spine joint
    /// pivot in model space. Zero per-frame allocations.
    pub fn sampleBlendedBonesWithFlex(self: *Model3D, inputs: []const ClipWeight, yaw_bend: f32, pitch_bend: f32, out: [][16]f32) usize {
        if (self.skin_joints.len == 0) return 0;
        if (self.animations.len == 0 or self.pose_accum.len != self.nodes.len) {
            return self.sampleBones(0, out);
        }

        var total_w: f32 = 0;
        for (inputs) |inp| {
            if (inp.clip < self.animations.len and inp.weight > 0.0005) {
                total_w += inp.weight;
            }
        }
        if (total_w <= 0.0005) {
            return self.sampleBones(0, out);
        }
        const inv_total = 1.0 / total_w;

        for (self.pose_accum) |*pa| pa.* = .{};

        for (inputs) |inp| {
            if (inp.clip >= self.animations.len or inp.weight <= 0.0005) continue;
            const w = inp.weight * inv_total;
            const clip = self.animations[inp.clip];
            for (clip.channels) |ch| {
                if (ch.node >= self.nodes.len) continue;
                const v = sampleChannelWithDur(ch, clip.duration, inp.time);
                const acc = &self.pose_accum[ch.node];
                switch (ch.path) {
                    .translation => {
                        acc.t.x += v[0] * w;
                        acc.t.y += v[1] * w;
                        acc.t.z += v[2] * w;
                        acc.wt += w;
                    },
                    .scale => {
                        acc.s.x += v[0] * w;
                        acc.s.y += v[1] * w;
                        acc.s.z += v[2] * w;
                        acc.ws += w;
                    },
                    .rotation => {
                        var qx = v[0];
                        var qy = v[1];
                        var qz = v[2];
                        var qw = v[3];
                        if (acc.wr > 0) {
                            const dot_q = acc.r.x * qx + acc.r.y * qy + acc.r.z * qz + acc.r.w * qw;
                            if (dot_q < 0) {
                                qx = -qx;
                                qy = -qy;
                                qz = -qz;
                                qw = -qw;
                            }
                        }
                        acc.r.x += qx * w;
                        acc.r.y += qy * w;
                        acc.r.z += qz * w;
                        acc.r.w += qw * w;
                        acc.wr += w;
                    },
                }
            }
        }

        for (self.nodes, 0..) |*n, ni| {
            const acc = self.pose_accum[ni];
            if (acc.wt > 0) {
                const rem = @max(0.0, 1.0 - acc.wt);
                n.t = .{
                    .x = acc.t.x + n.rest_t.x * rem,
                    .y = acc.t.y + n.rest_t.y * rem,
                    .z = acc.t.z + n.rest_t.z * rem,
                };
            } else {
                n.t = n.rest_t;
            }
            if (acc.ws > 0) {
                const rem = @max(0.0, 1.0 - acc.ws);
                n.s = .{
                    .x = acc.s.x + n.rest_s.x * rem,
                    .y = acc.s.y + n.rest_s.y * rem,
                    .z = acc.s.z + n.rest_s.z * rem,
                };
            } else {
                n.s = n.rest_s;
            }
            if (acc.wr > 0) {
                const rem = @max(0.0, 1.0 - acc.wr);
                var rx = acc.r.x;
                var ry = acc.r.y;
                var rz = acc.r.z;
                var rw = acc.r.w;
                if (rem > 0.0005) {
                    const dot_q = rx * n.rest_r.x + ry * n.rest_r.y + rz * n.rest_r.z + rw * n.rest_r.w;
                    const sign: f32 = if (dot_q < 0) -1.0 else 1.0;
                    rx += n.rest_r.x * sign * rem;
                    ry += n.rest_r.y * sign * rem;
                    rz += n.rest_r.z * sign * rem;
                    rw += n.rest_r.w * sign * rem;
                }
                const len = @sqrt(rx * rx + ry * ry + rz * rz + rw * rw);
                if (len > 1e-8) {
                    const inv = 1.0 / len;
                    n.r = .{ .x = rx * inv, .y = ry * inv, .z = rz * inv, .w = rw * inv };
                } else {
                    n.r = n.rest_r;
                }
            } else {
                n.r = n.rest_r;
            }
        }

        for (self.globals) |*g| g.* = Mat4.identity();
        for (self.roots) |r| {
            if (r < self.nodes.len) self.computeGlobalBent(r, Mat4.identity(), yaw_bend, pitch_bend);
        }
        self.computeSkinMats();
        const count = @min(self.skin_joints.len, out.len);
        for (0..count) |i| out[i] = self.skin_mats[i].m;
        return count;
    }

    fn spineFlexWeight(self: *const Model3D, node_idx: u32) f32 {
        const sb = self.spine_bones;
        // Positive weight on neck (+nose), negative weights on posterior spine (-tail)
        // so both rotate toward the same side to form one continuous C-curve or arch.
        if (sb.neck != null and sb.neck.? == node_idx) return 0.16;
        if (sb.spine_1 != null and sb.spine_1.? == node_idx) return -0.11;
        if (sb.spine_2 != null and sb.spine_2.? == node_idx) return -0.13;
        if (sb.spine_3 != null and sb.spine_3.? == node_idx) return -0.14;
        if (sb.spine_4 != null and sb.spine_4.? == node_idx) return -0.13;
        if (sb.tail_1 != null and sb.tail_1.? == node_idx) return -0.11;
        if (sb.tail_2 != null and sb.tail_2.? == node_idx) return -0.08;
        return 0;
    }

    fn computeGlobalBent(self: *Model3D, node_idx: u32, parent: Mat4, yaw_bend: f32, pitch_bend: f32) void {
        if (node_idx >= self.nodes.len) return;
        const n = self.nodes[node_idx];
        const local = Mat4.fromTrs(n.t, n.r, n.s);
        var global = Mat4.mul(parent, local);
        if (@abs(yaw_bend) >= 0.001 or @abs(pitch_bend) >= 0.001) {
            const w = self.spineFlexWeight(node_idx);
            if (w != 0) {
                const px = global.m[12];
                const py = global.m[13];
                const pz = global.m[14];
                var rot = Mat4.identity();
                if (@abs(yaw_bend) >= 0.001) rot = Mat4.mul(rot, Mat4.rotateY(yaw_bend * w));
                if (@abs(pitch_bend) >= 0.001) rot = Mat4.mul(rot, Mat4.rotateX(pitch_bend * w * 0.72));
                const to_origin = Mat4.translate(.{ .x = -px, .y = -py, .z = -pz });
                const from_origin = Mat4.translate(.{ .x = px, .y = py, .z = pz });
                global = Mat4.mul(from_origin, Mat4.mul(rot, Mat4.mul(to_origin, global)));
            }
        }
        self.globals[node_idx] = global;
        for (n.children) |c| self.computeGlobalBent(c, global, yaw_bend, pitch_bend);
    }

    // ---- animation -------------------------------------------------------

    fn sampleChannelWithDur(ch: Channel, duration: f32, time: f32) [4]f32 {
        const n = ch.times.len;
        if (n == 0) return .{ 0, 0, 0, 0 };
        const t = if (duration > 0) @mod(time, duration) else 0;
        var lo: usize = 0;
        var hi: usize = n - 1;
        while (lo + 1 < hi) {
            const mid = lo + (hi - lo) / 2;
            if (ch.times[mid] <= t) lo = mid else hi = mid;
        }
        const i = if (lo + 1 < n and ch.times[lo + 1] < t) lo + 1 else lo;
        const c = ch.components;
        if (i + 1 >= n or ch.step) {
            const o = i * c;
            return .{ ch.values[o], ch.values[o + 1], ch.values[o + 2], if (c == 4) ch.values[o + 3] else 0 };
        }
        const t0 = ch.times[i];
        const t1 = ch.times[i + 1];
        const f = if (t1 > t0) std.math.clamp((t - t0) / (t1 - t0), 0, 1) else 0;
        const o0 = i * c;
        const o1 = (i + 1) * c;
        if (ch.path == .rotation) {
            return slerp4(
                .{ ch.values[o0], ch.values[o0 + 1], ch.values[o0 + 2], ch.values[o0 + 3] },
                .{ ch.values[o1], ch.values[o1 + 1], ch.values[o1 + 2], ch.values[o1 + 3] },
                f,
            );
        }
        return .{
            ch.values[o0] + (ch.values[o1] - ch.values[o0]) * f,
            ch.values[o0 + 1] + (ch.values[o1 + 1] - ch.values[o0 + 1]) * f,
            ch.values[o0 + 2] + (ch.values[o1 + 2] - ch.values[o0 + 2]) * f,
            0,
        };
    }

    fn updateNodeGlobals(self: *Model3D, time: f32) void {
        for (self.nodes) |*n| {
            n.t = n.rest_t;
            n.r = n.rest_r;
            n.s = n.rest_s;
        }
        for (self.channels) |ch| {
            if (ch.node >= self.nodes.len) continue;
            const v = sampleChannelWithDur(ch, self.duration, time);
            const n = &self.nodes[ch.node];
            switch (ch.path) {
                .translation => n.t = .{ .x = v[0], .y = v[1], .z = v[2] },
                .rotation => n.r = .{ .x = v[0], .y = v[1], .z = v[2], .w = v[3] },
                .scale => n.s = .{ .x = v[0], .y = v[1], .z = v[2] },
            }
        }
        for (self.globals) |*g| g.* = Mat4.identity();
        for (self.roots) |r| {
            if (r < self.nodes.len) self.computeGlobal(r, Mat4.identity());
        }
    }

    fn computeGlobal(self: *Model3D, node_idx: u32, parent: Mat4) void {
        if (node_idx >= self.nodes.len) return;
        const n = self.nodes[node_idx];
        const local = Mat4.fromTrs(n.t, n.r, n.s);
        const global = Mat4.mul(parent, local);
        self.globals[node_idx] = global;
        for (n.children) |c| self.computeGlobal(c, global);
    }

    fn computeSkinMats(self: *Model3D) void {
        for (self.skin_joints, 0..) |j, i| {
            const g = if (j.node < self.globals.len) self.globals[j.node] else Mat4.identity();
            self.skin_mats[i] = Mat4.mul(g, j.inv_bind);
        }
    }

    // ---- rendering -------------------------------------------------------

    pub const RenderMode = enum { color, shadow };

    /// Renders the model into `self.out_bgra` at `w`x`h`. `model` places the
    /// model in world space. Returns the image, or null when not ready.
    pub fn render(self: *Model3D, model: Mat4, camera: Camera, time: f32, w: i32, h: i32) ?*gpu.Image {
        return self.renderMode(model, camera, time, w, h, .color);
    }

    /// `shadow` writes a pure black silhouette (premultiplied alpha only), which
    /// the 2D pipeline composites as a soft drop shadow: one extra render of the
    /// same skinned mesh, never a second visible copy.
    pub fn renderMode(self: *Model3D, model: Mat4, camera: Camera, time: f32, w: i32, h: i32, mode: RenderMode) ?*gpu.Image {
        if (w <= 0 or h <= 0 or self.vertices.len == 0) return null;
        if (self.world_verts.len != self.vertices.len) {
            if (self.world_verts.len > 0) self.a.free(self.world_verts);
            self.world_verts = self.a.alloc(Vertex, self.vertices.len) catch return null;
        }
        if (self.screen.len != self.vertices.len) {
            if (self.screen.len > 0) self.a.free(self.screen);
            self.screen = self.a.alloc(ScreenVert, self.vertices.len) catch return null;
        }
        self.ensureOutput(w, h, mode) catch return null;

        self.updateNodeGlobals(time);
        self.computeSkinMats();
        self.skinVertices();

        const aspect = @as(f32, @floatFromInt(w)) / @as(f32, @floatFromInt(h));
        const view = Mat4.lookAt(camera.eye, camera.target, camera.up);
        const proj = if (camera.ortho)
            Mat4.ortho(camera.ortho_half_h, aspect, -50, 50)
        else
            Mat4.perspective(camera.fov_y, aspect, 0.05, 100);
        const mvp = Mat4.mul(proj, Mat4.mul(view, model));

        // Raster state.
        const fw: f32 = @floatFromInt(w);
        const fh: f32 = @floatFromInt(h);
        const target_bgra: []u8 = if (mode == .color) self.out_bgra else self.shadow_bgra;
        const target_depth: []f32 = if (mode == .color) self.depth else self.shadow_depth;
        @memset(target_depth, 1e30);
        @memset(target_bgra, 0);

        for (self.world_verts, 0..) |v, i| {
            const clip = mvp.transformPoint(.{ .x = v.pos[0], .y = v.pos[1], .z = v.pos[2] });
            // Recover w: transformPoint already divided; recompute clip w.
            const cx = mvp.m[0] * v.pos[0] + mvp.m[4] * v.pos[1] + mvp.m[8] * v.pos[2] + mvp.m[12];
            const cy = mvp.m[1] * v.pos[0] + mvp.m[5] * v.pos[1] + mvp.m[9] * v.pos[2] + mvp.m[13];
            const cz = mvp.m[2] * v.pos[0] + mvp.m[6] * v.pos[1] + mvp.m[10] * v.pos[2] + mvp.m[14];
            const cw = mvp.m[3] * v.pos[0] + mvp.m[7] * v.pos[1] + mvp.m[11] * v.pos[2] + mvp.m[15];
            const inv_w = if (@abs(cw) > 1e-6) 1.0 / cw else 0;
            _ = clip;
            self.screen[i] = .{
                .x = (cx * inv_w * 0.5 + 0.5) * fw,
                .y = (1.0 - (cy * inv_w * 0.5 + 0.5)) * fh,
                .z = cz * inv_w,
                .inv_w = inv_w,
                .uv = v.uv,
                .nrm = normalize(model.transformDir(.{ .x = v.nrm[0], .y = v.nrm[1], .z = v.nrm[2] })),
            };
        }

        const light = normalize(Vec3{ .x = -0.4, .y = -0.9, .z = 0.35 });
        for (self.primitives) |prim| {
            if (prim.index_count < 3) continue;
            const mat = if (prim.material < self.materials.len) self.materials[prim.material] else Material{};
            var t: usize = 0;
            while (t + 2 < prim.index_count) : (t += 3) {
                // glTF indices are local to each mesh's vertex block; our
                // vertices are concatenated, so rebase by `vertex_start`.
                const v0 = prim.vertex_start + self.indices[prim.index_start + t];
                const v1 = prim.vertex_start + self.indices[prim.index_start + t + 1];
                const v2 = prim.vertex_start + self.indices[prim.index_start + t + 2];
                if (v0 >= self.screen.len or v1 >= self.screen.len or v2 >= self.screen.len) continue;
                rasterTriangle(self.screen[v0], self.screen[v1], self.screen[v2], mat, light, w, h, target_bgra, target_depth, mode);
            }
        }

        self.frame_serial +%= 1;
        if (self.frame_serial == 0) self.frame_serial = 1;
        if (mode == .color) {
            self.render_image = .{ .id = self.frame_serial, .w = self.out_w, .h = self.out_h, .bgra = self.out_bgra };
            return &self.render_image;
        }
        self.shadow_image = .{ .id = self.frame_serial ^ 0x5A5A, .w = self.shadow_w, .h = self.shadow_h, .bgra = self.shadow_bgra };
        return &self.shadow_image;
    }

    fn ensureOutput(self: *Model3D, w: i32, h: i32, mode: RenderMode) !void {
        const a = self.a;
        const total: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(h));
        if (mode == .color) {
            if (!(self.out_w == w and self.out_h == h and self.out_bgra.len > 0)) {
                if (self.out_bgra.len > 0) a.free(self.out_bgra);
                if (self.depth.len > 0) a.free(self.depth);
                self.out_bgra = try a.alloc(u8, total * 4);
                self.depth = try a.alloc(f32, total);
                self.out_w = w;
                self.out_h = h;
            }
        } else {
            if (!(self.shadow_w == w and self.shadow_h == h and self.shadow_bgra.len > 0)) {
                if (self.shadow_bgra.len > 0) a.free(self.shadow_bgra);
                if (self.shadow_depth.len > 0) a.free(self.shadow_depth);
                self.shadow_bgra = try a.alloc(u8, total * 4);
                self.shadow_depth = try a.alloc(f32, total);
                self.shadow_w = w;
                self.shadow_h = h;
            }
        }
    }

    fn skinVertices(self: *Model3D) void {
        if (self.skin_joints.len == 0) {
            @memcpy(self.world_verts, self.vertices);
            return;
        }
        for (self.vertices, 0..) |v, i| {
            const j0 = self.joints[i * 4];
            const j1 = self.joints[i * 4 + 1];
            const j2 = self.joints[i * 4 + 2];
            const j3 = self.joints[i * 4 + 3];
            const w0 = self.weights[i * 4];
            const w1 = self.weights[i * 4 + 1];
            const w2 = self.weights[i * 4 + 2];
            const w3 = self.weights[i * 4 + 3];
            var px: f32 = 0;
            var py: f32 = 0;
            var pz: f32 = 0;
            var nx: f32 = 0;
            var ny: f32 = 0;
            var nz: f32 = 0;
            accumulateSkin(self.skin_mats, j0, w0, v, &px, &py, &pz, &nx, &ny, &nz);
            accumulateSkin(self.skin_mats, j1, w1, v, &px, &py, &pz, &nx, &ny, &nz);
            accumulateSkin(self.skin_mats, j2, w2, v, &px, &py, &pz, &nx, &ny, &nz);
            accumulateSkin(self.skin_mats, j3, w3, v, &px, &py, &pz, &nx, &ny, &nz);
            self.world_verts[i] = .{ .pos = .{ px, py, pz }, .nrm = .{ nx, ny, nz }, .uv = v.uv };
        }
    }

    fn rasterTriangle(a: ScreenVert, b: ScreenVert, c: ScreenVert, mat: Material, light: Vec3, w: i32, h: i32, target_bgra: []u8, target_depth: []f32, mode: RenderMode) void {
        const min_x = @max(0, @as(i32, @intFromFloat(@floor(@min(a.x, @min(b.x, c.x))))));
        const max_x = @min(w - 1, @as(i32, @intFromFloat(@ceil(@max(a.x, @max(b.x, c.x))))));
        const min_y = @max(0, @as(i32, @intFromFloat(@floor(@min(a.y, @min(b.y, c.y))))));
        const max_y = @min(h - 1, @as(i32, @intFromFloat(@ceil(@max(a.y, @max(b.y, c.y))))));
        if (min_x > max_x or min_y > max_y) return;

        const area = edge(a, b, c);
        if (@abs(area) < 1e-6) return;

        var y = min_y;
        while (y <= max_y) : (y += 1) {
            var x = min_x;
            while (x <= max_x) : (x += 1) {
                const px = @as(f32, @floatFromInt(x)) + 0.5;
                const py = @as(f32, @floatFromInt(y)) + 0.5;
                var w0 = edge(b, c, .{ .x = px, .y = py });
                var w1 = edge(c, a, .{ .x = px, .y = py });
                var w2 = edge(a, b, .{ .x = px, .y = py });
                if (area < 0) {
                    w0 = -w0;
                    w1 = -w1;
                    w2 = -w2;
                }
                if (w0 < 0 or w1 < 0 or w2 < 0) continue;
                const inv = 1.0 / @abs(area);
                const bw0 = w0 * inv;
                const bw1 = w1 * inv;
                const bw2 = w2 * inv;
                const z = a.z * bw0 + b.z * bw1 + c.z * bw2;
                const idx: usize = @intCast(y * w + x);
                if (z >= target_depth[idx]) continue;
                target_depth[idx] = z;
                const o = idx * 4;

                if (mode == .shadow) {
                    // Premultiplied black silhouette (RGB 0, A = 255).
                    target_bgra[o] = 0;
                    target_bgra[o + 1] = 0;
                    target_bgra[o + 2] = 0;
                    target_bgra[o + 3] = 255;
                    continue;
                }

                const u = a.uv[0] * bw0 + b.uv[0] * bw1 + c.uv[0] * bw2;
                const vv = a.uv[1] * bw0 + b.uv[1] * bw1 + c.uv[1] * bw2;
                var rgb = sampleMaterial(mat, u, vv);
                rgb[0] *= mat.base_color[0];
                rgb[1] *= mat.base_color[1];
                rgb[2] *= mat.base_color[2];

                const n = Vec3{
                    .x = a.nrm.x * bw0 + b.nrm.x * bw1 + c.nrm.x * bw2,
                    .y = a.nrm.y * bw0 + b.nrm.y * bw1 + c.nrm.y * bw2,
                    .z = a.nrm.z * bw0 + b.nrm.z * bw1 + c.nrm.z * bw2,
                };
                const nn = normalize(n);
                const diff = @max(0, -dot(nn, light));
                // Strong ambient keeps the cute model bright against the deep
                // ocean, like the reference renders.
                const shade = 0.62 + 0.62 * diff;
                rgb[0] = @min(1, rgb[0] * shade + mat.emissive[0] * 0.6);
                rgb[1] = @min(1, rgb[1] * shade + mat.emissive[1] * 0.6);
                rgb[2] = @min(1, rgb[2] * shade + mat.emissive[2] * 0.6);

                // Premultiplied BGRA, opaque.
                target_bgra[o] = toByte(rgb[2]);
                target_bgra[o + 1] = toByte(rgb[1]);
                target_bgra[o + 2] = toByte(rgb[0]);
                target_bgra[o + 3] = 255;
            }
        }
    }
};

fn accumulateSkin(skin: []const Mat4, joint: u16, w: f32, v: Vertex, px: *f32, py: *f32, pz: *f32, nx: *f32, ny: *f32, nz: *f32) void {
    if (w <= 0) return;
    if (joint >= skin.len) return;
    const m = skin[joint];
    const p = m.transformPoint(.{ .x = v.pos[0], .y = v.pos[1], .z = v.pos[2] });
    px.* += p.x * w;
    py.* += p.y * w;
    pz.* += p.z * w;
    const n = m.transformDir(.{ .x = v.nrm[0], .y = v.nrm[1], .z = v.nrm[2] });
    nx.* += n.x * w;
    ny.* += n.y * w;
    nz.* += n.z * w;
}

fn edge(a: Model3D.ScreenVert, b: Model3D.ScreenVert, p: Model3D.ScreenVert) f32 {
    return (p.x - a.x) * (b.y - a.y) - (p.y - a.y) * (b.x - a.x);
}

fn sampleMaterial(mat: Material, u: f32, v: f32) [3]f32 {
    if (!mat.has_texture or mat.tex_w <= 0 or mat.tex_h <= 0 or mat.owned_bgra.len == 0) {
        return .{ 1, 1, 1 };
    }
    const fx = std.math.clamp(u, 0, 0.9999) * @as(f32, @floatFromInt(mat.tex_w));
    const fy = std.math.clamp(v, 0, 0.9999) * @as(f32, @floatFromInt(mat.tex_h));
    const x0: i32 = @intFromFloat(fx);
    const y0: i32 = @intFromFloat(fy);
    const x1 = @min(x0 + 1, mat.tex_w - 1);
    const y1 = @min(y0 + 1, mat.tex_h - 1);
    const wx = fx - @as(f32, @floatFromInt(x0));
    const wy = fy - @as(f32, @floatFromInt(y0));
    const stride = mat.tex_w * 4;
    // Texture is premultiplied BGRA; treat as opaque colour.
    const p00: usize = @intCast(y0 * stride + x0 * 4);
    const p10: usize = @intCast(y0 * stride + x1 * 4);
    const p01: usize = @intCast(y1 * stride + x0 * 4);
    const p11: usize = @intCast(y1 * stride + x1 * 4);
    const b = bilerp(@as(f32, @floatFromInt(mat.owned_bgra[p00])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p10])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p01])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p11])) / 255, wx, wy);
    const g = bilerp(@as(f32, @floatFromInt(mat.owned_bgra[p00 + 1])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p10 + 1])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p01 + 1])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p11 + 1])) / 255, wx, wy);
    const r = bilerp(@as(f32, @floatFromInt(mat.owned_bgra[p00 + 2])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p10 + 2])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p01 + 2])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p11 + 2])) / 255, wx, wy);
    return .{ r, g, b };
}

fn bilerp(a00: f32, a10: f32, a01: f32, a11: f32, wx: f32, wy: f32) f32 {
    const top = a00 + (a10 - a00) * wx;
    const bot = a01 + (a11 - a01) * wx;
    return top + (bot - top) * wy;
}

fn toByte(v: f32) u8 {
    const s = v * 255.0 + 0.5;
    if (s <= 0) return 0;
    if (s >= 255) return 255;
    return @intFromFloat(s);
}

fn slerp4(a: [4]f32, b_in: [4]f32, t: f32) [4]f32 {
    // Shortest-arc normalised linear interpolation prevents antipodal flips.
    var b = b_in;
    const d = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
    if (d < 0) {
        b = .{ -b[0], -b[1], -b[2], -b[3] };
    }
    var out = [4]f32{
        a[0] + (b[0] - a[0]) * t,
        a[1] + (b[1] - a[1]) * t,
        a[2] + (b[2] - a[2]) * t,
        a[3] + (b[3] - a[3]) * t,
    };
    const len = @sqrt(out[0] * out[0] + out[1] * out[1] + out[2] * out[2] + out[3] * out[3]);
    if (len > 1e-8) {
        const inv = 1.0 / len;
        out[0] *= inv;
        out[1] *= inv;
        out[2] *= inv;
        out[3] *= inv;
    }
    return out;
}

// ---- glTF JSON helpers ---------------------------------------------------

fn getField(v: std.json.Value, key: []const u8) ?std.json.Value {
    if (v != .object) return null;
    return v.object.get(key);
}

fn intField(v: std.json.Value, key: []const u8) ?i64 {
    const f = getField(v, key) orelse return null;
    return switch (f) {
        .integer => f.integer,
        .float => @intFromFloat(f.float),
        else => null,
    };
}

fn vec3From(v: std.json.Value) Vec3 {
    if (v != .array) return .{};
    const it = v.array.items;
    return .{
        .x = if (it.len > 0) asF32(it[0]) else 0,
        .y = if (it.len > 1) asF32(it[1]) else 0,
        .z = if (it.len > 2) asF32(it[2]) else 0,
    };
}

fn vec4From(v: std.json.Value) [4]f32 {
    if (v != .array) return .{ 1, 1, 1, 1 };
    const it = v.array.items;
    return .{
        if (it.len > 0) asF32(it[0]) else 1,
        if (it.len > 1) asF32(it[1]) else 1,
        if (it.len > 2) asF32(it[2]) else 1,
        if (it.len > 3) asF32(it[3]) else 1,
    };
}

fn quatFrom(v: std.json.Value) Quat {
    if (v != .array) return .{};
    const it = v.array.items;
    return .{
        .x = if (it.len > 0) asF32(it[0]) else 0,
        .y = if (it.len > 1) asF32(it[1]) else 0,
        .z = if (it.len > 2) asF32(it[2]) else 0,
        .w = if (it.len > 3) asF32(it[3]) else 1,
    };
}

fn asF32(v: std.json.Value) f32 {
    return switch (v) {
        .integer => @floatFromInt(v.integer),
        .float => @floatCast(v.float),
        else => 0,
    };
}

fn accessorCount(root: std.json.Value, index: usize) usize {
    const accs = getField(root, "accessors") orelse return 0;
    if (index >= accs.array.items.len) return 0;
    const acc = accs.array.items[index];
    const cnt = getField(acc, "count") orelse return 0;
    return @intCast(cnt.integer);
}

fn componentSize(component_type: i64) usize {
    return switch (component_type) {
        5120, 5121 => 1, // i8/u8
        5122, 5123 => 2, // i16/u16
        5125, 5126 => 4, // u32/f32
        else => 4,
    };
}

fn typeComponents(t: []const u8) usize {
    if (std.mem.eql(u8, t, "SCALAR")) return 1;
    if (std.mem.eql(u8, t, "VEC2")) return 2;
    if (std.mem.eql(u8, t, "VEC3")) return 3;
    if (std.mem.eql(u8, t, "VEC4")) return 4;
    if (std.mem.eql(u8, t, "MAT4")) return 16;
    return 1;
}

fn accessorView(root: std.json.Value, bin: []const u8, index: usize) ?struct { bytes: []const u8, stride: usize, component_type: i64, components: usize } {
    const accs = getField(root, "accessors") orelse return null;
    if (index >= accs.array.items.len) return null;
    const acc = accs.array.items[index];
    const bv_idx: usize = @intCast(intField(acc, "bufferView") orelse return null);
    const comp_type = intField(acc, "componentType") orelse return null;
    const type_str = (getField(acc, "type") orelse return null).string;
    const components = typeComponents(type_str);
    const views = getField(root, "bufferViews") orelse return null;
    if (bv_idx >= views.array.items.len) return null;
    const bv = views.array.items[bv_idx];
    const base_off: usize = @intCast(intField(bv, "byteOffset") orelse 0);
    const bv_len: usize = @intCast(intField(bv, "byteLength") orelse return null);
    const acc_off: usize = @intCast(intField(acc, "byteOffset") orelse 0);
    var stride: usize = 0;
    if (getField(bv, "byteStride")) |s| {
        if (s == .integer) stride = @intCast(s.integer);
    }
    if (stride == 0) stride = components * componentSize(comp_type);
    const start = base_off + acc_off;
    if (start > bin.len) return null;
    const end = @min(bin.len, base_off + bv_len);
    _ = end;
    return .{ .bytes = bin[start..], .stride = stride, .component_type = comp_type, .components = components };
}

fn bufferViewBytes(root: std.json.Value, bin: []const u8, index: usize) ?[]const u8 {
    const views = getField(root, "bufferViews") orelse return null;
    if (index >= views.array.items.len) return null;
    const bv = views.array.items[index];
    const base_off: usize = @intCast(intField(bv, "byteOffset") orelse 0);
    const bv_len: usize = @intCast(intField(bv, "byteLength") orelse return null);
    if (base_off + bv_len > bin.len) return null;
    return bin[base_off .. base_off + bv_len];
}

fn readAccessorFloats(root: std.json.Value, bin: []const u8, index: usize, out: []f32) !void {
    const view = accessorView(root, bin, index) orelse return;
    const count = accessorCount(root, index);
    const comps = view.components;
    var i: usize = 0;
    while (i < count and i * comps < out.len) : (i += 1) {
        var c: usize = 0;
        while (c < comps) : (c += 1) {
            const off = i * view.stride + c * componentSize(view.component_type);
            if (off + 4 > view.bytes.len) return;
            out[i * comps + c] = readComponent(view.component_type, view.bytes[off..]);
        }
    }
}

fn readComponent(comp_type: i64, bytes: []const u8) f32 {
    return switch (comp_type) {
        5126 => @bitCast(std.mem.readInt(u32, bytes[0..4], .little)),
        5125 => @floatFromInt(std.mem.readInt(u32, bytes[0..4], .little)),
        5123 => @floatFromInt(std.mem.readInt(u16, bytes[0..2], .little)),
        5121 => @floatFromInt(bytes[0]),
        5122 => @floatFromInt(std.mem.readInt(i16, bytes[0..2], .little)),
        5120 => @floatFromInt(@as(i8, @bitCast(bytes[0]))),
        else => 0,
    };
}

fn readAccessorVec3(root: std.json.Value, bin: []const u8, index: usize, out: []Vertex, comptime field: enum { pos, nrm }) !void {
    const view = accessorView(root, bin, index) orelse return;
    for (out, 0..) |*v, i| {
        const base = i * view.stride;
        if (base + 12 > view.bytes.len) return;
        const x = readComponent(view.component_type, view.bytes[base..]);
        const y = readComponent(view.component_type, view.bytes[base + 4 ..]);
        const z = readComponent(view.component_type, view.bytes[base + 8 ..]);
        if (field == .pos) v.pos = .{ x, y, z } else v.nrm = .{ x, y, z };
    }
}

fn readAccessorVec2(root: std.json.Value, bin: []const u8, index: usize, out: []Vertex) !void {
    const view = accessorView(root, bin, index) orelse return;
    for (out, 0..) |*v, i| {
        const base = i * view.stride;
        if (base + 8 > view.bytes.len) return;
        v.uv = .{ readComponent(view.component_type, view.bytes[base..]), readComponent(view.component_type, view.bytes[base + 4 ..]) };
    }
}

fn readAccessorJoints(root: std.json.Value, bin: []const u8, index: usize, out: []u16) !void {
    const view = accessorView(root, bin, index) orelse return;
    var i: usize = 0;
    while (i * 4 < out.len) : (i += 1) {
        const base = i * view.stride;
        if (base + 4 * componentSize(view.component_type) > view.bytes.len) return;
        var c: usize = 0;
        while (c < 4) : (c += 1) {
            const off = base + c * componentSize(view.component_type);
            out[i * 4 + c] = @intFromFloat(readComponent(view.component_type, view.bytes[off..]));
        }
    }
}

fn readAccessorIndices(root: std.json.Value, bin: []const u8, index: usize, out: []u32) !void {
    const view = accessorView(root, bin, index) orelse return;
    for (out, 0..) |*v, i| {
        const base = i * view.stride;
        v.* = @intFromFloat(readComponent(view.component_type, view.bytes[base..]));
    }
}

fn readAccessorMat4(root: std.json.Value, bin: []const u8, index: usize, joints: []Joint) !void {
    const view = accessorView(root, bin, index) orelse return;
    for (joints, 0..) |*j, i| {
        const base = i * view.stride;
        var m = Mat4{ .m = undefined };
        var k: usize = 0;
        while (k < 16) : (k += 1) {
            const off = base + k * 4;
            if (off + 4 > view.bytes.len) return;
            m.m[k] = readComponent(5126, view.bytes[off..]);
        }
        j.inv_bind = m;
    }
}

// ---- tests ---------------------------------------------------------------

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
