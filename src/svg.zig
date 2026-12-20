const std = @import("std");
const color_mod = @import("ui/color.zig");
const xml_impl = @import("svg/xml.zig");
const raster = @import("svg/raster.zig");

pub const Rgba = color_mod.Rgba;

pub const Paint = union(enum) {
    none,
    current_color,
    rgba: Rgba,
};

pub const LineCap = enum { butt, round, square };
pub const LineJoin = enum { miter, round, bevel };
pub const FillRule = enum { nonzero, evenodd };

pub const Point = struct { x: f32, y: f32 };

pub const Subpath = struct {
    points: std.ArrayListUnmanaged(Point) = .{},
    closed: bool = false,
};

pub const Shape = struct {
    subpaths: std.ArrayListUnmanaged(Subpath) = .{},
    fill: Paint = .{ .rgba = .{ .r = 0, .g = 0, .b = 0, .a = 1 } },
    stroke: Paint = .none,
    stroke_width: f32 = 1,
    line_cap: LineCap = .butt,
    line_join: LineJoin = .miter,
    fill_rule: FillRule = .nonzero,
    fill_opacity: f32 = 1,
    stroke_opacity: f32 = 1,
    opacity: f32 = 1,

    pub fn deinit(self: *Shape, a: std.mem.Allocator) void {
        for (self.subpaths.items) |*sp| sp.points.deinit(a);
        self.subpaths.deinit(a);
    }
};

pub const Transform = struct {
    a: f32 = 1,
    b: f32 = 0,
    c: f32 = 0,
    d: f32 = 1,
    e: f32 = 0,
    f: f32 = 0,

    pub fn apply(self: Transform, x: f32, y: f32) Point {
        return .{
            .x = self.a * x + self.c * y + self.e,
            .y = self.b * x + self.d * y + self.f,
        };
    }

    pub fn mul(m1: Transform, m2: Transform) Transform {
        return .{
            .a = m1.a * m2.a + m1.c * m2.b,
            .b = m1.b * m2.a + m1.d * m2.b,
            .c = m1.a * m2.c + m1.c * m2.d,
            .d = m1.b * m2.c + m1.d * m2.d,
            .e = m1.a * m2.e + m1.c * m2.f + m1.e,
            .f = m1.b * m2.e + m1.d * m2.f + m1.f,
        };
    }

    pub fn scaleFactor(self: Transform) f32 {
        const sx = @sqrt(self.a * self.a + self.b * self.b);
        const sy = @sqrt(self.c * self.c + self.d * self.d);
        return (sx + sy) * 0.5;
    }
};

pub const SvgDoc = struct {
    a: std.mem.Allocator,
    width: f32 = 24,
    height: f32 = 24,
    vb_x: f32 = 0,
    vb_y: f32 = 0,
    vb_w: f32 = 24,
    vb_h: f32 = 24,
    uses_current_color: bool = false,
    has_stroke: bool = false,
    shapes: std.ArrayListUnmanaged(Shape) = .{},

    pub fn deinit(self: *SvgDoc) void {
        for (self.shapes.items) |*sh| sh.deinit(self.a);
        self.shapes.deinit(self.a);
        self.* = undefined;
    }
};

pub const SvgError = error{
    InvalidSvg,
    OutOfMemory,
};

pub fn parse(a: std.mem.Allocator, xml: []const u8) SvgError!SvgDoc {
    var doc = SvgDoc{ .a = a };
    errdefer doc.deinit();

    var p = XmlParser{ .src = xml, .doc = &doc };
    try p.parseRoot();
    return doc;
}

/// The stroke width the drawing uses, in its own (viewBox) units: the first
/// stroked shape's, or null when nothing in it is stroked.
pub fn strokeWidthOf(doc: *const SvgDoc) ?f32 {
    for (doc.shapes.items) |*sh| {
        if (sh.stroke != .none and sh.stroke_width > 0) return sh.stroke_width;
    }
    return null;
}

