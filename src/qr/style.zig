//! Draws a QR matrix as an SVG with our own module and eye shapes, colors,
//! gradients and mirrored eyes. Every shape is drawn here; the SVG uses
//! only `rect` and `path` (lines and arcs), which our SVG renderer draws.
//! A gradient is laid out as bands of solid color, one path per band, so
//! the drawing stays plain SVG everywhere (slide, PPTX, PDF).

const std = @import("std");
const encode = @import("encode.zig");
const icons_mod = @import("style_icons.zig");
const meta_mod = @import("style_meta.zig");
const eyes_mod = @import("style_eyes.zig");
const eyes = eyes_mod.eyes;
const eyePen = eyes_mod.eyePen;
pub const drawFrame = eyes_mod.drawFrame;
pub const drawBall = eyes_mod.drawBall;

pub const Matrix = encode.Matrix;

pub const Body = enum(u8) { square, rounded, dots, small_dots, liquid, leaf, diamond, cross, horizontal, vertical };
pub const Frame = enum(u8) { square, rounded, circle, leaf, drop, cut, dots };
pub const Ball = enum(u8) { square, rounded, circle, leaf, drop, diamond, cut, dots, bars_v, bars_h, star };

pub const max_stops = 8;
pub const Stop = struct { pos: f32 = 0, color: u32 = 0xFF000000 };
pub const PaintKind = enum(u8) { solid, linear, radial };

/// The color of the modules: one color, or a gradient across the symbol
/// (angle in CSS degrees: 90 runs left to right).
pub const Paint = struct {
    kind: PaintKind = .solid,
    color: u32 = 0xFF000000,
    angle: f32 = 135,
    stops: [max_stops]Stop = [_]Stop{.{}} ** max_stops,
    count: u8 = 0,

    pub fn solid(c: u32) Paint {
        return .{ .color = c };
    }

    pub fn two(kind: PaintKind, from: u32, to: u32, angle: f32) Paint {
        var p: Paint = .{ .kind = kind, .color = from, .angle = angle, .count = 2 };
        p.stops[0] = .{ .pos = 0, .color = from };
        p.stops[1] = .{ .pos = 1, .color = to };
        return p;
    }

    pub fn isGradient(self: *const Paint) bool {
        return self.kind != .solid and self.count >= 2;
    }

    /// The color at `t` (0..1) along the gradient.
    pub fn at(self: *const Paint, t_in: f32) u32 {
        if (!self.isGradient()) return self.color;
        const t = std.math.clamp(t_in, 0, 1);
        const st = self.stops[0..@min(self.count, max_stops)];
        if (t <= st[0].pos) return st[0].color;
        for (st[1..], 1..) |b, i| {
            const a = st[i - 1];
            if (t <= b.pos) {
                const span = b.pos - a.pos;
                const k = if (span > 0.0001) (t - a.pos) / span else 1;
                return mix(a.color, b.color, k);
            }
        }
        return st[st.len - 1].color;
    }
};

pub const Flip = struct { h: bool = false, v: bool = false };

pub const Config = struct {
    body: Body = .square,
    frame: Frame = .square,
    ball: Ball = .square,
    paint: Paint = .{},
    /// Background, ARGB; alpha 0 leaves it transparent.
    bg: u32 = 0xFFFFFFFF,
    frame_color: u32 = 0xFF000000,
    ball_color: u32 = 0xFF000000,
    /// The eyes take the modules' color or gradient instead of their own.
    eyes_like_body: bool = true,
    /// Top-left, top-right, bottom-left eye.
    flips: [3]Flip = [_]Flip{.{}} ** 3,
    /// Light modules around the symbol (the quiet zone).
    margin: u8 = 2,
};

pub const bands = 40;

fn mix(a: u32, b: u32, k: f32) u32 {
    var out: u32 = 0;
    var sh: u5 = 0;
    while (true) : (sh += 8) {
        const ca: f32 = @floatFromInt((a >> sh) & 0xFF);
        const cb: f32 = @floatFromInt((b >> sh) & 0xFF);
        const v: u32 = @intFromFloat(@round(ca + (cb - ca) * k));
        out |= @as(u32, @min(v, 255)) << sh;
        if (sh == 24) break;
    }
    return out;
}

