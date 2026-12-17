const std = @import("std");

pub const Kind = enum(u8) { rect, diamond, ellipse, line, arrow, draw, text, image };

pub const StrokeStyle = enum(u8) { solid, dashed, dotted };

pub const Vec = [2]f32;

pub const Box = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,

    pub fn w(b: Box) f32 {
        return b.x1 - b.x0;
    }

    pub fn h(b: Box) f32 {
        return b.y1 - b.y0;
    }

    pub fn grow(b: Box, d: f32) Box {
        return .{ .x0 = b.x0 - d, .y0 = b.y0 - d, .x1 = b.x1 + d, .y1 = b.y1 + d };
    }

    pub fn join(b: Box, o: Box) Box {
        return .{ .x0 = @min(b.x0, o.x0), .y0 = @min(b.y0, o.y0), .x1 = @max(b.x1, o.x1), .y1 = @max(b.y1, o.y1) };
    }

    pub fn contains(b: Box, o: Box) bool {
        return o.x0 >= b.x0 and o.y0 >= b.y0 and o.x1 <= b.x1 and o.y1 <= b.y1;
    }

    pub fn overlaps(b: Box, o: Box) bool {
        return !(o.x0 > b.x1 or o.x1 < b.x0 or o.y0 > b.y1 or o.y1 < b.y0);
    }

    pub fn from(a: Vec, c: Vec) Box {
        return .{ .x0 = @min(a[0], c[0]), .y0 = @min(a[1], c[1]), .x1 = @max(a[0], c[0]), .y1 = @max(a[1], c[1]) };
    }
};

pub const Style = struct {
    stroke: u32 = 0xFF1B2A3A,
    fill: u32 = 0,
    width: f32 = 2,
    stroke_style: StrokeStyle = .solid,
    round: bool = true,
    font_size: f32 = 20,
    arrow_end: bool = true,
};

