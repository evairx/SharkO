const std = @import("std");
const motor = @import("motor");
const ops = motor.deck.ops;
const state = @import("../state.zig");
const geom = @import("../input/geom.zig");
const pick = @import("../input/pick.zig");
const types = @import("../input/types.zig");
const theme = @import("../toolbar/theme.zig");
const draw = @import("draw.zig");

const Frame = draw.Frame;
const SlidesState = state.SlidesState;

fn outline(f: *const Frame, r: geom.Rect, bw: f32, col: u32) void {
    const c = r.center();
    draw.turned(f, f.px(c[0]), f.py(c[1]), r.w / 2 * f.zoom, r.h / 2 * f.zoom, r.rot, 0, bw, .{}, draw.color(col, 1));
}

fn dashed(f: *const Frame, r: geom.Rect, bw: f32, col: u32) void {
    const corners = [_]geom.Handle{ .nw, .ne, .se, .sw };
    const dash = 4.5 * f.k;
    const space = 3 * f.k;
    const cc = draw.color(col, 1);
    for (corners, 0..) |h, i| {
        const a = geom.handlePoint(r, h);
        const b = geom.handlePoint(r, corners[(i + 1) % 4]);
        const ax = f.px(a[0]);
        const ay = f.py(a[1]);
        const dx = f.px(b[0]) - ax;
        const dy = f.py(b[1]) - ay;
        const len = @sqrt(dx * dx + dy * dy);
        if (len < 0.5) continue;
        const ux = dx / len;
        const uy = dy / len;
        var t: f32 = 0;
        while (t < len) : (t += dash + space) {
            const e = @min(t + dash, len);
            draw.line(f, ax + ux * t, ay + uy * t, ax + ux * e, ay + uy * e, bw / 2, cc);
        }
    }
}

pub fn hover(f: *const Frame, id: u32) void {
    const sl = f.s.slide() orelse return;
    const e = sl.find(id) orelse return;
    dashed(f, pick.rectOf(e), 1.5 * f.k, theme.withAlpha(theme.select, 0.7));
}

pub fn outlines(f: *const Frame) void {
    const s = f.s;
    if (s.sel.items.len < 2) return;
    const sl = s.slide() orelse return;
    for (s.sel.items) |id| {
        const e = sl.find(id) orelse continue;
        outline(f, pick.rectOf(e), f.k, theme.withAlpha(theme.select, 0.65));
    }
}

fn handleBox(f: *const Frame, sp: geom.Vec, deg: f32, h: geom.Handle) void {
    const sz = pick.handleSize(h);
    const radius: f32 = if (geom.isCorner(h)) 2 else 4;
    draw.turned(f, f.px(sp[0]), f.py(sp[1]), sz[0] / 2 * f.k, sz[1] / 2 * f.k, deg, radius * f.k, 2 * f.k, draw.color(theme.fg, 1), draw.color(theme.select, 1));
}

pub fn handles(f: *const Frame, t: pick.Target) void {
    const r = t.rect;
    outline(f, r, 2 * f.k, theme.select);
    if (t.locked) return;
    for (geom.handles) |h| {
        if (t.group and !geom.isCorner(h)) continue;
        handleBox(f, geom.handlePoint(r, h), r.rot, h);
    }
}

/// The box of the text being edited stays drawn (no handles: the element
/// does not move or resize while its text is edited).
pub fn editing(f: *const Frame) void {
    const ed = f.s.editing orelse return;
    const sl = f.s.slide() orelse return;
    const e = sl.find(ed.id) orelse return;
    outline(f, pick.rectOf(e), 2 * f.k, theme.select);
}

pub fn marquee(f: *const Frame, b: ops.Box) void {
    if (b.x1 - b.x0 < 0.5 and b.y1 - b.y0 < 0.5) return;
    const x0 = f.px(b.x0);
    const y0 = f.py(b.y0);
    draw.box(f, x0, y0, (b.x1 - b.x0) * f.zoom, (b.y1 - b.y0) * f.zoom, 0, 1.5 * f.k, draw.color(theme.withAlpha(theme.select, 0.14), 1), draw.color(theme.select, 1));
}

pub fn guides(f: *const Frame, list: []const types.Guide) void {
    const th = 1.5 * f.k;
    const col = draw.color(theme.snap, 1);
    for (list) |g| {
        if (g.vertical) {
            draw.fillRect(f, f.px(g.pos) - th / 2, f.py(g.from), th, (g.to - g.from) * f.zoom, col);
        } else {
            draw.fillRect(f, f.px(g.from), f.py(g.pos) - th / 2, (g.to - g.from) * f.zoom, th, col);
        }
    }
}

pub fn badge(f: *const Frame, d: *const types.Drag, t: pick.Target) void {
    var buf: [40]u8 = undefined;
    const msg = switch (d.badge) {
        .none => return,
        .size => std.fmt.bufPrint(&buf, "{d} \u{00D7} {d} px", .{ @as(i32, @intFromFloat(@round(d.badge_a))), @as(i32, @intFromFloat(@round(d.badge_b))) }) catch return,
        .angle => std.fmt.bufPrint(&buf, "{d}\u{00B0}", .{@as(i32, @intFromFloat(@round(d.badge_a)))}) catch return,
    };
    const b = geom.aabb(t.rect);
    const above = b.y1 + 42 / (f.zoom / f.k) > f.s.doc.canvas_h;
    const top = if (above) @max(f.py(b.y0) - 32 * f.k, f.py(0) + 4 * f.k) else f.py(b.y1) + 12 * f.k;
    draw.pill(f, msg, f.px((b.x0 + b.x1) / 2), top);
}
