const std = @import("std");
const color_mod = @import("../ui/color.zig");
const svg = @import("../svg.zig");
const Rgba = color_mod.Rgba;
const Paint = svg.Paint;
const LineCap = svg.LineCap;
const Point = svg.Point;
const Shape = svg.Shape;

pub fn resolvePaint(p: Paint, current: Rgba, alpha_mul: f32) ?Rgba {
    const base: Rgba = switch (p) {
        .none => return null,
        .current_color => current,
        .rgba => |c| c,
    };
    const a = std.math.clamp(base.a * alpha_mul, 0, 1);
    if (a <= 0) return null;
    return .{ .r = base.r, .g = base.g, .b = base.b, .a = a };
}

pub const Edge = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    dir: i32,
};

pub fn rasterizeFill(dst: []u8, w: i32, h: i32, sh: *const Shape, scale: f32, ox: f32, oy: f32, col: Rgba) void {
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

    const sr = toU8(col.r);
    const sg = toU8(col.g);
    const sb = toU8(col.b);
    const sa = toU8(col.a);

    if (scanlineFill(dst, w, sh, scale, ox, oy, ix0, iy0, ix1, iy1, sr, sg, sb, sa)) return;
    fillReference(dst, w, sh, scale, ox, oy, ix0, iy0, ix1, iy1, sr, sg, sb, sa);
}

const sub_offsets = [4]f32{ 0.125, 0.375, 0.625, 0.875 };

