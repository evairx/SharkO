const std = @import("std");
const layout = @import("../../layout.zig");
const gpu = @import("../../renderer.zig");
const element = @import("../element.zig");
const interact = @import("../interact.zig");
const rt = @import("../render_tree.zig");
const hud_mod = @import("../hud.zig");
const profiler = @import("../profiler.zig");

pub fn containsElem(list: []const *element.Element, target: *element.Element) bool {
    for (list) |e| if (e == target) return true;
    return false;
}

pub fn relayoutDirty(
    a: std.mem.Allocator,
    root: *element.Element,
    dirty: []const interact.DirtyItem,
    vw: f32,
    vh: f32,
    geom_changed: *std.ArrayListUnmanaged(*element.Element),
) void {
    var need_root = false;
    var boundaries = std.ArrayListUnmanaged(*element.Element){};
    defer boundaries.deinit(a);
    var tails = std.ArrayListUnmanaged(*element.Element){};
    defer tails.deinit(a);

    for (dirty) |d| {
        if (!d.ch.layout or !d.el.layout_dirty) continue;
        d.el.layout_dirty = false;
        if (d.el.flexTailTarget(root)) |tail| {
            if (!containsElem(tails.items, tail)) tails.append(a, tail) catch {};
            continue;
        }
        const b = d.el.relayoutRoot();
        if (b == root) {
            need_root = true;
            continue;
        }
        if (!containsElem(boundaries.items, b)) boundaries.append(a, b) catch {};
    }

    for (tails.items) |tail| {
        if (need_root) {
            var cur = tail.parent;
            while (cur) |c| : (cur = c.parent) c.node.markDirty();
            continue;
        }
        if (layout.computeFlexTailItem(tail.parent.?.node, tail.node)) {
            if (!tail.parent.?.layout_dirty) tail.parent.?.node.clearDirty();
            rt.syncLayoutRects(tail, geom_changed, a);
        } else {
            var cur: ?*element.Element = tail;
            while (cur) |c| : (cur = c.parent) c.node.markDirty();
            need_root = true;
        }
    }

    for (boundaries.items) |b| {
        if (need_root) {
            var cur = b.parent;
            while (cur) |c| : (cur = c.parent) c.node.markDirty();
            continue;
        }
        if (layout.computeSubtree(b.node)) {
            rt.syncLayoutRects(b, geom_changed, a);
        } else {
            var cur: ?*element.Element = b;
            while (cur) |c| : (cur = c.parent) c.node.markDirty();
            need_root = true;
        }
    }

    if (need_root) {
        layout.computeIncremental(root.node, vw, vh);
        rt.syncLayoutRects(root, geom_changed, a);
    }
}

pub fn syncDirtyBounds(root: *element.Element, dirty: []const interact.DirtyItem, geom_changed: []const *element.Element) void {
    var need_full = geom_changed.len > 0;
    if (!need_full) {
        for (dirty) |d| {
            if (d.el.scale != d.el.last_painted_scale or d.el.outline_width != d.el.last_painted_outline_w or d.ch.layout or d.ch.moved) {
                need_full = true;
                break;
            }
        }
    }
    if (need_full) {
        _ = rt.syncVisualBounds(root, interact.identity);
    } else {
        for (dirty) |d| {
            d.el.prev_vis_bounds = d.el.vis_bounds;
        }
    }
}

pub fn tightElementDamage(e: *const element.Element) layout.Rect {
    if (e.kind == .text and e.scale == 1 and element.rectEql(e.vis_bounds, e.prev_vis_bounds)) {
        const b = e.node.getRect();
        const max_w = @max(e.prev_nat_w, e.nat_w);
        if (max_w > 0 and max_w + 4 <= b.w) {
            return .{ .x = b.x - 1, .y = b.y, .w = max_w + 6, .h = b.h };
        }
    }
    return rt.unionRect(e.prev_vis_bounds, e.vis_bounds);
}

