const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const model = motor.deck.model;
const anim = @import("anim.zig");
const gfx = @import("gfx.zig");
const field_mod = @import("field.zig");
const color = @import("color.zig");

pub const Kind = enum(u8) { none, text, svg, shape, table, other };
pub const Menu = enum(u8) { font, list, align_, layer, border, radius };
pub const menu_count = 6;
pub const Target = enum(u8) { text, svg_fill, svg_bg, svg_border, shape_bg, shape_border, table_cell };
pub const Mode = enum(u8) { solid, gradient };
pub const Drag = enum(u8) { none, sv, hue, alpha, thumb, angle, slider };

pub const Hook = struct { f: *const fn (?*anyopaque) void, ctx: ?*anyopaque };

pub const Slide = struct {
    t0: i64 = 0,
    to: u1 = 0,
    from_w: f32 = 0,
    to_w: f32 = 0,
    from_x: f32 = 0,
    to_x: f32 = 0,
    from_p: f32 = 0,
};

pub const Tip = struct {
    target: u32 = 0,
    since: i64 = 0,
    shown: bool = false,
    show_t0: i64 = 0,
    hide_t0: i64 = 0,
    move_t0: i64 = 0,
    x: f32 = 0,
    y: f32 = 0,
    from_x: f32 = 0,
    from_y: f32 = 0,
    below: bool = false,
    text: []const u8 = "",
};

pub const max_recent = 14;

pub const Picker = struct {
    pop: anim.Pop = .{},
    style_pop: anim.Pop = .{},
    target: Target = .text,
    trigger: u32 = 0,
    mode: Mode = .solid,
    allow_grad: bool = true,
    hsv: color.Hsv = .{},
    alpha: f32 = 1,
    grad: model.Gradient = model.Gradient.two(0xFF0066FF, 0xFF8A2BE2, 90),
    active_stop: usize = 0,
    editing_stop: ?usize = null,
    recents: [max_recent]u32 = [_]u32{0} ** max_recent,
    n_recent: usize = 0,
    drag: Drag = .none,
    drag_stop: usize = 0,
    angle_x: f32 = 0,
    angle_v: f32 = 0,
    eyedrop: bool = false,
    h: f32 = 360,
    up: bool = false,
    x: f32 = 0,
    y: f32 = 0,
    tab_t0: i64 = 0,

    pub fn current(self: *const Picker) u32 {
        return color.hsvColor(self.hsv, self.alpha);
    }

    pub fn remember(self: *Picker, c: u32) void {
        const v = color.solid(c);
        var i: usize = 0;
        while (i < self.n_recent and self.recents[i] != v) i += 1;
        if (i == self.n_recent) {
            if (self.n_recent < max_recent) self.n_recent += 1;
            i = self.n_recent - 1;
        }
        while (i > 0) : (i -= 1) self.recents[i] = self.recents[i - 1];
        self.recents[0] = v;
    }
};

pub const BarState = struct {
    a: std.mem.Allocator = undefined,
    inited: bool = false,
    tip_shown: ui.Store(bool) = undefined,
    tip_label: ui.Store([]const u8) = undefined,
    hits: gfx.Hits = .{},
    hover: u32 = 0,
    press: u32 = 0,
    mouse: [2]f32 = .{ -1, -1 },
    now: i64 = 0,
    kind: Kind = .none,
    el: u32 = 0,
    cell: bool = false,
    shown: bool = false,
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    below: bool = false,
    enter_t0: i64 = 0,
    page: u1 = 0,
    slide: Slide = .{},
    track_vw: f32 = 0,
    track_x: f32 = 0,
    track_p: f32 = 0,
    own_press_ns: i64 = 0,
    press_x: f32 = 0,
    press_moved: bool = false,
    link_mode: bool = false,
    pops: [menu_count]anim.Pop = [_]anim.Pop{.{}} ** menu_count,
    bounce: u32 = 0,
    bounce_t0: i64 = 0,
    field: field_mod.Field = .{},
    font_scroll: f32 = 0,
    font_max: f32 = 0,
    picker: Picker = .{},
    side: u8 = 0,
    rad_split: bool = false,
    table_count: u16 = 1,
    tip: Tip = .{},
    assistant: ?Hook = null,
    menu_box: [menu_count][4]f32 = [_][4]f32{.{ 0, 0, 0, 0 }} ** menu_count,

    pub fn init(self: *BarState, a: std.mem.Allocator) !void {
        self.* = .{ .a = a };
        self.tip_shown = ui.stores(bool, a, false);
        self.tip_label = ui.stores([]const u8, a, "");
        self.inited = true;
    }

    pub fn deinit(self: *BarState) void {
        if (!self.inited) return;
        self.tip_shown.deinit();
        self.tip_label.deinit();
        self.inited = false;
    }

    pub fn pop(self: *BarState, m: Menu) *anim.Pop {
        return &self.pops[@intFromEnum(m)];
    }

    pub fn isOpen(self: *const BarState, m: Menu) bool {
        return self.pops[@intFromEnum(m)].open;
    }

    pub fn anyOpen(self: *const BarState) bool {
        for (self.pops) |p| if (p.open) return true;
        return self.picker.pop.open;
    }

    pub fn openMenu(self: *BarState, m: Menu, trigger: u32, up: bool) void {
        self.closeAll(self.now, null);
        self.pop(m).show(self.now, up);
        self.bounce = trigger;
        self.bounce_t0 = self.now;
        if (m == .font) self.font_scroll = 0;
    }

    pub fn closeAll(self: *BarState, now: i64, except: ?Menu) void {
        for (&self.pops, 0..) |*p, i| {
            if (except) |e| if (@intFromEnum(e) == i) continue;
            p.hide(now);
        }
        self.picker.pop.hide(now);
        self.picker.style_pop.hide(now);
        self.picker.eyedrop = false;
        self.picker.drag = .none;
        if (self.field.active() and !self.fieldInBar()) self.field.blur();
    }

    pub fn killAll(self: *BarState) void {
        for (&self.pops) |*p| p.kill();
        self.picker.pop.kill();
        self.picker.style_pop.kill();
        self.picker.eyedrop = false;
        self.picker.drag = .none;
        self.field.blur();
    }

    fn fieldInBar(self: *const BarState) bool {
        const ids = @import("ids.zig");
        return ids.inBar(ids.idOf(self.field.owner));
    }

    pub fn moving(self: *const BarState) bool {
        if (self.enter_t0 != 0 and !anim.done(self.now, self.enter_t0, 400)) return true;
        if (self.slide.t0 != 0) return true;
        for (self.pops) |p| if (p.moving(self.now)) return true;
        return self.picker.pop.moving(self.now) or self.picker.style_pop.moving(self.now);
    }
};

test "recent colors keep the newest first without repeats" {
    var p: Picker = .{};
    p.remember(0xFF112233);
    p.remember(0xFF445566);
    p.remember(0xFF112233);
    try std.testing.expectEqual(@as(usize, 2), p.n_recent);
    try std.testing.expectEqual(@as(u32, 0xFF112233), p.recents[0]);
    try std.testing.expectEqual(@as(u32, 0xFF445566), p.recents[1]);
}
