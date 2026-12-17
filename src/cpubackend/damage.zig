const std = @import("std");
const r = @import("../renderer.zig");
const raster_mod = @import("../raster.zig");
const rects = @import("rects.zig");
const cpubackend = @import("../cpubackend.zig");
const irect = raster_mod.irect;
const quadBox = rects.quadBox;
const innerConstBox = rects.innerConstBox;
const mergeRects = rects.mergeRects;
const Backend = cpubackend.Backend;

pub fn diff(self: *Backend, dst: *std.ArrayListUnmanaged(irect), prev_q: []const f32, prev_h: []const u64, cur_q: []const f32, cur_h: []const u64, width: i32, height: i32) void {
    self.diffRects(prev_q, prev_h, cur_q, cur_h, width, height);
    if (self.dmg_rects.items.len == 0) return;
    const merged = mergeRects(self.a, dst, &self.dmg_rects, width, height);
    dst.* = merged;
}

pub fn emitPairOrDelta(self: *Backend, p: []const f32, c: []const f32, width: i32, height: i32) void {
    if (!self.emitRectDelta(p, c, width, height)) {
        self.appendQuadBox(p, width, height);
        self.appendQuadBox(c, width, height);
    }
}

pub fn appendQuadBox(self: *Backend, q: []const f32, width: i32, height: i32) void {
    var rc = irect{
        .x0 = @intFromFloat(@floor(q[0])),
        .y0 = @intFromFloat(@floor(q[1])),
        .x1 = @intFromFloat(@ceil(q[2])),
        .y1 = @intFromFloat(@ceil(q[3])),
    };
    rc.x0 = @max(rc.x0, 0);
    rc.y0 = @max(rc.y0, 0);
    rc.x1 = @min(rc.x1, width);
    rc.y1 = @min(rc.y1, height);
    if (!rc.empty()) self.dmg_rects.append(self.a, rc) catch {};
}

pub fn emitRectDelta(self: *Backend, p: []const f32, c: []const f32, width: i32, height: i32) bool {
    if (p[11] != 0 or c[11] != 0 or p[10] != c[10]) return false;
    var k: usize = 12;
    while (k < 24) : (k += 1) if (p[k] != c[k]) return false;
    if (!(p[2] > p[0] and p[3] > p[1] and c[2] > c[0] and c[3] > c[1])) return false;
    const pbx = (p[6] - p[4]) / (p[2] - p[0]);
    const pby = (p[7] - p[5]) / (p[3] - p[1]);
    const cbx = (c[6] - c[4]) / (c[2] - c[0]);
    const cby = (c[7] - c[5]) / (c[3] - c[1]);
    if (!(pbx > 0 and pby > 0 and pbx == cbx and pby == cby)) return false;

    const bp = quadBox(p);
    const bc = quadBox(c);
    var u = bp.union_(bc);
    u.x0 = @max(u.x0, 0);
    u.y0 = @max(u.y0, 0);
    u.x1 = @min(u.x1, width);
    u.y1 = @min(u.y1, height);
    if (u.empty()) return true;

    const max_r = @max(@max(p[12], p[13]), @max(p[14], p[15]));
    const inset = @max(max_r, p[10]) + 1;
    var com = innerConstBox(p, pbx, pby, inset).intersect(innerConstBox(c, cbx, cby, inset));
    if (com.empty()) return false;

    if (p[10] == 0 and max_r == 0 and pbx == 1 and pby == 1) {
        const left_same = p[0] == c[0] and p[4] + p[8] == c[4] + c[8];
        const right_same = p[2] == c[2] and p[6] - p[8] == c[6] - c[8];
        const top_same = p[1] == c[1] and p[5] + p[9] == c[5] + c[9];
        const bot_same = p[3] == c[3] and p[7] - p[9] == c[7] - c[9];
        if (left_same and (!right_same or p[8] == c[8])) com.x0 = @min(bp.x0, bc.x0);
        if (right_same and (!left_same or p[8] == c[8])) com.x1 = @max(bp.x1, bc.x1);
        if (top_same and (!bot_same or p[9] == c[9])) com.y0 = @min(bp.y0, bc.y0);
        if (bot_same and (!top_same or p[9] == c[9])) com.y1 = @max(bp.y1, bc.y1);
    }
    com = com.intersect(u);
    if (com.empty()) return false;

    if (com.y0 > u.y0) self.dmg_rects.append(self.a, .{ .x0 = u.x0, .y0 = u.y0, .x1 = u.x1, .y1 = com.y0 }) catch {};
    if (u.y1 > com.y1) self.dmg_rects.append(self.a, .{ .x0 = u.x0, .y0 = com.y1, .x1 = u.x1, .y1 = u.y1 }) catch {};
    if (com.x0 > u.x0) self.dmg_rects.append(self.a, .{ .x0 = u.x0, .y0 = com.y0, .x1 = com.x0, .y1 = com.y1 }) catch {};
    if (u.x1 > com.x1) self.dmg_rects.append(self.a, .{ .x0 = com.x1, .y0 = com.y0, .x1 = u.x1, .y1 = com.y1 }) catch {};
    return true;
}

