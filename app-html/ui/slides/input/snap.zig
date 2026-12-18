const std = @import("std");
const motor = @import("motor");
const ops = motor.deck.ops;
const types = @import("types.zig");

const Box = ops.Box;
const Guide = types.Guide;

pub const Result = struct {
    dx: f32 = 0,
    dy: f32 = 0,
    guides: [types.max_guides]Guide = undefined,
    count: usize = 0,

    fn add(self: *Result, g: Guide) void {
        if (self.count >= types.max_guides) return;
        for (self.guides[0..self.count]) |o| {
            if (o.vertical == g.vertical and @abs(o.pos - g.pos) < 0.01) return;
        }
        self.guides[self.count] = g;
        self.count += 1;
    }
};

fn axisPoints(lo: f32, hi: f32) [3]f32 {
    return .{ lo, (lo + hi) / 2, hi };
}

fn best(targets: []const Box, lo: f32, hi: f32, thr: f32, comptime vertical: bool) ?f32 {
    var out: ?f32 = null;
    var gap = thr;
    const mine = axisPoints(lo, hi);
    for (targets) |t| {
        const tp = if (vertical) axisPoints(t.x0, t.x1) else axisPoints(t.y0, t.y1);
        for (mine) |m| {
            for (tp) |p| {
                const d = p - m;
                if (@abs(d) < gap) {
                    gap = @abs(d);
                    out = d;
                }
            }
        }
    }
    return out;
}

pub fn snapMove(targets: []const Box, box: Box, thr: f32) Result {
    var r = Result{};
    const sx = best(targets, box.x0, box.x1, thr, true);
    const sy = best(targets, box.y0, box.y1, thr, false);
    r.dx = sx orelse 0;
    r.dy = sy orelse 0;
    const moved = Box{ .x0 = box.x0 + r.dx, .y0 = box.y0 + r.dy, .x1 = box.x1 + r.dx, .y1 = box.y1 + r.dy };
    const mx = axisPoints(moved.x0, moved.x1);
    const my = axisPoints(moved.y0, moved.y1);
    for (targets) |t| {
        if (sx != null) {
            for (axisPoints(t.x0, t.x1)) |p| {
                for (mx) |m| {
                    if (@abs(p - m) < 0.01) r.add(.{ .vertical = true, .pos = p, .from = @min(moved.y0, t.y0), .to = @max(moved.y1, t.y1) });
                }
            }
        }
        if (sy != null) {
            for (axisPoints(t.y0, t.y1)) |p| {
                for (my) |m| {
                    if (@abs(p - m) < 0.01) r.add(.{ .vertical = false, .pos = p, .from = @min(moved.x0, t.x0), .to = @max(moved.x1, t.x1) });
                }
            }
        }
    }
    return r;
}

test "snaps the left edge to a target edge within the threshold" {
    const targets = [_]Box{.{ .x0 = 100, .y0 = 0, .x1 = 200, .y1 = 50 }};
    const r = snapMove(&targets, .{ .x0 = 103, .y0 = 300, .x1 = 160, .y1 = 340 }, 6);
    try std.testing.expectApproxEqAbs(@as(f32, -3), r.dx, 0.001);
    try std.testing.expectEqual(@as(f32, 0), r.dy);
    try std.testing.expect(r.count >= 1 and r.guides[0].vertical);
}

test "no snap outside the threshold" {
    const targets = [_]Box{.{ .x0 = 100, .y0 = 0, .x1 = 200, .y1 = 50 }};
    const r = snapMove(&targets, .{ .x0 = 120, .y0 = 300, .x1 = 130, .y1 = 340 }, 6);
    try std.testing.expectEqual(@as(f32, 0), r.dx);
    try std.testing.expectEqual(@as(usize, 0), r.count);
}

test "centers snap to the page center" {
    const targets = [_]Box{.{ .x0 = 0, .y0 = 0, .x1 = 1280, .y1 = 720 }};
    const r = snapMove(&targets, .{ .x0 = 590, .y0 = 100, .x1 = 690, .y1 = 200 }, 6);
    try std.testing.expectApproxEqAbs(@as(f32, 0), r.dx, 0.001);
    try std.testing.expect(r.count >= 1);
    const r2 = snapMove(&targets, .{ .x0 = 593, .y0 = 100, .x1 = 693, .y1 = 200 }, 6);
    try std.testing.expectApproxEqAbs(@as(f32, -3), r2.dx, 0.001);
}