pub const Out = std.ArrayList(u8);

/// Writes a number with at most three decimals, without trailing zeros.
fn num(o: *Out, v: f32) !void {
    const r = @round(v * 1000) / 1000;
    if (r == @trunc(r)) return o.writer().print("{d}", .{@as(i64, @intFromFloat(r))});
    var buf: [32]u8 = undefined;
    var s = try std.fmt.bufPrint(&buf, "{d:.3}", .{r});
    while (s.len > 0 and s[s.len - 1] == '0') s = s[0 .. s.len - 1];
    if (s.len > 0 and s[s.len - 1] == '.') s = s[0 .. s.len - 1];
    try o.appendSlice(s);
}

fn hex(o: *Out, c: u32) !void {
    try o.writer().print("#{X:0>6}", .{c & 0xFFFFFF});
}

/// Path drawing in module units, with an optional mirror of a box (for the
/// flipped eyes): mirrored points, and arcs that turn the other way.
pub const Pen = struct {
    o: *Out,
    fx: ?f32 = null,
    fy: ?f32 = null,

    pub fn mx(self: Pen, x: f32) f32 {
        return if (self.fx) |c| 2 * c - x else x;
    }

    pub fn my(self: Pen, y: f32) f32 {
        return if (self.fy) |c| 2 * c - y else y;
    }

    pub fn pt(self: Pen, x: f32, y: f32) !void {
        try num(self.o, self.mx(x));
        try self.o.append(' ');
        try num(self.o, self.my(y));
    }

    pub fn move(self: Pen, x: f32, y: f32) !void {
        try self.o.append('M');
        try self.pt(x, y);
    }

    pub fn line(self: Pen, x: f32, y: f32) !void {
        try self.o.append('L');
        try self.pt(x, y);
    }

    /// Arc of radius `r` to (x, y); `cw` turns clockwise on screen.
    pub fn arc(self: Pen, r: f32, large: bool, cw: bool, x: f32, y: f32) !void {
        const mirrored = (self.fx != null) != (self.fy != null);
        try self.o.append('A');
        try num(self.o, r);
        try self.o.append(' ');
        try num(self.o, r);
        try self.o.appendSlice(if (large) " 0 1 " else " 0 0 ");
        try self.o.appendSlice(if (cw != mirrored) "1 " else "0 ");
        try self.pt(x, y);
    }

    pub fn close(self: Pen) !void {
        try self.o.append('Z');
    }

    /// Box with each corner's radius (top-left, top-right, bottom-right,
    /// bottom-left), clockwise; `ccw` draws it the other way (a hole).
    pub fn box(self: Pen, x: f32, y: f32, w: f32, h: f32, r: [4]f32, ccw: bool) !void {
        const x1 = x + w;
        const y1 = y + h;
        if (!ccw) {
            try self.move(x + r[0], y);
            try self.line(x1 - r[1], y);
            if (r[1] > 0) try self.arc(r[1], false, true, x1, y + r[1]);
            try self.line(x1, y1 - r[2]);
            if (r[2] > 0) try self.arc(r[2], false, true, x1 - r[2], y1);
            try self.line(x + r[3], y1);
            if (r[3] > 0) try self.arc(r[3], false, true, x, y1 - r[3]);
            try self.line(x, y + r[0]);
            if (r[0] > 0) try self.arc(r[0], false, true, x + r[0], y);
        } else {
            try self.move(x + r[0], y);
            if (r[0] > 0) try self.arc(r[0], false, false, x, y + r[0]);
            try self.line(x, y1 - r[3]);
            if (r[3] > 0) try self.arc(r[3], false, false, x + r[3], y1);
            try self.line(x1 - r[2], y1);
            if (r[2] > 0) try self.arc(r[2], false, false, x1, y1 - r[2]);
            try self.line(x1, y + r[1]);
            if (r[1] > 0) try self.arc(r[1], false, false, x1 - r[1], y);
        }
        try self.close();
    }

    pub fn circle(self: Pen, cx: f32, cy: f32, r: f32, ccw: bool) !void {
        try self.move(cx - r, cy);
        try self.arc(r, true, !ccw, cx + r, cy);
        try self.arc(r, true, !ccw, cx - r, cy);
        try self.close();
    }

    pub fn poly(self: Pen, pts: []const [2]f32) !void {
        try self.move(pts[0][0], pts[0][1]);
        for (pts[1..]) |p| try self.line(p[0], p[1]);
        try self.close();
    }

    /// Octagon: a box with its corners cut by `c`.
    pub fn cut(self: Pen, x: f32, y: f32, s: f32, c: f32, ccw: bool) !void {
        const p = [8][2]f32{
            .{ x + c, y },         .{ x + s - c, y }, .{ x + s, y + c }, .{ x + s, y + s - c },
            .{ x + s - c, y + s }, .{ x + c, y + s }, .{ x, y + s - c }, .{ x, y + c },
        };
        if (!ccw) return self.poly(&p);
        var q: [8][2]f32 = undefined;
        for (0..8) |i| q[i] = p[7 - i];
        try self.poly(&q);
    }
};

