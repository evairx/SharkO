const std = @import("std");
const r = @import("../renderer.zig");
const raster_mod = @import("../raster.zig");
const irect = raster_mod.irect;

const damage_max_rects = 16;
const damage_gap = 8;
const merge_max_waste: i64 = 4096;

pub fn colorEql(a: r.Color, b: r.Color) bool {
    return a.r == b.r and a.g == b.g and a.b == b.b and a.a == b.a;
}

pub fn alignUp256(n: i32) i32 {
    return (n + 255) & ~@as(i32, 255);
}

pub fn hasAtlasOps(ops: []const r.Op) bool {
    for (ops) |o| {
        if (o.kind == .upload or o.kind == .clear_atlas) return true;
    }
    return false;
}

pub fn hashQuads(a: std.mem.Allocator, dst: *std.ArrayListUnmanaged(u64), verts: []const f32) std.ArrayListUnmanaged(u64) {
    dst.clearRetainingCapacity();
    var i: usize = 0;
    while (i + r.floats_per_quad <= verts.len) : (i += r.floats_per_quad) {
        const words: *align(4) const [12]u64 = @ptrCast(&verts[i]);
        var h: u64 = 14695981039346656037;
        for (words.*) |word| h = (h ^ word) *% 1099511628211;
        dst.append(a, h) catch {};
    }
    return dst.*;
}

pub fn quadBox(q: []const f32) irect {
    return .{
        .x0 = @intFromFloat(@floor(q[0])),
        .y0 = @intFromFloat(@floor(q[1])),
        .x1 = @intFromFloat(@ceil(q[2])),
        .y1 = @intFromFloat(@ceil(q[3])),
    };
}

pub fn innerConstBox(q: []const f32, bx: f32, by: f32, inset: f32) irect {
    return .{
        .x0 = @intFromFloat(@ceil(@as(f64, q[0]) + @as(f64, @floatCast((-q[8] + inset - q[4]) / bx)) - 0.5)),
        .y0 = @intFromFloat(@ceil(@as(f64, q[1]) + @as(f64, @floatCast((-q[9] + inset - q[5]) / by)) - 0.5)),
        .x1 = @as(i32, @intFromFloat(@floor(@as(f64, q[0]) + @as(f64, @floatCast((q[8] - inset - q[4]) / bx)) - 0.5))) + 1,
        .y1 = @as(i32, @intFromFloat(@floor(@as(f64, q[1]) + @as(f64, @floatCast((q[9] - inset - q[5]) / by)) - 0.5))) + 1,
    };
}

pub fn near(a: irect, b: irect, gap: i32) bool {
    return a.x0 - gap < b.x1 and b.x0 - gap < a.x1 and a.y0 - gap < b.y1 and b.y0 - gap < a.y1;
}

pub fn touchOrOverlap(a: irect, b: irect) bool {
    return a.x0 <= b.x1 and b.x0 <= a.x1 and a.y0 <= b.y1 and b.y0 <= a.y1;
}

pub fn clampRects(rs: *std.ArrayListUnmanaged(irect), width: i32, height: i32) void {
    var n: usize = 0;
    for (rs.items) |r0| {
        var rr = r0;
        rr.x0 = @max(rr.x0, 0);
        rr.y0 = @max(rr.y0, 0);
        rr.x1 = @min(rr.x1, width);
        rr.y1 = @min(rr.y1, height);
        if (!rr.empty()) {
            rs.items[n] = rr;
            n += 1;
        }
    }
    rs.shrinkRetainingCapacity(n);
}

