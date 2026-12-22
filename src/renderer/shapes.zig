const std = @import("std");
const renderer = @import("../renderer.zig");
const Color = renderer.Color;
const Radii = renderer.Radii;
const floats_per_quad = renderer.floats_per_quad;
const mode_rect = renderer.mode_rect;
const mode_linear_gradient = renderer.mode_linear_gradient;
const mode_radial_gradient = renderer.mode_radial_gradient;
const mode_ellipse = renderer.mode_ellipse;
const mode_glass = renderer.mode_glass;
const mode_shadow = renderer.mode_shadow;
const mode_water_letter = renderer.mode_water_letter;
const Renderer = renderer.Renderer;

pub fn quad(self: *Renderer, x0: f32, y0: f32, x1: f32, y1: f32, px0: f32, py0: f32, px1: f32, py1: f32, size: [4]f32, radii: [4]f32, fill: Color, border: Color) void {
    self.quadEx(x0, y0, x1, y1, px0, py0, px1, py1, size, radii, fill, border, .{ 1, 0, 0, 0 }, .{ 0, 0, 0, 0 });
}

pub fn quadEx(
    self: *Renderer,
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    px0: f32,
    py0: f32,
    px1: f32,
    py1: f32,
    size: [4]f32,
    radii: [4]f32,
    fill_in: Color,
    border_in: Color,
    xform: [4]f32,
    extra: [4]f32,
) void {
    var fill = fill_in;
    var border = border_in;
    if (self.alpha_mul != 1) {
        const k = self.alpha_mul;
        fill = .{ .r = fill.r * k, .g = fill.g * k, .b = fill.b * k, .a = fill.a * k };
        const mode = size[3];
        if (mode == mode_rect or mode == mode_linear_gradient or mode == mode_radial_gradient) {
            border = .{ .r = border.r * k, .g = border.g * k, .b = border.b * k, .a = border.a * k };
        }
    }
    self.verts.appendSlice(self.a, &.{
        x0,       y0,       x1,       y1,
        px0,      py0,      px1,      py1,
        size[0],  size[1],  size[2],  size[3],
        radii[0], radii[1], radii[2], radii[3],
        fill.r,   fill.g,   fill.b,   fill.a,
        border.r, border.g, border.b, border.a,
        xform[0], xform[1], xform[2], xform[3],
        extra[0], extra[1], extra[2], extra[3],
    }) catch {};
}

pub fn clampRadii(r: Radii, hw: f32, hh: f32) [4]f32 {
    const lim = @min(hw, hh);
    return .{
        @min(@max(r.tl, 0), lim),
        @min(@max(r.tr, 0), lim),
        @min(@max(r.br, 0), lim),
        @min(@max(r.bl, 0), lim),
    };
}

pub fn rect(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radius: f32, border_width: f32, fill: Color, border: Color) void {
    self.rectRounded(x, y, w, h, .{ .tl = radius, .tr = radius, .br = radius, .bl = radius }, border_width, fill, border);
}

pub fn rectRounded(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, border_width: f32, fill: Color, border: Color) void {
    if (!(w > 0 and h > 0)) return;
    const hw = w / 2;
    const hh = h / 2;
    const cr = clampRadii(radii, hw, hh);
    const bw = @min(@max(border_width, 0), @min(hw, hh));
    const pad: f32 = 1;
    self.quad(x - pad, y - pad, x + w + pad, y + h + pad, -hw - pad, -hh - pad, hw + pad, hh + pad, .{ hw, hh, bw, 0 }, cr, fill, border);
}

pub fn boxShadow(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, blur: f32, color: Color) void {
    if (!(w > 0 and h > 0 and color.a > 0)) return;
    const hw = w / 2;
    const hh = h / 2;
    const cr = clampRadii(radii, hw, hh);
    const sigma = @max(blur / 3.0, 0.5);
    const pad = @max(blur, 1.0) + 1.0;
    self.quadEx(
        x - pad,
        y - pad,
        x + w + pad,
        y + h + pad,
        -hw - pad,
        -hh - pad,
        hw + pad,
        hh + pad,
        .{ hw, hh, 0, mode_shadow },
        cr,
        color,
        .{},
        .{ 1, 0, 0, 0 },
        .{ sigma, 0, 0, 0 },
    );
}