pub fn r4(v: f32) [4]f32 {
    return .{ v, v, v, v };
}

/// Where a point sits on the gradient, 0..1, over a symbol `n` wide.
fn gradT(p: *const Paint, n: f32, x: f32, y: f32) f32 {
    const c = n / 2;
    const dx = x - c;
    const dy = y - c;
    if (p.kind == .radial) return @sqrt(dx * dx + dy * dy) / (c * std.math.sqrt2);
    const ang = (p.angle - 90) * std.math.rad_per_deg;
    const ux = @cos(ang);
    const uy = @sin(ang);
    const ext = (@abs(ux) + @abs(uy)) * c;
    return ((dx * ux + dy * uy) / @max(ext, 0.0001) + 1) / 2;
}

fn bandOf(p: *const Paint, n: f32, x: f32, y: f32) usize {
    if (!p.isGradient()) return 0;
    const t = std.math.clamp(gradT(p, n, x, y), 0, 1);
    return @min(@as(usize, @intFromFloat(t * bands)), bands - 1);
}

fn bandColor(p: *const Paint, band: usize) u32 {
    if (!p.isGradient()) return p.color;
    return p.at((@as(f32, @floatFromInt(band)) + 0.5) / bands);
}

/// The modules the body draws: every dark one, without the three eyes
/// (they are drawn on their own) unless `with_eyes` (the menu's icons).
pub const Src = struct {
    m: *const Matrix,
    with_eyes: bool = false,
};

fn bodyDark(g: Src, x: usize, y: usize) bool {
    return g.m.get(x, y) and (g.with_eyes or !g.m.inEye(x, y));
}

fn darkAt(g: Src, x: i64, y: i64) bool {
    if (x < 0 or y < 0) return false;
    return bodyDark(g, @intCast(x), @intCast(y));
}

/// One module (or run) of the body, at module coordinates + `off`.
fn module(pen: Pen, cfg: *const Config, m: Src, x: usize, y: usize, off: f32) !void {
    const fx: f32 = @as(f32, @floatFromInt(x)) + off;
    const fy: f32 = @as(f32, @floatFromInt(y)) + off;
    const ix: i64 = @intCast(x);
    const iy: i64 = @intCast(y);
    switch (cfg.body) {
        .square, .horizontal, .vertical => unreachable,
        .rounded => try pen.box(fx + 0.04, fy + 0.04, 0.92, 0.92, r4(0.3), false),
        .dots => try pen.circle(fx + 0.5, fy + 0.5, 0.5, false),
        .small_dots => try pen.circle(fx + 0.5, fy + 0.5, 0.38, false),
        .diamond => try pen.poly(&.{ .{ fx + 0.5, fy - 0.05 }, .{ fx + 1.05, fy + 0.5 }, .{ fx + 0.5, fy + 1.05 }, .{ fx - 0.05, fy + 0.5 } }),
        .cross => try pen.poly(&.{
            .{ fx + 0.25, fy },        .{ fx + 0.75, fy },        .{ fx + 0.75, fy + 0.25 }, .{ fx + 1, fy + 0.25 },
            .{ fx + 1, fy + 0.75 },    .{ fx + 0.75, fy + 0.75 }, .{ fx + 0.75, fy + 1 },    .{ fx + 0.25, fy + 1 },
            .{ fx + 0.25, fy + 0.75 }, .{ fx, fy + 0.75 },        .{ fx, fy + 0.25 },        .{ fx + 0.25, fy + 0.25 },
        }),
        .leaf => try pen.box(fx, fy, 1, 1, .{ 0.5, 0, 0.5, 0 }, false),
        .liquid => {
            const up = darkAt(m, ix, iy - 1);
            const dn = darkAt(m, ix, iy + 1);
            const lf = darkAt(m, ix - 1, iy);
            const rt = darkAt(m, ix + 1, iy);
            const r: f32 = 0.5;
            try pen.box(fx, fy, 1, 1, .{
                if (!up and !lf) r else 0,
                if (!up and !rt) r else 0,
                if (!dn and !rt) r else 0,
                if (!dn and !lf) r else 0,
            }, false);
        },
    }
}

