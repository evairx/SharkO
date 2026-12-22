const std = @import("std");
const model = @import("../model.zig");
const xml = @import("xml.zig");
const paint = @import("paint.zig");
const geom = @import("geom.zig");
const text = @import("text.zig");
const raster = @import("raster.zig");
const table = @import("table.zig");
const builder = @import("builder.zig");
const clip = @import("clip.zig");

const Builder = builder.Builder;
const Frame = builder.Frame;
const Err = xml.Err;

const side_order = [_]model.Side{ .top, .bottom, .left, .right };

pub fn emit(s: *Builder, el: *const model.Element) Err!void {
    const sl = clip.Slide.of(s.ctx.deck);
    const box = clip.Rect{ .x = el.x, .y = el.y, .w = el.w, .h = el.h };
    switch (clip.reach(box, el.rot, sl)) {
        .outside => return,
        .inside => {},
        .partial => switch (el.body) {
            .shape => |k| if (k != .line) return clippedShape(s, el, k, sl),
            else => {},
        },
    }
    switch (el.body) {
        .shape => |k| try shape(s, el, k),
        .text => |*t| try textBox(s, el, t),
        .image => |*im| try image(s, el, im),
        .svg => |*sv| try svg(s, el, sv),
        .table => |*t| try table.emit(s, el, t),
    }
}

fn geometry(b: *xml.Buf, el: *const model.Element, f: Frame) Err!void {
    switch (el.body) {
        .shape => |k| switch (k) {
            .rect => try geom.forRadii(b, f.w, f.h, el.radii),
            .ellipse => try geom.preset(b, "ellipse"),
            .line => try geom.preset(b, "line"),
            else => try geom.polygon(b, k, f.w, f.h),
        },
        else => try geom.forRadii(b, f.w, f.h, el.radii),
    }
}

fn outline(s: *Builder, el: *const model.Element) Err!void {
    const b = &s.nodes;
    if (el.borders.uniform()) |l| {
        if (l.visible()) return paint.line(b, l, s.ctx.scale, el.opacity);
    }
    try paint.noLine(b);
}

fn sideBorders(s: *Builder, el: *const model.Element, f: Frame) Err!void {
    if (el.borders.uniform() != null) return;
    const b = &s.nodes;
    const corners = el.radii.clamped(@floatCast(f.w), @floatCast(f.h));
    for (side_order) |side| {
        const l = el.borders.side(side);
        if (!l.visible()) continue;
        const id = s.nextId();
        try b.print("<p:sp><p:nvSpPr><p:cNvPr id=\"{d}\" name=\"Border {d}\"{s}/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr>", .{ id, id, s.eye() });
        try builder.xfrm(b, "a:xfrm", f);
        try geom.sideBorder(b, side, f.w, f.h, corners, l.width);
        try b.raw("<a:noFill/>");
        try paint.line(b, l, s.ctx.scale, el.opacity);
        try b.raw("</p:spPr></p:sp>");
    }
}

fn open(s: *Builder, kind: []const u8, tx_box: bool, el: *const model.Element, f: Frame) Err!u32 {
    const b = &s.nodes;
    const id = s.nextId();
    try b.print("<p:sp><p:nvSpPr><p:cNvPr id=\"{d}\" name=\"{s} {d}\"{s}/>", .{ id, kind, id, s.eye() });
    try b.raw(if (tx_box) "<p:cNvSpPr txBox=\"1\"/>" else "<p:cNvSpPr/>");
    try b.raw("<p:nvPr/></p:nvSpPr><p:spPr>");
    try builder.xfrm(b, "a:xfrm", f);
    try geometry(b, el, f);
    try paint.fill(b, el.fill, el.opacity);
    try outline(s, el);
    try paint.shadow(b, el.shadow, s.ctx.scale, el.opacity);
    try b.raw("</p:spPr>");
    return id;
}

fn clippedShape(s: *Builder, el: *const model.Element, kind: model.ShapeKind, sl: clip.Slide) Err!void {
    const f = s.frame(el.x, el.y, el.w, el.h, el.rot);
    const q = clip.localSlide(.{ .x = el.x, .y = el.y, .w = el.w, .h = el.h }, el.rot, sl);
    const shape_pts = clip.shapePoints(kind, f.w, f.h, el.radii);
    const visible = clip.clipPoly(shape_pts.slice(), q);
    if (visible.n < 3) return;
    const b = &s.nodes;
    const id = s.nextId();
    try b.print("<p:sp><p:nvSpPr><p:cNvPr id=\"{d}\" name=\"Shape {d}\"{s}/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr>", .{ id, id, s.eye() });
    try builder.xfrm(b, "a:xfrm", f);
    var stroke: ?model.Line = null;
    if (el.borders.uniform()) |l| {
        if (l.visible()) stroke = l;
    }
    try clip.geometry(b, f.w, f.h, visible.slice(), if (stroke != null) shape_pts.slice() else null, q);
    try paint.fill(b, el.fill, el.opacity);
    if (stroke) |l| try paint.line(b, l, s.ctx.scale, el.opacity) else try paint.noLine(b);
    try paint.shadow(b, el.shadow, s.ctx.scale, el.opacity);
    try b.raw("</p:spPr></p:sp>");
}

