const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const state = @import("../state.zig");
const kit = @import("../kit.zig");
const theme = @import("../toolbar/theme.zig");
const anim = @import("../toolbar/anim.zig");

const SlidesState = state.SlidesState;

const delay_ms: f32 = 1000;
const fade_ms: f32 = 140;
const move_ms: f32 = 180;
const gap: f32 = 4;
const edge: f32 = 8;
const box_w: f32 = 360;
const box_h: f32 = 32;

pub const Tips = struct {
    label: ui.Store([]const u8) = undefined,
    motion: ui.Store(ui.Motion) = undefined,
    root: ?*ui.Element = null,
    box: ?*ui.Element = null,
    hover: ?*const kit.Tip = null,
    blocked: ?*const kit.Tip = null,
    target: ?*const kit.Tip = null,
    shown: bool = false,
    since: i64 = 0,
    show_t0: i64 = 0,
    move_t0: i64 = 0,
    x: f32 = 0,
    y: f32 = 0,
    from_x: f32 = 0,
    from_y: f32 = 0,
    inited: bool = false,

    pub fn init(self: *Tips, a: std.mem.Allocator) void {
        self.* = .{ .inited = true };
        self.label = ui.stores([]const u8, a, "");
        self.motion = ui.stores(ui.Motion, a, .{ .opacity = 0, .move = true });
    }

    pub fn deinit(self: *Tips) void {
        if (!self.inited) return;
        self.label.deinit();
        self.motion.deinit();
        self.inited = false;
    }

    pub fn enter(self: *Tips, t: *const kit.Tip) void {
        self.hover = t;
    }

    pub fn leave(self: *Tips, t: *const kit.Tip) void {
        if (self.hover == t) self.hover = null;
        if (self.blocked == t) self.blocked = null;
    }

    pub fn press(self: *Tips, t: *const kit.Tip) void {
        self.blocked = t;
    }
};

pub fn build(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const t = &s.frame.tips;
    const text = try ui.textStore([]const u8, a, &t.label, "", "");
    _ = text.fontSize(12.5).fontWeight(400).colorHex(theme.text & 0xFFFFFF);
    const box = try ui.div(a);
    _ = box.px(11).py(6).rounded(8).bgColor(ui.rgba(theme.surface)).border(1, theme.shadow_tip.ring)
        .with(.{ .pointer = false }).with(.{ .shadow = .{ .offset_x = 0, .offset_y = 8, .blur = 20, .spread = 0, .color = ui.rgba(theme.shadow_tip.color) } })
        .children(&.{text});
    const wrap = try ui.div(a);
    _ = wrap.absolute().left(0).top(0).w(ui.px(box_w)).h(ui.px(box_h)).z(60).flex().justifyCenter()
        .with(.{ .align_items = .end }).passThrough().children(&.{box});
    try ui.motionStore(a, wrap, &t.motion);
    t.box = box;
    return wrap;
}

fn hide(t: *Tips) void {
    t.shown = false;
    t.target = null;
    t.move_t0 = 0;
    t.motion.set(.{ .opacity = 0, .x = t.x, .y = t.y, .move = true });
}

fn current(t: *const Tips) ?*const kit.Tip {
    const h = t.hover orelse return null;
    if (t.blocked == h) return null;
    if (h.open) |o| {
        if (o.get()) return null;
    }
    return h;
}

pub fn spot(button: motor.layout.Rect, root: motor.layout.Rect, tw: f32, below: bool) [2]f32 {
    const cx = button.x - root.x + button.w / 2;
    var left = cx - tw / 2;
    left = std.math.clamp(left, edge, @max(edge, root.w - tw - edge));
    const y = if (below) button.y - root.y + button.h + gap + 4 else button.y - root.y - gap - box_h;
    return .{ left - (box_w - tw) / 2, y };
}

pub fn tick(s: *SlidesState, now: i64) void {
    const t = &s.frame.tips;
    if (!t.inited) return;
    const root = t.root orelse return;
    const target = current(t) orelse {
        if (t.shown or t.target != null) hide(t);
        return;
    };
    if (target != t.target) {
        if (t.shown) {
            t.from_x = t.x;
            t.from_y = t.y;
            t.move_t0 = now;
        } else {
            t.since = now;
            t.move_t0 = 0;
        }
        t.target = target;
        t.label.set(target.text);
    }
    const r = target.el.node.getRect();
    if (r.w <= 0) return;
    const tw = if (t.box) |b| b.node.getRect().w else 0;
    const p = spot(r, root.node.getRect(), if (tw > 0) tw else box_w, target.below);
    if (!t.shown) {
        if (anim.elapsed(now, t.since) < delay_ms) return;
        t.shown = true;
        t.show_t0 = now;
        t.x = p[0];
        t.y = p[1];
    } else if (t.move_t0 != 0) {
        const m = anim.eased(.power4_out, now, t.move_t0, 0, move_ms);
        t.x = anim.lerp(t.from_x, p[0], m);
        t.y = anim.lerp(t.from_y, p[1], m);
        if (m >= 1) t.move_t0 = 0;
    } else {
        t.x = p[0];
        t.y = p[1];
    }
    const k = anim.eased(.power2_out, now, t.show_t0, 0, fade_ms);
    t.motion.set(.{ .opacity = k, .x = t.x, .y = t.y + 3 * (1 - k), .move = true });
}

test "the tip sits above the button and stays inside the editor" {
    const p = spot(.{ .x = 100, .y = 500, .w = 32, .h = 32 }, .{ .x = 0, .y = 0, .w = 800, .h = 600 }, 80, false);
    try std.testing.expectEqual(@as(f32, 500 - gap - box_h), p[1]);
    try std.testing.expectEqual(@as(f32, 116 - 40 - (box_w - 80) / 2), p[0]);
    const q = spot(.{ .x = 0, .y = 500, .w = 32, .h = 32 }, .{ .x = 0, .y = 0, .w = 800, .h = 600 }, 80, false);
    try std.testing.expectEqual(@as(f32, edge - (box_w - 80) / 2), q[0]);
}
