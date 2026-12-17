const std = @import("std");
const attrs_impl = @import("attrs.zig");
const svg = @import("../svg.zig");
const isSpace = attrs_impl.isSpace;
const parseSimpleFloat = attrs_impl.parseSimpleFloat;
const Point = svg.Point;
const Subpath = svg.Subpath;
const Transform = svg.Transform;

pub fn addEllipse(a: std.mem.Allocator, cx: f32, cy: f32, rx: f32, ry: f32, xf: Transform, dst: *std.ArrayListUnmanaged(Subpath)) !void {
    const segs: usize = 36;
    var sp = Subpath{ .closed = true };
    errdefer sp.points.deinit(a);
    var i: usize = 0;
    while (i < segs) : (i += 1) {
        const ang = @as(f32, @floatFromInt(i)) * (2.0 * std.math.pi / @as(f32, @floatFromInt(segs)));
        try sp.points.append(a, xf.apply(cx + rx * @cos(ang), cy + ry * @sin(ang)));
    }
    try dst.append(a, sp);
}

pub fn addRect(a: std.mem.Allocator, x: f32, y: f32, rw: f32, rh: f32, rx_in: f32, ry_in: f32, xf: Transform, dst: *std.ArrayListUnmanaged(Subpath)) !void {
    const rx = @min(rx_in, rw * 0.5);
    const ry = @min(ry_in, rh * 0.5);
    var sp = Subpath{ .closed = true };
    errdefer sp.points.deinit(a);
    if (rx <= 0 or ry <= 0) {
        try sp.points.append(a, xf.apply(x, y));
        try sp.points.append(a, xf.apply(x + rw, y));
        try sp.points.append(a, xf.apply(x + rw, y + rh));
        try sp.points.append(a, xf.apply(x, y + rh));
    } else {
        const corners = [_]struct { cx: f32, cy: f32, a0: f32, a1: f32 }{
            .{ .cx = x + rw - rx, .cy = y + ry, .a0 = -std.math.pi * 0.5, .a1 = 0 },
            .{ .cx = x + rw - rx, .cy = y + rh - ry, .a0 = 0, .a1 = std.math.pi * 0.5 },
            .{ .cx = x + rx, .cy = y + rh - ry, .a0 = std.math.pi * 0.5, .a1 = std.math.pi },
            .{ .cx = x + rx, .cy = y + ry, .a0 = std.math.pi, .a1 = std.math.pi * 1.5 },
        };
        const steps: usize = 8;
        for (corners) |c| {
            var i: usize = 0;
            while (i <= steps) : (i += 1) {
                const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
                const ang = c.a0 + t * (c.a1 - c.a0);
                try sp.points.append(a, xf.apply(c.cx + rx * @cos(ang), c.cy + ry * @sin(ang)));
            }
        }
    }
    try dst.append(a, sp);
}

pub const PathLexer = struct {
    s: []const u8,
    pos: usize = 0,

    fn skipSep(self: *PathLexer) void {
        while (self.pos < self.s.len) : (self.pos += 1) {
            const c = self.s[self.pos];
            if (isSpace(c) or c == ',') continue;
            break;
        }
    }

    fn peekCmd(self: *PathLexer) ?u8 {
        self.skipSep();
        if (self.pos >= self.s.len) return null;
        const c = self.s[self.pos];
        if (std.ascii.isAlphabetic(c)) return c;
        return null;
    }

    fn nextFlag(self: *PathLexer) ?bool {
        self.skipSep();
        if (self.pos >= self.s.len) return null;
        const c = self.s[self.pos];
        if (c == '0' or c == '1') {
            self.pos += 1;
            return c == '1';
        }
        return null;
    }

    pub fn nextFloat(self: *PathLexer) ?f32 {
        self.skipSep();
        if (self.pos >= self.s.len) return null;
        const start = self.pos;
        if (self.s[self.pos] == '+' or self.s[self.pos] == '-') self.pos += 1;
        var has_digit = false;
        while (self.pos < self.s.len and std.ascii.isDigit(self.s[self.pos])) : (self.pos += 1) {
            has_digit = true;
        }
        if (self.pos < self.s.len and self.s[self.pos] == '.') {
            self.pos += 1;
            while (self.pos < self.s.len and std.ascii.isDigit(self.s[self.pos])) : (self.pos += 1) {
                has_digit = true;
            }
        }
        if (!has_digit) {
            self.pos = start;
            return null;
        }
        if (self.pos < self.s.len and (self.s[self.pos] == 'e' or self.s[self.pos] == 'E')) {
            const exp_save = self.pos;
            self.pos += 1;
            if (self.pos < self.s.len and (self.s[self.pos] == '+' or self.s[self.pos] == '-')) self.pos += 1;
            var exp_digits = false;
            while (self.pos < self.s.len and std.ascii.isDigit(self.s[self.pos])) : (self.pos += 1) {
                exp_digits = true;
            }
            if (!exp_digits) self.pos = exp_save;
        }
        return parseSimpleFloat(self.s[start..self.pos]);
    }
};

