const renderer = @import("../renderer.zig");
const Color = renderer.Color;
const floats_per_quad = renderer.floats_per_quad;
const mode_circle = renderer.mode_circle;
const mode_ocean = renderer.mode_ocean;
const mode_wake = renderer.mode_wake;
const mode_swipe = renderer.mode_swipe;
const OceanParams = renderer.OceanParams;
const max_mesh_bones = renderer.max_mesh_bones;
const MeshDraw = renderer.MeshDraw;
const Renderer = renderer.Renderer;

pub fn oceanBackdrop(self: *Renderer, x: f32, y: f32, w: f32, h: f32, params: OceanParams) void {
    if (!(w > 0 and h > 0)) return;
    const hw = w * 0.5;
    const hh = h * 0.5;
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

pub fn panSwipe(self: *Renderer, x: f32, y: f32, w: f32, h: f32, blur_px: f32, strength: f32, progress: f32, time: f32) void {
    if (!self.gpu_active or !(w > 0 and h > 0) or !(strength > 0)) return;
    self.flush();
    const qidx: u32 = @intCast(self.verts.items.len / floats_per_quad);
    self.swipeQuad(x, y, w, h, blur_px, strength, progress, time, 0);
    self.ops.append(self.a, .{ .kind = .backdrop, .a = qidx, .b = 1 }) catch {};
    self.draw_start = self.verts.items.len / floats_per_quad;
}

pub fn panSwipeLight(self: *Renderer, x: f32, y: f32, w: f32, h: f32, blur_px: f32, strength: f32, progress: f32, time: f32) void {
    if (!self.gpu_active or !(w > 0 and h > 0) or !(strength > 0)) return;
    self.swipeQuad(x, y, w, h, blur_px, strength, progress, time, 1);
}

pub fn swipeQuad(self: *Renderer, x: f32, y: f32, w: f32, h: f32, blur_px: f32, strength: f32, progress: f32, time: f32, pass: f32) void {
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
