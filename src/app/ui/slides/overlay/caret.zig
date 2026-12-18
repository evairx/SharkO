const std = @import("std");
const motor = @import("motor");
const w = motor.win32;
const model = motor.deck.model;
const ops = motor.deck.ops;
const geom = @import("../input/geom.zig");
const place = @import("../text_edit/place.zig");
const text_layout = @import("../text_layout.zig");
const draw = @import("draw.zig");
const theme = @import("../toolbar/theme.zig");

const Frame = draw.Frame;

pub const blink_ns: i64 = 530 * std.time.ns_per_ms;
const selection_color: u32 = 0x592B9AE0;

fn rectIn(f: *const Frame, e: *const model.Element, x0: f32, y0: f32, x1: f32, y1: f32, fill: u32) void {
    const c = e.center();
    const mid = geom.rotate(.{ (x0 + x1) / 2, (y0 + y1) / 2 }, c, e.rot);
    draw.turned(f, f.px(mid[0]), f.py(mid[1]), (x1 - x0) / 2 * f.zoom, (y1 - y0) / 2 * f.zoom, e.rot, 0, 0, draw.color(fill, 1), .{});
}

pub fn cellFrame(f: *const Frame, e: *const model.Element, b: ops.Box) void {
    const c = e.center();
    const mid = geom.rotate(.{ (b.x0 + b.x1) / 2, (b.y0 + b.y1) / 2 }, c, e.rot);
    draw.turned(f, f.px(mid[0]), f.py(mid[1]), b.w() / 2 * f.zoom, b.h() / 2 * f.zoom, e.rot, 0, 2 * f.k, .{}, draw.color(theme.amber, 1));
}

pub fn paint(f: *const Frame) void {
    const s = f.s;
    const ed = s.editing orelse return;
    const sl = s.slide() orelse return;
    const e = sl.find(ed.id) orelse return;
    const t = s.editingText() orelse return;
    const sp = place.spot(s, e, ed.cell) orelse return;
    if (e.body == .table) cellFrame(f, e, sp.box);
    const l = sp.layout;
    const r = ed.range();
    if (r[0] != r[1]) {
        for (l.lines.items) |ln| {
            const lo = @max(r[0], ln.start);
            const hi = @min(r[1], ln.end);
            const blank = ln.start == ln.end and r[0] <= ln.start and r[1] > ln.start;
            if (lo >= hi and !blank) continue;
            const xa = text_layout.caret(l, lo).x;
            var xb = text_layout.caret(l, hi).x;
            if (r[1] > ln.end) xb += 4;
            if (xb <= xa) continue;
            rectIn(f, e, sp.ox + xa, sp.oy + ln.y, sp.ox + xb, sp.oy + ln.y + ln.h, selection_color);
        }
    }
    const on = @mod(@divTrunc(w.clockNow(), blink_ns), 2) == 0;
    if (!on or r[0] != r[1]) return;
    const c = text_layout.caret(l, ed.caret);
    const st = ed.pending orelse ops.styleAt(t, ed.caret);
    const half = 0.75 / f.zoom * f.k;
    rectIn(f, e, sp.ox + c.x - half, sp.oy + c.y, sp.ox + c.x + half, sp.oy + c.y + c.h, st.color | 0xFF000000);
}
