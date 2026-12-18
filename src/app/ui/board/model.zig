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
    /// 0..1, applied to stroke and fill alike.
    opacity: f32 = 1,
    /// Corner radius in board units for rectangles. Negative means the
    /// automatic one that follows `round`.
    radius: f32 = -1,
};

/// How strongly a point touches an item: `edge` for its outline, ink or
/// frame, `inside` for the empty middle of an unfilled closed shape.
pub const Hit = enum(u8) { none, inside, edge };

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
    /// Turn in radians around the frame's centre. Paths bake their turn into
    /// their points, so it only applies to frames.
    rot: f32 = 0,
    /// Items sharing a non-zero group id are picked together.
    group: u32 = 0,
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

    pub fn canRotate(self: *const Item) bool {
        return switch (self.kind) {
            .rect, .diamond, .ellipse, .image => true,
            else => false,
        };
    }

    pub fn center(self: *const Item) Vec {
        const b = self.box();
        return .{ (b.x0 + b.x1) / 2, (b.y0 + b.y1) / 2 };
    }

    /// A board point seen in the item's own unturned frame.
    pub fn toLocal(self: *const Item, p: Vec) Vec {
        if (self.rot == 0 or !self.canRotate()) return p;
        return rotateAround(p, self.center(), -self.rot);
    }

    /// A point of the unturned frame placed on the board.
    pub fn toWorld(self: *const Item, p: Vec) Vec {
        if (self.rot == 0 or !self.canRotate()) return p;
        return rotateAround(p, self.center(), self.rot);
    }

    /// Box that holds the item as drawn, turn included.
    pub fn bounds(self: *const Item) Box {
        const b = self.box();
        if (self.rot == 0 or !self.canRotate()) return b;
        const c = @cos(self.rot);
        const sn = @sin(self.rot);
        const hw = b.w() / 2;
        const hh = b.h() / 2;
        const ex = @abs(c) * hw + @abs(sn) * hh;
        const ey = @abs(sn) * hw + @abs(c) * hh;
        const cx = (b.x0 + b.x1) / 2;
        const cy = (b.y0 + b.y1) / 2;
        return .{ .x0 = cx - ex, .y0 = cy - ey, .x1 = cx + ex, .y1 = cy + ey };
    }

    /// Corner radius in board units.
    pub fn cornerRadius(self: *const Item) f32 {
        const b = self.box();
        const half = @min(b.w(), b.h()) / 2;
        if (self.style.radius >= 0) return @min(self.style.radius, half);
        return if (self.style.round) @min(@min(b.w(), b.h()) * 0.25, 32) else 0;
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

    /// True when (px, py) touches the item, outline or inside.
    pub fn hit(self: *const Item, px: f32, py: f32, tol: f32) bool {
        return self.hitKind(px, py, tol) != .none;
    }

    /// Closed shapes count inside as well as on their outline, as in a
    /// design tool; the inside of an unfilled one is a weaker hit so items
    /// drawn within it can still be picked.
    pub fn hitKind(self: *const Item, wx: f32, wy: f32, tol: f32) Hit {
        const t = tol + self.style.width / 2;
        const lp = self.toLocal(.{ wx, wy });
        const px = lp[0];
        const py = lp[1];
        const b = self.box();
        if (!b.grow(t).contains(.{ .x0 = px, .y0 = py, .x1 = px, .y1 = py })) return .none;
        const filled = (self.style.fill >> 24) != 0;
        const soft: Hit = if (filled) .edge else .inside;
        switch (self.kind) {
            .text, .image => return .edge,
            .rect => {
                const inside = px > b.x0 + t and px < b.x1 - t and py > b.y0 + t and py < b.y1 - t;
                return if (inside) soft else .edge;
            },
            .ellipse => {
                const rx = @max(b.w() / 2, 0.5);
                const ry = @max(b.h() / 2, 0.5);
                const dx = px - (b.x0 + rx);
                const dy = py - (b.y0 + ry);
                const n = @sqrt((dx * dx) / (rx * rx) + (dy * dy) / (ry * ry));
                const dist = (n - 1) * @min(rx, ry);
                if (@abs(dist) <= t) return .edge;
                return if (n <= 1) soft else .none;
            },
            .diamond => {
                const c = diamondPoints(b);
                for (0..4) |i| {
                    if (segDist(.{ px, py }, c[i], c[(i + 1) % 4]) <= t) return .edge;
                }
                return if (insidePolygon(&c, px, py)) soft else .none;
            },
            .line, .arrow, .draw => {
                const n = self.points.items.len;
                if (n == 1) return if (dist2(.{ px, py }, self.point(0)) <= t * t) .edge else .none;
                var i: usize = 0;
                while (i + 1 < n) : (i += 1) {
                    if (segDist(.{ px, py }, self.point(i), self.point(i + 1)) <= t) return .edge;
                }
                return .none;
            },
        }
    }
};

