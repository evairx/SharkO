const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const kit = @import("../kit.zig");
const insert = @import("insert.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

/// The bar under the slide: only what goes on it (text, shapes, images).
/// Moving between slides comes later; layers, background, play, undo and
/// export live in the top bar (see `top.zig`).
pub fn build(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const bar = try kit.pill(a);
    _ = bar.children(&.{try insert.group(a, s)});
    const wrap = try ui.div(a);
    _ = bar.flexShrink(0).h(ui.px(kit.pill_h));
    _ = wrap.wFull().flexShrink(0).p4(4, 0, 14, 0).flex().justifyCenter().passThrough().children(&.{bar});
    return wrap;
}
