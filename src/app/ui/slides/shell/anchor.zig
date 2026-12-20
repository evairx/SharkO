const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;

pub const Anchor = struct {
    menu: ?*ui.Element = null,
    button: ?*ui.Element = null,
    area: ?*ui.Element = null,
    /// Set for a menu that drops down below a button in the top bar: the
    /// menu lives in this layer (above every screen), not in `area`, and
    /// `area` only bounds it sideways.
    below_in: ?*ui.Element = null,
    /// Empty space at the menu's top (room for a shadow drawn inside it),
    /// pulled up so its visible part keeps the usual gap to the button.
    inset: f32 = 0,
    motion: ui.Store(ui.Motion) = undefined,
    x: f32 = -1,
    y: f32 = -1,
    inited: bool = false,

    pub const margin: f32 = 10;
    pub const gap: f32 = 8;

    pub fn init(self: *Anchor, a: std.mem.Allocator) void {
        self.* = .{ .inited = true };
        self.motion = ui.Store(ui.Motion).init(a, .{ .move = true });
    }

    pub fn deinit(self: *Anchor) void {
        if (!self.inited) return;
        self.motion.deinit();
        self.inited = false;
    }

    pub fn bindMenu(self: *Anchor, a: std.mem.Allocator, menu: *ui.Element) !void {
        self.menu = menu;
        try ui.motionStore(a, menu, &self.motion);
    }

    pub fn tick(self: *Anchor) void {
        if (!self.inited) return;
        const menu = self.menu orelse return;
        const button = self.button orelse return;
        const area = self.area orelse return;
        const b = button.node.getRect();
        const ar = area.node.getRect();
        const mr = menu.node.getRect();
        if (b.w <= 0 or ar.w <= 0 or mr.w <= 0) return;
        var x = @round(place(b.x + b.w / 2 - ar.x, mr.w, ar.w) * 2) / 2;
        var y = @round(@max(0, ar.h - mr.h - gap) * 2) / 2;
        if (self.below_in) |layer| {
            const lr = layer.node.getRect();
            x = @round((ar.x + x - lr.x) * 2) / 2;
            y = @round((b.y + b.h + gap - self.inset - lr.y) * 2) / 2;
        }
        if (x == self.x and y == self.y) return;
        self.x = x;
        self.y = y;
        self.motion.set(.{ .move = true, .x = x, .y = y });
    }
};

pub fn place(center: f32, menu_w: f32, area_w: f32) f32 {
    const want = center - menu_w / 2;
    const hi = area_w - menu_w - Anchor.margin;
    return @max(Anchor.margin, @min(want, hi));
}

test "a bar menu centers on its button and stays inside the area" {
    try std.testing.expectEqual(@as(f32, 100), place(300, 400, 1000));
    try std.testing.expectEqual(Anchor.margin, place(20, 400, 1000));
    try std.testing.expectEqual(@as(f32, 1000 - 400 - Anchor.margin), place(990, 400, 1000));
    try std.testing.expectEqual(Anchor.margin, place(100, 900, 600));
}