pub fn parsePathData(a: std.mem.Allocator, d: []const u8, xf: Transform, dst: *std.ArrayListUnmanaged(Subpath)) !void {
    var lex = PathLexer{ .s = d };
    var cur = Point{ .x = 0, .y = 0 };
    var start_pt = Point{ .x = 0, .y = 0 };
    var last_ctrl = Point{ .x = 0, .y = 0 };
    var prev_cmd: u8 = 0;
    var cmd: u8 = 0;
    var cur_sp: ?Subpath = null;
    errdefer if (cur_sp) |*sp| sp.points.deinit(a);

    while (true) {
        if (lex.peekCmd()) |c| {
            cmd = c;
            lex.pos += 1;
        } else {
            if (cmd == 0 or lex.pos >= d.len) break;
            lex.skipSep();
            if (lex.pos >= d.len) break;
            if (cmd == 'M') cmd = 'L' else if (cmd == 'm') cmd = 'l';
        }

        switch (cmd) {
            'M', 'm' => {
                const x = lex.nextFloat() orelse break;
                const y = lex.nextFloat() orelse break;
                if (cur_sp) |sp| {
                    if (sp.points.items.len > 0) try dst.append(a, sp) else {
                        var tmp = sp;
                        tmp.points.deinit(a);
                    }
                    cur_sp = null;
                }
                if (cmd == 'm') {
                    cur.x += x;
                    cur.y += y;
                } else {
                    cur = .{ .x = x, .y = y };
                }
                start_pt = cur;
                var sp = Subpath{};
                try sp.points.append(a, xf.apply(cur.x, cur.y));
                cur_sp = sp;
                prev_cmd = cmd;
            },
            'L', 'l' => {
                const x = lex.nextFloat() orelse break;
                const y = lex.nextFloat() orelse break;
                if (cmd == 'l') {
                    cur.x += x;
                    cur.y += y;
                } else {
                    cur = .{ .x = x, .y = y };
                }
                if (cur_sp == null) cur_sp = Subpath{};
                try cur_sp.?.points.append(a, xf.apply(cur.x, cur.y));
                prev_cmd = cmd;
            },
            'H', 'h' => {
                const x = lex.nextFloat() orelse break;
                cur.x = if (cmd == 'h') cur.x + x else x;
                if (cur_sp == null) cur_sp = Subpath{};
                try cur_sp.?.points.append(a, xf.apply(cur.x, cur.y));
                prev_cmd = cmd;
            },
            'V', 'v' => {
                const y = lex.nextFloat() orelse break;
                cur.y = if (cmd == 'v') cur.y + y else y;
                if (cur_sp == null) cur_sp = Subpath{};
                try cur_sp.?.points.append(a, xf.apply(cur.x, cur.y));
                prev_cmd = cmd;
            },
            'C', 'c' => {
                const x1 = lex.nextFloat() orelse break;
                const y1 = lex.nextFloat() orelse break;
                const x2 = lex.nextFloat() orelse break;
                const y2 = lex.nextFloat() orelse break;
                const x = lex.nextFloat() orelse break;
                const y = lex.nextFloat() orelse break;
                const rel = cmd == 'c';
                const p1 = if (rel) Point{ .x = cur.x + x1, .y = cur.y + y1 } else Point{ .x = x1, .y = y1 };
                const p2 = if (rel) Point{ .x = cur.x + x2, .y = cur.y + y2 } else Point{ .x = x2, .y = y2 };
                const p3 = if (rel) Point{ .x = cur.x + x, .y = cur.y + y } else Point{ .x = x, .y = y };
                if (cur_sp == null) cur_sp = Subpath{};
                try flattenCubic(a, cur, p1, p2, p3, xf, &cur_sp.?.points);
                last_ctrl = p2;
                cur = p3;
                prev_cmd = cmd;
            },
            'S', 's' => {
                const x2 = lex.nextFloat() orelse break;
                const y2 = lex.nextFloat() orelse break;
                const x = lex.nextFloat() orelse break;
                const y = lex.nextFloat() orelse break;
                const rel = cmd == 's';
                const p1 = if (prev_cmd == 'C' or prev_cmd == 'c' or prev_cmd == 'S' or prev_cmd == 's')
                    Point{ .x = 2 * cur.x - last_ctrl.x, .y = 2 * cur.y - last_ctrl.y }
                else
                    cur;
                const p2 = if (rel) Point{ .x = cur.x + x2, .y = cur.y + y2 } else Point{ .x = x2, .y = y2 };
                const p3 = if (rel) Point{ .x = cur.x + x, .y = cur.y + y } else Point{ .x = x, .y = y };
                if (cur_sp == null) cur_sp = Subpath{};
                try flattenCubic(a, cur, p1, p2, p3, xf, &cur_sp.?.points);
                last_ctrl = p2;
                cur = p3;
                prev_cmd = cmd;
            },
            'Q', 'q' => {
                const x1 = lex.nextFloat() orelse break;
                const y1 = lex.nextFloat() orelse break;
                const x = lex.nextFloat() orelse break;
                const y = lex.nextFloat() orelse break;
                const rel = cmd == 'q';
                const p1 = if (rel) Point{ .x = cur.x + x1, .y = cur.y + y1 } else Point{ .x = x1, .y = y1 };
                const p2 = if (rel) Point{ .x = cur.x + x, .y = cur.y + y } else Point{ .x = x, .y = y };
                if (cur_sp == null) cur_sp = Subpath{};
                try flattenQuad(a, cur, p1, p2, xf, &cur_sp.?.points);
                last_ctrl = p1;
                cur = p2;
                prev_cmd = cmd;
            },
            'T', 't' => {
                const x = lex.nextFloat() orelse break;
                const y = lex.nextFloat() orelse break;
                const rel = cmd == 't';
                const p1 = if (prev_cmd == 'Q' or prev_cmd == 'q' or prev_cmd == 'T' or prev_cmd == 't')
                    Point{ .x = 2 * cur.x - last_ctrl.x, .y = 2 * cur.y - last_ctrl.y }
                else
                    cur;
                const p2 = if (rel) Point{ .x = cur.x + x, .y = cur.y + y } else Point{ .x = x, .y = y };
                if (cur_sp == null) cur_sp = Subpath{};
                try flattenQuad(a, cur, p1, p2, xf, &cur_sp.?.points);
                last_ctrl = p1;
                cur = p2;
                prev_cmd = cmd;
            },
            'A', 'a' => {
                const rx = lex.nextFloat() orelse break;
                const ry = lex.nextFloat() orelse break;
                const rot = lex.nextFloat() orelse break;
                const large_arc = lex.nextFlag() orelse break;
                const sweep = lex.nextFlag() orelse break;
                const x = lex.nextFloat() orelse break;
                const y = lex.nextFloat() orelse break;
                const end_pt = if (cmd == 'a') Point{ .x = cur.x + x, .y = cur.y + y } else Point{ .x = x, .y = y };
                if (cur_sp == null) cur_sp = Subpath{};
                try flattenArc(a, cur, rx, ry, rot, large_arc, sweep, end_pt, xf, &cur_sp.?.points);
                cur = end_pt;
                prev_cmd = cmd;
            },
            'Z', 'z' => {
                if (cur_sp) |*sp| {
                    sp.closed = true;
                    if (sp.points.items.len > 0) try dst.append(a, sp.*) else sp.points.deinit(a);
                    cur_sp = null;
                }
                cur = start_pt;
                prev_cmd = cmd;
                cmd = 0;
            },
            else => break,
        }
    }

    if (cur_sp) |sp| {
        if (sp.points.items.len > 0) try dst.append(a, sp) else {
            var tmp = sp;
            tmp.points.deinit(a);
        }
    }
}