pub fn splitOverlaps(a: std.mem.Allocator, rs: *std.ArrayListUnmanaged(irect)) void {
    var i: usize = 0;
    while (i < rs.items.len) : (i += 1) {
        var j = i + 1;
        while (j < rs.items.len) {
            const inter = rs.items[i].intersect(rs.items[j]);
            if (inter.empty()) {
                j += 1;
                continue;
            }
            if (inter.eql(rs.items[i])) {
                rs.items[i] = rs.items[j];
                rs.items[j] = rs.items[rs.items.len - 1];
                rs.shrinkRetainingCapacity(rs.items.len - 1);
                j = i + 1;
                continue;
            }
            const b = rs.items[j];
            var pieces: [4]irect = undefined;
            var np: usize = 0;
            if (inter.y0 > b.y0) {
                pieces[np] = .{ .x0 = b.x0, .y0 = b.y0, .x1 = b.x1, .y1 = inter.y0 };
                np += 1;
            }
            if (b.y1 > inter.y1) {
                pieces[np] = .{ .x0 = b.x0, .y0 = inter.y1, .x1 = b.x1, .y1 = b.y1 };
                np += 1;
            }
            if (inter.x0 > b.x0) {
                pieces[np] = .{ .x0 = b.x0, .y0 = inter.y0, .x1 = inter.x0, .y1 = inter.y1 };
                np += 1;
            }
            if (b.x1 > inter.x1) {
                pieces[np] = .{ .x0 = inter.x1, .y0 = inter.y0, .x1 = b.x1, .y1 = inter.y1 };
                np += 1;
            }
            if (np == 0) {
                rs.items[j] = rs.items[rs.items.len - 1];
                rs.shrinkRetainingCapacity(rs.items.len - 1);
                continue;
            }
            rs.items[j] = pieces[0];
            var k: usize = 1;
            while (k < np) : (k += 1) rs.append(a, pieces[k]) catch {};
            j += 1;
        }
    }
}

pub fn resolvePartialClips(a: std.mem.Allocator, dst: *std.ArrayListUnmanaged(irect), rs: *std.ArrayListUnmanaged(irect), width: i32, height: i32) std.ArrayListUnmanaged(irect) {
    clampRects(rs, width, height);

    var changed = true;
    while (changed) {
        changed = false;
        var i: usize = 0;
        while (i < rs.items.len) : (i += 1) {
            var j = i + 1;
            while (j < rs.items.len) {
                if (!touchOrOverlap(rs.items[i], rs.items[j])) {
                    j += 1;
                    continue;
                }
                const u = rs.items[i].union_(rs.items[j]);
                const inter = rs.items[i].intersect(rs.items[j]);
                const inter_area: i64 = if (!inter.empty()) inter.area() else 0;
                const waste = u.area() - rs.items[i].area() - rs.items[j].area() + inter_area;
                if (waste == 0) {
                    rs.items[i] = u;
                    rs.items[j] = rs.items[rs.items.len - 1];
                    rs.shrinkRetainingCapacity(rs.items.len - 1);
                    changed = true;
                } else {
                    j += 1;
                }
            }
        }
    }

    splitOverlaps(a, rs);
    dst.appendSlice(a, rs.items) catch {};
    return dst.*;
}

pub fn mergeRects(a: std.mem.Allocator, dst: *std.ArrayListUnmanaged(irect), rs: *std.ArrayListUnmanaged(irect), width: i32, height: i32) std.ArrayListUnmanaged(irect) {
    clampRects(rs, width, height);

    var changed = true;
    while (changed) {
        changed = false;
        var i: usize = 0;
        while (i < rs.items.len) : (i += 1) {
            var j = i + 1;
            while (j < rs.items.len) {
                if (!near(rs.items[i], rs.items[j], damage_gap)) {
                    j += 1;
                    continue;
                }
                const u = rs.items[i].union_(rs.items[j]);
                const inter = rs.items[i].intersect(rs.items[j]);
                var inter_area: i64 = 0;
                if (!inter.empty()) inter_area = inter.area();
                const waste = u.area() - rs.items[i].area() - rs.items[j].area() + inter_area;
                if (waste <= merge_max_waste) {
                    rs.items[i] = u;
                    rs.items[j] = rs.items[rs.items.len - 1];
                    rs.shrinkRetainingCapacity(rs.items.len - 1);
                    changed = true;
                } else {
                    j += 1;
                }
            }
        }
    }

    splitOverlaps(a, rs);

    if (rs.items.len > damage_max_rects) {
        var u = rs.items[0];
        for (rs.items[1..]) |rr| u = u.union_(rr);
        rs.clearRetainingCapacity();
        rs.append(a, u) catch {};
    }

    dst.appendSlice(a, rs.items) catch {};
    return dst.*;
}
