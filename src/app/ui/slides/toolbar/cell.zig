const std = @import("std");
const state = @import("../state.zig");
const st = @import("state.zig");
const theme = @import("theme.zig");
const gfx = @import("gfx.zig");
const ids = @import("ids.zig");
const actions = @import("actions.zig");
const widgets = @import("widgets.zig");

const SlidesState = state.SlidesState;
const BarState = st.BarState;
const G = gfx.G;

pub const size: f32 = 30;
const gap: f32 = 6;

pub fn spot(s: *SlidesState) ?[2]f32 {
    const cb = actions.cellDeletable(s) orelse return null;
    const e = actions.single(s) orelse return null;
    const v = &s.view;
    const z = v.zoom;
    const sz = size / z;
    const g = gap / z;
    var bx = e.x + e.w + g;
    if (bx + sz > s.doc.canvas_w - 2) {
        bx = e.x - g - sz;
        if (bx < 2) bx = e.x + e.w - sz - g;
    }
    const by = (cb.y0 + cb.y1) / 2 - sz / 2;
    return v.toLocal(bx, by);
}

pub fn paint(g: *G, s: *SlidesState, b: *const BarState) void {
    if (s.pointer.drag.mode != .none and s.pointer.drag.started) return;
    const p = spot(s) orelse return;
    const h = ids.hid(.cell_del, 0);
    const hov = widgets.hovered(b, h);
    g.shadow(p[0], p[1], size, size, 8, theme.shadow_tip);
    g.rect(p[0], p[1], size, size, 8, if (hov) theme.danger else theme.surface);
    g.icon(.trash, p[0] + 6, p[1] + 6, 18, if (hov) theme.fg else theme.text);
    g.hit(h, p[0], p[1], size, size);
}

test "the delete button is square" {
    try std.testing.expectEqual(@as(f32, 30), size);
}
