const std = @import("std");
const media = @import("../media.zig");
const model3d = @import("../model3d.zig");
const gltf = @import("gltf.zig");
const Vertex = model3d.Vertex;
const Primitive = model3d.Primitive;
const Material = model3d.Material;
const Joint = model3d.Joint;
const Channel = model3d.Channel;
const AnimationClip = model3d.AnimationClip;
const Node = model3d.Node;
const Model3D = model3d.Model3D;
const getField = gltf.getField;
const intField = gltf.intField;
const vec3From = gltf.vec3From;
const vec4From = gltf.vec4From;
const quatFrom = gltf.quatFrom;
const asF32 = gltf.asF32;
const accessorCount = gltf.accessorCount;
const bufferViewBytes = gltf.bufferViewBytes;
const readAccessorFloats = gltf.readAccessorFloats;
const readAccessorVec3 = gltf.readAccessorVec3;
const readAccessorVec2 = gltf.readAccessorVec2;
const readAccessorJoints = gltf.readAccessorJoints;
const readAccessorIndices = gltf.readAccessorIndices;
const readAccessorMat4 = gltf.readAccessorMat4;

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

pub fn parseNodes(self: *Model3D, a: std.mem.Allocator, root: std.json.Value) !void {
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

pub fn parseMeshes(self: *Model3D, a: std.mem.Allocator, root: std.json.Value, bin: []const u8) !void {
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

pub const DecodedTexture = struct { data: []u8, w: i32, h: i32 };

pub fn parseMaterials(self: *Model3D, a: std.mem.Allocator, root: std.json.Value, bin: []const u8) !void {
    const mats_val = getField(root, "materials") orelse {
        self.materials = try a.alloc(Material, 0);
        return;
    };
    const mats = mats_val.array.items;
    const out = try a.alloc(Material, mats.len);
    for (out) |*m| m.* = .{};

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
                    texture_image = null;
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

pub const max_model_texture_dim: i32 = 512;

pub fn decodeImage(a: std.mem.Allocator, root: std.json.Value, bin: []const u8, index: usize) !?DecodedTexture {
    const images_val = getField(root, "images") orelse return null;
    if (index >= images_val.array.items.len) return null;
    const img_obj = images_val.array.items[index];
    const bv_idx: usize = @intCast(getField(img_obj, "bufferView").?.integer);
    const bytes = bufferViewBytes(root, bin, bv_idx) orelse return null;
    var decoded = media.decodeRasterImage(a, bytes) catch return null;
    while (decoded.w > max_model_texture_dim or decoded.h > max_model_texture_dim) {
        const nw = @max(1, @divTrunc(decoded.w, 2));
        const nh = @max(1, @divTrunc(decoded.h, 2));
        const next = downsampleHalf(a, decoded.bgra, decoded.w, decoded.h, nw, nh) catch break;
        a.free(decoded.bgra);
        decoded = .{ .w = nw, .h = nh, .bgra = next };
    }
    return .{ .data = decoded.bgra, .w = decoded.w, .h = decoded.h };
}

pub fn downsampleHalf(a: std.mem.Allocator, src: []const u8, sw: i32, sh: i32, dw: i32, dh: i32) ![]u8 {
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

pub fn parseSkin(self: *Model3D, a: std.mem.Allocator, root: std.json.Value, bin: []const u8) !void {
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

pub fn parseAnimation(self: *Model3D, a: std.mem.Allocator, root: std.json.Value, bin: []const u8) !void {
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