fn shape(s: *Builder, el: *const model.Element, kind: model.ShapeKind) Err!void {
    const f = s.frame(el.x, el.y, el.w, el.h, el.rot);
    if (kind == .line) return connector(s, el, f);
    _ = try open(s, "Shape", false, el, f);
    try s.nodes.raw("</p:sp>");
    try sideBorders(s, el, f);
}

fn connector(s: *Builder, el: *const model.Element, f: Frame) Err!void {
    var stroke: ?model.Line = null;
    if (el.borders.side(.top).visible()) {
        stroke = el.borders.side(.top);
    } else for (el.borders.sides) |l| {
        if (l.visible()) {
            stroke = l;
            break;
        }
    }
    if (stroke == null) {
        const color: ?u32 = switch (el.fill) {
            .solid => |c| c,
            .gradient => |g| if (g.count > 0) g.stops[0].color else null,
            .none => null,
        };
        if (color) |c| stroke = .{ .width = 2, .color = c };
    }
    const l = stroke orelse return;
    const b = &s.nodes;
    const id = s.nextId();
    var line_frame = f;
    line_frame.y = f.y + @divTrunc(f.cy, 2);
    line_frame.cy = 0;
    try b.print("<p:cxnSp><p:nvCxnSpPr><p:cNvPr id=\"{d}\" name=\"Line {d}\"{s}/><p:cNvCxnSpPr/><p:nvPr/></p:nvCxnSpPr><p:spPr>", .{ id, id, s.eye() });
    try builder.xfrm(b, "a:xfrm", line_frame);
    try geom.preset(b, "line");
    try paint.line(b, l, s.ctx.scale, el.opacity);
    try paint.shadow(b, el.shadow, s.ctx.scale, el.opacity);
    try b.raw("</p:spPr></p:cxnSp>");
}

fn textBox(s: *Builder, el: *const model.Element, t: *const model.Text) Err!void {
    var f = s.frame(el.x, el.y, el.w, el.h, el.rot);
    const plain = std.meta.activeTag(el.fill) == .none and !el.borders.any();
    if (plain) {
        const extra = s.ctx.emu(6);
        f.cx += extra;
        switch (t.@"align") {
            .center => f.x -= @divTrunc(extra, 2),
            .right => f.x -= extra,
            else => {},
        }
    }
    _ = try open(s, "Text", true, el, f);
    const b = &s.nodes;
    const env = s.env(el.opacity);
    const anchor = switch (t.anchor) {
        .top => "t",
        .middle => "ctr",
        .bottom => "b",
    };
    const inset = if (t.anchor == .top) text.topInset(t, env) else 0;
    try b.print("<p:txBody><a:bodyPr wrap=\"square\" lIns=\"0\" tIns=\"{d}\" rIns=\"0\" bIns=\"0\" anchor=\"{s}\"><a:noAutofit/></a:bodyPr><a:lstStyle/>", .{ inset, anchor });
    try text.paragraphs(b, t, env);
    try b.raw("</p:txBody></p:sp>");
    try sideBorders(s, el, f);
}

const Rect = clip.Rect;

fn unit(v: f32) f64 {
    return if (v == v) std.math.clamp(@as(f64, v), 0, 1) else 0.5;
}

