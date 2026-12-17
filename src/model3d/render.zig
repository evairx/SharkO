const gpu = @import("../renderer.zig");
const model3d = @import("../model3d.zig");
const math = @import("math.zig");
const RenderMode = Model3D.RenderMode;
const ScreenVert = Model3D.ScreenVert;
const Vec3 = model3d.Vec3;
const Mat4 = model3d.Mat4;
const dot = math.dot;
const normalize = math.normalize;
const Vertex = model3d.Vertex;
const Material = model3d.Material;
const Camera = model3d.Camera;
const Model3D = model3d.Model3D;
const std = @import("std");

pub fn render(self: *Model3D, model: Mat4, camera: Camera, time: f32, w: i32, h: i32) ?*gpu.Image {
    return self.renderMode(model, camera, time, w, h, .color);
}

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

    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(h);
    const target_bgra: []u8 = if (mode == .color) self.out_bgra else self.shadow_bgra;
    const target_depth: []f32 = if (mode == .color) self.depth else self.shadow_depth;
    @memset(target_depth, 1e30);
    @memset(target_bgra, 0);

    for (self.world_verts, 0..) |v, i| {
        const clip = mvp.transformPoint(.{ .x = v.pos[0], .y = v.pos[1], .z = v.pos[2] });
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

pub fn ensureOutput(self: *Model3D, w: i32, h: i32, mode: RenderMode) !void {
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

pub fn skinVertices(self: *Model3D) void {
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

pub fn rasterTriangle(a: ScreenVert, b: ScreenVert, c: ScreenVert, mat: Material, light: Vec3, w: i32, h: i32, target_bgra: []u8, target_depth: []f32, mode: RenderMode) void {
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
            const shade = 0.62 + 0.62 * diff;
            rgb[0] = @min(1, rgb[0] * shade + mat.emissive[0] * 0.6);
            rgb[1] = @min(1, rgb[1] * shade + mat.emissive[1] * 0.6);
            rgb[2] = @min(1, rgb[2] * shade + mat.emissive[2] * 0.6);

            target_bgra[o] = toByte(rgb[2]);
            target_bgra[o + 1] = toByte(rgb[1]);
            target_bgra[o + 2] = toByte(rgb[0]);
            target_bgra[o + 3] = 255;
        }
    }
}

pub fn accumulateSkin(skin: []const Mat4, joint: u16, w: f32, v: Vertex, px: *f32, py: *f32, pz: *f32, nx: *f32, ny: *f32, nz: *f32) void {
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

pub fn edge(a: Model3D.ScreenVert, b: Model3D.ScreenVert, p: Model3D.ScreenVert) f32 {
    return (p.x - a.x) * (b.y - a.y) - (p.y - a.y) * (b.x - a.x);
}

pub fn sampleMaterial(mat: Material, u: f32, v: f32) [3]f32 {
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
    const p00: usize = @intCast(y0 * stride + x0 * 4);
    const p10: usize = @intCast(y0 * stride + x1 * 4);
    const p01: usize = @intCast(y1 * stride + x0 * 4);
    const p11: usize = @intCast(y1 * stride + x1 * 4);
    const b = bilerp(@as(f32, @floatFromInt(mat.owned_bgra[p00])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p10])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p01])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p11])) / 255, wx, wy);
    const g = bilerp(@as(f32, @floatFromInt(mat.owned_bgra[p00 + 1])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p10 + 1])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p01 + 1])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p11 + 1])) / 255, wx, wy);
    const r = bilerp(@as(f32, @floatFromInt(mat.owned_bgra[p00 + 2])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p10 + 2])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p01 + 2])) / 255, @as(f32, @floatFromInt(mat.owned_bgra[p11 + 2])) / 255, wx, wy);
    return .{ r, g, b };
}

pub fn bilerp(a00: f32, a10: f32, a01: f32, a11: f32, wx: f32, wy: f32) f32 {
    const top = a00 + (a10 - a00) * wx;
    const bot = a01 + (a11 - a01) * wx;
    return top + (bot - top) * wy;
}

pub fn toByte(v: f32) u8 {
    const s = v * 255.0 + 0.5;
    if (s <= 0) return 0;
    if (s >= 255) return 255;
    return @intFromFloat(s);
}