/// The fill as it was first written: every sample tests every edge. Kept as
/// the reference the scanline fill must match bit for bit, and for shapes
/// too large for the scanline fill's fixed buffers.
fn fillReference(dst: []u8, w: i32, sh: *const Shape, scale: f32, ox: f32, oy: f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32, sr: u32, sg: u32, sb: u32, sa: u32) void {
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

const max_crossings = 2048;
const max_row = 4096;
const max_spans = 2048;

const Crossing = struct { x: f32, dir: i32 };

fn crossingLess(_: void, a: Crossing, b: Crossing) bool {
    return a.x < b.x;
}

/// The same samples and the same inside test as `fillReference`, but each
/// sample row finds where the edges cross it once, sorts the crossings and
/// sweeps the row: the winding at a sample is the sum of the directions of
/// the crossings to its right, as in the reference. Returns false (drawing
/// nothing) when a row has more crossings or pixels than its buffers hold.
fn scanlineFill(dst: []u8, w: i32, sh: *const Shape, scale: f32, ox: f32, oy: f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32, sr: u32, sg: u32, sb: u32, sa: u32) bool {
    const row_w: usize = @intCast(ix1 - ix0);
    if (row_w > max_row) return false;
    var hits: [max_row]u8 = undefined;
    var xs: [max_crossings]Crossing = undefined;
    // Each subpath's rows (device y), so a sample row skips the subpaths it
    // does not cross without walking their edges.
    var spans_buf: [max_spans][2]f32 = undefined;
    const spans: ?[][2]f32 = if (sh.subpaths.items.len <= max_spans) blk: {
        for (sh.subpaths.items, 0..) |sp, i| {
            var lo: f32 = std.math.inf(f32);
            var hi: f32 = -std.math.inf(f32);
            for (sp.points.items) |pt| {
                const y = pt.y * scale + oy;
                lo = @min(lo, y);
                hi = @max(hi, y);
            }
            spans_buf[i] = .{ lo, hi };
        }
        break :blk spans_buf[0..sh.subpaths.items.len];
    } else null;
    // A shape with more edges than the buffer has room for has every row
    // checked before anything is drawn, so a fallback never draws it twice.
    var edges: usize = 0;
    for (sh.subpaths.items) |sp| edges += sp.points.items.len;
    var py = iy0;
    if (edges > max_crossings) while (py < iy1) : (py += 1) {
        for (sub_offsets) |sy_off| {
            const sy = @as(f32, @floatFromInt(py)) + sy_off;
            if (rowCrossings(sh, spans, scale, ox, oy, sy, &xs) == null) return false;
        }
    };
    py = iy0;
    while (py < iy1) : (py += 1) {
        @memset(hits[0..row_w], 0);
        for (sub_offsets) |sy_off| {
            const sy = @as(f32, @floatFromInt(py)) + sy_off;
            const n = rowCrossings(sh, spans, scale, ox, oy, sy, &xs).?;
            if (n == 0) continue;
            const list = xs[0..n];
            std.sort.pdq(Crossing, list, {}, crossingLess);
            var total: i32 = 0;
            for (list) |c| total += c.dir;
            var j: usize = 0;
            var left: i32 = 0;
            var px = ix0;
            while (px < ix1) : (px += 1) {
                var count: u8 = 0;
                for (sub_offsets) |sx_off| {
                    const sx = @as(f32, @floatFromInt(px)) + sx_off;
                    while (j < n and list[j].x <= sx) : (j += 1) left += list[j].dir;
                    const winding = total - left;
                    const inside = switch (sh.fill_rule) {
                        .nonzero => winding != 0,
                        .evenodd => (@mod(winding, 2) != 0),
                    };
                    if (inside) count += 1;
                }
                hits[@intCast(px - ix0)] += count;
            }
        }
        var px = ix0;
        while (px < ix1) : (px += 1) {
            const h: u32 = hits[@intCast(px - ix0)];
            if (h > 0) {
                const cov = (h * 255 + 8) / 16;
                blendPixel(dst, w, px, py, sr, sg, sb, mul255(sa, cov));
            }
        }
    }
    return true;
}

/// Where the shape's edges cross the sample row `sy`, worked out exactly as
/// `fillReference` does; a crossing at NaN, which no sample counts there,
/// is left out. Null when there are more than the buffer holds.
fn rowCrossings(sh: *const Shape, spans: ?[][2]f32, scale: f32, ox: f32, oy: f32, sy: f32, out: []Crossing) ?usize {
    var n: usize = 0;
    for (sh.subpaths.items, 0..) |sp, i| {
        const pts = sp.points.items;
        if (pts.len < 2) continue;
        // No edge crosses a row outside the subpath's span (NaN spans are
        // kept, as the reference would walk them).
        if (spans) |sv| if (sv[i][0] > sy or sv[i][1] < sy) continue;
        const cnt = pts.len;
        var k: usize = 0;
        while (k < cnt) : (k += 1) {
            const p0 = pts[k];
            const p1 = pts[(k + 1) % cnt];
            const ax = p0.x * scale + ox;
            const ay = p0.y * scale + oy;
            const bx = p1.x * scale + ox;
            const by = p1.y * scale + oy;
            if ((ay <= sy and by > sy) or (by <= sy and ay > sy)) {
                const t = (sy - ay) / (by - ay);
                const x_int = ax + t * (bx - ax);
                if (std.math.isNan(x_int)) continue;
                if (n == out.len) return null;
                out[n] = .{ .x = x_int, .dir = if (by > ay) @as(i32, 1) else @as(i32, -1) };
                n += 1;
            }
        }
    }
    return n;
}

pub const max_fitted_points = 2048;

pub const whole_stroke_tolerance: f32 = 0.02;

pub const max_grid_stroke: f32 = 6;

pub const StrokeFit = struct {
    half_w: f32,

    fn of(half_w: f32) ?StrokeFit {
        const width = half_w * 2;
        if (!(width > 0) or width > max_grid_stroke) return null;
        const whole = @round(width);
        const fitted = if (whole >= 1 and @abs(width - whole) <= whole_stroke_tolerance) whole else width;
        return .{ .half_w = fitted * 0.5 };
    }

    fn snap(self: StrokeFit, v: f32) f32 {
        return @round(v - self.half_w) + self.half_w;
    }
};

pub fn devicePoints(sh: *const Shape, scale: f32, ox: f32, oy: f32, fit: ?StrokeFit, out: []Point) bool {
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

pub fn rasterizeStroke(dst: []u8, w: i32, h: i32, sh: *const Shape, scale: f32, stroke_scale: f32, ox: f32, oy: f32, col: Rgba) void {
    const raw_half_w = (sh.stroke_width * stroke_scale) * 0.5;
    if (raw_half_w <= 0) return;

    var device_buf: [max_fitted_points]Point = undefined;
    var fit = StrokeFit.of(raw_half_w);
    const fitted = devicePoints(sh, scale, ox, oy, fit, &device_buf);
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

pub inline fn devicePoint(pts: []const Point, k: usize, buf: []const Point, base: usize, fitted: bool, scale: f32, ox: f32, oy: f32) Point {
    if (fitted) return buf[base + k];
    return .{ .x = pts[k].x * scale + ox, .y = pts[k].y * scale + oy };
}

pub fn distToSegment(px: f32, py: f32, ax: f32, ay: f32, bx: f32, by: f32, half_w: f32, cap: LineCap, is_start: bool, is_end: bool) f32 {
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

pub fn toU8(f: f32) u32 {
    if (!(f > 0)) return 0;
    if (f >= 1) return 255;
    return @intFromFloat(f * 255.0 + 0.5);
}

pub fn mul255(a: u32, b: u32) u32 {
    const t = a * b + 128;
    return (t + (t >> 8)) >> 8;
}

pub fn blendPixel(dst: []u8, w: i32, x: i32, y: i32, sr: u32, sg: u32, sb: u32, sa: u32) void {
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

test "the scanline fill matches the reference fill bit for bit" {
    const a = std.testing.allocator;
    const sources = [_][]const u8{
        "<svg viewBox=\"0 0 24 24\"><path d=\"M12 3l2.6 5.6l6.1 .7l-4.5 4.2l1.2 6l-5.4 -3l-5.4 3l1.2 -6l-4.5 -4.2l6.1 -.7z\"/></svg>",
        "<svg viewBox=\"0 0 10 10\"><path fill-rule=\"evenodd\" d=\"M0 0H10V10H0Z M2 2H8V8H2Z\"/><path d=\"M1 1A2 2 0 1 1 5 1A2 2 0 1 1 1 1Z M6 6H9V9H6Z M6.5 6.5H8.5V8.5H6.5Z\"/></svg>",
        "<svg viewBox=\"0 0 7 5\"><path d=\"M0 0H1V1H0Z M1 0H2V1H1Z M0.5 1.5L3.2 4.9L6.9 0.1Z M4 2A1.5 1.5 0 1 0 7 2A1.5 1.5 0 1 0 4 2Z\"/></svg>",
    };
    for (sources) |src| {
        var doc = try svg.parse(a, src);
        defer doc.deinit();
        for ([_]i32{ 7, 33, 64, 101 }) |side| {
            const n: usize = @intCast(side * side * 4);
            const fast = try a.alloc(u8, n);
            defer a.free(fast);
            const slow = try a.alloc(u8, n);
            defer a.free(slow);
            @memset(fast, 0);
            @memset(slow, 0);
            const scale = svg.fitScale(&doc, side, side);
            const fw: f32 = @floatFromInt(side);
            const ox = (fw - doc.vb_w * scale) * 0.5 - doc.vb_x * scale;
            const oy = (fw - doc.vb_h * scale) * 0.5 - doc.vb_y * scale;
            for (doc.shapes.items) |*sh| {
                const c = Rgba{ .r = 0.2, .g = 0.4, .b = 0.9, .a = 0.8 };
                const sr = toU8(c.r);
                const sg = toU8(c.g);
                const sb = toU8(c.b);
                const sa = toU8(c.a);
                try std.testing.expect(scanlineFill(fast, side, sh, scale, ox, oy, 0, 0, side, side, sr, sg, sb, sa));
                fillReference(slow, side, sh, scale, ox, oy, 0, 0, side, side, sr, sg, sb, sa);
            }
            try std.testing.expectEqualSlices(u8, slow, fast);
        }
    }
}
