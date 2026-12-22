const std = @import("std");
const motor = @import("motor");
const w = motor.win32;
const model = motor.deck.model;
const ops = motor.deck.ops;
const state = @import("../state.zig");
const text_layout = @import("../text_layout.zig");
const geom = @import("geom.zig");
const snap = @import("snap.zig");
const types = @import("types.zig");
const pick = @import("pick.zig");

const SlidesState = state.SlidesState;
const Drag = types.Drag;

pub const snap_px: f32 = 6;
pub const start_px: f32 = 3;
pub const min_size: f32 = 8;
pub const angle_step: f32 = 15;

fn keyDown(vk: i32) bool {
    return (@as(u16, @bitCast(w.GetKeyState(vk))) & 0x8000) != 0;
}

fn dragOf(s: *SlidesState) *Drag {
    return &s.pointer.drag;
}

fn saveSelection(s: *SlidesState) bool {
    const sl = s.slide() orelse return false;
    const d = dragOf(s);
    d.saved.clearRetainingCapacity();
    var box: ?ops.Box = null;
    for (s.sel.items) |id| {
        const e = sl.find(id) orelse continue;
        if (e.locked) continue;
        d.saved.append(s.a, .{ .id = id, .x = e.x, .y = e.y, .w = e.w, .h = e.h, .rot = e.rot }) catch return false;
        const b = geom.aabb(pick.rectOf(e));
        box = if (box) |o| o.join(b) else b;
    }
    d.box0 = box orelse return false;
    return true;
}

pub fn beginMove(s: *SlidesState) void {
    const sl = s.slide() orelse return;
    const d = dragOf(s);
    if (!saveSelection(s)) return;
    d.targets.clearRetainingCapacity();
    d.targets.append(s.a, .{ .x0 = 0, .y0 = 0, .x1 = s.doc.canvas_w, .y1 = s.doc.canvas_h }) catch {};
    for (sl.elements.items) |*e| {
        if (e.hidden or s.isSelected(e.id)) continue;
        d.targets.append(s.a, geom.aabb(pick.rectOf(e))) catch {};
    }
    d.mode = .move;
}

pub fn beginResize(s: *SlidesState, h: geom.Handle, group: bool) void {
    const d = dragOf(s);
    if (!saveSelection(s)) return;
    d.handle = h;
    d.group = group;
    d.mode = .resize;
    if (!group) d.rect0 = .{ .x = d.saved.items[0].x, .y = d.saved.items[0].y, .w = d.saved.items[0].w, .h = d.saved.items[0].h, .rot = d.saved.items[0].rot };
}

pub fn beginRotate(s: *SlidesState) void {
    const d = dragOf(s);
    if (!saveSelection(s)) return;
    const sv = d.saved.items[0];
    d.rect0 = .{ .x = sv.x, .y = sv.y, .w = sv.w, .h = sv.h, .rot = sv.rot };
    d.angle0 = geom.angleOf(d.rect0.center(), d.start);
    d.mode = .rotate;
}

fn screenDist(d: *const Drag, x: f32, y: f32) f32 {
    return std.math.hypot(x - d.start_local[0], y - d.start_local[1]);
}

fn startOnce(s: *SlidesState, d: *Drag, x: f32, y: f32, comptime tag: []const u8) bool {
    if (d.started) return true;
    if (screenDist(d, x, y) < start_px) return false;
    d.started = true;
    s.record(state.editKey(tag, 0));
    return true;
}

pub fn move(s: *SlidesState, x: f32, y: f32, shift: bool) void {
    const sl = s.slide() orelse return;
    const d = dragOf(s);
    if (!startOnce(s, d, x, y, "move")) return;
    const p = s.view.toSlide(x, y);
    var dx = p[0] - d.start[0];
    var dy = p[1] - d.start[1];
    if (shift) {
        if (@abs(dx) >= @abs(dy)) dy = 0 else dx = 0;
    }
    d.guide_count = 0;
    if (!keyDown(w.VK_MENU)) {
        const moved = ops.Box{ .x0 = d.box0.x0 + dx, .y0 = d.box0.y0 + dy, .x1 = d.box0.x1 + dx, .y1 = d.box0.y1 + dy };
        const r = snap.snapMove(d.targets.items, moved, snap_px / s.view.zoom);
        dx += r.dx;
        dy += r.dy;
        d.guide_count = r.count;
        d.guides = r.guides;
    }
    for (d.saved.items) |sv| {
        const e = sl.find(sv.id) orelse continue;
        e.x = sv.x + dx;
        e.y = sv.y + dy;
    }
    s.changed();
}

