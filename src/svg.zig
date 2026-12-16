//! Pure Zig SVG parser and antialiased CPU vector rasterizer.
//!
//! Parses `<svg>`, `<g>`, `<path>`, `<circle>`, `<ellipse>`, `<rect>`, `<line>`,
//! `<polyline>`, and `<polygon>` (including `currentColor`, `viewBox`, SVG path
//! commands M/L/H/V/C/S/Q/T/A/Z, transforms, fills, and strokes) once into an
//! `SvgDoc`, then rasterizes on demand into a premultiplied BGRA8 buffer with
//! zero per-frame allocations when reusing the target slice.
const std = @import("std");
const color_mod = @import("ui/color.zig");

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

    fn deinit(self: *Shape, a: std.mem.Allocator) void {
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

const InheritedStyle = struct {
    fill: Paint = .{ .rgba = .{ .r = 0, .g = 0, .b = 0, .a = 1 } },
    stroke: Paint = .none,
    stroke_width: f32 = 1,
    line_cap: LineCap = .butt,
    line_join: LineJoin = .miter,
    fill_rule: FillRule = .nonzero,
    fill_opacity: f32 = 1,
    stroke_opacity: f32 = 1,
    opacity: f32 = 1,
    xf: Transform = .{},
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

/// Parses SVG XML into an `SvgDoc`. Caller owns returned doc and calls `deinit`.
pub fn parse(a: std.mem.Allocator, xml: []const u8) SvgError!SvgDoc {
    var doc = SvgDoc{ .a = a };
    errdefer doc.deinit();

    var p = XmlParser{ .src = xml, .doc = &doc };
    try p.parseRoot();
    return doc;
}

/// Rasterizes `doc` into `dst_bgra` (premultiplied BGRA8, length >= `w * h * 4`).
/// Clears `dst_bgra` to transparent before painting. Performs zero heap allocations.
pub fn rasterizeInto(doc: *const SvgDoc, dst_bgra: []u8, w: i32, h: i32, current_color: Rgba) void {
    if (w <= 0 or h <= 0) return;
    const total: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4;
    if (dst_bgra.len < total) return;
    @memset(dst_bgra[0..total], 0);

    if (doc.vb_w <= 0 or doc.vb_h <= 0) return;
    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(h);
    const scale = @min(fw / doc.vb_w, fh / doc.vb_h);
    const ox = (fw - doc.vb_w * scale) * 0.5 - doc.vb_x * scale;
    const oy = (fh - doc.vb_h * scale) * 0.5 - doc.vb_y * scale;

    for (doc.shapes.items) |*sh| {
        if (sh.opacity <= 0 or sh.subpaths.items.len == 0) continue;
        if (resolvePaint(sh.fill, current_color, sh.fill_opacity * sh.opacity)) |fc| {
            rasterizeFill(dst_bgra, w, h, sh, scale, ox, oy, fc);
        }
        if (sh.stroke_width > 0) {
            if (resolvePaint(sh.stroke, current_color, sh.stroke_opacity * sh.opacity)) |sc| {
                rasterizeStroke(dst_bgra, w, h, sh, scale, ox, oy, sc);
            }
        }
    }
}

fn resolvePaint(p: Paint, current: Rgba, alpha_mul: f32) ?Rgba {
    const base: Rgba = switch (p) {
        .none => return null,
        .current_color => current,
        .rgba => |c| c,
    };
    const a = std.math.clamp(base.a * alpha_mul, 0, 1);
    if (a <= 0) return null;
    return .{ .r = base.r, .g = base.g, .b = base.b, .a = a };
}

// ---- Rasterizer: 4x4 antialiased scanline fill + analytical SDF stroke ----

const Edge = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    dir: i32,
};

fn rasterizeFill(dst: []u8, w: i32, h: i32, sh: *const Shape, scale: f32, ox: f32, oy: f32, col: Rgba) void {
    // Compute tight pixel bounding box and count edges on stack/inline.
    var min_x: f32 = @floatFromInt(w);
    var min_y: f32 = @floatFromInt(h);
    var max_x: f32 = 0;
    var max_y: f32 = 0;
    var has_pts = false;

    for (sh.subpaths.items) |sp| {
        for (sp.points.items) |pt| {
            const x = pt.x * scale + ox;
            const y = pt.y * scale + oy;
            min_x = @min(min_x, x);
            min_y = @min(min_y, y);
            max_x = @max(max_x, x);
            max_y = @max(max_y, y);
            has_pts = true;
        }
    }
    if (!has_pts) return;

    const ix0 = @max(@as(i32, @intFromFloat(@floor(min_x))), 0);
    const iy0 = @max(@as(i32, @intFromFloat(@floor(min_y))), 0);
    const ix1 = @min(@as(i32, @intFromFloat(@ceil(max_x))), w);
    const iy1 = @min(@as(i32, @intFromFloat(@ceil(max_y))), h);
    if (ix0 >= ix1 or iy0 >= iy1) return;

    const sub_offsets = [4]f32{ 0.125, 0.375, 0.625, 0.875 };
    const sr = toU8(col.r);
    const sg = toU8(col.g);
    const sb = toU8(col.b);
    const sa = toU8(col.a);

    var py = iy0;
    while (py < iy1) : (py += 1) {
        var px = ix0;
        while (px < ix1) : (px += 1) {
            var hits: u32 = 0;
            for (sub_offsets) |sy_off| {
                const sy = @as(f32, @floatFromInt(py)) + sy_off;
                for (sub_offsets) |sx_off| {
                    const sx = @as(f32, @floatFromInt(px)) + sx_off;
                    var winding: i32 = 0;
                    for (sh.subpaths.items) |sp| {
                        const pts = sp.points.items;
                        if (pts.len < 2) continue;
                        const n = pts.len;
                        const segs = if (n >= 2) n else 0;
                        var k: usize = 0;
                        while (k < segs) : (k += 1) {
                            const p0 = pts[k];
                            const p1 = pts[(k + 1) % n];
                            const ax = p0.x * scale + ox;
                            const ay = p0.y * scale + oy;
                            const bx = p1.x * scale + ox;
                            const by = p1.y * scale + oy;
                            if ((ay <= sy and by > sy) or (by <= sy and ay > sy)) {
                                const t = (sy - ay) / (by - ay);
                                const x_int = ax + t * (bx - ax);
                                if (sx < x_int) {
                                    winding += if (by > ay) @as(i32, 1) else @as(i32, -1);
                                }
                            }
                        }
                    }
                    const inside = switch (sh.fill_rule) {
                        .nonzero => winding != 0,
                        .evenodd => (@mod(winding, 2) != 0),
                    };
                    if (inside) hits += 1;
                }
            }
            if (hits > 0) {
                const cov = (hits * 255 + 8) / 16;
                blendPixel(dst, w, px, py, sr, sg, sb, mul255(sa, cov));
            }
        }
    }
}

/// Most points a stroked shape can have and still be fitted to the pixel grid; larger shapes are
/// drawn unfitted. 2048 points live on the stack (16 KB), so fitting never allocates.
const max_fitted_points = 2048;

/// How close a stroke must come to a whole number of pixels to be drawn as exactly that many.
const stroke_fit_tolerance: f32 = 0.34;

/// Pixel-grid fitting of a stroke: a stroke close to a whole number of pixels wide is drawn that
/// wide, and the straight horizontal and vertical runs are moved onto the pixel grid, so a 1 px
/// line covers one row of pixels fully instead of two rows at half strength. This is what keeps
/// small icons sharp; curves and diagonals keep their antialiasing.
const StrokeFit = struct {
    half_w: f32,
    /// Odd widths centre on pixel centres (x.5), even widths on pixel edges.
    odd: bool,

    fn of(half_w: f32) ?StrokeFit {
        const width = half_w * 2;
        const whole = @round(width);
        if (whole < 1 or whole > 4 or @abs(width - whole) > stroke_fit_tolerance) return null;
        return .{ .half_w = whole * 0.5, .odd = @mod(whole, 2) == 1 };
    }

    fn snap(self: StrokeFit, v: f32) f32 {
        return if (self.odd) @round(v - 0.5) + 0.5 else @round(v);
    }
};

/// Writes the device-space points of `sh` into `out`, fitted to the pixel grid when `fit` is set.
/// Returns false when the shape has more points than `out` holds.
fn devicePoints(sh: *const Shape, scale: f32, ox: f32, oy: f32, fit: ?StrokeFit, out: []Point) bool {
    var base: usize = 0;
    for (sh.subpaths.items) |sp| {
        const pts = sp.points.items;
        if (base + pts.len > out.len) return false;
        for (pts, 0..) |pt, i| {
            var x = pt.x * scale + ox;
            var y = pt.y * scale + oy;
            if (fit) |f| {
                var vertical = false;
                var horizontal = false;
                const n = pts.len;
                const neighbours = [2]?usize{
                    if (i > 0) i - 1 else if (sp.closed and n > 2) n - 1 else null,
                    if (i + 1 < n) i + 1 else if (sp.closed and n > 2) 0 else null,
                };
                for (neighbours) |maybe| {
                    const j = maybe orelse continue;
                    const dx = @abs(pts[j].x - pt.x) * scale;
                    const dy = @abs(pts[j].y - pt.y) * scale;
                    // A run of at least a pixel that is straight within a few percent.
                    if (dy >= 1 and dx <= dy * 0.08) vertical = true;
                    if (dx >= 1 and dy <= dx * 0.08) horizontal = true;
                }
                if (vertical) x = f.snap(x);
                if (horizontal) y = f.snap(y);
            }
            out[base + i] = .{ .x = x, .y = y };
        }
        base += pts.len;
    }
    return true;
}

fn rasterizeStroke(dst: []u8, w: i32, h: i32, sh: *const Shape, scale: f32, ox: f32, oy: f32, col: Rgba) void {
    const raw_half_w = (sh.stroke_width * scale) * 0.5;
    if (raw_half_w <= 0) return;

    var device_buf: [max_fitted_points]Point = undefined;
    var fit = StrokeFit.of(raw_half_w);
    const fitted = devicePoints(sh, scale, ox, oy, fit, &device_buf);
    // Too many points to keep on the stack: drawn at their exact width, unfitted.
    if (!fitted) fit = null;
    const half_w = if (fit) |f| f.half_w else raw_half_w;

    var min_x: f32 = @floatFromInt(w);
    var min_y: f32 = @floatFromInt(h);
    var max_x: f32 = 0;
    var max_y: f32 = 0;
    var has_pts = false;

    for (sh.subpaths.items) |sp| {
        for (sp.points.items) |pt| {
            const x = pt.x * scale + ox;
            const y = pt.y * scale + oy;
            min_x = @min(min_x, x);
            min_y = @min(min_y, y);
            max_x = @max(max_x, x);
            max_y = @max(max_y, y);
            has_pts = true;
        }
    }
    if (!has_pts) return;

    // Fitting moves points by up to half a pixel.
    const pad = half_w + 2;
    const ix0 = @max(@as(i32, @intFromFloat(@floor(min_x - pad))), 0);
    const iy0 = @max(@as(i32, @intFromFloat(@floor(min_y - pad))), 0);
    const ix1 = @min(@as(i32, @intFromFloat(@ceil(max_x + pad))), w);
    const iy1 = @min(@as(i32, @intFromFloat(@ceil(max_y + pad))), h);
    if (ix0 >= ix1 or iy0 >= iy1) return;

    const sr = toU8(col.r);
    const sg = toU8(col.g);
    const sb = toU8(col.b);
    const sa = toU8(col.a);
    const max_reach = half_w + 0.75;

    var py = iy0;
    while (py < iy1) : (py += 1) {
        const cy = @as(f32, @floatFromInt(py)) + 0.5;
        var px = ix0;
        while (px < ix1) : (px += 1) {
            const cx = @as(f32, @floatFromInt(px)) + 0.5;
            var min_d: f32 = 1e9;

            var base: usize = 0;
            for (sh.subpaths.items) |sp| {
                const pts = sp.points.items;
                defer base += pts.len;
                if (pts.len == 0) continue;
                if (pts.len == 1) {
                    if (sh.line_cap == .round) {
                        const p = devicePoint(pts, 0, &device_buf, base, fitted, scale, ox, oy);
                        const dx = cx - p.x;
                        const dy = cy - p.y;
                        min_d = @min(min_d, @sqrt(dx * dx + dy * dy));
                    }
                    continue;
                }
                const seg_count = if (sp.closed) pts.len else pts.len - 1;
                var k: usize = 0;
                while (k < seg_count) : (k += 1) {
                    const p0 = devicePoint(pts, k, &device_buf, base, fitted, scale, ox, oy);
                    const p1 = devicePoint(pts, (k + 1) % pts.len, &device_buf, base, fitted, scale, ox, oy);
                    const ax = p0.x;
                    const ay = p0.y;
                    const bx = p1.x;
                    const by = p1.y;
                    // Quick AABB reject before sqrt.
                    if (cx < @min(ax, bx) - max_reach or cx > @max(ax, bx) + max_reach or
                        cy < @min(ay, by) - max_reach or cy > @max(ay, by) + max_reach)
                    {
                        continue;
                    }
                    const is_start = !sp.closed and k == 0;
                    const is_end = !sp.closed and k + 1 == seg_count;
                    const d = distToSegment(cx, cy, ax, ay, bx, by, half_w, sh.line_cap, is_start, is_end);
                    if (d < min_d) min_d = d;
                }
            }

            const cov_f = std.math.clamp(0.5 + (half_w - min_d), 0.0, 1.0);
            if (cov_f > 0) {
                const cov = toU8(cov_f);
                blendPixel(dst, w, px, py, sr, sg, sb, mul255(sa, cov));
            }
        }
    }
}

inline fn devicePoint(pts: []const Point, k: usize, buf: []const Point, base: usize, fitted: bool, scale: f32, ox: f32, oy: f32) Point {
    if (fitted) return buf[base + k];
    return .{ .x = pts[k].x * scale + ox, .y = pts[k].y * scale + oy };
}

fn distToSegment(px: f32, py: f32, ax: f32, ay: f32, bx: f32, by: f32, half_w: f32, cap: LineCap, is_start: bool, is_end: bool) f32 {
    const vx = bx - ax;
    const vy = by - ay;
    const len_sq = vx * vx + vy * vy;
    if (len_sq <= 1e-8) {
        const dx = px - ax;
        const dy = py - ay;
        return @sqrt(dx * dx + dy * dy);
    }
    const wx = px - ax;
    const wy = py - ay;
    const t_raw = (wx * vx + wy * vy) / len_sq;

    if (cap != .round and ((is_start and t_raw < 0) or (is_end and t_raw > 1))) {
        const len = @sqrt(len_sq);
        const ux = vx / len;
        const uy = vy / len;
        const along = wx * ux + wy * uy;
        const perp = @abs(-wx * uy + wy * ux);
        const ext = if (cap == .square) half_w else 0;
        const over = if (is_start and t_raw < 0) (-along - ext) else (along - len - ext);
        const dx = @max(over, 0);
        const dy = @max(perp - half_w, 0);
        if (over > 0) {
            return half_w + @sqrt(dx * dx + dy * dy);
        }
        return @max(perp, half_w + over);
    }

    const t = std.math.clamp(t_raw, 0.0, 1.0);
    const dx = wx - t * vx;
    const dy = wy - t * vy;
    return @sqrt(dx * dx + dy * dy);
}

fn toU8(f: f32) u32 {
    if (!(f > 0)) return 0;
    if (f >= 1) return 255;
    return @intFromFloat(f * 255.0 + 0.5);
}

fn mul255(a: u32, b: u32) u32 {
    const t = a * b + 128;
    return (t + (t >> 8)) >> 8;
}

/// Premultiplied BGRA8 source-over blend into `dst`.
fn blendPixel(dst: []u8, w: i32, x: i32, y: i32, sr: u32, sg: u32, sb: u32, sa: u32) void {
    if (sa == 0) return;
    const off: usize = (@as(usize, @intCast(y)) * @as(usize, @intCast(w)) + @as(usize, @intCast(x))) * 4;
    const pr = mul255(sr, sa);
    const pg = mul255(sg, sa);
    const pb = mul255(sb, sa);
    if (sa >= 255) {
        dst[off] = @intCast(pb);
        dst[off + 1] = @intCast(pg);
        dst[off + 2] = @intCast(pr);
        dst[off + 3] = 255;
        return;
    }
    const ia = 255 - sa;
    const ob = @min(pb + mul255(dst[off], ia), 255);
    const og = @min(pg + mul255(dst[off + 1], ia), 255);
    const or_ = @min(pr + mul255(dst[off + 2], ia), 255);
    const oa = @min(sa + mul255(dst[off + 3], ia), 255);
    dst[off] = @intCast(ob);
    dst[off + 1] = @intCast(og);
    dst[off + 2] = @intCast(or_);
    dst[off + 3] = @intCast(oa);
}

// ---- XML parser for SVG ----

const Attr = struct { name: []const u8, val: []const u8 };

const XmlParser = struct {
    src: []const u8,
    pos: usize = 0,
    doc: *SvgDoc,

    fn parseRoot(self: *XmlParser) SvgError!void {
        while (self.pos < self.src.len) {
            const lt = std.mem.indexOfScalarPos(u8, self.src, self.pos, '<') orelse break;
            self.pos = lt;
            if (self.startsWith("<!--")) {
                const end = std.mem.indexOfPos(u8, self.src, self.pos + 4, "-->") orelse return SvgError.InvalidSvg;
                self.pos = end + 3;
                continue;
            }
            if (self.startsWith("<?") or self.startsWith("<!")) {
                self.skipUntilGt();
                continue;
            }
            self.pos += 1;
            const name = self.readName();
            if (std.ascii.eqlIgnoreCase(name, "svg")) {
                var base = InheritedStyle{};
                var attrs_buf: [32]Attr = undefined;
                const parsed = self.readAttrs(&attrs_buf);
                self.applySvgRootAttrs(parsed.attrs, &base);
                if (!parsed.self_closing) {
                    try self.parseChildren("svg", base);
                }
                return;
            }
            self.skipUntilGt();
        }
        return SvgError.InvalidSvg;
    }

    fn applySvgRootAttrs(self: *XmlParser, attrs: []const Attr, style: *InheritedStyle) void {
        var has_w = false;
        var has_h = false;
        var has_vb = false;
        for (attrs) |at| {
            if (std.ascii.eqlIgnoreCase(at.name, "width")) {
                if (parseSvgLen(at.val)) |v| {
                    self.doc.width = v;
                    has_w = true;
                }
            } else if (std.ascii.eqlIgnoreCase(at.name, "height")) {
                if (parseSvgLen(at.val)) |v| {
                    self.doc.height = v;
                    has_h = true;
                }
            } else if (std.ascii.eqlIgnoreCase(at.name, "viewBox")) {
                var nums: [4]f32 = undefined;
                if (parseFloatList(at.val, &nums) == 4 and nums[2] > 0 and nums[3] > 0) {
                    self.doc.vb_x = nums[0];
                    self.doc.vb_y = nums[1];
                    self.doc.vb_w = nums[2];
                    self.doc.vb_h = nums[3];
                    has_vb = true;
                }
            }
        }
        if (has_vb and !has_w) self.doc.width = self.doc.vb_w;
        if (has_vb and !has_h) self.doc.height = self.doc.vb_h;
        if (!has_vb) {
            self.doc.vb_w = self.doc.width;
            self.doc.vb_h = self.doc.height;
        }
        applyPresentationAttrs(attrs, style);
    }

    fn parseChildren(self: *XmlParser, parent_tag: []const u8, parent_style: InheritedStyle) SvgError!void {
        while (self.pos < self.src.len) {
            const lt = std.mem.indexOfScalarPos(u8, self.src, self.pos, '<') orelse return;
            self.pos = lt;
            if (self.startsWith("<!--")) {
                const end = std.mem.indexOfPos(u8, self.src, self.pos + 4, "-->") orelse return;
                self.pos = end + 3;
                continue;
            }
            if (self.startsWith("<?") or self.startsWith("<!")) {
                self.skipUntilGt();
                continue;
            }
            if (self.pos + 1 < self.src.len and self.src[self.pos + 1] == '/') {
                self.pos += 2;
                const close_name = self.readName();
                self.skipUntilGt();
                if (std.ascii.eqlIgnoreCase(close_name, parent_tag)) return;
                continue;
            }

            self.pos += 1;
            const tag = self.readName();
            if (tag.len == 0) continue;

            var attrs_buf: [32]Attr = undefined;
            const parsed = self.readAttrs(&attrs_buf);

            // Skip `<defs>`, `<title>`, `<desc>`, `<metadata>`, `<style>`.
            if (std.ascii.eqlIgnoreCase(tag, "defs") or std.ascii.eqlIgnoreCase(tag, "title") or
                std.ascii.eqlIgnoreCase(tag, "desc") or std.ascii.eqlIgnoreCase(tag, "metadata") or
                std.ascii.eqlIgnoreCase(tag, "style"))
            {
                if (!parsed.self_closing) self.skipElement(tag);
                continue;
            }

            var st = parent_style;
            applyPresentationAttrs(parsed.attrs, &st);

            if (std.ascii.eqlIgnoreCase(tag, "g") or std.ascii.eqlIgnoreCase(tag, "svg")) {
                if (!parsed.self_closing) {
                    try self.parseChildren(tag, st);
                }
                continue;
            }

            try self.emitShape(tag, parsed.attrs, st);

            if (!parsed.self_closing) {
                try self.parseChildren(tag, st);
            }
        }
    }

    fn emitShape(self: *XmlParser, tag: []const u8, attrs: []const Attr, st: InheritedStyle) SvgError!void {
        var shape = Shape{
            .fill = st.fill,
            .stroke = st.stroke,
            .stroke_width = st.stroke_width * st.xf.scaleFactor(),
            .line_cap = st.line_cap,
            .line_join = st.line_join,
            .fill_rule = st.fill_rule,
            .fill_opacity = st.fill_opacity,
            .stroke_opacity = st.stroke_opacity,
            .opacity = st.opacity,
        };
        errdefer shape.deinit(self.doc.a);

        if (std.ascii.eqlIgnoreCase(tag, "path")) {
            const d = findAttr(attrs, "d") orelse return;
            try parsePathData(self.doc.a, d, st.xf, &shape.subpaths);
        } else if (std.ascii.eqlIgnoreCase(tag, "circle")) {
            const cx = parseAttrFloat(attrs, "cx") orelse 0;
            const cy = parseAttrFloat(attrs, "cy") orelse 0;
            const r = parseAttrFloat(attrs, "r") orelse 0;
            if (r > 0) try addEllipse(self.doc.a, cx, cy, r, r, st.xf, &shape.subpaths);
        } else if (std.ascii.eqlIgnoreCase(tag, "ellipse")) {
            const cx = parseAttrFloat(attrs, "cx") orelse 0;
            const cy = parseAttrFloat(attrs, "cy") orelse 0;
            const rx = parseAttrFloat(attrs, "rx") orelse 0;
            const ry = parseAttrFloat(attrs, "ry") orelse 0;
            if (rx > 0 and ry > 0) try addEllipse(self.doc.a, cx, cy, rx, ry, st.xf, &shape.subpaths);
        } else if (std.ascii.eqlIgnoreCase(tag, "rect")) {
            const x = parseAttrFloat(attrs, "x") orelse 0;
            const y = parseAttrFloat(attrs, "y") orelse 0;
            const rw = parseAttrFloat(attrs, "width") orelse 0;
            const rh = parseAttrFloat(attrs, "height") orelse 0;
            var rx = parseAttrFloat(attrs, "rx") orelse 0;
            var ry = parseAttrFloat(attrs, "ry") orelse 0;
            if (rx > 0 and ry == 0) ry = rx;
            if (ry > 0 and rx == 0) rx = ry;
            if (rw > 0 and rh > 0) try addRect(self.doc.a, x, y, rw, rh, rx, ry, st.xf, &shape.subpaths);
        } else if (std.ascii.eqlIgnoreCase(tag, "line")) {
            const x1 = parseAttrFloat(attrs, "x1") orelse 0;
            const y1 = parseAttrFloat(attrs, "y1") orelse 0;
            const x2 = parseAttrFloat(attrs, "x2") orelse 0;
            const y2 = parseAttrFloat(attrs, "y2") orelse 0;
            var sp = Subpath{ .closed = false };
            try sp.points.append(self.doc.a, st.xf.apply(x1, y1));
            try sp.points.append(self.doc.a, st.xf.apply(x2, y2));
            try shape.subpaths.append(self.doc.a, sp);
        } else if (std.ascii.eqlIgnoreCase(tag, "polyline") or std.ascii.eqlIgnoreCase(tag, "polygon")) {
            const pts_str = findAttr(attrs, "points") orelse return;
            var sp = Subpath{ .closed = std.ascii.eqlIgnoreCase(tag, "polygon") };
            errdefer sp.points.deinit(self.doc.a);
            var num_lex = PathLexer{ .s = pts_str };
            while (num_lex.nextFloat()) |x| {
                const y = num_lex.nextFloat() orelse break;
                try sp.points.append(self.doc.a, st.xf.apply(x, y));
            }
            if (sp.points.items.len >= 2) {
                try shape.subpaths.append(self.doc.a, sp);
            } else {
                sp.points.deinit(self.doc.a);
            }
        } else {
            return;
        }

        if (shape.subpaths.items.len == 0) return;
        if (shape.fill == .none and shape.stroke == .none) {
            shape.deinit(self.doc.a);
            return;
        }
        if (shape.fill == .current_color or shape.stroke == .current_color) {
            self.doc.uses_current_color = true;
        }
        try self.doc.shapes.append(self.doc.a, shape);
    }

    fn readAttrs(self: *XmlParser, buf: []Attr) struct { attrs: []const Attr, self_closing: bool } {
        var n: usize = 0;
        var self_closing = false;
        while (self.pos < self.src.len) {
            self.skipSpace();
            if (self.pos >= self.src.len) break;
            if (self.src[self.pos] == '>') {
                self.pos += 1;
                break;
            }
            if (self.startsWith("/>")) {
                self.pos += 2;
                self_closing = true;
                break;
            }
            const name = self.readAttrName();
            if (name.len == 0) {
                self.pos += 1;
                continue;
            }
            self.skipSpace();
            var val: []const u8 = "";
            if (self.pos < self.src.len and self.src[self.pos] == '=') {
                self.pos += 1;
                self.skipSpace();
                val = self.readAttrValue();
            }
            if (n < buf.len) {
                buf[n] = .{ .name = name, .val = val };
                n += 1;
            }
        }
        return .{ .attrs = buf[0..n], .self_closing = self_closing };
    }

    fn skipElement(self: *XmlParser, tag: []const u8) void {
        while (self.pos < self.src.len) {
            const lt = std.mem.indexOfScalarPos(u8, self.src, self.pos, '<') orelse {
                self.pos = self.src.len;
                return;
            };
            self.pos = lt;
            if (self.pos + 1 < self.src.len and self.src[self.pos + 1] == '/') {
                self.pos += 2;
                const name = self.readName();
                self.skipUntilGt();
                if (std.ascii.eqlIgnoreCase(name, tag)) return;
            } else {
                self.pos += 1;
            }
        }
    }

    fn readName(self: *XmlParser) []const u8 {
        const start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == ':') continue;
            break;
        }
        return self.src[start..self.pos];
    }

    fn readAttrName(self: *XmlParser) []const u8 {
        const start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (isSpace(c) or c == '=' or c == '>' or c == '/' or c == '"' or c == '\'') break;
        }
        return self.src[start..self.pos];
    }

    fn readAttrValue(self: *XmlParser) []const u8 {
        if (self.pos >= self.src.len) return "";
        const q = self.src[self.pos];
        if (q == '"' or q == '\'') {
            self.pos += 1;
            const start = self.pos;
            while (self.pos < self.src.len and self.src[self.pos] != q) : (self.pos += 1) {}
            const val = self.src[start..self.pos];
            if (self.pos < self.src.len) self.pos += 1;
            return val;
        }
        const start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (isSpace(c) or c == '>' or c == '/') break;
        }
        return self.src[start..self.pos];
    }

    fn skipSpace(self: *XmlParser) void {
        while (self.pos < self.src.len and isSpace(self.src[self.pos])) : (self.pos += 1) {}
    }

    fn skipUntilGt(self: *XmlParser) void {
        var q: u8 = 0;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (q != 0) {
                if (c == q) q = 0;
                continue;
            }
            if (c == '"' or c == '\'') q = c else if (c == '>') {
                self.pos += 1;
                return;
            }
        }
    }

    fn startsWith(self: *const XmlParser, prefix: []const u8) bool {
        return std.mem.startsWith(u8, self.src[self.pos..], prefix);
    }
};