pub fn flattenCubic(a: std.mem.Allocator, p0: Point, p1: Point, p2: Point, p3: Point, xf: Transform, pts: *std.ArrayListUnmanaged(Point)) !void {
    const steps: usize = 16;
    var i: usize = 1;
    while (i <= steps) : (i += 1) {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        const u = 1.0 - t;
        const x = u * u * u * p0.x + 3 * u * u * t * p1.x + 3 * u * t * t * p2.x + t * t * t * p3.x;
        const y = u * u * u * p0.y + 3 * u * u * t * p1.y + 3 * u * t * t * p2.y + t * t * t * p3.y;
        try pts.append(a, xf.apply(x, y));
    }
}

pub fn flattenQuad(a: std.mem.Allocator, p0: Point, p1: Point, p2: Point, xf: Transform, pts: *std.ArrayListUnmanaged(Point)) !void {
    const steps: usize = 12;
    var i: usize = 1;
    while (i <= steps) : (i += 1) {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        const u = 1.0 - t;
        const x = u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x;
        const y = u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y;
        try pts.append(a, xf.apply(x, y));
    }
}

pub fn flattenArc(
    a: std.mem.Allocator,
    p0: Point,
    rx_in: f32,
    ry_in: f32,
    x_rot_deg: f32,
    large_arc: bool,
    sweep: bool,
    p1: Point,
    xf: Transform,
    pts: *std.ArrayListUnmanaged(Point),
) !void {
    if (@abs(p0.x - p1.x) < 1e-6 and @abs(p0.y - p1.y) < 1e-6) return;
    var rx = @abs(rx_in);
    var ry = @abs(ry_in);
    if (rx < 1e-6 or ry < 1e-6) {
        try pts.append(a, xf.apply(p1.x, p1.y));
        return;
    }

    const phi: f64 = @as(f64, x_rot_deg) * std.math.pi / 180.0;
    const cos_p = @cos(phi);
    const sin_p = @sin(phi);

    const dx2 = (@as(f64, p0.x) - @as(f64, p1.x)) * 0.5;
    const dy2 = (@as(f64, p0.y) - @as(f64, p1.y)) * 0.5;
    const x1p = cos_p * dx2 + sin_p * dy2;
    const y1p = -sin_p * dx2 + cos_p * dy2;

    var rx64: f64 = rx;
    var ry64: f64 = ry;
    const lambda = (x1p * x1p) / (rx64 * rx64) + (y1p * y1p) / (ry64 * ry64);
    if (lambda > 1.0) {
        const s = @sqrt(lambda);
        rx64 *= s;
        ry64 *= s;
        rx = @floatCast(rx64);
        ry = @floatCast(ry64);
    }

    const rx2 = rx64 * rx64;
    const ry2 = ry64 * ry64;
    const x1p2 = x1p * x1p;
    const y1p2 = y1p * y1p;
    const num = @max(0.0, rx2 * ry2 - rx2 * y1p2 - ry2 * x1p2);
    const den = rx2 * y1p2 + ry2 * x1p2;
    const sign: f64 = if (large_arc == sweep) -1.0 else 1.0;
    const coef = sign * @sqrt(if (den > 0) num / den else 0.0);

    const cxp = coef * (rx64 * y1p / ry64);
    const cyp = coef * (-ry64 * x1p / rx64);

    const cx = cos_p * cxp - sin_p * cyp + (@as(f64, p0.x) + @as(f64, p1.x)) * 0.5;
    const cy = sin_p * cxp + cos_p * cyp + (@as(f64, p0.y) + @as(f64, p1.y)) * 0.5;

    const ux = (x1p - cxp) / rx64;
    const uy = (y1p - cyp) / ry64;
    const vx = (-x1p - cxp) / rx64;
    const vy = (-y1p - cyp) / ry64;

    const theta1 = vecAngle(1.0, 0.0, ux, uy);
    var dtheta = vecAngle(ux, uy, vx, vy);
    if (!sweep and dtheta > 0) dtheta -= 2.0 * std.math.pi;
    if (sweep and dtheta < 0) dtheta += 2.0 * std.math.pi;

    const steps_f = @ceil(@abs(dtheta) / 0.12);
    const steps: usize = @max(@as(usize, 6), @min(@as(usize, 64), @as(usize, @intFromFloat(steps_f))));
    var i: usize = 1;
    while (i <= steps) : (i += 1) {
        const t = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(steps));
        const ang = theta1 + t * dtheta;
        const ca = @cos(ang);
        const sa = @sin(ang);
        const px = cx + cos_p * rx64 * ca - sin_p * ry64 * sa;
        const py = cy + sin_p * rx64 * ca + cos_p * ry64 * sa;
        try pts.append(a, xf.apply(@floatCast(px), @floatCast(py)));
    }
}

pub fn vecAngle(ux: f64, uy: f64, vx: f64, vy: f64) f64 {
    const dot = ux * vx + uy * vy;
    const len = @sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy));
    const ratio = std.math.clamp(if (len > 0) dot / len else 1.0, -1.0, 1.0);
    const ang = std.math.acos(ratio);
    return if (ux * vy - uy * vx < 0) -ang else ang;
}