pub fn waterLetterPulse(
    self: *Renderer,
    cx: f32,
    cy: f32,
    radius: f32,
    age_norm: f32,
    seed: f32,
    clip_x0: f32,
    clip_y0: f32,
    clip_x1: f32,
    clip_y1: f32,
) void {
    if (!(radius > 0 and age_norm >= 0 and age_norm <= 1)) return;
    const rx0 = cx - radius;
    const ry0 = cy - radius;
    const rx1 = cx + radius;
    const ry1 = cy + radius;
    const x0 = @max(rx0, clip_x0);
    const y0 = @max(ry0, clip_y0);
    const x1 = @min(rx1, clip_x1);
    const y1 = @min(ry1, clip_y1);
    if (!(x1 > x0 and y1 > y0)) return;
    const px0 = x0 - cx;
    const py0 = y0 - cy;
    const px1 = x1 - cx;
    const py1 = y1 - cy;
    self.quadEx(
        x0,
        y0,
        x1,
        y1,
        px0,
        py0,
        px1,
        py1,
        .{ radius, radius, 0, mode_water_letter },
        .{ px0, py0, px1, py1 },
        .{ .r = 0.25, .g = 0.78, .b = 0.98, .a = 1.0 },
        .{},
        .{ 1, 0, 0, 0 },
        .{ age_norm, seed, 0, 0 },
    );
}

pub fn glassCard(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, border_width: f32, fill: Color, border: Color, blur_px: f32, specular: f32) void {
    self.glassCardEx(x, y, w, h, radii, border_width, fill, border, blur_px, specular, 0, 0);
}

/// `glassCard` with `frost` (0..1): 1 blurs what is behind smoothly, like
/// CSS `backdrop-filter: blur()` (the backend builds mips of the backdrop).
/// The pane fades as a whole with `alpha_mul`.
pub fn glassCardEx(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, border_width: f32, fill: Color, border: Color, blur_px: f32, specular: f32, frost: f32, feather_x: f32) void {
    if (!(w > 0 and h > 0)) return;
    self.flush();
    const qidx: u32 = @intCast(self.verts.items.len / floats_per_quad);
    const hw = w / 2;
    const hh = h / 2;
    const cr = clampRadii(radii, hw, hh);
    const bw = @min(@max(border_width, 0), @min(hw, hh));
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
        .{ hw, hh, bw, mode_glass },
        cr,
        fill,
        border,
        .{ std.math.clamp(self.alpha_mul, 0, 1), 0, 0, 0 },
        .{ @max(blur_px, 0), @max(specular, 0), std.math.clamp(frost, 0, 1), @max(feather_x, 0) },
    );
    self.ops.append(self.a, .{ .kind = .backdrop, .a = qidx, .b = 1 }) catch {};
    self.draw_start = self.verts.items.len / floats_per_quad;
}

/// A drop, by its centre and radius; radius 0 is no drop.
pub const Drop = struct { x: f32 = 0, y: f32 = 0, r: f32 = 0 };

/// How far a drop's neck reaches, in drop radii.
pub const drop_neck: f32 = 1.5;

/// Frosted glass (see `glassCardEx`) that flows together with a drop next to
/// it, like slime: where they come close a neck joins them. The CPU
/// rasterizer has neither the blur nor the drop: it fills the plain box.
pub fn frostedSlime(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radius: f32, drop: Drop, border_width: f32, fill: Color, border: Color, blur_px: f32) void {
    if (!(w > 0 and h > 0)) return;
    self.flush();
    const qidx: u32 = @intCast(self.verts.items.len / floats_per_quad);
    const hw = w / 2;
    const hh = h / 2;
    const cx = x + hw;
    const cy = y + hh;
    const dr = @max(drop.r, 0);
    // The box and the drop with its neck, around the box's centre.
    const reach_px = dr * (1 + drop_neck / 4) + 1;
    const ex = if (dr > 0) @max(hw + dr * drop_neck / 4 + 1, @abs(drop.x - cx) + reach_px) else hw + 1;
    const ey = if (dr > 0) @max(hh + dr * drop_neck / 4 + 1, @abs(drop.y - cy) + reach_px) else hh + 1;
    self.quadEx(
        cx - ex,
        cy - ey,
        cx + ex,
        cy + ey,
        -ex,
        -ey,
        ex,
        ey,
        .{ hw, hh, @min(@max(border_width, 0), @min(hw, hh)), mode_glass },
        clampRadii(.{ .tl = radius, .tr = radius, .br = radius, .bl = radius }, hw, hh),
        fill,
        border,
        .{ std.math.clamp(self.alpha_mul, 0, 1), drop.x - cx, drop.y - cy, dr },
        .{ @max(blur_px, 0), 0, 1, 0 },
    );
    self.ops.append(self.a, .{ .kind = .backdrop, .a = qidx, .b = 1 }) catch {};
    self.draw_start = self.verts.items.len / floats_per_quad;
}

