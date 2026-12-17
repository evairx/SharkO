const renderer = @import("../renderer.zig");
const shapes = @import("shapes.zig");
const clampRadii = shapes.clampRadii;
const Color = renderer.Color;
const AtlasRegion = renderer.AtlasRegion;
const Radii = renderer.Radii;
const atlas_size = renderer.atlas_size;
const floats_per_quad = renderer.floats_per_quad;
const mode_image_rotated = renderer.mode_image_rotated;
const Image = renderer.Image;
const Renderer = renderer.Renderer;

pub fn drawImageRotated(self: *Renderer, x: f32, y: f32, w: f32, h: f32, img: *Image, angle: f32) void {
    self.drawImageRotatedAlpha(x, y, w, h, img, angle, 1);
}

pub fn drawImageRotatedAlpha(self: *Renderer, x: f32, y: f32, w: f32, h: f32, img: *Image, angle: f32, alpha: f32) void {
    if (img.w <= 0 or img.h <= 0 or !(w > 0 and h > 0) or alpha <= 0) return;
    self.flush();
    const hw = w / 2;
    const hh = h / 2;
    const c = @cos(angle);
    const s = @sin(angle);
    const ex = @abs(c) * hw + @abs(s) * hh;
    const ey = @abs(s) * hw + @abs(c) * hh;
    const cx = x + hw;
    const cy = y + hh;
    const pad: f32 = 2;
    const qidx: u32 = @intCast(self.verts.items.len / floats_per_quad);
    const iidx: u32 = @intCast(self.imgs.items.len);
    self.imgs.append(self.a, img) catch {};
    self.quadEx(
        cx - ex - pad,
        cy - ey - pad,
        cx + ex + pad,
        cy + ey + pad,
        -ex - pad,
        -ey - pad,
        ex + pad,
        ey + pad,
        .{ hw, hh, 0, mode_image_rotated },
        .{ 0, 0, 0, 0 },
        Color{ .r = 1, .g = 1, .b = 1, .a = @min(alpha, 1) },
        Color{},
        .{ c, s, 0, 0 },
        .{ 0, 0, 0, 0 },
    );
    self.ops.append(self.a, .{ .kind = .image, .a = qidx, .b = iidx }) catch {};
    self.draw_start = @as(usize, qidx) + 1;
}

/// A turned image like drawImageRotatedAlpha, cut to a clip rectangle.
pub fn drawImageRotatedClipped(self: *Renderer, x: f32, y: f32, w: f32, h: f32, img: *Image, angle: f32, alpha: f32, cx0: f32, cy0: f32, cx1: f32, cy1: f32) void {
    if (img.w <= 0 or img.h <= 0 or !(w > 0 and h > 0) or alpha <= 0) return;
    const hw = w / 2;
    const hh = h / 2;
    const c = @cos(angle);
    const s = @sin(angle);
    const ex = @abs(c) * hw + @abs(s) * hh;
    const ey = @abs(s) * hw + @abs(c) * hh;
    const cx = x + hw;
    const cy = y + hh;
    const pad: f32 = 2;
    const x0 = @max(cx - ex - pad, cx0);
    const y0 = @max(cy - ey - pad, cy0);
    const x1 = @min(cx + ex + pad, cx1);
    const y1 = @min(cy + ey + pad, cy1);
    if (!(x1 > x0 and y1 > y0)) return;
    self.flush();
    const qidx: u32 = @intCast(self.verts.items.len / floats_per_quad);
    const iidx: u32 = @intCast(self.imgs.items.len);
    self.imgs.append(self.a, img) catch {};
    self.quadEx(x0, y0, x1, y1, x0 - cx, y0 - cy, x1 - cx, y1 - cy, .{ hw, hh, 0, mode_image_rotated }, .{ 0, 0, 0, 0 }, Color{ .r = 1, .g = 1, .b = 1, .a = @min(alpha, 1) }, Color{}, .{ c, s, 0, 0 }, .{ 0, 0, 0, 0 });
    self.ops.append(self.a, .{ .kind = .image, .a = qidx, .b = iidx }) catch {};
    self.draw_start = @as(usize, qidx) + 1;
}

