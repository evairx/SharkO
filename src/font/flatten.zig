const std = @import("std");
const font = @import("../font.zig");
const Error = font.Error;
const GPoint = font.GPoint;

pub const Vec2 = struct {
    x: f32,
    y: f32,
    pub fn sub(self: Vec2, ox: f32, oy: f32) Vec2 {
        return .{ .x = self.x - ox, .y = self.y - oy };
    }
};

pub fn flattenContour(a: std.mem.Allocator, segs: *std.ArrayListUnmanaged(Vec2), pts: []const GPoint, s: f32) Error!void {
    const n = pts.len;
    if (n < 2) return;
    const pt = struct {
        fn f(p: GPoint, sc: f32) Vec2 {
            return .{ .x = p.x * sc, .y = -p.y * sc };
        }
    }.f;
    const mid = struct {
        fn f(x: Vec2, y: Vec2) Vec2 {
            return .{ .x = (x.x + y.x) / 2, .y = (x.y + y.y) / 2 };
        }
    }.f;

    var first: Vec2 = undefined;
    var begin: usize = 0;
    var count: usize = 0;
    if (pts[0].on) {
        first = pt(pts[0], s);
        begin = 1;
        count = n - 1;
    } else if (pts[n - 1].on) {
        first = pt(pts[n - 1], s);
        begin = 0;
        count = n - 1;
    } else {
        first = mid(pt(pts[0], s), pt(pts[n - 1], s));
        begin = 0;
        count = n;
    }

    var cur = first;
    var ctrl: Vec2 = undefined;
    var have_ctrl = false;
    var k: usize = 0;
    while (k < count) : (k += 1) {
        var idx = begin + k;
        if (idx >= n) idx -= n;
        const p = pt(pts[idx], s);
        if (pts[idx].on) {
            if (have_ctrl) {
                try flattenQuad(a, segs, cur, ctrl, p);
                cur = p;
                have_ctrl = false;
            } else {
                try segs.append(a, cur);
                try segs.append(a, p);
                cur = p;
            }
            continue;
        }
        if (have_ctrl) {
            const m = mid(ctrl, p);
            try flattenQuad(a, segs, cur, ctrl, m);
            cur = m;
        }
        ctrl = p;
        have_ctrl = true;
    }
    if (have_ctrl) {
        try flattenQuad(a, segs, cur, ctrl, first);
        cur = first;
    }
    if (cur.x != first.x or cur.y != first.y) {
        try segs.append(a, cur);
        try segs.append(a, first);
    }
}

pub fn flattenQuad(a: std.mem.Allocator, segs: *std.ArrayListUnmanaged(Vec2), p0: Vec2, p1: Vec2, p2: Vec2) Error!void {
    const ddx = p0.x - 2 * p1.x + p2.x;
    const ddy = p0.y - 2 * p1.y + p2.y;
    const dd: f64 = @sqrt(@as(f64, ddx * ddx + ddy * ddy));
    var n: usize = @intFromFloat(@ceil(@sqrt(dd / (4 * 0.05))));
    n = @max(1, @min(n, 64));
    var prev = p0;
    var i: usize = 1;
    while (i <= n) : (i += 1) {
        var p: Vec2 = undefined;
        if (i == n) {
            p = p2;
        } else {
            const t: f32 = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
            const u = 1 - t;
            p = .{
                .x = u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x,
                .y = u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y,
            };
        }
        try segs.append(a, prev);
        try segs.append(a, p);
        prev = p;
    }
}

pub const Accum = struct {
    w: usize,
    h: usize,
    stride: usize,
    a: []f32,

    pub fn init(a: std.mem.Allocator, w: usize, h: usize) Error!Accum {
        const stride = w + 2;
        const buf = a.alloc(f32, stride * h + 2) catch return Error.OutOfMemory;
        @memset(buf, 0);
        return .{ .w = w, .h = h, .stride = stride, .a = buf };
    }
    pub fn deinit(self: *Accum, a: std.mem.Allocator) void {
        a.free(self.a);
    }

    pub fn line(self: *Accum, p0_in: Vec2, p1_in: Vec2) void {
        var p0 = p0_in;
        var p1 = p1_in;
        if (p0.y == p1.y) return;
        var dir: f32 = 1;
        if (p0.y > p1.y) {
            dir = -1;
            const t = p0;
            p0 = p1;
            p1 = t;
        }
        const dxdy = (p1.x - p0.x) / (p1.y - p0.y);
        var x = p0.x;
        if (p0.y < 0) x -= p0.y * dxdy;
        const y_start: usize = @intCast(@max(0, @as(i32, @intFromFloat(@floor(p0.y)))));
        const y_end: usize = @intCast(@min(@as(i32, @intCast(self.h)), @as(i32, @intFromFloat(@ceil(p1.y)))));
        const maxx: f32 = @floatFromInt(self.w);
        var y = y_start;
        while (y < y_end) : (y += 1) {
            const row = y * self.stride;
            const fy: f32 = @floatFromInt(y);
            const dy = @min(fy + 1, p1.y) - @max(fy, p0.y);
            const xnext = x + dxdy * dy;
            const d = dy * dir;
            var x0 = x;
            var x1 = xnext;
            if (x0 > x1) {
                const t = x0;
                x0 = x1;
                x1 = t;
            }
            x0 = @max(0, @min(x0, maxx));
            x1 = @max(0, @min(x1, maxx));
            const x0floor = @floor(x0);
            const x0i: usize = @intCast(@as(i32, @intFromFloat(x0floor)));
            const x1ceil = @ceil(x1);
            const x1i: usize = @intCast(@as(i32, @intFromFloat(x1ceil)));
            if (x1i <= x0i + 1) {
                const xmf = 0.5 * (x0 + x1) - x0floor;
                self.a[row + x0i] += d - d * xmf;
                self.a[row + x0i + 1] += d * xmf;
            } else {
                const s = 1 / (x1 - x0);
                const x0f = x0 - x0floor;
                const a0 = 0.5 * s * (1 - x0f) * (1 - x0f);
                const x1f = x1 - x1ceil + 1;
                const am = 0.5 * s * x1f * x1f;
                self.a[row + x0i] += d * a0;
                if (x1i == x0i + 2) {
                    self.a[row + x0i + 1] += d * (1 - a0 - am);
                } else {
                    const a1 = s * (1.5 - x0f);
                    self.a[row + x0i + 1] += d * (a1 - a0);
                    var xi = x0i + 2;
                    while (xi < x1i - 1) : (xi += 1) self.a[row + xi] += d * s;
                    const a2 = a1 + @as(f32, @floatFromInt(x1i - x0i - 3)) * s;
                    self.a[row + x1i - 1] += d * (1 - a2 - am);
                }
                self.a[row + x1i] += d * am;
            }
            x = xnext;
        }
    }

    pub fn coverage(self: *Accum, out: []u8) void {
        var y: usize = 0;
        while (y < self.h) : (y += 1) {
            const row = self.a[y * self.stride .. y * self.stride + self.w];
            const dst = out[y * self.w .. (y + 1) * self.w];
            var acc: f32 = 0;
            for (row, 0..) |v, x| {
                acc += v;
                var c = acc;
                if (c < 0) c = -c;
                if (c > 1) c = 1;
                dst[x] = sharpenCoverage(c);
            }
        }
    }
};

pub fn sharpenCoverage(coverage: f32) u8 {
    const value: i32 = @intFromFloat(coverage * 255 + 0.5);
    if (value <= 24) return 0;
    if (value >= 231) return 255;
    return @intCast(@divTrunc((value - 24) * 255 + 103, 207));
}
