const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const ops = motor.deck.ops;
const state = @import("../state.zig");
const geom = @import("geom.zig");

const SlidesState = state.SlidesState;

pub const handle_radius: f32 = 7;
pub const knob_gap: f32 = 26;
pub const knob_radius: f32 = 8;
pub const rotate_zone: f32 = 24;

pub const Pick = union(enum) {
    none,
    resize: geom.Handle,
    group: geom.Handle,
    rotate,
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
        return .{ .rect = rectOf(e), .group = false, .locked = e.locked };
    }
    const b = ops.bounds(sl, ids) orelse return null;
    var any_free = false;
    for (ids) |id| {
        const e = sl.find(id) orelse continue;
        if (!e.locked) any_free = true;
    }
    return .{ .rect = geom.boxRect(b), .group = true, .locked = !any_free };
}

pub fn rectOf(e: *const model.Element) geom.Rect {
    return .{ .x = e.x, .y = e.y, .w = e.w, .h = e.h, .rot = e.rot };
}

pub fn knobPoint(r: geom.Rect, zoom: f32) geom.Vec {
    const c = r.center();
    return geom.rotate(.{ c[0], r.y - knob_gap / zoom }, c, r.rot);
}

pub fn at(s: *SlidesState, lx: f32, ly: f32) Pick {
    const t = target(s) orelse return .none;
    if (t.locked) return .none;
    const v = &s.view;
    const r = t.rect;
    const zoom = v.zoom;
    const rad2 = handle_radius * handle_radius;
    for (geom.handles) |h| {
        if (t.group and !geom.isCorner(h)) continue;
        const sp = geom.handlePoint(r, h);
        const lp = v.toLocal(sp[0], sp[1]);
        const dx = lp[0] - lx;
        const dy = lp[1] - ly;
        if (dx * dx + dy * dy <= rad2) return if (t.group) .{ .group = h } else .{ .resize = h };
    }
    if (t.group) return .none;
    const kp = v.toLocal(knobPoint(r, zoom)[0], knobPoint(r, zoom)[1]);
    const kx = kp[0] - lx;
    const ky = kp[1] - ly;
    if (kx * kx + ky * ky <= knob_radius * knob_radius) return .rotate;
    const c = r.center();
    const cl = v.toLocal(c[0], c[1]);
    const local = geom.rotate(.{ lx, ly }, cl, -r.rot);
    const hw = r.w / 2 * zoom;
    const hh = r.h / 2 * zoom;
    for ([_]geom.Handle{ .nw, .ne, .se, .sw }) |h| {
        const d = geom.dir(h);
        const ox = (local[0] - cl[0]) * d[0] - hw;
        const oy = (local[1] - cl[1]) * d[1] - hh;
        if (ox > -2 and oy > -2 and ox * ox + oy * oy <= rotate_zone * rotate_zone) return .rotate;
    }
    return .none;
}
