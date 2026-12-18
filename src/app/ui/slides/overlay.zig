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
const toolbar = @import("toolbar.zig");

fn rotation(s: anytype) f32 {
    const t = pick.target(s) orelse return 0;
    return if (t.group) 0 else t.rect.rot;
}

pub fn resizeCursor(h: geom.Handle, deg: f32) gpu.Cursor {
    const base: f32 = switch (h) {
        .n, .s => 0,
        .ne, .sw => 45,
        .e, .w => 90,
        .nw, .se => 135,
    };
    const turned = @mod(base + deg + 22.5, 180);
    const step: u8 = @intFromFloat(@floor(turned / 45));
    return switch (step) {
        0 => .ns_resize,
        1 => .nesw_resize,
        2 => .ew_resize,
        else => .nwse_resize,
    };
}

fn rotateCursor(h: geom.Handle) gpu.Cursor {
    return switch (h) {
        .ne => .rotate_ne,
        .se => .rotate_se,
        .sw => .rotate_sw,
        else => .rotate_nw,
    };
}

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
    if (inside and idle and !toolbar.covers(s, lx, ly)) {
        const p = s.view.toSlide(lx, ly);
        switch (pick.at(s, lx, ly)) {
            .none => {
                hovered = ops.hitTest(sl, p[0], p[1]);
                if (s.editing) |ed| {
                    if (hovered != null and hovered.? == ed.id) cursor = .ibeam;
                }
            },
            .resize, .group => |h| cursor = resizeCursor(h, rotation(s)),
            .rotate => |h| cursor = rotateCursor(h),
        }
    }
    if (d.mode == .move and d.started) cursor = .grabbing;
    if (d.mode == .text) cursor = .ibeam;
    if (d.mode == .resize) cursor = resizeCursor(d.handle, if (d.group) 0 else d.rect0.rot);
    if (d.mode == .rotate) cursor = rotateCursor(d.handle);
    if (d.mode == .marquee) cursor = .default;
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

test "resize cursors follow the element rotation" {
    try std.testing.expectEqual(gpu.Cursor.ns_resize, resizeCursor(.n, 0));
    try std.testing.expectEqual(gpu.Cursor.ew_resize, resizeCursor(.n, 90));
    try std.testing.expectEqual(gpu.Cursor.nwse_resize, resizeCursor(.se, 0));
    try std.testing.expectEqual(gpu.Cursor.nesw_resize, resizeCursor(.sw, 360));
}
