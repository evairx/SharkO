const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const state = @import("state.zig");
const text_edit = @import("text_edit.zig");
const pointer = @import("input/pointer.zig");
const keys = @import("input/keys.zig");
const toolbar = @import("toolbar.zig");
const types = @import("input/types.zig");
const SlidesState = state.SlidesState;

pub const Drag = types.Drag;

pub const InputState = struct {
    a: std.mem.Allocator = undefined,
    mouse: [2]f32 = .{ 0, 0 },
    drag: Drag = .{},
    pastes: u32 = 0,
    /// The Windows clipboard's sequence number when the app copied its own
    /// elements: once another app copies something, Ctrl+V pastes that.
    copy_seq: u32 = 0,

    pub fn init(self: *InputState, a: std.mem.Allocator) !void {
        self.* = .{ .a = a };
        try self.drag.saved.ensureTotalCapacity(a, 32);
        try self.drag.targets.ensureTotalCapacity(a, 64);
        try self.drag.base.ensureTotalCapacity(a, 32);
    }

    pub fn deinit(self: *InputState) void {
        self.drag.deinit(self.a);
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
    _ = toolbar.wheel(stateOf(ctx), notches);
}

fn onPointer(kind: ui.TextPointerKind, x: f32, y: f32, shift: bool, clicks: u8, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    if (toolbar.pointer(s, kind, x, y, shift)) return;
    pointer.handle(s, kind, x, y, shift, clicks);
}

fn onInput(ev: motor.window.InputEvent, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    switch (ev) {
        .char => |cp| if (!toolbar.char(s, cp)) text_edit.onChar(s, cp),
        .key => |k| {
            if (toolbar.key(s, k)) return;
            if (s.editing != null) {
                _ = text_edit.onKey(s, k);
                return;
            }
            _ = keys.onKey(s, k);
        },
        .blur => {
            s.pointer.drag.reset();
            toolbar.blur(s);
        },
    }
}

test {
    _ = @import("input/geom.zig");
    _ = @import("input/snap.zig");
    _ = @import("input/keys.zig");
    _ = @import("input/pick.zig");
    _ = @import("input/clip.zig");
}