pub fn upload(self: *Renderer, w: i32, h: i32, alpha: []const u8) ?AtlasRegion {
    if (w < 0 or h < 0 or alpha.len < @as(usize, @intCast(w * h))) return null;
    if (w == 0 or h == 0) return AtlasRegion{};
    const cw = w + 1;
    const ch = h + 1;
    if (cw > atlas_size or ch > atlas_size) return null;
    var slot = self.pack(cw, ch);
    if (slot == null) {
        self.flush();
        self.ops.append(self.a, .{ .kind = .clear_atlas }) catch {};
        self.shelves.clearRetainingCapacity();
        self.next_y = 0;
        self.gen += 1;
        slot = self.pack(cw, ch);
        if (slot == null) return null;
    }
    const pos = slot.?;
    const off = (self.stage.items.len + 3) & ~@as(usize, 3);
    while (self.stage.items.len < off) self.stage.append(self.a, 0) catch {};
    self.stage.appendSlice(self.a, alpha[0..@intCast(w * h)]) catch {};
    self.ops.append(self.a, .{
        .kind = .upload,
        .x = @intCast(pos.x),
        .y = @intCast(pos.y),
        .w = @intCast(w),
        .h = @intCast(h),
        .off = @intCast(off),
    }) catch {};
    return .{ .x = pos.x, .y = pos.y, .w = w, .h = h };
}

pub fn pack(self: *Renderer, cw: i32, ch: i32) ?struct { x: i32, y: i32 } {
    var best: isize = -1;
    for (self.shelves.items, 0..) |s, i| {
        if (s.h >= ch and s.x + cw <= atlas_size and (best < 0 or s.h < self.shelves.items[@intCast(best)].h)) {
            best = @intCast(i);
        }
    }
    if (best >= 0) {
        const s = &self.shelves.items[@intCast(best)];
        const x = s.x;
        const y = s.y;
        s.x += cw;
        return .{ .x = x, .y = y };
    }
    if (self.next_y + ch > atlas_size) return null;
    const y = self.next_y;
    self.shelves.append(self.a, .{ .y = y, .h = ch, .x = cw }) catch return null;
    self.next_y += ch;
    return .{ .x = 0, .y = y };
}

pub fn atlasGeneration(self: *const Renderer) i32 {
    return self.gen;
}

pub fn glyph(self: *Renderer, x: f32, y: f32, region: AtlasRegion, color: Color) void {
    if (region.w <= 0 or region.h <= 0) return;
    const w: f32 = @floatFromInt(region.w);
    const h: f32 = @floatFromInt(region.h);
    self.quad(x, y, x + w, y + h, @floatFromInt(region.x), @floatFromInt(region.y), @floatFromInt(region.x + region.w), @floatFromInt(region.y + region.h), .{ 0, 0, 0, 1 }, .{ 0, 0, 0, 0 }, color, Color{});
}

pub fn glyphClipped(self: *Renderer, x: f32, y: f32, region: AtlasRegion, color: Color, cx0: f32, cy0: f32, cx1: f32, cy1: f32) void {
    if (region.w <= 0 or region.h <= 0) return;
    const gw: f32 = @floatFromInt(region.w);
    const gh: f32 = @floatFromInt(region.h);
    const x0 = @max(x, cx0);
    const y0 = @max(y, cy0);
    const x1 = @min(x + gw, cx1);
    const y1 = @min(y + gh, cy1);
    if (!(x1 > x0 and y1 > y0)) return;
    const tu0 = @as(f32, @floatFromInt(region.x)) + (x0 - x);
    const tv0 = @as(f32, @floatFromInt(region.y)) + (y0 - y);
    const tu1 = @as(f32, @floatFromInt(region.x)) + (x1 - x);
    const tv1 = @as(f32, @floatFromInt(region.y)) + (y1 - y);
    self.quad(x0, y0, x1, y1, tu0, tv0, tu1, tv1, .{ 0, 0, 0, 1 }, .{ 0, 0, 0, 0 }, color, Color{});
}

