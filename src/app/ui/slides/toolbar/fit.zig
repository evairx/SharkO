const std = @import("std");

pub const Area = struct {
    x0: f32 = 0,
    y0: f32 = 0,
    x1: f32 = 0,
    y1: f32 = 0,

    pub fn width(a: Area) f32 {
        return a.x1 - a.x0;
    }

    pub fn height(a: Area) f32 {
        return a.y1 - a.y0;
    }

    pub fn valid(a: Area) bool {
        return a.x1 > a.x0 and a.y1 > a.y0;
    }

    pub fn intersect(a: Area, o: Area) Area {
        return .{ .x0 = @max(a.x0, o.x0), .y0 = @max(a.y0, o.y0), .x1 = @min(a.x1, o.x1), .y1 = @min(a.y1, o.y1) };
    }
};

pub const slide_inset: f32 = 8;

pub fn span(v: f32, len: f32, lo: f32, hi: f32) f32 {
    if (len >= hi - lo) return lo + (hi - lo - len) / 2;
    return std.math.clamp(v, lo, hi - len);
}

pub fn slideArea(slide: Area, window: Area) Area {
    const inner = Area{ .x0 = slide.x0 + slide_inset, .y0 = slide.y0 + slide_inset, .x1 = slide.x1 - slide_inset, .y1 = slide.y1 - slide_inset };
    const a = inner.intersect(window);
    return if (a.valid()) a else window;
}

pub const Spot = struct { x: f32, y: f32, flipped: bool };

/// Where the element's bar goes: centered over the element (`center` is
/// the middle of its box), kept inside the area, above it or flipped under.
pub fn bar(a: Area, w: f32, h: f32, gap: f32, center: f32, box_top: f32, box_bottom: f32) Spot {
    const x = span(center - w / 2, w, a.x0, a.x1);
    const above = box_top - gap - h;
    if (above >= a.y0 and above + h <= a.y1) return .{ .x = x, .y = above, .flipped = false };
    const under = box_bottom + gap;
    if (under >= a.y0 and under + h <= a.y1) return .{ .x = x, .y = under, .flipped = true };
    return .{ .x = x, .y = span(above, h, a.y0, a.y1), .flipped = false };
}

fn fitsBelow(a: Area, bottom: f32, h: f32, gap: f32) ?f32 {
    const y = bottom + gap;
    return if (y >= a.y0 and y + h <= a.y1) y else null;
}

fn fitsAbove(a: Area, top: f32, h: f32, gap: f32) ?f32 {
    const y = top - gap - h;
    return if (y >= a.y0 and y + h <= a.y1) y else null;
}

pub fn popup(slide: Area, window: Area, x: f32, w: f32, h: f32, gap: f32, anchor_top: f32, anchor_bottom: f32) Spot {
    for ([_]Area{ slide, window }) |a| {
        const px = span(x, w, a.x0, a.x1);
        if (fitsBelow(a, anchor_bottom, h, gap)) |y| return .{ .x = px, .y = y, .flipped = false };
        if (fitsAbove(a, anchor_top, h, gap)) |y| return .{ .x = px, .y = y, .flipped = true };
    }
    return .{ .x = span(x, w, slide.x0, slide.x1), .y = anchor_bottom + gap, .flipped = false };
}

pub fn tip(a: Area, x: f32, w: f32, h: f32, gap: f32, top: f32, bottom: f32) Spot {
    const px = span(x, w, a.x0, a.x1);
    const above = top - gap - h;
    if (above >= a.y0) return .{ .x = px, .y = above, .flipped = false };
    return .{ .x = px, .y = bottom + gap, .flipped = true };
}

const testing = std.testing;
const slide_area = Area{ .x0 = 100, .y0 = 80, .x1 = 900, .y1 = 530 };
const window_area = Area{ .x0 = 16, .y0 = 44, .x1 = 1350, .y1 = 700 };

test "span keeps a box inside the edges and centers it when it is too wide" {
    try testing.expectEqual(@as(f32, 100), span(40, 200, 100, 900));
    try testing.expectEqual(@as(f32, 700), span(850, 200, 100, 900));
    try testing.expectEqual(@as(f32, 300), span(300, 200, 100, 900));
    try testing.expectEqual(@as(f32, 50), span(0, 200, 100, 200));
}

test "the bar stays inside the slide on the left and right edges" {
    const l = bar(slide_area, 500, 46, 10, 20, 300, 340);
    try testing.expectEqual(@as(f32, 100), l.x);
    const r = bar(slide_area, 500, 46, 10, 820, 300, 340);
    try testing.expectEqual(@as(f32, 400), r.x);
    try testing.expectEqual(@as(f32, 244), r.y);
    try testing.expect(!r.flipped);
}

test "the bar is centered over the element when there is room" {
    const c = bar(slide_area, 200, 46, 10, 500, 300, 340);
    try testing.expectEqual(@as(f32, 400), c.x);
    const near_left = bar(slide_area, 200, 46, 10, 150, 300, 340);
    try testing.expectEqual(@as(f32, 100), near_left.x);
}

test "the bar flips under the element at the top of the slide" {
    const p = bar(slide_area, 500, 46, 10, 300, 90, 140);
    try testing.expect(p.flipped);
    try testing.expectEqual(@as(f32, 150), p.y);
}

test "the bar stays inside the slide when the element leaves through the bottom or the top" {
    const low = bar(slide_area, 500, 46, 10, 300, 700, 760);
    try testing.expectEqual(@as(f32, 484), low.y);
    const high = bar(slide_area, 500, 46, 10, 300, -60, 20);
    try testing.expectEqual(@as(f32, 80), high.y);
    const full = bar(slide_area, 500, 46, 10, 300, 82, 528);
    try testing.expectEqual(@as(f32, 80), full.y);
}

test "the slide area keeps the window margins and an inset" {
    const a = slideArea(.{ .x0 = 0, .y0 = 30, .x1 = 1000, .y1 = 600 }, window_area);
    try testing.expectEqual(@as(f32, 16), a.x0);
    try testing.expectEqual(@as(f32, 44), a.y0);
    try testing.expectEqual(@as(f32, 992), a.x1);
    try testing.expectEqual(@as(f32, 592), a.y1);
    const gone = slideArea(.{ .x0 = 2000, .y0 = 30, .x1 = 2500, .y1 = 600 }, window_area);
    try testing.expectEqual(window_area, gone);
}

test "a popup opens below, then above, inside the slide before it uses the window" {
    const down = popup(slide_area, window_area, 880, 256, 200, 8, 100, 146);
    try testing.expectEqual(@as(f32, 644), down.x);
    try testing.expectEqual(@as(f32, 154), down.y);
    try testing.expect(!down.flipped);
    const up = popup(slide_area, window_area, 300, 256, 200, 8, 420, 466);
    try testing.expectEqual(@as(f32, 212), up.y);
    try testing.expect(up.flipped);
    const tall = popup(slide_area, window_area, 300, 256, 320, 8, 250, 296);
    try testing.expectEqual(@as(f32, 304), tall.y);
    try testing.expect(!tall.flipped);
}

test "a tooltip stays over the slide horizontally and drops under the bar at the top" {
    const t = tip(slide_area, 60, 80, 28, 2, 90, 136);
    try testing.expectEqual(@as(f32, 100), t.x);
    try testing.expect(t.flipped);
    try testing.expectEqual(@as(f32, 138), t.y);
}
