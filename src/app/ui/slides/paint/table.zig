const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const ops = motor.deck.ops;
const prim = @import("prim.zig");
const text = @import("text.zig");
const rtext = @import("rtext.zig");
const text_layout = @import("../text_layout.zig");
const paint_mod = @import("../paint.zig");

const Frame = paint_mod.Frame;

fn turn(e: *const model.Element, x: f32, y: f32) [2]f32 {
    if (e.rot == 0) return .{ x, y };
    const ang = e.rot * std.math.rad_per_deg;
    const cx = e.x + e.w / 2;
    const cy = e.y + e.h / 2;
    const dx = x - cx;
    const dy = y - cy;
    return .{ cx + dx * @cos(ang) - dy * @sin(ang), cy + dx * @sin(ang) + dy * @cos(ang) };
}

pub fn shift(anchor: model.Anchor, room: f32, used: f32) f32 {
    return switch (anchor) {
        .top => 0,
        .middle => @max((room - used) / 2, 0),
        .bottom => @max(room - used, 0),
    };
}

pub fn paint(f: *const Frame, sl: *const model.Slide, e: *const model.Element, t: *const model.Table, alpha: f32) void {
    if (t.rows == 0 or t.cols == 0 or t.cells.items.len < @as(usize, t.rows) * t.cols) return;
    const z = f.zoom;
    var r: usize = 0;
    while (r < t.rows) : (r += 1) {
        var c: usize = 0;
        while (c < t.cols) : (c += 1) {
            const ce = t.cellConst(r, c);
            if (ce.merged or (ce.fill >> 24) == 0) continue;
            const b = ops.tableCellBox(e, r, c);
            const m = turn(e, (b.x0 + b.x1) / 2, (b.y0 + b.y1) / 2);
            prim.box(f, f.px(m[0]), f.py(m[1]), b.w() * z / 2, b.h() * z / 2, e.rot, .{ 0, 0, 0, 0 }, 0, prim.color(ce.fill, alpha), .{});
        }
    }
    if (t.grid.visible()) {
        const bw = @max(t.grid.width * z, 0.75);
        const col = prim.color(t.grid.color, alpha);
        r = 0;
        while (r < t.rows) : (r += 1) {
            var c: usize = 0;
            while (c < t.cols) : (c += 1) {
                if (t.cellConst(r, c).merged) continue;
                const b = ops.tableCellBox(e, r, c);
                const m = turn(e, (b.x0 + b.x1) / 2, (b.y0 + b.y1) / 2);
                prim.box(f, f.px(m[0]), f.py(m[1]), b.w() * z / 2 + bw / 2, b.h() * z / 2 + bw / 2, e.rot, .{ 0, 0, 0, 0 }, bw, .{}, col);
            }
        }
    }
    r = 0;
    while (r < t.rows) : (r += 1) {
        var c: usize = 0;
        while (c < t.cols) : (c += 1) {
            const ce = t.cellConst(r, c);
            if (ce.merged) continue;
            if (ce.text.text.items.len == 0 and ce.text.list == .none) continue;
            const l = text_layout.forElement(f.s, sl, e, .{ .r = r, .c = c }) orelse continue;
            const b = ops.tableCellBox(e, r, c);
            const ix = b.x0 + ce.pad;
            const iy = b.y0 + ce.pad;
            const iw = @max(b.w() - 2 * ce.pad, 1);
            const ih = @max(b.h() - 2 * ce.pad, 1);
            const sh = shift(ce.valign, ih, l.height);
            if (e.rot == 0) {
                text.paint(f, &ce.text, l, ix, iy + sh, alpha);
                continue;
            }
            const m = turn(e, ix + iw / 2, iy + ih / 2);
            const fake = model.Element{ .x = m[0] - iw / 2, .y = m[1] - ih / 2, .w = iw, .h = ih, .rot = e.rot };
            rtext.paint(f, &fake, &ce.text, l, sh, alpha);
        }
    }
}