pub fn rotateAround(p: Vec, c: Vec, ang: f32) Vec {
    const cs = @cos(ang);
    const sn = @sin(ang);
    const dx = p[0] - c[0];
    const dy = p[1] - c[1];
    return .{ c[0] + dx * cs - dy * sn, c[1] + dx * sn + dy * cs };
}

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

pub const Handle = enum(u8) { none, n, s, e, w, ne, nw, se, sw, rot };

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
        .rot => .{ cx, b.y0 },
    };
}

pub const all_handles = [_]Handle{ .nw, .n, .ne, .e, .se, .s, .sw, .w };

/// Resizes a frame by dragging one handle to (px, py). `keep` keeps the
/// original aspect ratio (Shift) and `from_center` grows both sides at once
/// (Alt). The result may be flipped when the handle crosses the other side.
pub fn resizeBox(orig: Box, hd: Handle, px: f32, py: f32, keep: bool, from_center: bool) Box {
    const mx: f32 = switch (hd) {
        .e, .ne, .se => 1,
        .w, .nw, .sw => -1,
        else => 0,
    };
    const my: f32 = switch (hd) {
        .s, .se, .sw => 1,
        .n, .ne, .nw => -1,
        else => 0,
    };
    const ow = orig.w();
    const oh = orig.h();
    const cx = (orig.x0 + orig.x1) / 2;
    const cy = (orig.y0 + orig.y1) / 2;
    var nw = ow;
    var nh = oh;
    if (mx != 0) {
        const fixed = if (from_center) cx else if (mx > 0) orig.x0 else orig.x1;
        const d = (px - fixed) * mx;
        nw = if (from_center) 2 * d else d;
    }
    if (my != 0) {
        const fixed = if (from_center) cy else if (my > 0) orig.y0 else orig.y1;
        const d = (py - fixed) * my;
        nh = if (from_center) 2 * d else d;
    }
    if (keep and ow > 0 and oh > 0) {
        const sx = nw / ow;
        const sy = nh / oh;
        if (mx != 0 and my != 0) {
            const k = @max(@abs(sx), @abs(sy));
            nw = std.math.copysign(ow * k, sx);
            nh = std.math.copysign(oh * k, sy);
        } else if (mx != 0) {
            nh = oh * @abs(sx);
        } else if (my != 0) {
            nw = ow * @abs(sy);
        }
    }
    var b = orig;
    if (mx == 0 or from_center) {
        b.x0 = cx - nw / 2;
        b.x1 = cx + nw / 2;
    } else if (mx > 0) {
        b.x1 = orig.x0 + nw;
    } else {
        b.x0 = orig.x1 - nw;
    }
    if (my == 0 or from_center) {
        b.y0 = cy - nh / 2;
        b.y1 = cy + nh / 2;
    } else if (my > 0) {
        b.y1 = orig.y0 + nh;
    } else {
        b.y0 = orig.y1 - nh;
    }
    if (mx > 0 and !from_center and nw < 0) std.mem.swap(f32, &b.x0, &b.x1);
    if (mx < 0 and !from_center and nw < 0) std.mem.swap(f32, &b.x0, &b.x1);
    if (my > 0 and !from_center and nh < 0) std.mem.swap(f32, &b.y0, &b.y1);
    if (my < 0 and !from_center and nh < 0) std.mem.swap(f32, &b.y0, &b.y1);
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

    /// The item under (px, py): ink, outlines and filled shapes first, then
    /// the empty middle of an unfilled shape.
    pub fn topAt(self: *Scene, px: f32, py: f32, tol: f32) ?*Item {
        var soft: ?*Item = null;
        var i = self.items.items.len;
        while (i > 0) {
            i -= 1;
            switch (self.items.items[i].hitKind(px, py, tol)) {
                .edge => return &self.items.items[i],
                .inside => {
                    if (soft == null) soft = &self.items.items[i];
                },
                .none => {},
            }
        }
        return soft;
    }

    /// Selects every item that shares a group with a selected one.
    pub fn spreadGroups(self: *Scene) void {
        for (self.items.items) |*it| {
            if (!it.selected or it.group == 0) continue;
            for (self.items.items) |*o| {
                if (o.group == it.group) o.selected = true;
            }
        }
    }

    pub fn setSelected(self: *Scene, it: *Item, on: bool) void {
        if (it.group == 0) {
            it.selected = on;
            return;
        }
        const g = it.group;
        for (self.items.items) |*o| {
            if (o.group == g) o.selected = on;
        }
    }

    pub fn newGroupId(self: *const Scene) u32 {
        var m: u32 = 0;
        for (self.items.items) |it| m = @max(m, it.group);
        return m + 1;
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
            const b = it.bounds();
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

test "closed shapes are hit inside, unfilled ones more weakly" {
    var r = Item{ .kind = .rect, .x = 0, .y = 0, .w = 100, .h = 60 };
    try testing.expectEqual(Hit.edge, r.hitKind(0, 30, 2));
    try testing.expectEqual(Hit.inside, r.hitKind(50, 30, 2));
    r.style.fill = 0xFFFF0000;
    try testing.expectEqual(Hit.edge, r.hitKind(50, 30, 2));
    try testing.expect(!r.hit(150, 30, 2));

    const e = Item{ .kind = .ellipse, .x = 0, .y = 0, .w = 100, .h = 50 };
    try testing.expectEqual(Hit.edge, e.hitKind(100, 25, 2));
    try testing.expectEqual(Hit.inside, e.hitKind(50, 25, 2));
    try testing.expect(!e.hit(2, 2, 1));

    var d = Item{ .kind = .diamond, .x = 0, .y = 0, .w = 100, .h = 100 };
    try testing.expectEqual(Hit.edge, d.hitKind(25, 25, 2));
    try testing.expectEqual(Hit.inside, d.hitKind(50, 50, 2));
    try testing.expect(!d.hit(5, 5, 2));
}

test "a turned rectangle is hit in its own frame" {
    const r = Item{ .kind = .rect, .x = 0, .y = 0, .w = 200, .h = 20, .rot = std.math.pi / 2.0 };
    // Turned a quarter, the long side runs up and down through the centre.
    try testing.expect(r.hit(100, 90, 1));
    try testing.expect(!r.hit(10, 10, 1));
    const b = r.bounds();
    try testing.expectApproxEqAbs(@as(f32, 20), b.w(), 0.01);
}

test "topAt prefers an item drawn inside an empty frame" {
    const a = testing.allocator;
    var scene = Scene{};
    defer scene.deinit(a);
    _ = try scene.add(a, .{ .kind = .rect, .x = 50, .y = 50, .w = 20, .h = 20, .style = .{ .fill = 0xFF000000 } });
    _ = try scene.add(a, .{ .kind = .rect, .x = 0, .y = 0, .w = 200, .h = 200 });
    try testing.expectEqual(@as(u32, 1), scene.topAt(60, 60, 1).?.id);
    try testing.expectEqual(@as(u32, 2), scene.topAt(150, 150, 1).?.id);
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
    const b = resizeBox(.{ .x0 = 0, .y0 = 0, .x1 = 100, .y1 = 50 }, .se, 200, 60, true, false);
    try testing.expectApproxEqAbs(@as(f32, 2), b.w() / b.h(), 0.001);
    const c = resizeBox(.{ .x0 = 0, .y0 = 0, .x1 = 100, .y1 = 50 }, .e, 150, 0, false, true);
    try testing.expectApproxEqAbs(@as(f32, -50), c.x0, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 150), c.x1, 0.001);
    const d = resizeBox(.{ .x0 = 0, .y0 = 0, .x1 = 100, .y1 = 50 }, .nw, 20, 10, false, false);
    try testing.expectApproxEqAbs(@as(f32, 20), d.x0, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 100), d.x1, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 10), d.y0, 0.001);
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