fn applyPresentationAttrs(attrs: []const Attr, st: *InheritedStyle) void {
    for (attrs) |at| {
        if (std.ascii.eqlIgnoreCase(at.name, "style")) {
            var it = std.mem.splitScalar(u8, at.val, ';');
            while (it.next()) |decl| {
                const colon = std.mem.indexOfScalar(u8, decl, ':') orelse continue;
                const k = std.mem.trim(u8, decl[0..colon], " \t\r\n");
                const v = std.mem.trim(u8, decl[colon + 1 ..], " \t\r\n");
                applyOneStyleProp(k, v, st);
            }
        } else {
            applyOneStyleProp(at.name, at.val, st);
        }
    }
}

fn applyOneStyleProp(name: []const u8, val_in: []const u8, st: *InheritedStyle) void {
    const val = std.mem.trim(u8, val_in, " \t\r\n");
    if (std.ascii.eqlIgnoreCase(name, "fill")) {
        if (parsePaint(val)) |p| st.fill = p;
    } else if (std.ascii.eqlIgnoreCase(name, "stroke")) {
        if (parsePaint(val)) |p| st.stroke = p;
    } else if (std.ascii.eqlIgnoreCase(name, "stroke-width")) {
        if (parseSvgLen(val)) |w| st.stroke_width = w;
    } else if (std.ascii.eqlIgnoreCase(name, "stroke-linecap")) {
        if (std.ascii.eqlIgnoreCase(val, "round")) st.line_cap = .round else if (std.ascii.eqlIgnoreCase(val, "square")) st.line_cap = .square else if (std.ascii.eqlIgnoreCase(val, "butt")) st.line_cap = .butt;
    } else if (std.ascii.eqlIgnoreCase(name, "stroke-linejoin")) {
        if (std.ascii.eqlIgnoreCase(val, "round")) st.line_join = .round else if (std.ascii.eqlIgnoreCase(val, "bevel")) st.line_join = .bevel else if (std.ascii.eqlIgnoreCase(val, "miter")) st.line_join = .miter;
    } else if (std.ascii.eqlIgnoreCase(name, "fill-rule")) {
        if (std.ascii.eqlIgnoreCase(val, "evenodd")) st.fill_rule = .evenodd else if (std.ascii.eqlIgnoreCase(val, "nonzero")) st.fill_rule = .nonzero;
    } else if (std.ascii.eqlIgnoreCase(name, "opacity")) {
        if (parseSimpleFloat(val)) |o| st.opacity *= std.math.clamp(o, 0, 1);
    } else if (std.ascii.eqlIgnoreCase(name, "fill-opacity")) {
        if (parseSimpleFloat(val)) |o| st.fill_opacity = std.math.clamp(o, 0, 1);
    } else if (std.ascii.eqlIgnoreCase(name, "stroke-opacity")) {
        if (parseSimpleFloat(val)) |o| st.stroke_opacity = std.math.clamp(o, 0, 1);
    } else if (std.ascii.eqlIgnoreCase(name, "transform")) {
        if (parseTransform(val)) |xf| st.xf = st.xf.mul(xf);
    }
}