pub fn diffRects(self: *Backend, prev_q: []const f32, prev_h: []const u64, cur_q: []const f32, cur_h: []const u64, width: i32, height: i32) void {
    self.dmg_rects.clearRetainingCapacity();
    const n_prev = prev_h.len;
    const n_cur = cur_h.len;
    const n_min = @min(n_prev, n_cur);
    var pre: usize = 0;
    while (pre < n_min and prev_h[pre] == cur_h[pre]) pre += 1;
    if (pre == n_prev and pre == n_cur) return;
    var suf: usize = 0;
    const rem_min = @min(n_prev - pre, n_cur - pre);
    while (suf < rem_min and prev_h[n_prev - 1 - suf] == cur_h[n_cur - 1 - suf]) suf += 1;
    var prev_end = n_prev - suf;
    var cur_end = n_cur - suf;

    const qslice = struct {
        fn f(arr: []const f32, i: usize) []const f32 {
            return arr[i * r.floats_per_quad .. (i + 1) * r.floats_per_quad];
        }
    }.f;

    if (prev_end == cur_end) {
        var i = pre;
        while (i < cur_end) : (i += 1) {
            if (prev_h[i] == cur_h[i]) continue;
            self.emitPairOrDelta(qslice(prev_q, i), qslice(cur_q, i), width, height);
        }
        return;
    }

    while (pre < prev_end and pre < cur_end) {
        if (prev_h[pre] == cur_h[pre]) {
            pre += 1;
            continue;
        }
        if (!self.emitRectDelta(qslice(prev_q, pre), qslice(cur_q, pre), width, height)) break;
        pre += 1;
    }
    while (prev_end > pre and cur_end > pre) {
        if (prev_h[prev_end - 1] == cur_h[cur_end - 1]) {
            prev_end -= 1;
            cur_end -= 1;
            continue;
        }
        if (!self.emitRectDelta(qslice(prev_q, prev_end - 1), qslice(cur_q, cur_end - 1), width, height)) break;
        prev_end -= 1;
        cur_end -= 1;
    }

    if (pre == prev_end) {
        var i = pre;
        while (i < cur_end) : (i += 1) self.appendQuadBox(cur_q[i * r.floats_per_quad ..], width, height);
        return;
    }
    if (pre == cur_end) {
        var i = pre;
        while (i < prev_end) : (i += 1) self.appendQuadBox(prev_q[i * r.floats_per_quad ..], width, height);
        return;
    }
    if (prev_end - pre == 1 and cur_end - pre == 1) {
        self.appendQuadBox(cur_q[pre * r.floats_per_quad ..], width, height);
        self.appendQuadBox(prev_q[pre * r.floats_per_quad ..], width, height);
        return;
    }

    self.mp.clearRetainingCapacity();
    self.mc.clearRetainingCapacity();
    var i = pre;
    while (i < prev_end) : (i += 1) {
        const gop = self.mp.getOrPut(self.a, prev_h[i]) catch break;
        if (!gop.found_existing) gop.value_ptr.* = 0;
        gop.value_ptr.* += 1;
    }
    i = pre;
    while (i < cur_end) : (i += 1) {
        const gop = self.mc.getOrPut(self.a, cur_h[i]) catch break;
        if (!gop.found_existing) gop.value_ptr.* = 0;
        gop.value_ptr.* += 1;
    }
    i = pre;
    while (i < cur_end) : (i += 1) {
        const x = cur_h[i];
        if (self.mp.get(x)) |v| {
            if (v > 0) {
                self.mp.put(self.a, x, v - 1) catch {};
                continue;
            }
        }
        self.appendQuadBox(cur_q[i * r.floats_per_quad ..], width, height);
    }
    i = pre;
    while (i < prev_end) : (i += 1) {
        const x = prev_h[i];
        if (self.mc.get(x)) |v| {
            if (v > 0) {
                self.mc.put(self.a, x, v - 1) catch {};
                continue;
            }
        }
        self.appendQuadBox(prev_q[i * r.floats_per_quad ..], width, height);
    }
}
