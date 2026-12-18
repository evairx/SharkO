const std = @import("std");
const motor = @import("motor");
const ops = motor.deck.ops;
const geom = @import("geom.zig");

pub const max_guides = 8;

pub const Mode = enum { none, move, resize, rotate, marquee, text };

pub const Badge = enum { none, size, angle };

pub const Saved = struct {
    id: u32 = 0,
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
    rot: f32 = 0,
};

pub const Guide = struct {
    vertical: bool = true,
    pos: f32 = 0,
    from: f32 = 0,
    to: f32 = 0,
};

pub const Drag = struct {
    mode: Mode = .none,
    start: geom.Vec = .{ 0, 0 },
    start_local: geom.Vec = .{ 0, 0 },
    started: bool = false,
    handle: geom.Handle = .se,
    group: bool = false,
    box0: ops.Box = .{},
    rect0: geom.Rect = .{},
    angle0: f32 = 0,
    collapse_to: ?u32 = null,
    marquee: ops.Box = .{},
    marquee_add: bool = false,
    guides: [max_guides]Guide = [_]Guide{.{}} ** max_guides,
    guide_count: usize = 0,
    badge: Badge = .none,
    badge_a: f32 = 0,
    badge_b: f32 = 0,
    saved: std.ArrayListUnmanaged(Saved) = .{},
    targets: std.ArrayListUnmanaged(ops.Box) = .{},
    base: std.ArrayListUnmanaged(u32) = .{},

    pub fn deinit(self: *Drag, a: std.mem.Allocator) void {
        self.saved.deinit(a);
        self.targets.deinit(a);
        self.base.deinit(a);
    }

    pub fn reset(self: *Drag) void {
        self.mode = .none;
        self.started = false;
        self.group = false;
        self.collapse_to = null;
        self.guide_count = 0;
        self.badge = .none;
        self.saved.clearRetainingCapacity();
        self.targets.clearRetainingCapacity();
        self.base.clearRetainingCapacity();
    }

    pub fn activeGuides(self: *const Drag) []const Guide {
        return self.guides[0..self.guide_count];
    }
};