fn parsePaint(s: []const u8) ?Paint {
    if (std.ascii.eqlIgnoreCase(s, "none") or std.ascii.eqlIgnoreCase(s, "transparent")) return .none;
    if (std.ascii.eqlIgnoreCase(s, "currentColor")) return .current_color;
    if (color_mod.parse(s)) |c| return .{ .rgba = c } else |_| {}

    const named = [_]struct { n: []const u8, hex: u24 }{
        .{ .n = "black", .hex = 0x000000 },
        .{ .n = "white", .hex = 0xFFFFFF },
        .{ .n = "red", .hex = 0xFF0000 },
        .{ .n = "green", .hex = 0x008000 },
        .{ .n = "lime", .hex = 0x00FF00 },
        .{ .n = "blue", .hex = 0x0000FF },
        .{ .n = "yellow", .hex = 0xFFFF00 },
        .{ .n = "cyan", .hex = 0x00FFFF },
        .{ .n = "magenta", .hex = 0xFF00FF },
        .{ .n = "orange", .hex = 0xFFA500 },
        .{ .n = "purple", .hex = 0x800080 },
        .{ .n = "gray", .hex = 0x808080 },
        .{ .n = "grey", .hex = 0x808080 },
        .{ .n = "silver", .hex = 0xC0C0C0 },
    };
    for (named) |c| {
        if (std.ascii.eqlIgnoreCase(s, c.n)) {
            return .{ .rgba = .{
                .r = @as(f32, @floatFromInt((c.hex >> 16) & 0xFF)) / 255.0,
                .g = @as(f32, @floatFromInt((c.hex >> 8) & 0xFF)) / 255.0,
                .b = @as(f32, @floatFromInt(c.hex & 0xFF)) / 255.0,
                .a = 1,
            } };
        }
    }
    return null;
}

