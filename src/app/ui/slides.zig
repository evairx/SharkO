const state = @import("slides/state.zig");
const shell = @import("slides/shell.zig");
const toolbar = @import("slides/toolbar.zig");

pub const SlidesState = state.SlidesState;
pub const buildEditor = shell.build;
pub const buildTopPill = shell.buildTopPill;
pub const buildTopMenus = shell.buildTopMenus;
pub const buildPresenter = shell.buildPresenter;
pub const tick = shell.tick;

pub const setFonts = shell.setFonts;

pub fn closeMenus(s: *SlidesState) void {
    _ = toolbar.closeMenus(s);
    _ = shell.closeMenus(s);
}
