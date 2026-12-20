//! Elements the assistant adds come in instead of popping up: each fades in
//! while it rises a few units into place, on the same easing curves as the
//! editor's menus. Only the live editor draws it (not thumbnails or the
//! exported file), and only for a moment after the element was added.

const std = @import("std");
const motion = @import("../../motion.zig");

pub const duration_ms: i64 = 460;
/// How far below its place an element starts, in slide units.
pub const rise: f32 = 16;
const cap = 32;

pub const Fx = struct { alpha: f32, dy: f32 };

const Item = struct { slide: usize, id: u32, t0: i64 };

pub const Appear = struct {
    items: [cap]Item = undefined,
    n: usize = 0,

    /// Element `id` on slide `slide` was just added at `now` (ns).
    pub fn add(self: *Appear, slide: usize, id: u32, now: i64) void {
        self.prune(now);
        for (self.items[0..self.n]) |*it| {
            if (it.slide == slide and it.id == id) {
                it.t0 = now;
                return;
            }
        }
        if (self.n == cap) {
            std.mem.copyForwards(Item, self.items[0 .. cap - 1], self.items[1..cap]);
            self.n -= 1;
        }
        self.items[self.n] = .{ .slide = slide, .id = id, .t0 = now };
        self.n += 1;
    }

    /// How element `id` is drawn at `now`, or null when it is settled.
    pub fn sample(self: *const Appear, slide: usize, id: u32, now: i64) ?Fx {
        for (self.items[0..self.n]) |it| {
            if (it.slide != slide or it.id != id) continue;
            return fxAt(now - it.t0);
        }
        return null;
    }

    /// Something is still coming in (the editor keeps repainting).
    pub fn active(self: *const Appear, now: i64) bool {
        for (self.items[0..self.n]) |it| {
            if (now - it.t0 < duration_ms * std.time.ns_per_ms) return true;
        }
        return false;
    }

    pub fn prune(self: *Appear, now: i64) void {
        var keep: usize = 0;
        for (self.items[0..self.n]) |it| {
            if (now - it.t0 >= duration_ms * std.time.ns_per_ms) continue;
            self.items[keep] = it;
            keep += 1;
        }
        self.n = keep;
    }

    pub fn clear(self: *Appear) void {
        self.n = 0;
    }
};

/// The look `elapsed` ns after the element was added: null once settled.
pub fn fxAt(elapsed: i64) ?Fx {
    const total = duration_ms * std.time.ns_per_ms;
    if (elapsed >= total) return null;
    const t = std.math.clamp(@as(f32, @floatFromInt(@max(elapsed, 0))) / @as(f32, @floatFromInt(total)), 0, 1);
    return .{
        .alpha = motion.ease(.power2_out, std.math.clamp(t * 1.35, 0, 1)),
        .dy = (1 - motion.ease(.expo_out, t)) * rise,
    };
}

test "an added element fades in from below and settles in place" {
    const start = fxAt(0).?;
    try std.testing.expectEqual(@as(f32, 0), start.alpha);
    try std.testing.expectApproxEqAbs(rise, start.dy, 0.001);
    const mid = fxAt(duration_ms * std.time.ns_per_ms / 2).?;
    try std.testing.expect(mid.alpha > 0.5 and mid.alpha <= 1);
    try std.testing.expect(mid.dy > 0 and mid.dy < rise / 2);
    try std.testing.expect(fxAt(duration_ms * std.time.ns_per_ms) == null);
}

test "the list tracks each element once and forgets settled ones" {
    var ap = Appear{};
    ap.add(0, 7, 0);
    ap.add(0, 7, 10);
    ap.add(1, 7, 20);
    try std.testing.expectEqual(@as(usize, 2), ap.n);
    try std.testing.expect(ap.sample(0, 7, 30) != null);
    try std.testing.expect(ap.sample(0, 8, 30) == null);
    try std.testing.expect(ap.active(30));
    const later = 30 + duration_ms * std.time.ns_per_ms;
    try std.testing.expect(!ap.active(later));
    ap.prune(later);
    try std.testing.expectEqual(@as(usize, 0), ap.n);
}