fn parseTransform(s: []const u8) ?Transform {
    var out = Transform{};
    var found = false;
    var i: usize = 0;
    while (i < s.len) {
        while (i < s.len and (isSpace(s[i]) or s[i] == ',')) : (i += 1) {}
        const start = i;
        while (i < s.len and std.ascii.isAlphabetic(s[i])) : (i += 1) {}
        const name = s[start..i];
        while (i < s.len and isSpace(s[i])) : (i += 1) {}
        if (i >= s.len or s[i] != '(') break;
        const close = std.mem.indexOfScalarPos(u8, s, i + 1, ')') orelse break;
        var nums: [6]f32 = undefined;
        const count = parseFloatList(s[i + 1 .. close], &nums);
        i = close + 1;

        var m = Transform{};
        if (std.ascii.eqlIgnoreCase(name, "translate") and count >= 1) {
            m.e = nums[0];
            m.f = if (count >= 2) nums[1] else 0;
            found = true;
        } else if (std.ascii.eqlIgnoreCase(name, "scale") and count >= 1) {
            m.a = nums[0];
            m.d = if (count >= 2) nums[1] else nums[0];
            found = true;
        } else if (std.ascii.eqlIgnoreCase(name, "rotate") and count >= 1) {
            const rad = nums[0] * std.math.pi / 180.0;
            const cs = @cos(rad);
            const sn = @sin(rad);
            if (count >= 3) {
                const cx = nums[1];
                const cy = nums[2];
                m = (Transform{ .e = cx, .f = cy }).mul(.{ .a = cs, .b = sn, .c = -sn, .d = cs }).mul(.{ .e = -cx, .f = -cy });
            } else {
                m = .{ .a = cs, .b = sn, .c = -sn, .d = cs };
            }
            found = true;
        } else if (std.ascii.eqlIgnoreCase(name, "matrix") and count == 6) {
            m = .{ .a = nums[0], .b = nums[1], .c = nums[2], .d = nums[3], .e = nums[4], .f = nums[5] };
            found = true;
        }
        out = out.mul(m);
    }
    return if (found) out else null;
}

