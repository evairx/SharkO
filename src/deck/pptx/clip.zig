const std = @import("std");
const model = @import("../model.zig");
const xml = @import("xml.zig");

const unit: f64 = 100;
const eps: f64 = 0.01;

pub const Pt = [2]f64;
pub const max_pts = 192;

pub const Poly = struct {
    pts: [max_pts]Pt = undefined,
    n: usize = 0,

    pub fn add(self: *Poly, p: Pt) void {
        if (self.n < max_pts) {
            self.pts[self.n] = p;
            self.n += 1;
        }
    }

    pub fn slice(self: *const Poly) []const Pt {
        return self.pts[0..self.n];
    }
};

pub const Rect = struct { x: f32, y: f32, w: f32, h: f32 };
pub const Reach = enum { inside, outside, partial };

pub const Slide = struct {
    w: f64,
    h: f64,

    pub fn of(d: *const model.Deck) Slide {
        return .{
            .w = if (d.canvas_w > 1) d.canvas_w else model.canvas_w,
            .h = if (d.canvas_h > 1) d.canvas_h else model.canvas_h,
        };
    }
};

fn angle(rot: f32) f64 {
    const r: f64 = if (rot == rot) rot else 0;
    return r * std.math.rad_per_deg;
}

fn corners(r: Rect, rot: f32) [4]Pt {
    const a = angle(rot);
    const c = @cos(a);
    const s = @sin(a);
    const cx = @as(f64, r.x) + @as(f64, r.w) / 2;
    const cy = @as(f64, r.y) + @as(f64, r.h) / 2;
    const hw = @as(f64, r.w) / 2;
    const hh = @as(f64, r.h) / 2;
    const local = [4]Pt{ .{ -hw, -hh }, .{ hw, -hh }, .{ hw, hh }, .{ -hw, hh } };
    var out: [4]Pt = undefined;
    for (local, 0..) |p, i| out[i] = .{ cx + p[0] * c - p[1] * s, cy + p[0] * s + p[1] * c };
    return out;
}

pub fn reach(r: Rect, rot: f32, sl: Slide) Reach {
    if (!std.math.isFinite(r.x) or !std.math.isFinite(r.y) or !std.math.isFinite(r.w) or !std.math.isFinite(r.h) or !std.math.isFinite(rot)) return .inside;
    const q = corners(r, rot);
    var x0: f64 = q[0][0];
    var y0: f64 = q[0][1];
    var x1 = x0;
    var y1 = y0;
    for (q[1..]) |p| {
        x0 = @min(x0, p[0]);
        y0 = @min(y0, p[1]);
        x1 = @max(x1, p[0]);
        y1 = @max(y1, p[1]);
    }
    if (x1 <= eps or y1 <= eps or x0 >= sl.w - eps or y0 >= sl.h - eps) return .outside;
    if (x0 >= -eps and y0 >= -eps and x1 <= sl.w + eps and y1 <= sl.h + eps) return .inside;
    return .partial;
}

pub fn localSlide(r: Rect, rot: f32, sl: Slide) [4]Pt {
    const a = angle(rot);
    const c = @cos(a);
    const s = @sin(a);
    const cx = @as(f64, r.x) + @as(f64, r.w) / 2;
    const cy = @as(f64, r.y) + @as(f64, r.h) / 2;
    const world = [4]Pt{ .{ 0, 0 }, .{ sl.w, 0 }, .{ sl.w, sl.h }, .{ 0, sl.h } };
    var out: [4]Pt = undefined;
    for (world, 0..) |p, i| {
        const dx = p[0] - cx;
        const dy = p[1] - cy;
        out[i] = .{ dx * c + dy * s + @as(f64, r.w) / 2, -dx * s + dy * c + @as(f64, r.h) / 2 };
    }
    return out;
}

fn side(a: Pt, b: Pt, p: Pt) f64 {
    return (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0]);
}

fn orient(q: [4]Pt) f64 {
    var area: f64 = 0;
    for (0..4) |i| {
        const a = q[i];
        const b = q[(i + 1) % 4];
        area += a[0] * b[1] - b[0] * a[1];
    }
    return if (area < 0) -1 else 1;
}

pub fn clipPoly(subject: []const Pt, q: [4]Pt) Poly {
    const o = orient(q);
    var cur: Poly = .{};
    for (subject) |p| cur.add(p);
    for (0..4) |e| {
        const a = q[e];
        const b = q[(e + 1) % 4];
        var next: Poly = .{};
        const pts = cur.slice();
        for (pts, 0..) |p, i| {
            const prev = pts[(i + pts.len - 1) % pts.len];
            const in_p = side(a, b, p) * o >= 0;
            const in_prev = side(a, b, prev) * o >= 0;
            if (in_p != in_prev) next.add(cross(prev, p, a, b));
            if (in_p) next.add(p);
        }
        cur = next;
        if (cur.n < 3) return .{};
    }
    return cur;
}

fn cross(p0: Pt, p1: Pt, a: Pt, b: Pt) Pt {
    const d0 = side(a, b, p0);
    const d1 = side(a, b, p1);
    const den = d0 - d1;
    const t = if (@abs(den) < 1e-12) 0 else d0 / den;
    return .{ p0[0] + (p1[0] - p0[0]) * t, p0[1] + (p1[1] - p0[1]) * t };
}

