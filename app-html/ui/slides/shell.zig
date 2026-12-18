const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const state = @import("state.zig");
const paint = @import("paint.zig");
const input = @import("input.zig");
const toolbar = @import("toolbar.zig");
const app_state = @import("../app_state.zig");
const SlidesState = state.SlidesState;
const AppState = app_state.AppState;

pub const ShellState = struct {
    a: std.mem.Allocator = undefined,

    pub fn init(self: *ShellState, a: std.mem.Allocator) !void {
        self.* = .{ .a = a };
    }

    pub fn deinit(self: *ShellState) void {
        _ = self;
    }
};

pub fn build(a: std.mem.Allocator, app: *AppState) !*ui.Element {
    const s = &app.slides;
    const canvas = try ui.canvas(a);
    _ = canvas.absolute().inset(0).paintCanvasText(paint.paint, s, true).textSink(input.sink(s));
    s.canvas = canvas;
    const bar = try toolbar.build(a, s);
    const stage = try ui.div(a);
    _ = stage.relative().flex1().hFull().minW(ui.px(0)).children(&.{ canvas, bar });
    const root = try ui.div(a);
    _ = root.flex1().hFull().minW(ui.px(0)).flex().children(&.{stage});
    return root;
}

pub fn onChange(s: *SlidesState) void {
    _ = s;
}

pub fn tick(app: *AppState, now_ns: i64) void {
    _ = app;
    _ = now_ns;
}