/// One item on the board. Box kinds keep their frame in x/y/w/h; line, arrow
/// and draw keep their points relative to x/y. w and h may be negative while a
/// box is being drawn; `normalize` flips them once the drag ends.
pub const Item = struct {
    id: u32 = 0,
    kind: Kind = .rect,
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
    style: Style = .{},
    points: std.ArrayListUnmanaged(Vec) = .{},
    text: std.ArrayListUnmanaged(u8) = .{},
    image: u16 = 0,
    selected: bool = false,
    erasing: bool = false,

    pub fn deinit(self: *Item, a: std.mem.Allocator) void {
        self.points.deinit(a);
        self.text.deinit(a);
    }

    pub fn clone(self: *const Item, a: std.mem.Allocator) !Item {
        var out = self.*;
        out.points = .{};
        out.text = .{};
        errdefer out.deinit(a);
        try out.points.appendSlice(a, self.points.items);
        try out.text.appendSlice(a, self.text.items);
        return out;
    }

    pub fn isPath(self: *const Item) bool {
        return self.kind == .line or self.kind == .arrow or self.kind == .draw;
    }

    pub fn normalize(self: *Item) void {
        if (self.isPath()) return;
        if (self.w < 0) {
            self.x += self.w;
            self.w = -self.w;
        }
        if (self.h < 0) {
            self.y += self.h;
            self.h = -self.h;
        }
    }

    pub fn box(self: *const Item) Box {
        if (self.isPath()) {
            if (self.points.items.len == 0) return .{ .x0 = self.x, .y0 = self.y, .x1 = self.x, .y1 = self.y };
            var b = Box{ .x0 = std.math.floatMax(f32), .y0 = std.math.floatMax(f32), .x1 = -std.math.floatMax(f32), .y1 = -std.math.floatMax(f32) };
            for (self.points.items) |p| {
                b.x0 = @min(b.x0, p[0]);
                b.y0 = @min(b.y0, p[1]);
                b.x1 = @max(b.x1, p[0]);
                b.y1 = @max(b.y1, p[1]);
            }
            return .{ .x0 = b.x0 + self.x, .y0 = b.y0 + self.y, .x1 = b.x1 + self.x, .y1 = b.y1 + self.y };
        }
        return Box.from(.{ self.x, self.y }, .{ self.x + self.w, self.y + self.h });
    }

    pub fn point(self: *const Item, i: usize) Vec {
        const p = self.points.items[i];
        return .{ p[0] + self.x, p[1] + self.y };
    }

    pub fn tooSmall(self: *const Item) bool {
        return switch (self.kind) {
            .rect, .diamond, .ellipse => @abs(self.w) < 2 and @abs(self.h) < 2,
            .line, .arrow => blk: {
                const b = self.box();
                break :blk b.w() < 2 and b.h() < 2;
            },
            .draw => self.points.items.len == 0,
            .text => self.text.items.len == 0,
            .image => false,
        };
    }

    /// True when (px, py) touches the item. Shapes with no fill are only hit on
    /// their outline, as on a real whiteboard; text and images on their frame.
    pub fn hit(self: *const Item, px: f32, py: f32, tol: f32) bool {
        const t = tol + self.style.width / 2;
        const b = self.box();
        if (!b.grow(t).contains(.{ .x0 = px, .y0 = py, .x1 = px, .y1 = py })) return false;
        const filled = (self.style.fill >> 24) != 0;
        switch (self.kind) {
            .text, .image => return true,
            .rect => {
                if (filled) return true;
                const inside = px > b.x0 + t and px < b.x1 - t and py > b.y0 + t and py < b.y1 - t;
                return !inside;
            },
            .ellipse => {
                const rx = @max(b.w() / 2, 0.5);
                const ry = @max(b.h() / 2, 0.5);
                const dx = px - (b.x0 + rx);
                const dy = py - (b.y0 + ry);
                const n = @sqrt((dx * dx) / (rx * rx) + (dy * dy) / (ry * ry));
                const dist = (n - 1) * @min(rx, ry);
                if (filled and n <= 1) return true;
                return @abs(dist) <= t;
            },
            .diamond => {
                const c = diamondPoints(b);
                if (filled and insidePolygon(&c, px, py)) return true;
                for (0..4) |i| {
                    if (segDist(.{ px, py }, c[i], c[(i + 1) % 4]) <= t) return true;
                }
                return false;
            },
            .line, .arrow, .draw => {
                const n = self.points.items.len;
                if (n == 1) return dist2(.{ px, py }, self.point(0)) <= t * t;
                var i: usize = 0;
                while (i + 1 < n) : (i += 1) {
                    if (segDist(.{ px, py }, self.point(i), self.point(i + 1)) <= t) return true;
                }
                return false;
            },
        }
    }
};

pub fn diamondPoints(b: Box) [4]Vec {
    const cx = (b.x0 + b.x1) / 2;
    const cy = (b.y0 + b.y1) / 2;
    return .{ .{ cx, b.y0 }, .{ b.x1, cy }, .{ cx, b.y1 }, .{ b.x0, cy } };
}

pub fn dist2(a: Vec, b: Vec) f32 {
    const dx = a[0] - b[0];
    const dy = a[1] - b[1];
    return dx * dx + dy * dy;
}

pub fn segDist(p: Vec, a: Vec, b: Vec) f32 {
    const bax = b[0] - a[0];
    const bay = b[1] - a[1];
    const len2 = bax * bax + bay * bay;
    var t: f32 = 0;
    if (len2 > 1e-9) t = std.math.clamp(((p[0] - a[0]) * bax + (p[1] - a[1]) * bay) / len2, 0, 1);
    return @sqrt(dist2(p, .{ a[0] + bax * t, a[1] + bay * t }));
}

pub fn insidePolygon(pts: []const Vec, px: f32, py: f32) bool {
    var inside = false;
    var j = pts.len - 1;
    for (pts, 0..) |p, i| {
        const q = pts[j];
        if ((p[1] > py) != (q[1] > py)) {
            const x = (q[0] - p[0]) * (py - p[1]) / (q[1] - p[1]) + p[0];
            if (px < x) inside = !inside;
        }
        j = i;
    }
    return inside;
}