pub fn radialGlow(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, center_x: f32, center_y: f32, radius: f32, strength: f32, edge_only: bool) void {
    if (!(w > 0 and h > 0 and radius > 0 and strength > 0)) return;
    const hw = w / 2;
    const hh = h / 2;
    const pad: f32 = 1;
    const cr = clampRadii(radii, hw, hh);
    self.quad(
        x - pad,
        y - pad,
        x + w + pad,
        y + h + pad,
        -hw - pad,
        -hh - pad,
        hw + pad,
        hh + pad,
        .{ hw, hh, 0, if (edge_only) 5 else 3 },
        cr,
        .{ .r = strength, .g = strength, .b = strength, .a = strength },
        .{ .r = center_x - hw, .g = center_y - hh, .b = radius, .a = 0 },
    );
}

pub fn edgeGlow(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, angle: f32, ring_width: f32, strength: f32) void {
    if (!(w > 0 and h > 0 and strength > 0)) return;
    const hw = w / 2;
    const hh = h / 2;
    const pad: f32 = 1;
    const cr = clampRadii(radii, hw, hh);
    self.quad(
        x - pad,
        y - pad,
        x + w + pad,
        y + h + pad,
        -hw - pad,
        -hh - pad,
        hw + pad,
        hh + pad,
        .{ hw, hh, ring_width, 4 },
        cr,
        .{ .r = 1, .g = 1, .b = 1, .a = 0.95 },
        .{ .r = @cos(angle), .g = @sin(angle), .b = @cos(0.42), .a = strength },
    );
}

pub fn linearGradient(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, from: Color, to: Color, angle: f32) void {
    if (!(w > 0 and h > 0)) return;
    const hw = w / 2;
    const hh = h / 2;
    const pad: f32 = 1;
    const cr = clampRadii(radii, hw, hh);
    const dx = @cos(angle);
    const dy = @sin(angle);
    const extent = @abs(dx) * hw + @abs(dy) * hh;
    self.quadEx(
        x - pad,
        y - pad,
        x + w + pad,
        y + h + pad,
        -hw - pad,
        -hh - pad,
        hw + pad,
        hh + pad,
        .{ hw, hh, 0, mode_linear_gradient },
        cr,
        from,
        to,
        .{ 1, 0, 0, 0 },
        .{ dx, dy, @max(extent, 0.0001), 0 },
    );
}

pub fn radialGradient(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, from: Color, to: Color, cx: f32, cy: f32, radius: f32) void {
    self.radialGradientEx(x, y, w, h, radii, from, to, cx, cy, radius, radius, 0);
}

pub fn radialGradientEx(self: *Renderer, x: f32, y: f32, w: f32, h: f32, radii: Radii, from: Color, to: Color, cx: f32, cy: f32, rx: f32, ry: f32, angle: f32) void {
    if (!(w > 0 and h > 0 and rx > 0)) return;
    const hw = w / 2;
    const hh = h / 2;
    const pad: f32 = 1;
    const cr = clampRadii(radii, hw, hh);
    self.quadEx(
        x - pad,
        y - pad,
        x + w + pad,
        y + h + pad,
        -hw - pad,
        -hh - pad,
        hw + pad,
        hh + pad,
        .{ hw, hh, 0, mode_radial_gradient },
        cr,
        from,
        to,
        .{ @cos(angle), @sin(angle), 0, 0 },
        .{ cx, cy, rx, if (ry > 0) ry else rx },
    );
}

pub fn ellipse(self: *Renderer, x: f32, y: f32, w: f32, h: f32, rx: f32, ry: f32, angle: f32, color: Color) void {
    if (!(w > 0 and h > 0 and rx > 0 and ry > 0)) return;
    const hw = w / 2;
    const hh = h / 2;
    const c = @cos(angle);
    const s = @sin(angle);
    const ex = @max(hw, @sqrt(rx * rx * c * c + ry * ry * s * s));
    const ey = @max(hh, @sqrt(rx * rx * s * s + ry * ry * c * c));
    const cx = x + hw;
    const cy = y + hh;
    const pad: f32 = 1.5;
    self.quadEx(
        cx - ex - pad,
        cy - ey - pad,
        cx + ex + pad,
        cy + ey + pad,
        -ex - pad,
        -ey - pad,
        ex + pad,
        ey + pad,
        .{ ex, ey, 0, mode_ellipse },
        .{ 0, 0, 0, 0 },
        color,
        Color{},
        .{ c, s, 0, 0 },
        .{ 0, 0, rx, ry },
    );
}
