const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;

pub const Vec = [2]f32;
pub const Pts = std.ArrayListUnmanaged(Vec);

pub const Px = struct { r: f32 = 0, g: f32 = 0, b: f32 = 0, a: f32 = 0 };

pub fn unpack(argb: u32, mul: f32) Px {
    const a = @as(f32, @floatFromInt((argb >> 24) & 0xFF)) / 255 * mul;
    return .{
        .r = @as(f32, @floatFromInt((argb >> 16) & 0xFF)) / 255 * a,
        .g = @as(f32, @floatFromInt((argb >> 8) & 0xFF)) / 255 * a,
        .b = @as(f32, @floatFromInt(argb & 0xFF)) / 255 * a,
        .a = a,
    };
}

fn mix(p: Px, q: Px, t: f32) Px {
    return .{ .r = p.r + (q.r - p.r) * t, .g = p.g + (q.g - p.g) * t, .b = p.b + (q.b - p.b) * t, .a = p.a + (q.a - p.a) * t };
}

pub fn arc(a: std.mem.Allocator, out: *Pts, cx: f32, cy: f32, rx: f32, ry: f32, from: f32, to: f32, steps: usize) void {
    if (rx <= 0.01 or ry <= 0.01) {
        out.append(a, .{ cx, cy }) catch {};
        return;
    }
    var i: usize = 0;
    while (i <= steps) : (i += 1) {
        const t = from + (to - from) * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        out.append(a, .{ cx + @cos(t) * rx, cy + @sin(t) * ry }) catch {};
    }
}

pub fn outline(a: std.mem.Allocator, out: *Pts, kind: model.ShapeKind, ox: f32, oy: f32, w: f32, h: f32, radii: model.Radii) void {
    out.clearRetainingCapacity();
    const pi = std.math.pi;
    switch (kind) {
        .ellipse => arc(a, out, ox + w / 2, oy + h / 2, w / 2, h / 2, 0, 2 * pi, 72),
        .rect => {
            const r = radii.clamped(w, h);
            arc(a, out, ox + r.tl, oy + r.tl, r.tl, r.tl, pi, 1.5 * pi, 10);
            arc(a, out, ox + w - r.tr, oy + r.tr, r.tr, r.tr, 1.5 * pi, 2 * pi, 10);
            arc(a, out, ox + w - r.br, oy + h - r.br, r.br, r.br, 0, 0.5 * pi, 10);
            arc(a, out, ox + r.bl, oy + h - r.bl, r.bl, r.bl, 0.5 * pi, pi, 10);
        },
        else => {
            var buf: [24][2]f32 = undefined;
            for (model.outline(kind, &buf)) |p| out.append(a, .{ ox + p[0] * w, oy + p[1] * h }) catch {};
        },
    }
}

pub const Paint = struct {
    fill: model.Fill = .none,
    alpha: f32 = 1,
    w: f32 = 1,
    h: f32 = 1,
    ox: f32 = 0,
    oy: f32 = 0,

    fn at(self: *const Paint, x: f32, y: f32) Px {
        switch (self.fill) {
            .none => return .{},
            .solid => |c| return unpack(c, self.alpha),
            .gradient => |g| {
                if (g.count == 0) return .{};
                const px = x - self.ox - self.w / 2;
                const py = y - self.oy - self.h / 2;
                var t: f32 = 0;
                if (g.kind == .linear) {
                    const ang = g.angle * std.math.rad_per_deg;
                    const dx = @sin(ang);
                    const dy = -@cos(ang);
                    const len = @abs(self.w * dx) + @abs(self.h * dy);
                    t = (px * dx + py * dy) / @max(len, 0.001) + 0.5;
                } else {
                    const rx = self.w / 2 * std.math.sqrt2;
                    const ry = self.h / 2 * std.math.sqrt2;
                    t = @sqrt((px / rx) * (px / rx) + (py / ry) * (py / ry));
                }
                return stopAt(&g, std.math.clamp(t, 0, 1), self.alpha);
            },
        }
    }
};

fn stopAt(g: *const model.Gradient, t: f32, alpha: f32) Px {
    const n = @min(g.count, model.max_stops);
    if (n == 1 or t <= g.stops[0].pos) return unpack(g.stops[0].color, alpha);
    var i: usize = 1;
    while (i < n) : (i += 1) {
        const a = g.stops[i - 1];
        const b = g.stops[i];
        if (t <= b.pos) {
            const span = b.pos - a.pos;
            const k = if (span > 0.0001) (t - a.pos) / span else 1;
            return mix(unpack(a.color, alpha), unpack(b.color, alpha), k);
        }
    }
    return unpack(g.stops[n - 1].color, alpha);
}

