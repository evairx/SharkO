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
const state = @import("state.zig");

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

pub fn cursorAt(lx: f32, ly: f32, ctx: ?*anyopaque) gpu.Cursor {
    const s: *state.SlidesState = @ptrCast(@alignCast(ctx.?));
    const d = &s.pointer.drag;
    switch (d.mode) {
        .move => return if (d.started) .grabbing else .default,
        .text => return .ibeam,
        .resize => return resizeCursor(d.handle, if (d.group) 0 else d.rect0.rot),
        .rotate => return rotateCursor(d.handle),
        .marquee => return .arrow,
        .none => {},
    }
    if (toolbar.cursorAt(s, lx, ly)) |c| return c;
    const sl = s.slide() orelse return .default;
    switch (pick.at(s, lx, ly)) {
        .none => {
            const ed = s.editing orelse return .default;
            const p = s.view.toSlide(lx, ly);
            const id = ops.hitTest(sl, p[0], p[1]) orelse return .default;
            return if (id == ed.id) .ibeam else .default;
        },
        .resize, .group => |h| return resizeCursor(h, rotation(s)),
        .rotate => |h| return rotateCursor(h),
    }
}

pub fn paint(f: *const paint_mod.Frame) void {
    const s = f.s;
    const sl = s.slide() orelse return;
    const d = &s.pointer.drag;
    const m = f.rr.getMouse();
    const inside = m.x >= f.clip.x0 and m.y >= f.clip.y0 and m.x <= f.clip.x1 and m.y <= f.clip.y1;
    const lx = (m.x - f.clip.x0) / f.k;
    const ly = (m.y - f.clip.y0) / f.k;
    var hovered: ?u32 = null;
    if (inside and d.mode == .none and !toolbar.covers(s, lx, ly) and pick.at(s, lx, ly) == .none) {
        const p = s.view.toSlide(lx, ly);
        hovered = ops.hitTest(sl, p[0], p[1]);
    }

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