// ---- Shapes & SVG path `d="..."` parser ----

fn addEllipse(a: std.mem.Allocator, cx: f32, cy: f32, rx: f32, ry: f32, xf: Transform, dst: *std.ArrayListUnmanaged(Subpath)) !void {
    const segs: usize = 36;
    var sp = Subpath{ .closed = true };
    errdefer sp.points.deinit(a);
    var i: usize = 0;
    while (i < segs) : (i += 1) {
        const ang = @as(f32, @floatFromInt(i)) * (2.0 * std.math.pi / @as(f32, @floatFromInt(segs)));
        try sp.points.append(a, xf.apply(cx + rx * @cos(ang), cy + ry * @sin(ang)));
    }
    try dst.append(a, sp);
}

fn addRect(a: std.mem.Allocator, x: f32, y: f32, rw: f32, rh: f32, rx_in: f32, ry_in: f32, xf: Transform, dst: *std.ArrayListUnmanaged(Subpath)) !void {
    const rx = @min(rx_in, rw * 0.5);
    const ry = @min(ry_in, rh * 0.5);
    var sp = Subpath{ .closed = true };
    errdefer sp.points.deinit(a);
    if (rx <= 0 or ry <= 0) {
        try sp.points.append(a, xf.apply(x, y));
        try sp.points.append(a, xf.apply(x + rw, y));
        try sp.points.append(a, xf.apply(x + rw, y + rh));
        try sp.points.append(a, xf.apply(x, y + rh));
    } else {
        const corners = [_]struct { cx: f32, cy: f32, a0: f32, a1: f32 }{
            .{ .cx = x + rw - rx, .cy = y + ry, .a0 = -std.math.pi * 0.5, .a1 = 0 },
            .{ .cx = x + rw - rx, .cy = y + rh - ry, .a0 = 0, .a1 = std.math.pi * 0.5 },
            .{ .cx = x + rx, .cy = y + rh - ry, .a0 = std.math.pi * 0.5, .a1 = std.math.pi },
            .{ .cx = x + rx, .cy = y + ry, .a0 = std.math.pi, .a1 = std.math.pi * 1.5 },
        };
        const steps: usize = 8;
        for (corners) |c| {
            var i: usize = 0;
            while (i <= steps) : (i += 1) {
                const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
                const ang = c.a0 + t * (c.a1 - c.a0);
                try sp.points.append(a, xf.apply(c.cx + rx * @cos(ang), c.cy + ry * @sin(ang)));
            }
        }
    }
    try dst.append(a, sp);
}

