const state = @import("slides/state.zig");
const shell = @import("slides/shell.zig");
const toolbar = @import("slides/toolbar.zig");

pub const SlidesState = state.SlidesState;
pub const buildEditor = shell.build;
pub const tick = shell.tick;

pub fn closeMenus(s: *SlidesState) void {
    _ = toolbar.closeMenus(s);
}