/// Draws every line of the drawing `width` thick (viewBox units). A drawing
/// with no stroke at all gets an outline in each shape's fill paint, so a
/// filled icon grows bolder too; 0 takes every stroke away.
pub fn overrideStroke(doc: *SvgDoc, width: f32) void {
    const wd = @max(width, 0);
    const outline = !doc.has_stroke and wd > 0;
    for (doc.shapes.items) |*sh| {
        if (sh.stroke != .none) {
            sh.stroke_width = wd;
        } else if (outline and sh.fill != .none) {
            sh.stroke = sh.fill;
            sh.stroke_opacity = sh.fill_opacity;
            sh.stroke_width = wd;
            sh.line_join = .round;
            sh.line_cap = .round;
        }
    }
    if (outline) doc.has_stroke = true;
}

pub fn fitScale(doc: *const SvgDoc, w: i32, h: i32) f32 {
    if (doc.vb_w <= 0 or doc.vb_h <= 0 or w <= 0 or h <= 0) return 0;
    return @min(@as(f32, @floatFromInt(w)) / doc.vb_w, @as(f32, @floatFromInt(h)) / doc.vb_h);
}

pub fn strokeScale(doc: *const SvgDoc, w: i32, h: i32, min_stroke_scale: f32) f32 {
    const scale = fitScale(doc, w, h);
    if (!doc.has_stroke) return scale;
    return @max(scale, min_stroke_scale);
}

pub fn rasterizeInto(doc: *const SvgDoc, dst_bgra: []u8, w: i32, h: i32, current_color: Rgba, min_stroke_scale: f32) void {
    if (w <= 0 or h <= 0) return;
    const total: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4;
    if (dst_bgra.len < total) return;
    @memset(dst_bgra[0..total], 0);

    if (doc.vb_w <= 0 or doc.vb_h <= 0) return;
    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(h);
    const scale = fitScale(doc, w, h);
    const stroke_scale = strokeScale(doc, w, h, min_stroke_scale);
    const ox = (fw - doc.vb_w * scale) * 0.5 - doc.vb_x * scale;
    const oy = (fh - doc.vb_h * scale) * 0.5 - doc.vb_y * scale;

    for (doc.shapes.items) |*sh| {
        if (sh.opacity <= 0 or sh.subpaths.items.len == 0) continue;
        if (resolvePaint(sh.fill, current_color, sh.fill_opacity * sh.opacity)) |fc| {
            rasterizeFill(dst_bgra, w, h, sh, scale, ox, oy, fc);
        }
        if (sh.stroke_width > 0) {
            if (resolvePaint(sh.stroke, current_color, sh.stroke_opacity * sh.opacity)) |sc| {
                rasterizeStroke(dst_bgra, w, h, sh, scale, stroke_scale, ox, oy, sc);
            }
        }
    }
}

const resolvePaint = raster.resolvePaint;
const rasterizeFill = raster.rasterizeFill;
const rasterizeStroke = raster.rasterizeStroke;

const XmlParser = xml_impl.XmlParser;

test "a stroke width override thickens every stroked line and outlines a filled drawing" {
    const a = std.testing.allocator;
    var lines = try parse(a, "<svg viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\"><path d=\"M6 9l6 6l6 -6\"/></svg>");
    defer lines.deinit();
    try std.testing.expectEqual(@as(?f32, 2), strokeWidthOf(&lines));
    overrideStroke(&lines, 3.5);
    try std.testing.expectEqual(@as(?f32, 3.5), strokeWidthOf(&lines));
    var filled = try parse(a, "<svg viewBox=\"0 0 24 24\"><rect x=\"4\" y=\"4\" width=\"16\" height=\"16\"/></svg>");
    defer filled.deinit();
    try std.testing.expectEqual(@as(?f32, null), strokeWidthOf(&filled));
    overrideStroke(&filled, 2);
    try std.testing.expect(filled.has_stroke);
    try std.testing.expectEqual(@as(?f32, 2), strokeWidthOf(&filled));
}
