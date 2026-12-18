const std = @import("std");
const motor = @import("motor");
const ops = motor.deck.ops;
const gpu = motor.renderer;
const paint_mod = @import("paint.zig");
const geom = @import("input/geom.zig");
const pick = @import("input/pick.zig");
const draw = @import("overlay/draw.zig");
const select = @import("overlay/select.zig");
const caret = @import("overlay/caret.zig");

pub fn paint(f: *const paint_mod.Frame) void {
    const s = f.s;
    const sl = s.slide() orelse return;
    const d = &s.pointer.drag;
    const m = f.rr.getMouse();
    const inside = m.x >= f.clip.x0 and m.y >= f.clip.y0 and m.x <= f.clip.x1 and m.y <= f.clip.y1;
    const lx = (m.x - f.clip.x0) / f.k;
    const ly = (m.y - f.clip.y0) / f.k;
    const idle = d.mode == .none;
    var hovered: ?u32 = null;
    var cursor: gpu.Cursor = .default;
    if (inside and idle) {
        const p = s.view.toSlide(lx, ly);
        switch (pick.at(s, lx, ly)) {
            .none => {
                hovered = ops.hitTest(sl, p[0], p[1]);
                if (s.editing) |ed| {
                    if (hovered != null and hovered.? == ed.id) cursor = .ibeam;
                }
            },
            else => cursor = .pointer,
        }
    }
    if (d.mode == .move and d.started) cursor = .grabbing;
    if (d.mode == .text) cursor = .ibeam;
    if (d.mode == .resize or d.mode == .rotate) cursor = .pointer;
    if (inside or !idle) f.rr.setCursor(cursor);

    if (hovered) |id| {
        if (!s.isSelected(id)) select.hover(f, id);
    }
    select.outlines(f);
    const t = pick.target(s);
    if (t) |tg| {
        if (!(d.mode == .move and d.started)) select.handles(f, tg);
    }
    if (d.mode == .marquee) select.marquee(f, d.marquee);
    select.guides(f, d.activeGuides());
    if (t) |tg| select.badge(f, d, tg);
    caret.paint(f);
}