/// A text box whose width the user drags keeps that width and wraps in it
/// (an auto-width box stops hugging its text, as in Canva).
fn fixWidth(e: *model.Element, old_w: f32) void {
    switch (e.body) {
        .text => |*t| if (t.auto_width and @abs(e.w - old_w) > 0.01) {
            t.auto_width = false;
        },
        else => {},
    }
}

fn fit(s: *SlidesState, e: *model.Element) void {
    switch (e.body) {
        .text => |*t| if (t.auto_height or t.auto_width) text_layout.fit(s, e),
        else => {},
    }
}

pub fn resize(s: *SlidesState, x: f32, y: f32, shift: bool) void {
    const sl = s.slide() orelse return;
    const d = dragOf(s);
    if (!startOnce(s, d, x, y, "resize")) return;
    const p = s.view.toSlide(x, y);
    if (d.group) {
        const keep = !shift;
        const nr = geom.resize(geom.boxRect(d.box0), d.handle, p, keep, min_size);
        const sx = nr.w / @max(d.box0.w(), 0.001);
        const sy = nr.h / @max(d.box0.h(), 0.001);
        for (d.saved.items) |sv| {
            const e = sl.find(sv.id) orelse continue;
            e.x = nr.x + (sv.x - d.box0.x0) * sx;
            e.y = nr.y + (sv.y - d.box0.y0) * sy;
            e.w = @max(sv.w * sx, 1);
            e.h = @max(sv.h * sy, 1);
            fixWidth(e, sv.w);
            fit(s, e);
        }
        d.badge = .size;
        d.badge_a = nr.w;
        d.badge_b = nr.h;
        s.changed();
        return;
    }
    const sv = d.saved.items[0];
    const e = sl.find(sv.id) orelse return;
    const is_image = e.body == .image;
    const keep = geom.isCorner(d.handle) and (shift != is_image);
    const nr = geom.resize(d.rect0, d.handle, p, keep, min_size);
    e.x = nr.x;
    e.y = nr.y;
    e.w = nr.w;
    e.h = nr.h;
    fixWidth(e, sv.w);
    fit(s, e);
    d.badge = .size;
    d.badge_a = e.w;
    d.badge_b = e.h;
    s.changed();
}

pub fn rotate(s: *SlidesState, x: f32, y: f32, shift: bool) void {
    const sl = s.slide() orelse return;
    const d = dragOf(s);
    if (!startOnce(s, d, x, y, "rotate")) return;
    const p = s.view.toSlide(x, y);
    const e = sl.find(d.saved.items[0].id) orelse return;
    var a = geom.normAngle(d.rect0.rot + geom.angleOf(d.rect0.center(), p) - d.angle0);
    if (shift) a = geom.snapAngle(a, angle_step);
    e.rot = a;
    d.badge = .angle;
    d.badge_a = a;
    s.changed();
}

pub fn marquee(s: *SlidesState, x: f32, y: f32) void {
    const sl = s.slide() orelse return;
    const d = dragOf(s);
    if (!d.started) {
        if (screenDist(d, x, y) < start_px) return;
        d.started = true;
        s.bg_open = false;
    }
    const p = s.view.toSlide(x, y);
    d.marquee = geom.clampBox(geom.normBox(d.start, p), s.doc.canvas_w, s.doc.canvas_h);
    s.scratch.clearRetainingCapacity();
    ops.idsInBox(s.a, sl, d.marquee, &s.scratch) catch return;
    // Locked elements are left out of a marquee, as in Figma.
    var n: usize = 0;
    for (s.scratch.items) |id| {
        const e = sl.find(id) orelse continue;
        if (e.locked) continue;
        s.scratch.items[n] = id;
        n += 1;
    }
    s.scratch.items.len = n;
    if (d.marquee_add) {
        for (d.base.items) |id| {
            if (std.mem.indexOfScalar(u32, s.scratch.items, id) == null) s.scratch.append(s.a, id) catch {};
        }
    }
    if (std.mem.eql(u32, s.scratch.items, s.sel.items)) {
        s.touch();
        return;
    }
    s.selectMany(s.scratch.items);
}