const PathLexer = struct {
    s: []const u8,
    pos: usize = 0,

    fn skipSep(self: *PathLexer) void {
        while (self.pos < self.s.len) : (self.pos += 1) {
            const c = self.s[self.pos];
            if (isSpace(c) or c == ',') continue;
            break;
        }
    }

    fn peekCmd(self: *PathLexer) ?u8 {
        self.skipSep();
        if (self.pos >= self.s.len) return null;
        const c = self.s[self.pos];
        if (std.ascii.isAlphabetic(c)) return c;
        return null;
    }

    fn nextFlag(self: *PathLexer) ?bool {
        self.skipSep();
        if (self.pos >= self.s.len) return null;
        const c = self.s[self.pos];
        if (c == '0' or c == '1') {
            self.pos += 1;
            return c == '1';
        }
        return null;
    }

    fn nextFloat(self: *PathLexer) ?f32 {
        self.skipSep();
        if (self.pos >= self.s.len) return null;
        const start = self.pos;
        if (self.s[self.pos] == '+' or self.s[self.pos] == '-') self.pos += 1;
        var has_digit = false;
        while (self.pos < self.s.len and std.ascii.isDigit(self.s[self.pos])) : (self.pos += 1) {
            has_digit = true;
        }
        if (self.pos < self.s.len and self.s[self.pos] == '.') {
            self.pos += 1;
            while (self.pos < self.s.len and std.ascii.isDigit(self.s[self.pos])) : (self.pos += 1) {
                has_digit = true;
            }
        }
        if (!has_digit) {
            self.pos = start;
            return null;
        }
        if (self.pos < self.s.len and (self.s[self.pos] == 'e' or self.s[self.pos] == 'E')) {
            const exp_save = self.pos;
            self.pos += 1;
            if (self.pos < self.s.len and (self.s[self.pos] == '+' or self.s[self.pos] == '-')) self.pos += 1;
            var exp_digits = false;
            while (self.pos < self.s.len and std.ascii.isDigit(self.s[self.pos])) : (self.pos += 1) {
                exp_digits = true;
            }
            if (!exp_digits) self.pos = exp_save;
        }
        return parseSimpleFloat(self.s[start..self.pos]);
    }
};