pub fn drawImage(self: *Renderer, x: f32, y: f32, w: f32, h: f32, img: *Image) void {
    self.drawImageRounded(x, y, w, h, img, .{});
}

pub fn drawImageRounded(self: *Renderer, x: f32, y: f32, w: f32, h: f32, img: *Image, radii: Radii) void {
    if (img.w <= 0 or img.h <= 0 or !(w > 0 and h > 0)) return;
    self.flush();
    const qidx: u32 = @intCast(self.verts.items.len / floats_per_quad);
    const iidx: u32 = @intCast(self.imgs.items.len);
    self.imgs.append(self.a, img) catch {};
    const hw = w / 2;
    const hh = h / 2;
    const cr = clampRadii(radii, hw, hh);
    const idlo: u32 = @truncate(img.id);
    const idhi: u32 = @truncate(img.id >> 32);
    self.quad(x, y, x + w, y + h, 0, 0, 1, 1, .{ hw, hh, 0, 2 }, cr, Color{ .r = 1, .g = 1, .b = 1, .a = 1 }, .{ .r = @bitCast(idlo), .g = @bitCast(idhi), .b = 0, .a = 0 });
    self.ops.append(self.a, .{ .kind = .image, .a = qidx, .b = iidx }) catch {};
    self.draw_start = @as(usize, qidx) + 1;
}

pub fn drawImageClipped(self: *Renderer, x: f32, y: f32, w: f32, h: f32, img: *Image, cx0: f32, cy0: f32, cx1: f32, cy1: f32) void {
    self.drawImageClippedAlpha(x, y, w, h, img, cx0, cy0, cx1, cy1, 1);
}

/// `drawImageClipped` with the whole image faded to `alpha` (0..1).
pub fn drawImageClippedAlpha(self: *Renderer, x: f32, y: f32, w: f32, h: f32, img: *Image, cx0: f32, cy0: f32, cx1: f32, cy1: f32, alpha: f32) void {
    if (img.w <= 0 or img.h <= 0 or !(w > 0 and h > 0) or !(alpha > 0)) return;
    const x0 = @max(x, cx0);
    const y0 = @max(y, cy0);
    const x1 = @min(x + w, cx1);
    const y1 = @min(y + h, cy1);
    if (!(x1 > x0 and y1 > y0)) return;
    self.flush();
    const qidx: u32 = @intCast(self.verts.items.len / floats_per_quad);
    const iidx: u32 = @intCast(self.imgs.items.len);
    self.imgs.append(self.a, img) catch {};
    const idlo: u32 = @truncate(img.id);
    const idhi: u32 = @truncate(img.id >> 32);
    self.quad(x0, y0, x1, y1, (x0 - x) / w, (y0 - y) / h, (x1 - x) / w, (y1 - y) / h, .{ (x1 - x0) / 2, (y1 - y0) / 2, 0, 2 }, .{ 0, 0, 0, 0 }, Color{ .r = 1, .g = 1, .b = 1, .a = @min(alpha, 1) }, .{ .r = @bitCast(idlo), .g = @bitCast(idhi), .b = 0, .a = 0 });
    self.ops.append(self.a, .{ .kind = .image, .a = qidx, .b = iidx }) catch {};
    self.draw_start = @as(usize, qidx) + 1;
}

pub fn resetAtlas(self: *Renderer) void {
    self.shelves.clearRetainingCapacity();
    self.next_y = 0;
    self.gen += 1;
    self.requestFullFrame();
}