pub fn snap(v: f32, grid: f32) f32 {
    if (grid <= 0) return v;
    return @round(v / grid) * grid;
}

/// Angle snap for lines drawn with Shift: the end point moves to the nearest
/// multiple of 15 degrees around the start.
pub fn snapAngle(from: Vec, to: Vec) Vec {
    const dx = to[0] - from[0];
    const dy = to[1] - from[1];
    const len = @sqrt(dx * dx + dy * dy);
    if (len < 1e-6) return to;
    const step = std.math.pi / 12.0;
    const ang = @round(std.math.atan2(dy, dx) / step) * step;
    return .{ from[0] + @cos(ang) * len, from[1] + @sin(ang) * len };
}

pub const Handle = enum(u8) { none, n, s, e, w, ne, nw, se, sw };

pub fn handlePos(b: Box, hd: Handle) Vec {
    const cx = (b.x0 + b.x1) / 2;
    const cy = (b.y0 + b.y1) / 2;
    return switch (hd) {
        .none => .{ cx, cy },
        .n => .{ cx, b.y0 },
        .s => .{ cx, b.y1 },
        .e => .{ b.x1, cy },
        .w => .{ b.x0, cy },
        .ne => .{ b.x1, b.y0 },
        .nw => .{ b.x0, b.y0 },
        .se => .{ b.x1, b.y1 },
        .sw => .{ b.x0, b.y1 },
    };
}

pub const all_handles = [_]Handle{ .nw, .n, .ne, .e, .se, .s, .sw, .w };

/// Resizes a frame by dragging one handle to (px, py). `keep` keeps the
/// original aspect ratio (Shift).
pub fn resizeBox(orig: Box, hd: Handle, px: f32, py: f32, keep: bool) Box {
    var b = orig;
    switch (hd) {
        .n => b.y0 = py,
        .s => b.y1 = py,
        .e => b.x1 = px,
        .w => b.x0 = px,
        .ne => {
            b.x1 = px;
            b.y0 = py;
        },
        .nw => {
            b.x0 = px;
            b.y0 = py;
        },
        .se => {
            b.x1 = px;
            b.y1 = py;
        },
        .sw => {
            b.x0 = px;
            b.y1 = py;
        },
        .none => {},
    }
    if (keep and orig.w() > 0 and orig.h() > 0) {
        const ratio = orig.w() / orig.h();
        const corner = hd == .ne or hd == .nw or hd == .se or hd == .sw;
        if (corner) {
            const nw = b.x1 - b.x0;
            const nh = b.y1 - b.y0;
            if (@abs(nw) / ratio > @abs(nh)) {
                const want = std.math.copysign(@abs(nw) / ratio, nh);
                if (hd == .ne or hd == .nw) b.y0 = b.y1 - want else b.y1 = b.y0 + want;
            } else {
                const want = std.math.copysign(@abs(nh) * ratio, nw);
                if (hd == .nw or hd == .sw) b.x0 = b.x1 - want else b.x1 = b.x0 + want;
            }
        }
    }
    return b;
}

