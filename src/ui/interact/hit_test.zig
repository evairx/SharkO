const std = @import("std");
const layout = @import("../../layout.zig");
const element = @import("../element.zig");
const interact = @import("../interact.zig");
const Xform = interact.Xform;

pub fn contains(list: []const *element.Element, target: *element.Element) bool {
    for (list) |e| if (e == target) return true;
    return false;
}

pub fn hit(e: *element.Element, x: f32, y: f32, xf: Xform, chain: *std.ArrayListUnmanaged(*element.Element), a: std.mem.Allocator) bool {
    if (e.hidden) return false;
    const b = e.node.getRect();
    var xform = xf;
    if (e.scale != 1) xform = xform.scaled(e.scale, b);
    if (xform.k == 0) return false;
    if (e.has_z_subtree) {
        return hitZ(e, x, y, xform, chain, a);
    }
    var i = e.kids.items.len;
    while (i > 0) {
        i -= 1;
        if (hit(e.kids.items[i], x, y, xform, chain, a)) {
            chain.append(a, e) catch {};
            return true;
        }
    }
    if (e.pass_through) return false;
    const lx = (x - xform.tx) / xform.k;
    const ly = (y - xform.ty) / xform.k;
    if (lx >= b.x and lx < b.x + b.w and ly >= b.y and ly < b.y + b.h) {
        chain.append(a, e) catch {};
        return true;
    }
    return false;
}

pub fn hitZ(e: *element.Element, x: f32, y: f32, xf: Xform, chain: *std.ArrayListUnmanaged(*element.Element), a: std.mem.Allocator) bool {
    e.syncZLayers();
    var i = e.z_pos.items.len;
    while (i > 0) {
        i -= 1;
        const d = e.z_pos.items[i];
        if (hit(d, x, y, xf, chain, a)) {
            appendAncestors(chain, d.parent, e, a);
            return true;
        }
    }
    i = e.kids.items.len;
    while (i > 0) {
        i -= 1;
        if (hitFlow(e.kids.items[i], x, y, xf, chain, a)) {
            chain.append(a, e) catch {};
            return true;
        }
    }
    i = e.z_neg.items.len;
    while (i > 0) {
        i -= 1;
        const d = e.z_neg.items[i];
        if (hit(d, x, y, xf, chain, a)) {
            appendAncestors(chain, d.parent, e, a);
            return true;
        }
    }
    if (e.pass_through) return false;
    const b = e.node.getRect();
    const lx = (x - xf.tx) / xf.k;
    const ly = (y - xf.ty) / xf.k;
    if (lx >= b.x and lx < b.x + b.w and ly >= b.y and ly < b.y + b.h) {
        chain.append(a, e) catch {};
        return true;
    }
    return false;
}

pub fn hitFlow(e: *element.Element, x: f32, y: f32, xf: Xform, chain: *std.ArrayListUnmanaged(*element.Element), a: std.mem.Allocator) bool {
    if (e.hidden or e.has_z) return false;
    if (e.scale != 1 or e.opacity != 1) return hit(e, x, y, xf, chain, a);
    var i = e.kids.items.len;
    while (i > 0) {
        i -= 1;
        if (hitFlow(e.kids.items[i], x, y, xf, chain, a)) {
            chain.append(a, e) catch {};
            return true;
        }
    }
    if (e.pass_through) return false;
    const b = e.node.getRect();
    const lx = (x - xf.tx) / xf.k;
    const ly = (y - xf.ty) / xf.k;
    if (lx >= b.x and lx < b.x + b.w and ly >= b.y and ly < b.y + b.h) {
        chain.append(a, e) catch {};
        return true;
    }
    return false;
}

pub fn appendAncestors(chain: *std.ArrayListUnmanaged(*element.Element), from: ?*element.Element, stop: *element.Element, a: std.mem.Allocator) void {
    var cur = from;
    while (cur) |p| : (cur = p.parent) {
        if (p == stop) break;
        chain.append(a, p) catch {};
    }
    chain.append(a, stop) catch {};
}

pub fn containingBlockRect(e: *const element.Element) layout.Rect {
    if (e.node.style.position == .fixed) {
        return .{ .x = 0, .y = 0, .w = element.viewW, .h = element.viewH };
    }
    var cur = e.parent;
    while (cur) |p| : (cur = p.parent) {
        if (p.node.style.position != .static or p.parent == null) {
            return p.node.getRect();
        }
    }
    return .{ .x = 0, .y = 0, .w = element.viewW, .h = element.viewH };
}

pub fn pointInOverlays(x: f32, y: f32, overlays: []const layout.Rect) bool {
    for (overlays) |o| {
        if (o.w > 0 and o.h > 0 and x >= o.x and x < o.x + o.w and y >= o.y and y < o.y + o.h) return true;
    }
    return false;
}
