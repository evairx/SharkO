const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const state = @import("state.zig");
const SlidesState = state.SlidesState;

pub const BarState = struct {
    a: std.mem.Allocator = undefined,
    shown: ui.Store(bool) = undefined,
    inited: bool = false,

    pub fn init(self: *BarState, a: std.mem.Allocator) !void {
        self.* = .{ .a = a, .inited = true };
        self.shown = ui.stores(bool, a, false);
    }

    pub fn deinit(self: *BarState) void {
        if (!self.inited) return;
        self.shown.deinit();
        self.inited = false;
    }
};

pub fn build(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const layer = try ui.div(a);
    _ = layer.absolute().left(0).top(0).wFull().hFull().passThrough();
    _ = s;
    return layer;
}

pub fn sync(s: *SlidesState) void {
    if (!s.bar.inited) return;
}

pub fn place(s: *SlidesState) void {
    _ = s;
}

pub fn closeMenus(s: *SlidesState) bool {
    _ = s;
    return false;
}
