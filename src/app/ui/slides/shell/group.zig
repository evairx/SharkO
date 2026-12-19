const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

pub const unbounded: f32 = 100000;

pub const Group = struct {
    stage: ?*ui.Element = null,
    bottom: ?*ui.Element = null,
    height: ui.Store(f32) = undefined,
    last: f32 = unbounded,
    inited: bool = false,

    pub fn init(self: *Group, a: std.mem.Allocator) void {
        self.* = .{ .inited = true };
        self.height = ui.Store(f32).init(a, unbounded);
    }

    pub fn deinit(self: *Group) void {
        if (!self.inited) return;
        self.height.deinit();
        self.inited = false;
    }

    pub fn tick(self: *Group, s: *SlidesState) void {
        if (!self.inited) return;
        const stage = self.stage orelse return;
        const sr = stage.node.getRect();
        if (sr.w <= 0 or sr.h <= 0) return;
        const v = &s.view;
        const want = areaHeight(sr.w, s.doc.canvas_w, s.doc.canvas_h, v.left, v.right, v.top, v.bottom);
        if (want == self.last) return;
        self.last = want;
        self.height.set(want);
    }
};

pub fn areaHeight(stage_w: f32, canvas_w: f32, canvas_h: f32, left: f32, right: f32, top: f32, bottom: f32) f32 {
    if (!(canvas_w > 0 and canvas_h > 0)) return unbounded;
    const aw = @max(stage_w - left - right, 32);
    const zoom = @max(aw / canvas_w, 0.05);
    return @ceil(top + canvas_h * zoom + bottom);
}

test "the area height follows the slide fitted to the stage width" {
    try std.testing.expectEqual(@as(f32, 1150), areaHeight(1952, 1920, 1080, 16, 16, 60, 10));
    try std.testing.expectEqual(@as(f32, 635), areaHeight(992, 1920, 1080, 16, 16, 60, 10));
}

test "the gap below the slide is constant at any stage width" {
    const widths = [_]f32{ 600, 800, 1000, 1366 };
    for (widths) |w| {
        const aw = w - 32;
        const h = areaHeight(w, 1920, 1080, 16, 16, 60, 10);
        const slide_h = aw * 1080 / 1920;
        try std.testing.expect(h - 60 - slide_h - 10 < 1);
        try std.testing.expect(h - 60 - slide_h - 10 >= 0);
    }
}

test "a deck without size does not bound the area" {
    try std.testing.expectEqual(unbounded, areaHeight(800, 0, 0, 16, 16, 60, 10));
}