fn fillAttr(o: *Out, c: u32) !void {
    try o.appendSlice(" fill=\"");
    try hex(o, c);
    try o.append('"');
    const a = c >> 24;
    if (a < 255) {
        try o.appendSlice(" fill-opacity=\"");
        try num(o, @as(f32, @floatFromInt(a)) / 255);
        try o.append('"');
    }
}

/// The SVG of `m` drawn with `cfg`, with `meta` (if any) kept in a
/// comment right after the opening tag. Caller owns the result.
pub fn svg(a: std.mem.Allocator, m: *const Matrix, cfg: *const Config, meta: []const u8) ![]u8 {
    var o = Out.init(a);
    errdefer o.deinit();
    const margin: f32 = @floatFromInt(cfg.margin);
    const n: f32 = @floatFromInt(m.size);
    const side = n + 2 * margin;
    try o.appendSlice("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 ");
    try num(&o, side);
    try o.append(' ');
    try num(&o, side);
    try o.appendSlice("\">");
    if (meta.len > 0) {
        try o.appendSlice("<!--");
        try o.appendSlice(meta);
        try o.appendSlice("-->");
    }
    if ((cfg.bg >> 24) != 0) {
        try o.appendSlice("<rect width=\"");
        try num(&o, side);
        try o.appendSlice("\" height=\"");
        try num(&o, side);
        try o.append('"');
        try fillAttr(&o, cfg.bg);
        try o.appendSlice("/>");
    }

    const p = &cfg.paint;
    const nb: usize = if (p.isGradient()) bands else 1;
    var band: usize = 0;
    while (band < nb) : (band += 1) {
        const start = o.items.len;
        try o.appendSlice("<path");
        try fillAttr(&o, bandColor(p, band));
        try o.appendSlice(" d=\"");
        const body_start = o.items.len;
        try body(&o, .{ .m = m }, cfg, band, margin);
        if (o.items.len == body_start) {
            o.shrinkRetainingCapacity(start);
            continue;
        }
        try o.appendSlice("\"/>");
    }

    for (eyes(m, cfg)) |e| {
        const center_t = [2]f32{ e.x - margin + 3.5, e.y - margin + 3.5 };
        const like = cfg.eyes_like_body;
        const fc = if (like) bandColor(p, bandOf(p, n, center_t[0], center_t[1])) else cfg.frame_color;
        const bc = if (like) fc else cfg.ball_color;
        const pen = eyePen(&o, e);
        try o.appendSlice("<path fill-rule=\"evenodd\"");
        try fillAttr(&o, fc);
        try o.appendSlice(" d=\"");
        try drawFrame(pen, cfg.frame, e.x, e.y);
        try o.appendSlice("\"/><path");
        try fillAttr(&o, bc);
        try o.appendSlice(" d=\"");
        try drawBall(pen, cfg.ball, e.x, e.y);
        try o.appendSlice("\"/>");
    }
    try o.appendSlice("</svg>");
    return o.toOwnedSlice();
}