pub const Scene = struct {
    items: std.ArrayListUnmanaged(Item) = .{},
    next_id: u32 = 1,

    pub fn deinit(self: *Scene, a: std.mem.Allocator) void {
        for (self.items.items) |*it| it.deinit(a);
        self.items.deinit(a);
    }

    pub fn clone(self: *const Scene, a: std.mem.Allocator) !Scene {
        var out = Scene{ .next_id = self.next_id };
        errdefer out.deinit(a);
        try out.items.ensureTotalCapacity(a, self.items.items.len);
        for (self.items.items) |*it| out.items.appendAssumeCapacity(try it.clone(a));
        return out;
    }

    pub fn add(self: *Scene, a: std.mem.Allocator, item: Item) !*Item {
        var it = item;
        it.id = self.next_id;
        self.next_id += 1;
        try self.items.append(a, it);
        return &self.items.items[self.items.items.len - 1];
    }

    pub fn byId(self: *Scene, id: u32) ?*Item {
        for (self.items.items) |*it| if (it.id == id) return it;
        return null;
    }

    pub fn topAt(self: *Scene, px: f32, py: f32, tol: f32) ?*Item {
        var i = self.items.items.len;
        while (i > 0) {
            i -= 1;
            if (self.items.items[i].hit(px, py, tol)) return &self.items.items[i];
        }
        return null;
    }

    pub fn selectedCount(self: *const Scene) usize {
        var n: usize = 0;
        for (self.items.items) |it| {
            if (it.selected) n += 1;
        }
        return n;
    }

    pub fn firstSelected(self: *Scene) ?*Item {
        for (self.items.items) |*it| if (it.selected) return it;
        return null;
    }

    pub fn selectionBox(self: *const Scene) ?Box {
        var out: ?Box = null;
        for (self.items.items) |*it| {
            if (!it.selected) continue;
            const b = it.box();
            out = if (out) |o| o.join(b) else b;
        }
        return out;
    }

    pub fn clearSelection(self: *Scene) void {
        for (self.items.items) |*it| it.selected = false;
    }

    pub fn selectAll(self: *Scene) void {
        for (self.items.items) |*it| it.selected = true;
    }

    pub fn removeWhere(self: *Scene, a: std.mem.Allocator, comptime field: []const u8) usize {
        var removed: usize = 0;
        var i: usize = 0;
        while (i < self.items.items.len) {
            if (@field(self.items.items[i], field)) {
                var it = self.items.orderedRemove(i);
                it.deinit(a);
                removed += 1;
            } else i += 1;
        }
        return removed;
    }

    pub fn removeId(self: *Scene, a: std.mem.Allocator, id: u32) void {
        for (self.items.items, 0..) |*it, i| {
            if (it.id != id) continue;
            var gone = self.items.orderedRemove(i);
            gone.deinit(a);
            return;
        }
    }

    pub fn moveSelected(self: *Scene, dx: f32, dy: f32) void {
        for (self.items.items) |*it| {
            if (!it.selected) continue;
            it.x += dx;
            it.y += dy;
        }
    }

    /// Moves the selected items to the top of the stack (front) or the
    /// bottom (back), keeping their order among themselves.
    pub fn restack(self: *Scene, a: std.mem.Allocator, front: bool) !void {
        var picked = std.ArrayListUnmanaged(Item){};
        defer picked.deinit(a);
        var rest = std.ArrayListUnmanaged(Item){};
        defer rest.deinit(a);
        for (self.items.items) |it| {
            if (it.selected) try picked.append(a, it) else try rest.append(a, it);
        }
        self.items.clearRetainingCapacity();
        if (front) {
            self.items.appendSliceAssumeCapacity(rest.items);
            self.items.appendSliceAssumeCapacity(picked.items);
        } else {
            self.items.appendSliceAssumeCapacity(picked.items);
            self.items.appendSliceAssumeCapacity(rest.items);
        }
    }
};

/// Undo stack of whole-scene snapshots. A board holds a few hundred items at
/// most, so a deep copy per committed change is simpler and safer than diffs.
pub const History = struct {
    undo: std.ArrayListUnmanaged(Scene) = .{},
    redo: std.ArrayListUnmanaged(Scene) = .{},
    pub const limit = 80;

    pub fn deinit(self: *History, a: std.mem.Allocator) void {
        for (self.undo.items) |*s| s.deinit(a);
        for (self.redo.items) |*s| s.deinit(a);
        self.undo.deinit(a);
        self.redo.deinit(a);
    }

    /// Records `before` (the scene as it was before a change). Takes
    /// ownership of it.
    pub fn push(self: *History, a: std.mem.Allocator, before: Scene) void {
        var b = before;
        for (self.redo.items) |*s| s.deinit(a);
        self.redo.clearRetainingCapacity();
        if (self.undo.items.len >= limit) {
            var old = self.undo.orderedRemove(0);
            old.deinit(a);
        }
        self.undo.append(a, b) catch b.deinit(a);
    }

    pub fn step(self: *History, a: std.mem.Allocator, scene: *Scene, back: bool) bool {
        const from = if (back) &self.undo else &self.redo;
        const to = if (back) &self.redo else &self.undo;
        if (from.items.len == 0) return false;
        const snap_scene = from.pop().?;
        to.append(a, scene.*) catch {
            scene.deinit(a);
        };
        scene.* = snap_scene;
        return true;
    }
};

