const std = @import("std");
const motor = @import("motor");
const ops = motor.deck.ops;
const model = motor.deck.model;
const state = @import("../state.zig");
const geom = @import("../input/geom.zig");
const pick = @import("../input/pick.zig");
const types = @import("../input/types.zig");
const draw = @import("draw.zig");

const Frame = draw.Frame;
const SlidesState = state.SlidesState;

fn outline(f: *const Frame, r: geom.Rect, bw: f32, col: u32) void {
    const c = r.center();
    draw.turned(f, f.px(c[0]), f.py(c[1]), r.w / 2 * f.zoom, r.h / 2 * f.zoom, r.rot, 0, bw, .{}, draw.color(col, 1));
}

pub fn hover(f: *const Frame, id: u32) void {
    const sl = f.s.slide() orelse return;
    const e = sl.find(id) orelse return;
    outline(f, pick.rectOf(e), 1.5 * f.k, draw.select);
}

pub fn outlines(f: *const Frame) void {
    const s = f.s;
    const sl = s.slide() orelse return;
    const multi = s.sel.items.len > 1;
    for (s.sel.items) |id| {
        const e = sl.find(id) orelse continue;
        outline(f, pick.rectOf(e), (if (multi) @as(f32, 1.0) else @as(f32, 1.5)) * f.k, draw.select);
    }
}

fn handleBox(f: *const Frame, sp: geom.Vec, deg: f32) void {
    const hs = 4.5 * f.k;
    draw.turned(f, f.px(sp[0]), f.py(sp[1]), hs, hs, deg, 2 * f.k, 1.5 * f.k, draw.color(draw.white, 1), draw.color(draw.select, 1));
}

pub fn handles(f: *const Frame, t: pick.Target) void {
    const r = t.rect;
    if (t.group) outline(f, r, 1.5 * f.k, draw.select);
    if (t.locked) return;
    for (geom.handles) |h| {
        if (t.group and !geom.isCorner(h)) continue;
        handleBox(f, geom.handlePoint(r, h), r.rot);
    }
    if (t.group) return;
    const top = geom.handlePoint(r, .n);
    const kp = pick.knobPoint(r, f.zoom / f.k);
    draw.line(f, f.px(top[0]), f.py(top[1]), f.px(kp[0]), f.py(kp[1]), 0.6 * f.k, draw.color(draw.select, 1));
    const kr = 5 * f.k;
    draw.turned(f, f.px(kp[0]), f.py(kp[1]), kr, kr, 0, kr, 1.5 * f.k, draw.color(draw.white, 1), draw.color(draw.select, 1));
}

pub fn marquee(f: *const Frame, b: ops.Box) void {
    const x0 = f.px(b.x0);
    const y0 = f.py(b.y0);
    draw.box(f, x0, y0, (b.x1 - b.x0) * f.zoom, (b.y1 - b.y0) * f.zoom, 0, f.k, draw.color(0x1F2563EB, 1), draw.color(draw.select, 1));
}

pub fn guides(f: *const Frame, list: []const types.Guide) void {
    const th = @max(1, @round(f.k));
    const col = draw.color(draw.guide, 1);
    for (list) |g| {
        if (g.vertical) {
            draw.fillRect(f, @round(f.px(g.pos)) - th / 2, f.py(g.from), th, (g.to - g.from) * f.zoom, col);
        } else {
            draw.fillRect(f, f.px(g.from), @round(f.py(g.pos)) - th / 2, (g.to - g.from) * f.zoom, th, col);
        }
    }
}

pub fn badge(f: *const Frame, d: *const types.Drag, t: pick.Target) void {
    var buf: [40]u8 = undefined;
    const msg = switch (d.badge) {
        .none => return,
        .size => std.fmt.bufPrint(&buf, "{d} \u{00D7} {d}", .{ @as(i32, @intFromFloat(@round(d.badge_a))), @as(i32, @intFromFloat(@round(d.badge_b))) }) catch return,
        .angle => std.fmt.bufPrint(&buf, "{d}\u{00B0}", .{@as(i32, @intFromFloat(@round(d.badge_a)))}) catch return,
    };
    const b = geom.aabb(t.rect);
    draw.pill(f, msg, f.px((b.x0 + b.x1) / 2), f.py(b.y1) + 12 * f.k);
}
