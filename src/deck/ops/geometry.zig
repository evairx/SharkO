const std = @import("std");
const model = @import("../model.zig");
const types = @import("types.zig");

const A = std.mem.Allocator;
const Element = model.Element;
const Slide = model.Slide;
const Box = types.Box;
const Ids = types.Ids;
const IdList = types.IdList;

pub fn elementBox(e: *const Element) Box {
    return .{ .x0 = e.x, .y0 = e.y, .x1 = e.x + e.w, .y1 = e.y + e.h };
}

pub fn rotatedBox(e: *const Element) Box {
    if (e.rot == 0) return elementBox(e);
    const r = e.rot * std.math.pi / 180.0;
    const cs = @cos(r);
    const sn = @sin(r);
    const hx = e.w / 2;
    const hy = e.h / 2;
    const ex = @abs(hx * cs) + @abs(hy * sn);
    const ey = @abs(hx * sn) + @abs(hy * cs);
    const c = e.center();
    return .{ .x0 = c[0] - ex, .y0 = c[1] - ey, .x1 = c[0] + ex, .y1 = c[1] + ey };
}

pub fn unrotate(e: *const Element, x: f32, y: f32) [2]f32 {
    if (e.rot == 0) return .{ x, y };
    const r = e.rot * std.math.pi / 180.0;
    const cs = @cos(r);
    const sn = @sin(r);
    const c = e.center();
    const dx = x - c[0];
    const dy = y - c[1];
    return .{ c[0] + dx * cs + dy * sn, c[1] - dx * sn + dy * cs };
}

pub fn bounds(slide: *const Slide, ids: Ids) ?Box {
    var out: ?Box = null;
    for (slide.elements.items) |*e| {
        if (!types.inIds(ids, e.id)) continue;
        const b = rotatedBox(e);
        out = if (out) |o| o.join(b) else b;
    }
    return out;
}

fn maxBorder(e: *const Element) f32 {
    var m: f32 = 0;
    for (e.borders.sides) |l| m = @max(m, l.width);
    return m;
}

pub fn contains(e: *const Element, x: f32, y: f32) bool {
    const p = unrotate(e, x, y);
    switch (e.body) {
        .shape => |k| {
            if (k == .line) {
                const c = e.center();
                const tol = @max(6, maxBorder(e));
                return p[0] >= e.x and p[0] <= e.x + e.w and @abs(p[1] - c[1]) <= tol;
            }
            if (k == .ellipse) {
                if (e.w <= 0 or e.h <= 0) return false;
                const c = e.center();
                const nx = (p[0] - c[0]) / (e.w / 2);
                const ny = (p[1] - c[1]) / (e.h / 2);
                return nx * nx + ny * ny <= 1;
            }
        },
        else => {},
    }
    return p[0] >= e.x and p[0] <= e.x + e.w and p[1] >= e.y and p[1] <= e.y + e.h;
}

pub fn hitTest(slide: *const Slide, x: f32, y: f32) ?u32 {
    var i = slide.elements.items.len;
    while (i > 0) {
        i -= 1;
        const e = &slide.elements.items[i];
        if (!e.hidden and contains(e, x, y)) return e.id;
    }
    return null;
}

pub fn idsInBox(a: A, slide: *const Slide, box: Box, out: *IdList) !void {
    for (slide.elements.items) |*e| {
        if (!e.hidden and rotatedBox(e).overlaps(box)) try out.append(a, e.id);
    }
}