pub const Canvas = struct {
    a: std.mem.Allocator,
    px: []u8,
    w: usize,
    h: usize,
    cov: []f32,

    pub fn clear(self: *Canvas) void {
        @memset(self.px, 0);
    }

    fn blend(self: *Canvas, x: usize, y: usize, c: Px, k: f32) void {
        if (k <= 0.002 or c.a <= 0) return;
        const i = (y * self.w + x) * 4;
        const d = self.px[i .. i + 4];
        const inv = 1 - c.a * k;
        const nb = c.b * k * 255 + @as(f32, @floatFromInt(d[0])) * inv;
        const ng = c.g * k * 255 + @as(f32, @floatFromInt(d[1])) * inv;
        const nr = c.r * k * 255 + @as(f32, @floatFromInt(d[2])) * inv;
        const na = c.a * k * 255 + @as(f32, @floatFromInt(d[3])) * inv;
        d[0] = @intFromFloat(std.math.clamp(nb + 0.5, 0, 255));
        d[1] = @intFromFloat(std.math.clamp(ng + 0.5, 0, 255));
        d[2] = @intFromFloat(std.math.clamp(nr + 0.5, 0, 255));
        d[3] = @intFromFloat(std.math.clamp(na + 0.5, 0, 255));
    }

    pub fn fillPoly(self: *Canvas, pts: []const Vec, paint: *const Paint) void {
        if (pts.len < 3) return;
        var y0: f32 = std.math.floatMax(f32);
        var y1: f32 = -std.math.floatMax(f32);
        for (pts) |p| {
            y0 = @min(y0, p[1]);
            y1 = @max(y1, p[1]);
        }
        const ya: usize = @intFromFloat(std.math.clamp(@floor(y0), 0, @as(f32, @floatFromInt(self.h))));
        const yb: usize = @intFromFloat(std.math.clamp(@ceil(y1), 0, @as(f32, @floatFromInt(self.h))));
        var xs: [256]f32 = undefined;
        var y = ya;
        while (y < yb) : (y += 1) {
            @memset(self.cov, 0);
            var touched = false;
            var sub: usize = 0;
            while (sub < 4) : (sub += 1) {
                const sy = @as(f32, @floatFromInt(y)) + 0.125 + 0.25 * @as(f32, @floatFromInt(sub));
                var n: usize = 0;
                var j = pts.len - 1;
                for (pts, 0..) |p, i| {
                    const q = pts[j];
                    j = i;
                    if ((p[1] > sy) == (q[1] > sy)) continue;
                    if (n >= xs.len) break;
                    xs[n] = p[0] + (sy - p[1]) / (q[1] - p[1]) * (q[0] - p[0]);
                    n += 1;
                }
                std.mem.sort(f32, xs[0..n], {}, std.sort.asc(f32));
                var k: usize = 0;
                while (k + 1 < n) : (k += 2) {
                    self.span(xs[k], xs[k + 1]);
                    touched = true;
                }
            }
            if (!touched) continue;
            for (self.cov, 0..) |c, x| {
                if (c <= 0) continue;
                self.blend(x, y, paint.at(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5), @min(c, 1));
            }
        }
    }

    fn span(self: *Canvas, xa_in: f32, xb_in: f32) void {
        const wf: f32 = @floatFromInt(self.w);
        const xa = std.math.clamp(xa_in, 0, wf);
        const xb = std.math.clamp(xb_in, 0, wf);
        if (xb <= xa) return;
        const ia: usize = @intFromFloat(@floor(xa));
        const ib: usize = @intFromFloat(@min(@floor(xb), wf - 1));
        if (ia == ib) {
            self.cov[ia] += (xb - xa) * 0.25;
            return;
        }
        self.cov[ia] += (@as(f32, @floatFromInt(ia + 1)) - xa) * 0.25;
        var x = ia + 1;
        while (x < ib) : (x += 1) self.cov[x] += 0.25;
        if (ib < self.w) self.cov[ib] += (xb - @as(f32, @floatFromInt(ib))) * 0.25;
    }

    pub fn stroke(self: *Canvas, pa: Vec, pb: Vec, line: model.Line, scale: f32, alpha: f32, along: f32) void {
        const half = @max(line.width * scale, 0.75) / 2;
        const c = unpack(line.color, alpha);
        const dx = pb[0] - pa[0];
        const dy = pb[1] - pa[1];
        const len2 = dx * dx + dy * dy;
        const len = @sqrt(len2);
        const x0 = @max(@floor(@min(pa[0], pb[0]) - half - 1), 0);
        const y0 = @max(@floor(@min(pa[1], pb[1]) - half - 1), 0);
        const x1 = @min(@ceil(@max(pa[0], pb[0]) + half + 1), @as(f32, @floatFromInt(self.w)));
        const y1 = @min(@ceil(@max(pa[1], pb[1]) + half + 1), @as(f32, @floatFromInt(self.h)));
        if (x1 <= x0 or y1 <= y0) return;
        const unit = @max(line.width * scale, 1);
        const on_len: f32 = switch (line.dash) {
            .solid => 0,
            .dash => unit * 4,
            .dot => unit,
        };
        const period: f32 = switch (line.dash) {
            .solid => 0,
            .dash => unit * 7,
            .dot => unit * 2,
        };
        var y: usize = @intFromFloat(y0);
        while (y < @as(usize, @intFromFloat(y1))) : (y += 1) {
            var x: usize = @intFromFloat(x0);
            while (x < @as(usize, @intFromFloat(x1))) : (x += 1) {
                const px = @as(f32, @floatFromInt(x)) + 0.5 - pa[0];
                const py = @as(f32, @floatFromInt(y)) + 0.5 - pa[1];
                const t = if (len2 > 0.0001) std.math.clamp((px * dx + py * dy) / len2, 0, 1) else 0;
                const ex = px - dx * t;
                const ey = py - dy * t;
                const d = @sqrt(ex * ex + ey * ey) - half;
                var k = std.math.clamp(0.5 - d, 0, 1);
                if (k <= 0) continue;
                if (period > 0) {
                    const s = along + t * len;
                    if (@mod(s, period) > on_len) k = 0;
                }
                self.blend(x, y, c, k);
            }
        }
    }

    pub fn strokeRing(self: *Canvas, pts: []const Vec, lines: []const model.Line, scale: f32, alpha: f32) void {
        if (pts.len < 2 or lines.len == 0) return;
        var along: f32 = 0;
        for (pts, 0..) |p, i| {
            const q = pts[(i + 1) % pts.len];
            const line = lines[@min(i, lines.len - 1)];
            if (line.visible()) self.stroke(p, q, line, scale, alpha, along);
            along += @sqrt((q[0] - p[0]) * (q[0] - p[0]) + (q[1] - p[1]) * (q[1] - p[1]));
        }
    }
};