pub fn collectPartialClips(
    dst: *std.ArrayListUnmanaged(layout.Rect),
    a: std.mem.Allocator,
    dirty: []const interact.DirtyItem,
    geom_changed: []const *element.Element,
    prof: *profiler.Profiler,
    hud: *hud_mod.Hud,
    rr: *const gpu.Renderer,
    now_ns: i64,
) void {
    const outline_pad: f32 = if (prof.visible) 4 else 0;
    for (dirty) |d| {
        if (d.ch.moved) {
            if (d.el.prev_vis_bounds.w > 0 and d.el.prev_vis_bounds.h > 0) {
                dst.append(a, rt.expandRect(d.el.prev_vis_bounds, outline_pad)) catch {};
            }
            if (d.el.vis_bounds.w > 0 and d.el.vis_bounds.h > 0) {
                dst.append(a, rt.expandRect(d.el.vis_bounds, outline_pad)) catch {};
            }
            continue;
        }
        var box = tightElementDamage(d.el);
        if (outline_pad > 0) {
            const fb = rt.elemFlashBox(d.el);
            box = rt.unionRect(box, rt.expandRect(fb.rect, outline_pad));
        }
        if (box.w > 0 and box.h > 0) dst.append(a, box) catch {};
    }
    for (geom_changed) |e| {
        var box = rt.unionRect(e.prev_vis_bounds, e.vis_bounds);
        if (outline_pad > 0) box = rt.expandRect(box, outline_pad);
        if (box.w > 0 and box.h > 0) dst.append(a, box) catch {};
    }
    prof.collectDirtyClips(dst, a, dirty.len > 0 or geom_changed.len > 0, now_ns);
    hud.collectDirtyClips(dst, a, rr, now_ns);
}

/// Frosted glass blurs what lies behind it from the back buffer, so a
/// repaint that touches it must repaint everything it samples: otherwise the
/// part outside the damage still holds last frame's glass, which then gets
/// blurred again (stripes and ghost copies). Any frosted element whose
/// reach meets a clip adds its whole reach as a clip.
pub fn growForFrost(dst: *std.ArrayListUnmanaged(layout.Rect), a: std.mem.Allocator, e: *const element.Element) void {
    if (e.hidden or !e.has_image_subtree) return;
    if (e.glass) |gl| {
        if (gl.frost > 0 and e.vis_bounds.w > 0 and e.vis_bounds.h > 0) {
            const reach = rt.expandRect(e.vis_bounds, gl.blur + 8);
            if (rt.intersectsAny(reach, dst.items)) dst.append(a, reach) catch {};
        }
    }
    for (e.kids.items) |c| growForFrost(dst, a, c);
}

pub fn toDevClips(dst: *std.ArrayListUnmanaged(gpu.ClipRect), a: std.mem.Allocator, logical: []const layout.Rect, s: f32, max_w: i32, max_h: i32) void {
    dst.clearRetainingCapacity();
    for (logical) |rc| {
        if (rc.w <= 0 or rc.h <= 0) continue;
        const x0 = @max(@as(i32, @intFromFloat(@floor(rc.x * s))), 0);
        const y0 = @max(@as(i32, @intFromFloat(@floor(rc.y * s))), 0);
        const x1 = @min(@as(i32, @intFromFloat(@ceil((rc.x + rc.w) * s))), max_w);
        const y1 = @min(@as(i32, @intFromFloat(@ceil((rc.y + rc.h) * s))), max_h);
        if (x1 > x0 and y1 > y0) dst.append(a, .{ .x0 = x0, .y0 = y0, .x1 = x1, .y1 = y1 }) catch {};
    }
}

pub fn fromDevClips(dst: *std.ArrayListUnmanaged(layout.Rect), a: std.mem.Allocator, dev: []const gpu.ClipRect, s: f32) void {
    dst.clearRetainingCapacity();
    const inv_s: f32 = 1.0 / s;
    for (dev) |c| {
        if (c.x1 <= c.x0 or c.y1 <= c.y0) continue;
        dst.append(a, .{
            .x = @as(f32, @floatFromInt(c.x0)) * inv_s,
            .y = @as(f32, @floatFromInt(c.y0)) * inv_s,
            .w = @as(f32, @floatFromInt(c.x1 - c.x0)) * inv_s,
            .h = @as(f32, @floatFromInt(c.y1 - c.y0)) * inv_s,
        }) catch {};
    }
}
