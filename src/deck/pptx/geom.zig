const std = @import("std");
const model = @import("../model.zig");
const xml = @import("xml.zig");

const Buf = xml.Buf;
const Err = xml.Err;

const kappa: f64 = 0.5522847498;
const unit: f64 = 100;

const Map = struct {
    side: model.Side,
    w: f64,
    h: f64,

    fn point(self: Map, b: *Buf, u: f64, v: f64) Err!void {
        const xy: [2]f64 = switch (self.side) {
            .top => .{ u, v },
            .bottom => .{ u, self.h - v },
            .left => .{ v, u },
            .right => .{ self.w - v, u },
        };
        try b.print("<a:pt x=\"{d}\" y=\"{d}\"/>", .{ xml.round(xy[0] * unit), xml.round(xy[1] * unit) });
    }

    fn move(self: Map, b: *Buf, u: f64, v: f64) Err!void {
        try b.raw("<a:moveTo>");
        try self.point(b, u, v);
        try b.raw("</a:moveTo>");
    }

    fn line(self: Map, b: *Buf, u: f64, v: f64) Err!void {
        try b.raw("<a:lnTo>");
        try self.point(b, u, v);
        try b.raw("</a:lnTo>");
    }

    fn cubic(self: Map, b: *Buf, ua: f64, va: f64, ub: f64, vb: f64, uc: f64, vc: f64) Err!void {
        try b.raw("<a:cubicBezTo>");
        try self.point(b, ua, va);
        try self.point(b, ub, vb);
        try self.point(b, uc, vc);
        try b.raw("</a:cubicBezTo>");
    }
};

pub fn preset(b: *Buf, name: []const u8) Err!void {
    try b.print("<a:prstGeom prst=\"{s}\"><a:avLst/></a:prstGeom>", .{name});
}

fn open(b: *Buf, w: f64, h: f64, attrs: []const u8) Err!void {
    const pw = @max(xml.round(w * unit), 1);
    const ph = @max(xml.round(h * unit), 1);
    try b.print("<a:custGeom><a:avLst/><a:gdLst/><a:ahLst/><a:cxnLst/><a:rect l=\"l\" t=\"t\" r=\"r\" b=\"b\"/><a:pathLst><a:path w=\"{d}\" h=\"{d}\"{s}>", .{ pw, ph, attrs });
}

fn close(b: *Buf) Err!void {
    try b.raw("</a:path></a:pathLst></a:custGeom>");
}

pub fn forRadii(b: *Buf, w: f64, h: f64, r: model.Radii) Err!void {
    const c = r.clamped(@floatCast(w), @floatCast(h));
    const tl: f64 = c.tl;
    const tr: f64 = c.tr;
    const br: f64 = c.br;
    const bl: f64 = c.bl;
    const equal = @abs(tl - tr) < 0.25 and @abs(tl - br) < 0.25 and @abs(tl - bl) < 0.25;
    if (equal) {
        if (tl <= 1.5) return preset(b, "rect");
        const min_side = @max(@min(w, h), 1);
        const adj = @min(xml.round(tl / min_side * 100000), 50000);
        try b.print("<a:prstGeom prst=\"roundRect\"><a:avLst><a:gd name=\"adj\" fmla=\"val {d}\"/></a:avLst></a:prstGeom>", .{adj});
        return;
    }
    const m = Map{ .side = .top, .w = w, .h = h };
    const k = 1 - kappa;
    try open(b, w, h, "");
    try m.move(b, tl, 0);
    try m.line(b, w - tr, 0);
    if (tr > 0.2) try m.cubic(b, w - tr * k, 0, w, tr * k, w, tr);
    try m.line(b, w, h - br);
    if (br > 0.2) try m.cubic(b, w, h - br * k, w - br * k, h, w - br, h);
    try m.line(b, bl, h);
    if (bl > 0.2) try m.cubic(b, bl * k, h, 0, h - bl * k, 0, h - bl);
    try m.line(b, 0, tl);
    if (tl > 0.2) try m.cubic(b, 0, tl * k, tl * k, 0, tl, 0);
    try b.raw("<a:close/>");
    try close(b);
}

pub fn polygon(b: *Buf, kind: model.ShapeKind, w: f64, h: f64) Err!void {
    var buf: [24][2]f32 = undefined;
    const pts = model.outline(kind, &buf);
    const m = Map{ .side = .top, .w = w, .h = h };
    try open(b, w, h, "");
    for (pts, 0..) |p, i| {
        const x = @as(f64, p[0]) * w;
        const y = @as(f64, p[1]) * h;
        if (i == 0) try m.move(b, x, y) else try m.line(b, x, y);
    }
    try b.raw("<a:close/>");
    try close(b);
}

pub fn sideBorder(b: *Buf, side: model.Side, w: f64, h: f64, c: model.Radii, width: f64) Err!void {
    var len: f64 = w;
    var depth: f64 = h;
    var r1: f64 = 0;
    var r2: f64 = 0;
    switch (side) {
        .top => {
            r1 = c.tl;
            r2 = c.tr;
        },
        .bottom => {
            r1 = c.bl;
            r2 = c.br;
        },
        .left => {
            len = h;
            depth = w;
            r1 = c.tl;
            r2 = c.bl;
        },
        .right => {
            len = h;
            depth = w;
            r1 = c.tr;
            r2 = c.br;
        },
    }
    const m = Map{ .side = side, .w = w, .h = h };
    const t = @min(@max(0.2, width), depth);
    const half = t / 2;
    const mr1 = @max(0, r1 - half);
    const mr2 = @max(0, r2 - half);
    try open(b, w, h, " fill=\"none\"");
    if (r1 > half + 0.3) {
        try m.move(b, half, r1);
        try m.cubic(b, half, r1 - mr1 * kappa, r1 - mr1 * kappa, half, r1, half);
    } else {
        try m.move(b, 0, half);
    }
    const end = if (r2 > half + 0.3) len - r2 else len;
    try m.line(b, end, half);
    if (r2 > half + 0.3) {
        try m.cubic(b, len - r2 + mr2 * kappa, half, len - half, r2 - mr2 * kappa, len - half, r2);
    }
    try close(b);
}