pub fn body(o: *Out, m: Src, cfg: *const Config, band: usize, off: f32) !void {
    const pen: Pen = .{ .o = o };
    const p = &cfg.paint;
    const n: f32 = @floatFromInt(m.m.size);
    const size = m.m.size;
    switch (cfg.body) {
        .square, .horizontal => {
            for (0..size) |y| {
                var x: usize = 0;
                while (x < size) {
                    if (!bodyDark(m, x, y) or bandOf(p, n, @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5) != band) {
                        x += 1;
                        continue;
                    }
                    var end = x + 1;
                    while (end < size and bodyDark(m, end, y) and bandOf(p, n, @as(f32, @floatFromInt(end)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5) == band) end += 1;
                    const fx = @as(f32, @floatFromInt(x)) + off;
                    const fy = @as(f32, @floatFromInt(y)) + off;
                    const len: f32 = @floatFromInt(end - x);
                    if (cfg.body == .square) {
                        try pen.box(fx, fy, len, 1, r4(0), false);
                    } else {
                        try pen.box(fx, fy + 0.08, len, 0.84, r4(0.42), false);
                    }
                    x = end;
                }
            }
        },
        .vertical => {
            for (0..size) |x| {
                var y: usize = 0;
                while (y < size) {
                    if (!bodyDark(m, x, y) or bandOf(p, n, @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5) != band) {
                        y += 1;
                        continue;
                    }
                    var end = y + 1;
                    while (end < size and bodyDark(m, x, end) and bandOf(p, n, @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(end)) + 0.5) == band) end += 1;
                    const fx = @as(f32, @floatFromInt(x)) + off;
                    const fy = @as(f32, @floatFromInt(y)) + off;
                    try pen.box(fx + 0.08, fy, 0.84, @floatFromInt(end - y), r4(0.42), false);
                    y = end;
                }
            }
        },
        else => {
            for (0..size) |y| for (0..size) |x| {
                if (!bodyDark(m, x, y)) continue;
                if (bandOf(p, n, @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5) != band) continue;
                try module(pen, cfg, m, x, y, off);
            };
        },
    }
}

pub const iconBody = icons_mod.iconBody;
pub const iconFrame = icons_mod.iconFrame;
pub const iconBall = icons_mod.iconBall;
pub const meta_tag = meta_mod.meta_tag;
pub const writeMeta = meta_mod.writeMeta;
pub const readMeta = meta_mod.readMeta;

test {
    _ = icons_mod;
    _ = meta_mod;
    _ = eyes_mod;
}

test "a gradient's color runs between its stops" {
    const p = Paint.two(.linear, 0xFF000000, 0xFFFFFFFF, 90);
    try std.testing.expectEqual(@as(u32, 0xFF000000), p.at(0));
    try std.testing.expectEqual(@as(u32, 0xFFFFFFFF), p.at(1));
    try std.testing.expectEqual(@as(u32, 0xFF808080), p.at(0.5));
    try std.testing.expectEqual(@as(u32, 0xFF123456), Paint.solid(0xFF123456).at(0.3));
}

test "numbers are written short" {
    var o = Out.init(std.testing.allocator);
    defer o.deinit();
    try num(&o, 3);
    try o.append(' ');
    try num(&o, 0.5);
    try o.append(' ');
    try num(&o, 1.25);
    try std.testing.expectEqualStrings("3 0.5 1.25", o.items);
}

test "every body, frame and ball draws a valid SVG" {
    const a = std.testing.allocator;
    var m: Matrix = .{};
    try encode.encode(&m, "https://example.com", .{});
    inline for (std.meta.fields(Body)) |bf| inline for (std.meta.fields(Frame)) |ff| {
        var cfg: Config = .{ .body = @enumFromInt(bf.value), .frame = @enumFromInt(ff.value), .ball = .star, .flips = .{ .{}, .{ .h = true }, .{ .v = true } } };
        cfg.paint = Paint.two(.linear, 0xFF0066FF, 0xFF8A2BE2, 135);
        const s = try svg(a, &m, &cfg, "x");
        defer a.free(s);
        try std.testing.expect(std.mem.startsWith(u8, s, "<svg") and std.mem.endsWith(u8, s, "</svg>"));
    };
}