fn parsePathData(a: std.mem.Allocator, d: []const u8, xf: Transform, dst: *std.ArrayListUnmanaged(Subpath)) !void {
    var lex = PathLexer{ .s = d };
    var cur = Point{ .x = 0, .y = 0 };
    var start_pt = Point{ .x = 0, .y = 0 };
    var last_ctrl = Point{ .x = 0, .y = 0 };
    var prev_cmd: u8 = 0;
    var cmd: u8 = 0;
    var cur_sp: ?Subpath = null;
    errdefer if (cur_sp) |*sp| sp.points.deinit(a);

    while (true) {
        if (lex.peekCmd()) |c| {
            cmd = c;
            lex.pos += 1;
        } else {
            if (cmd == 0 or lex.pos >= d.len) break;
            lex.skipSep();
            if (lex.pos >= d.len) break;
            if (cmd == 'M') cmd = 'L' else if (cmd == 'm') cmd = 'l';
        }

        switch (cmd) {
            'M', 'm' => {
                const x = lex.nextFloat() orelse break;
                const y = lex.nextFloat() orelse break;
                if (cur_sp) |sp| {
                    if (sp.points.items.len > 0) try dst.append(a, sp) else {
                        var tmp = sp;
                        tmp.points.deinit(a);
                    }
                    cur_sp = null;
                }
                if (cmd == 'm') {
                    cur.x += x;
                    cur.y += y;
                } else {
                    cur = .{ .x = x, .y = y };
                }
                start_pt = cur;
                var sp = Subpath{};
                try sp.points.append(a, xf.apply(cur.x, cur.y));
                cur_sp = sp;
                prev_cmd = cmd;
            },
            'L', 'l' => {
                const x = lex.nextFloat() orelse break;
                const y = lex.nextFloat() orelse break;
                if (cmd == 'l') {
                    cur.x += x;
                    cur.y += y;
                } else {
                    cur = .{ .x = x, .y = y };
                }
                if (cur_sp == null) cur_sp = Subpath{};
                try cur_sp.?.points.append(a, xf.apply(cur.x, cur.y));
                prev_cmd = cmd;
            },
            'H', 'h' => {
                const x = lex.nextFloat() orelse break;
                cur.x = if (cmd == 'h') cur.x + x else x;
                if (cur_sp == null) cur_sp = Subpath{};
                try cur_sp.?.points.append(a, xf.apply(cur.x, cur.y));
                prev_cmd = cmd;
            },
            'V', 'v' => {
                const y = lex.nextFloat() orelse break;
                cur.y = if (cmd == 'v') cur.y + y else y;
                if (cur_sp == null) cur_sp = Subpath{};
                try cur_sp.?.points.append(a, xf.apply(cur.x, cur.y));
                prev_cmd = cmd;
            },
            'C', 'c' => {
                const x1 = lex.nextFloat() orelse break;
                const y1 = lex.nextFloat() orelse break;
                const x2 = lex.nextFloat() orelse break;
                const y2 = lex.nextFloat() orelse break;
                const x = lex.nextFloat() orelse break;
                const y = lex.nextFloat() orelse break;
                const rel = cmd == 'c';
                const p1 = if (rel) Point{ .x = cur.x + x1, .y = cur.y + y1 } else Point{ .x = x1, .y = y1 };
                const p2 = if (rel) Point{ .x = cur.x + x2, .y = cur.y + y2 } else Point{ .x = x2, .y = y2 };
                const p3 = if (rel) Point{ .x = cur.x + x, .y = cur.y + y } else Point{ .x = x, .y = y };
                if (cur_sp == null) cur_sp = Subpath{};
                try flattenCubic(a, cur, p1, p2, p3, xf, &cur_sp.?.points);
                last_ctrl = p2;
                cur = p3;
                prev_cmd = cmd;
            },
            'S', 's' => {
                const x2 = lex.nextFloat() orelse break;
                const y2 = lex.nextFloat() orelse break;
                const x = lex.nextFloat() orelse break;
                const y = lex.nextFloat() orelse break;
                const rel = cmd == 's';
                const p1 = if (prev_cmd == 'C' or prev_cmd == 'c' or prev_cmd == 'S' or prev_cmd == 's')
                    Point{ .x = 2 * cur.x - last_ctrl.x, .y = 2 * cur.y - last_ctrl.y }
                else
                    cur;
                const p2 = if (rel) Point{ .x = cur.x + x2, .y = cur.y + y2 } else Point{ .x = x2, .y = y2 };
                const p3 = if (rel) Point{ .x = cur.x + x, .y = cur.y + y } else Point{ .x = x, .y = y };
                if (cur_sp == null) cur_sp = Subpath{};
                try flattenCubic(a, cur, p1, p2, p3, xf, &cur_sp.?.points);
                last_ctrl = p2;
                cur = p3;
                prev_cmd = cmd;
            },
            'Q', 'q' => {
                const x1 = lex.nextFloat() orelse break;
                const y1 = lex.nextFloat() orelse break;
                const x = lex.nextFloat() orelse break;
                const y = lex.nextFloat() orelse break;
                const rel = cmd == 'q';
                const p1 = if (rel) Point{ .x = cur.x + x1, .y = cur.y + y1 } else Point{ .x = x1, .y = y1 };
                const p2 = if (rel) Point{ .x = cur.x + x, .y = cur.y + y } else Point{ .x = x, .y = y };
                if (cur_sp == null) cur_sp = Subpath{};
                try flattenQuad(a, cur, p1, p2, xf, &cur_sp.?.points);
                last_ctrl = p1;
                cur = p2;
                prev_cmd = cmd;
            },
            'T', 't' => {
                const x = lex.nextFloat() orelse break;
                const y = lex.nextFloat() orelse break;
                const rel = cmd == 't';
                const p1 = if (prev_cmd == 'Q' or prev_cmd == 'q' or prev_cmd == 'T' or prev_cmd == 't')
                    Point{ .x = 2 * cur.x - last_ctrl.x, .y = 2 * cur.y - last_ctrl.y }
                else
                    cur;
                const p2 = if (rel) Point{ .x = cur.x + x, .y = cur.y + y } else Point{ .x = x, .y = y };
                if (cur_sp == null) cur_sp = Subpath{};
                try flattenQuad(a, cur, p1, p2, xf, &cur_sp.?.points);
                last_ctrl = p1;
                cur = p2;
                prev_cmd = cmd;
            },
            'A', 'a' => {
                const rx = lex.nextFloat() orelse break;
                const ry = lex.nextFloat() orelse break;
                const rot = lex.nextFloat() orelse break;
                const large_arc = lex.nextFlag() orelse break;
                const sweep = lex.nextFlag() orelse break;
                const x = lex.nextFloat() orelse break;
                const y = lex.nextFloat() orelse break;
                const end_pt = if (cmd == 'a') Point{ .x = cur.x + x, .y = cur.y + y } else Point{ .x = x, .y = y };
                if (cur_sp == null) cur_sp = Subpath{};
                try flattenArc(a, cur, rx, ry, rot, large_arc, sweep, end_pt, xf, &cur_sp.?.points);
                cur = end_pt;
                prev_cmd = cmd;
            },
            'Z', 'z' => {
                if (cur_sp) |*sp| {
                    sp.closed = true;
                    if (sp.points.items.len > 0) try dst.append(a, sp.*) else sp.points.deinit(a);
                    cur_sp = null;
                }
                cur = start_pt;
                prev_cmd = cmd;
                cmd = 0;
            },
            else => break,
        }
    }

    if (cur_sp) |sp| {
        if (sp.points.items.len > 0) try dst.append(a, sp) else {
            var tmp = sp;
            tmp.points.deinit(a);
        }
    }
}

fn flattenCubic(a: std.mem.Allocator, p0: Point, p1: Point, p2: Point, p3: Point, xf: Transform, pts: *std.ArrayListUnmanaged(Point)) !void {
    const steps: usize = 16;
    var i: usize = 1;
    while (i <= steps) : (i += 1) {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        const u = 1.0 - t;
        const x = u * u * u * p0.x + 3 * u * u * t * p1.x + 3 * u * t * t * p2.x + t * t * t * p3.x;
        const y = u * u * u * p0.y + 3 * u * u * t * p1.y + 3 * u * t * t * p2.y + t * t * t * p3.y;
        try pts.append(a, xf.apply(x, y));
    }
}

fn flattenQuad(a: std.mem.Allocator, p0: Point, p1: Point, p2: Point, xf: Transform, pts: *std.ArrayListUnmanaged(Point)) !void {
    const steps: usize = 12;
    var i: usize = 1;
    while (i <= steps) : (i += 1) {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        const u = 1.0 - t;
        const x = u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x;
        const y = u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y;
        try pts.append(a, xf.apply(x, y));
    }
}