fn image(s: *Builder, el: *const model.Element, im: *const model.Image) Err!void {
    const assets = s.ctx.assets orelse return;
    const bytes = assets.get(assets.ctx, im.asset.slice()) orelse return;
    const mi = (try s.ctx.media.add(bytes)) orelse return;
    var nw: f64 = im.natural_w;
    var nh: f64 = im.natural_h;
    if (!(nw > 0 and nh > 0)) {
        if (raster.imageSize(bytes)) |sz| {
            nw = @floatFromInt(sz[0]);
            nh = @floatFromInt(sz[1]);
        }
    }
    var rect: Rect = .{ .x = el.x, .y = el.y, .w = el.w, .h = el.h };
    var crop = [4]i64{ 0, 0, 0, 0 };
    if (nw > 0 and nh > 0 and el.w > 0 and el.h > 0) {
        const ia = nw / nh;
        const fa = @as(f64, el.w) / el.h;
        switch (im.fit) {
            .stretch => {},
            .cover => if (ia > fa) {
                const total = 1 - fa / ia;
                crop[0] = xml.round(total * unit(im.focus_x) * 100000);
                crop[2] = xml.round(total * 100000) - crop[0];
            } else {
                const total = 1 - ia / fa;
                crop[1] = xml.round(total * unit(im.focus_y) * 100000);
                crop[3] = xml.round(total * 100000) - crop[1];
            },
            .contain => if (ia > fa) {
                const nh2: f32 = @floatCast(@as(f64, el.w) / ia);
                rect.y += (el.h - nh2) / 2;
                rect.h = nh2;
            } else {
                const nw2: f32 = @floatCast(@as(f64, el.h) * ia);
                rect.x += (el.w - nw2) / 2;
                rect.w = nw2;
            },
        }
    }
    try picture(s, el, mi, rect, crop);
}

fn clampPx(v: f32) u32 {
    if (!(v == v)) return 1;
    return @intFromFloat(std.math.clamp(@round(v * 2), 1, 4096));
}

fn svg(s: *Builder, el: *const model.Element, sv: *const model.Svg) Err!void {
    if (sv.source.items.len == 0 or !(el.w > 0 and el.h > 0)) return;
    const png = raster.svgToPngStroke(s.ctx.a, sv.source.items, sv.color, sv.stroke_width, clampPx(el.w), clampPx(el.h)) catch return;
    const mi = (try s.ctx.media.add(png)) orelse return;
    try picture(s, el, mi, .{ .x = el.x, .y = el.y, .w = el.w, .h = el.h }, .{ 0, 0, 0, 0 });
}

fn picture(s: *Builder, el: *const model.Element, media_index: u32, full: Rect, full_crop: [4]i64) Err!void {
    const b = &s.nodes;
    const sl = clip.Slide.of(s.ctx.deck);
    var rect = full;
    var crop = full_crop;
    const cut = clip.reach(rect, el.rot, sl) == .partial;
    var visible: clip.Poly = .{};
    var q: [4]clip.Pt = undefined;
    if (cut) {
        if (@abs(el.rot) < 0.01 or !(el.rot == el.rot)) {
            if (!clip.cropToSlide(&rect, &crop, sl)) return;
        } else {
            q = clip.localSlide(rect, el.rot, sl);
            const pts = clip.shapePoints(.rect, rect.w, rect.h, el.radii);
            visible = clip.clipPoly(pts.slice(), q);
            if (visible.n < 3) return;
        }
    } else if (clip.reach(rect, el.rot, sl) == .outside) return;
    const f = s.frame(rect.x, rect.y, rect.w, rect.h, el.rot);
    const rid = try s.rels.image(media_index);
    const id = s.nextId();
    try b.print("<p:pic><p:nvPicPr><p:cNvPr id=\"{d}\" name=\"Image {d}\"{s}/><p:cNvPicPr><a:picLocks noChangeAspect=\"1\"/></p:cNvPicPr><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed=\"{s}\">", .{ id, id, s.eye(), rid });
    if (el.opacity < 0.99) {
        const amt = xml.round(@as(f64, @max(el.opacity, 0)) * 100000);
        try b.print("<a:alphaModFix amt=\"{d}\"/>", .{amt});
    }
    try b.raw("</a:blip>");
    if (crop[0] != 0 or crop[1] != 0 or crop[2] != 0 or crop[3] != 0) {
        try b.print("<a:srcRect l=\"{d}\" t=\"{d}\" r=\"{d}\" b=\"{d}\"/>", .{ crop[0], crop[1], crop[2], crop[3] });
    }
    try b.raw("<a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr>");
    try builder.xfrm(b, "a:xfrm", f);
    if (visible.n >= 3) {
        try clip.geometry(b, f.w, f.h, visible.slice(), null, q);
    } else if (cut) {
        try geom.preset(b, "rect");
    } else {
        try geom.forRadii(b, f.w, f.h, el.radii);
    }
    if (!cut) {
        if (el.borders.uniform()) |l| {
            if (l.visible()) try paint.line(b, l, s.ctx.scale, el.opacity);
        }
    }
    try paint.shadow(b, el.shadow, s.ctx.scale, el.opacity);
    try b.raw("</p:spPr></p:pic>");
    if (!cut) try sideBorders(s, el, f);
}