const testing = std.testing;

test "outline-only shapes are hit on the edge, filled ones inside too" {
    var r = Item{ .kind = .rect, .x = 0, .y = 0, .w = 100, .h = 60 };
    try testing.expect(r.hit(0, 30, 2));
    try testing.expect(!r.hit(50, 30, 2));
    r.style.fill = 0xFFFF0000;
    try testing.expect(r.hit(50, 30, 2));
    try testing.expect(!r.hit(150, 30, 2));

    var e = Item{ .kind = .ellipse, .x = 0, .y = 0, .w = 100, .h = 50 };
    try testing.expect(e.hit(100, 25, 2));
    try testing.expect(!e.hit(50, 25, 2));

    var d = Item{ .kind = .diamond, .x = 0, .y = 0, .w = 100, .h = 100 };
    try testing.expect(d.hit(25, 25, 2));
    try testing.expect(!d.hit(50, 50, 2));
    d.style.fill = 0xFF00FF00;
    try testing.expect(d.hit(50, 50, 2));
    try testing.expect(!d.hit(5, 5, 2));
}

test "paths are hit near their segments" {
    const a = testing.allocator;
    var l = Item{ .kind = .line, .x = 10, .y = 10 };
    defer l.deinit(a);
    try l.points.append(a, .{ 0, 0 });
    try l.points.append(a, .{ 100, 0 });
    try testing.expect(l.hit(60, 11, 3));
    try testing.expect(!l.hit(60, 30, 3));
    const b = l.box();
    try testing.expectEqual(@as(f32, 110), b.x1);
}

test "snap and angle snap" {
    try testing.expectEqual(@as(f32, 40), snap(47, 20));
    try testing.expectEqual(@as(f32, 60), snap(51, 20));
    const p = snapAngle(.{ 0, 0 }, .{ 100, 3 });
    try testing.expectApproxEqAbs(@as(f32, 0), p[1], 0.001);
}

test "resize keeps aspect with shift" {
    const b = resizeBox(.{ .x0 = 0, .y0 = 0, .x1 = 100, .y1 = 50 }, .se, 200, 60, true);
    try testing.expectApproxEqAbs(@as(f32, 2), b.w() / b.h(), 0.001);
}

test "history undo and redo restore the scene" {
    const a = testing.allocator;
    var scene = Scene{};
    defer scene.deinit(a);
    var hist = History{};
    defer hist.deinit(a);
    hist.push(a, try scene.clone(a));
    _ = try scene.add(a, .{ .kind = .rect, .w = 10, .h = 10 });
    try testing.expectEqual(@as(usize, 1), scene.items.items.len);
    try testing.expect(hist.step(a, &scene, true));
    try testing.expectEqual(@as(usize, 0), scene.items.items.len);
    try testing.expect(hist.step(a, &scene, false));
    try testing.expectEqual(@as(usize, 1), scene.items.items.len);
}

test "restack moves the selection to the front and back" {
    const a = testing.allocator;
    var scene = Scene{};
    defer scene.deinit(a);
    _ = try scene.add(a, .{ .kind = .rect });
    _ = try scene.add(a, .{ .kind = .ellipse });
    scene.items.items[0].selected = true;
    try scene.restack(a, true);
    try testing.expectEqual(Kind.rect, scene.items.items[1].kind);
    try scene.restack(a, false);
    try testing.expectEqual(Kind.rect, scene.items.items[0].kind);
}