pub fn clipSeg(p0: Pt, p1: Pt, q: [4]Pt) ?[2]Pt {
    const o = orient(q);
    var t0: f64 = 0;
    var t1: f64 = 1;
    for (0..4) |e| {
        const a = q[e];
        const b = q[(e + 1) % 4];
        const d0 = side(a, b, p0) * o;
        const d1 = side(a, b, p1) * o;
        if (d0 < 0 and d1 < 0) return null;
        if (d0 >= 0 and d1 >= 0) continue;
        const t = d0 / (d0 - d1);
        if (d0 < 0) t0 = @max(t0, t) else t1 = @min(t1, t);
        if (t0 >= t1) return null;
    }
    return .{
        .{ p0[0] + (p1[0] - p0[0]) * t0, p0[1] + (p1[1] - p0[1]) * t0 },
        .{ p0[0] + (p1[0] - p0[0]) * t1, p0[1] + (p1[1] - p0[1]) * t1 },
    };
}

pub fn cropToSlide(r: *Rect, crop: *[4]i64, sl: Slide) bool {
    const x0 = @max(@as(f64, r.x), 0);
    const y0 = @max(@as(f64, r.y), 0);
    const x1 = @min(@as(f64, r.x) + r.w, sl.w);
    const y1 = @min(@as(f64, r.y) + r.h, sl.h);
    if (x1 - x0 <= eps or y1 - y0 <= eps or r.w <= 0 or r.h <= 0) return false;
    const fx0 = (x0 - r.x) / r.w;
    const fy0 = (y0 - r.y) / r.h;
    const fx1 = (x1 - r.x) / r.w;
    const fy1 = (y1 - r.y) / r.h;
    const sx: f64 = @floatFromInt(100000 - crop[0] - crop[2]);
    const sy: f64 = @floatFromInt(100000 - crop[1] - crop[3]);
    crop[0] += xml.round(fx0 * sx);
    crop[2] += xml.round((1 - fx1) * sx);
    crop[1] += xml.round(fy0 * sy);
    crop[3] += xml.round((1 - fy1) * sy);
    r.* = .{ .x = @floatCast(x0), .y = @floatCast(y0), .w = @floatCast(x1 - x0), .h = @floatCast(y1 - y0) };
    return true;
}

pub fn shapePoints(kind: model.ShapeKind, w: f64, h: f64, radii: model.Radii) Poly {
    var p: Poly = .{};
    switch (kind) {
        .ellipse => {
            const n = 96;
            for (0..n) |i| {
                const t = @as(f64, @floatFromInt(i)) * 2 * std.math.pi / n;
                p.add(.{ w / 2 + w / 2 * @cos(t), h / 2 + h / 2 * @sin(t) });
            }
        },
        .rect => {
            const c = radii.clamped(@floatCast(w), @floatCast(h));
            const tl: f64 = c.tl;
            const tr: f64 = c.tr;
            const br: f64 = c.br;
            const bl: f64 = c.bl;
            corner(&p, w - tr, tr, tr, -90);
            corner(&p, w - br, h - br, br, 0);
            corner(&p, bl, h - bl, bl, 90);
            corner(&p, tl, tl, tl, 180);
        },
        else => {
            var buf: [24][2]f32 = undefined;
            for (model.outline(kind, &buf)) |q| p.add(.{ @as(f64, q[0]) * w, @as(f64, q[1]) * h });
        },
    }
    return p;
}

fn corner(p: *Poly, cx: f64, cy: f64, r: f64, start: f64) void {
    if (r <= 0.2) {
        p.add(.{ cx, cy });
        return;
    }
    const n = 12;
    for (0..n + 1) |i| {
        const t = (start + @as(f64, @floatFromInt(i)) * 90 / n) * std.math.rad_per_deg;
        p.add(.{ cx + r * @cos(t), cy + r * @sin(t) });
    }
}

fn pt(b: *xml.Buf, p: Pt) xml.Err!void {
    try b.print("<a:pt x=\"{d}\" y=\"{d}\"/>", .{ xml.round(p[0] * unit), xml.round(p[1] * unit) });
}

fn pathOpen(b: *xml.Buf, w: f64, h: f64, attrs: []const u8) xml.Err!void {
    try b.print("<a:path w=\"{d}\" h=\"{d}\"{s}>", .{ @max(xml.round(w * unit), 1), @max(xml.round(h * unit), 1), attrs });
}

pub fn geometry(b: *xml.Buf, w: f64, h: f64, fill: []const Pt, outline: ?[]const Pt, q: [4]Pt) xml.Err!void {
    try b.raw("<a:custGeom><a:avLst/><a:gdLst/><a:ahLst/><a:cxnLst/><a:rect l=\"l\" t=\"t\" r=\"r\" b=\"b\"/><a:pathLst>");
    try pathOpen(b, w, h, if (outline != null) " stroke=\"0\"" else "");
    for (fill, 0..) |p, i| {
        try b.raw(if (i == 0) "<a:moveTo>" else "<a:lnTo>");
        try pt(b, p);
        try b.raw(if (i == 0) "</a:moveTo>" else "</a:lnTo>");
    }
    try b.raw("<a:close/></a:path>");
    if (outline) |pts| {
        try pathOpen(b, w, h, " fill=\"none\"");
        for (pts, 0..) |p, i| {
            const seg = clipSeg(p, pts[(i + 1) % pts.len], q) orelse continue;
            try b.raw("<a:moveTo>");
            try pt(b, seg[0]);
            try b.raw("</a:moveTo><a:lnTo>");
            try pt(b, seg[1]);
            try b.raw("</a:lnTo>");
        }
        try b.raw("</a:path>");
    }
    try b.raw("</a:pathLst></a:custGeom>");
}
