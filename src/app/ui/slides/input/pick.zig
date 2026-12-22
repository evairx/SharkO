const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const ops = motor.deck.ops;
const state = @import("../state.zig");
const geom = @import("geom.zig");

const SlidesState = state.SlidesState;

pub const corner_size: f32 = 10;
pub const edge_long: f32 = 18;
pub const edge_short: f32 = 7;
pub const zone_size: f32 = 38;
pub const zone_out: f32 = 28;
const slop: f32 = 3;

pub const Pick = union(enum) {
    none,
    resize: geom.Handle,
    group: geom.Handle,
    rotate: geom.Handle,
};

pub const Target = struct {
    rect: geom.Rect,
    group: bool,
    locked: bool,
};

pub fn target(s: *SlidesState) ?Target {
    if (s.editing != null) return null;
    const sl = s.slide() orelse return null;
    const ids = s.selected();
    if (ids.len == 0) return null;
    if (ids.len == 1) {
        const e = sl.find(ids[0]) orelse return null;
        return .{ .rect = rectOf(e), .group = false, .locked = e.locked or e.hidden };
    }
    const b = ops.bounds(sl, ids) orelse return null;
    var any_free = false;
    for (ids) |id| {
        const e = sl.find(id) orelse continue;
        if (!e.locked and !e.hidden) any_free = true;
    }
    return .{ .rect = geom.boxRect(b), .group = true, .locked = !any_free };
}

pub fn rectOf(e: *const model.Element) geom.Rect {
    return .{ .x = e.x, .y = e.y, .w = e.w, .h = e.h, .rot = e.rot };
}

pub fn handleSize(h: geom.Handle) [2]f32 {
    return switch (h) {
        .n, .s => .{ edge_long, edge_short },
        .e, .w => .{ edge_short, edge_long },
        else => .{ corner_size, corner_size },
    };
}

pub fn onSlide(p: geom.Vec, cw: f32, ch: f32) bool {
    const tol: f32 = 0.5;
    return p[0] >= -tol and p[1] >= -tol and p[0] <= cw + tol and p[1] <= ch + tol;
}

fn shown(s: *SlidesState, r: geom.Rect, h: geom.Handle) bool {
    return onSlide(geom.handlePoint(r, h), s.doc.canvas_w, s.doc.canvas_h);
}

pub fn at(s: *SlidesState, lx: f32, ly: f32) Pick {
    const t = target(s) orelse return .none;
    if (t.locked) return .none;
    const v = &s.view;
    const r = t.rect;
    const zoom = v.zoom;
    const c = r.center();
    const cl = v.toLocal(c[0], c[1]);
    const local = geom.rotate(.{ lx, ly }, cl, -r.rot);
    const px = local[0] - cl[0];
    const py = local[1] - cl[1];
    const hw = r.w / 2 * zoom;
    const hh = r.h / 2 * zoom;
    for (geom.handles) |h| {
        if (t.group and !geom.isCorner(h)) continue;
        if (!shown(s, r, h)) continue;
        const d = geom.dir(h);
        const sz = handleSize(h);
        if (@abs(px - d[0] * hw) <= sz[0] / 2 + slop and @abs(py - d[1] * hh) <= sz[1] / 2 + slop) {
            return if (t.group) .{ .group = h } else .{ .resize = h };
        }
    }
    if (t.group) return .none;
    const inner = zone_size - zone_out;
    for ([_]geom.Handle{ .nw, .ne, .se, .sw }) |h| {
        if (!shown(s, r, h)) continue;
        const d = geom.dir(h);
        const ox = px * d[0] - hw;
        const oy = py * d[1] - hh;
        if (ox >= -inner and ox <= zone_out and oy >= -inner and oy <= zone_out) return .{ .rotate = h };
    }
    return .none;
}

test "corner zones rotate and handles resize" {
    try std.testing.expectEqual(@as(f32, 18), handleSize(.n)[0]);
    try std.testing.expectEqual(@as(f32, 10), handleSize(.se)[1]);
}

test "handles outside the slide are not picked" {
    try std.testing.expect(onSlide(.{ 0, 0 }, 960, 540));
    try std.testing.expect(onSlide(.{ 960, 540 }, 960, 540));
    try std.testing.expect(!onSlide(.{ 980, 300 }, 960, 540));
    try std.testing.expect(!onSlide(.{ 300, -12 }, 960, 540));
    const r = geom.Rect{ .x = 900, .y = 100, .w = 120, .h = 60 };
    try std.testing.expect(onSlide(geom.handlePoint(r, .w), 960, 540));
    try std.testing.expect(!onSlide(geom.handlePoint(r, .e), 960, 540));
}
