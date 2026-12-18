const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const state = @import("state.zig");
const text_edit = @import("text_edit.zig");
const SlidesState = state.SlidesState;

pub const InputState = struct {
    a: std.mem.Allocator = undefined,
    mouse: [2]f32 = .{ 0, 0 },

    pub fn init(self: *InputState, a: std.mem.Allocator) !void {
        self.* = .{ .a = a };
    }

    pub fn deinit(self: *InputState) void {
        _ = self;
    }
};

pub fn sink(s: *SlidesState) ui.TextSink {
    return .{ .on_input = onInput, .on_pointer = onPointer, .on_wheel = onWheel, .on_focus = onFocus, .ctx = s };
}

fn stateOf(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

fn onFocus(focused: bool, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    s.focused = focused;
    s.touch();
}

fn onWheel(notches: f32, ctx: ?*anyopaque) void {
    _ = notches;
    _ = ctx;
}

fn onPointer(kind: ui.TextPointerKind, x: f32, y: f32, shift: bool, clicks: u8, ctx: ?*anyopaque) void {
    _ = kind;
    _ = shift;
    _ = clicks;
    const s = stateOf(ctx);
    s.pointer.mouse = .{ x, y };
}

fn onInput(ev: motor.window.InputEvent, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    switch (ev) {
        .char => |cp| text_edit.onChar(s, cp),
        .key => |k| _ = text_edit.onKey(s, k),
        .blur => {},
    }
}