/// W3C SVG 1.1 F.6.5/F.6.6 endpoint-to-center elliptical arc flattening.
fn flattenArc(
    a: std.mem.Allocator,
    p0: Point,
    rx_in: f32,
    ry_in: f32,
    x_rot_deg: f32,
    large_arc: bool,
    sweep: bool,
    p1: Point,
    xf: Transform,
    pts: *std.ArrayListUnmanaged(Point),
) !void {
    if (@abs(p0.x - p1.x) < 1e-6 and @abs(p0.y - p1.y) < 1e-6) return;
    var rx = @abs(rx_in);
    var ry = @abs(ry_in);
    if (rx < 1e-6 or ry < 1e-6) {
        try pts.append(a, xf.apply(p1.x, p1.y));
        return;
    }

    const phi: f64 = @as(f64, x_rot_deg) * std.math.pi / 180.0;
    const cos_p = @cos(phi);
    const sin_p = @sin(phi);

    const dx2 = (@as(f64, p0.x) - @as(f64, p1.x)) * 0.5;
    const dy2 = (@as(f64, p0.y) - @as(f64, p1.y)) * 0.5;
    const x1p = cos_p * dx2 + sin_p * dy2;
    const y1p = -sin_p * dx2 + cos_p * dy2;

    var rx64: f64 = rx;
    var ry64: f64 = ry;
    const lambda = (x1p * x1p) / (rx64 * rx64) + (y1p * y1p) / (ry64 * ry64);
    if (lambda > 1.0) {
        const s = @sqrt(lambda);
        rx64 *= s;
        ry64 *= s;
        rx = @floatCast(rx64);
        ry = @floatCast(ry64);
    }

    const rx2 = rx64 * rx64;
    const ry2 = ry64 * ry64;
    const x1p2 = x1p * x1p;
    const y1p2 = y1p * y1p;
    const num = @max(0.0, rx2 * ry2 - rx2 * y1p2 - ry2 * x1p2);
    const den = rx2 * y1p2 + ry2 * x1p2;
    const sign: f64 = if (large_arc == sweep) -1.0 else 1.0;
    const coef = sign * @sqrt(if (den > 0) num / den else 0.0);

    const cxp = coef * (rx64 * y1p / ry64);
    const cyp = coef * (-ry64 * x1p / rx64);

    const cx = cos_p * cxp - sin_p * cyp + (@as(f64, p0.x) + @as(f64, p1.x)) * 0.5;
    const cy = sin_p * cxp + cos_p * cyp + (@as(f64, p0.y) + @as(f64, p1.y)) * 0.5;

    const ux = (x1p - cxp) / rx64;
    const uy = (y1p - cyp) / ry64;
    const vx = (-x1p - cxp) / rx64;
    const vy = (-y1p - cyp) / ry64;

    const theta1 = vecAngle(1.0, 0.0, ux, uy);
    var dtheta = vecAngle(ux, uy, vx, vy);
    if (!sweep and dtheta > 0) dtheta -= 2.0 * std.math.pi;
    if (sweep and dtheta < 0) dtheta += 2.0 * std.math.pi;

    const steps_f = @ceil(@abs(dtheta) / 0.12);
    const steps: usize = @max(@as(usize, 6), @min(@as(usize, 64), @as(usize, @intFromFloat(steps_f))));
    var i: usize = 1;
    while (i <= steps) : (i += 1) {
        const t = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(steps));
        const ang = theta1 + t * dtheta;
        const ca = @cos(ang);
        const sa = @sin(ang);
        const px = cx + cos_p * rx64 * ca - sin_p * ry64 * sa;
        const py = cy + sin_p * rx64 * ca + cos_p * ry64 * sa;
        try pts.append(a, xf.apply(@floatCast(px), @floatCast(py)));
    }
}

fn vecAngle(ux: f64, uy: f64, vx: f64, vy: f64) f64 {
    const dot = ux * vx + uy * vy;
    const len = @sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy));
    const ratio = std.math.clamp(if (len > 0) dot / len else 1.0, -1.0, 1.0);
    const ang = std.math.acos(ratio);
    return if (ux * vy - uy * vx < 0) -ang else ang;
}

// ---- Small helpers ----

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n';
}

fn findAttr(attrs: []const Attr, name: []const u8) ?[]const u8 {
    for (attrs) |at| {
        if (std.ascii.eqlIgnoreCase(at.name, name)) return at.val;
    }
    return null;
}

fn parseAttrFloat(attrs: []const Attr, name: []const u8) ?f32 {
    const v = findAttr(attrs, name) orelse return null;
    return parseSvgLen(v);
}

fn parseSvgLen(s_in: []const u8) ?f32 {
    const s = std.mem.trim(u8, s_in, " \t\r\n");
    if (s.len == 0) return null;
    if (std.mem.endsWith(u8, s, "px")) {
        return parseSimpleFloat(s[0 .. s.len - 2]);
    }
    if (std.mem.endsWith(u8, s, "rem") or std.mem.endsWith(u8, s, "em")) {
        const cut: usize = if (std.mem.endsWith(u8, s, "rem")) 3 else 2;
        const v = parseSimpleFloat(s[0 .. s.len - cut]) orelse return null;
        return v * 16.0;
    }
    if (std.mem.endsWith(u8, s, "%")) return null;
    return parseSimpleFloat(s);
}

fn parseSimpleFloat(s_in: []const u8) ?f32 {
    const s = std.mem.trim(u8, s_in, " \t\r\n");
    if (s.len == 0) return null;
    var i: usize = 0;
    var neg = false;
    if (s[i] == '-') {
        neg = true;
        i += 1;
    } else if (s[i] == '+') {
        i += 1;
    }
    var val: f64 = 0;
    var has_digit = false;
    while (i < s.len and s[i] >= '0' and s[i] <= '9') : (i += 1) {
        val = val * 10.0 + @as(f64, @floatFromInt(s[i] - '0'));
        has_digit = true;
    }
    if (i < s.len and s[i] == '.') {
        i += 1;
        var scale: f64 = 0.1;
        while (i < s.len and s[i] >= '0' and s[i] <= '9') : (i += 1) {
            val += @as(f64, @floatFromInt(s[i] - '0')) * scale;
            scale *= 0.1;
            has_digit = true;
        }
    }
    if (!has_digit) return null;
    if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
        i += 1;
        var exp_neg = false;
        if (i < s.len and s[i] == '-') {
            exp_neg = true;
            i += 1;
        } else if (i < s.len and s[i] == '+') {
            i += 1;
        }
        var exp: i32 = 0;
        var has_exp = false;
        while (i < s.len and s[i] >= '0' and s[i] <= '9') : (i += 1) {
            if (exp < 100) exp = exp * 10 + @as(i32, s[i] - '0');
            has_exp = true;
        }
        if (!has_exp) return null;
        const p = std.math.pow(f64, 10.0, @floatFromInt(if (exp_neg) -exp else exp));
        val *= p;
    }
    if (i != s.len) return null;
    if (neg) val = -val;
    return @floatCast(val);
}

fn parseFloatList(s: []const u8, out: []f32) usize {
    var lex = PathLexer{ .s = s };
    var n: usize = 0;
    while (n < out.len) {
        out[n] = lex.nextFloat() orelse break;
        n += 1;
    }
    return n;
}
