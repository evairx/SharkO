const std = @import("std");
const font = @import("../font.zig");
const be32 = Font.be32;
const be16 = Font.be16;
const Error = font.Error;
const Outline = font.Outline;
const Font = font.Font;

pub fn glyphData(self: *const Font, g: i32) Error!?[]const u8 {
    if (g < 0 or g >= self.num_glyphs) return Error.Malformed;
    var start: u32 = undefined;
    var end: u32 = undefined;
    if (self.loca_long) {
        start = be32(self.loca, @as(usize, @intCast(g)) * 4) orelse return Error.Malformed;
        end = be32(self.loca, @as(usize, @intCast(g)) * 4 + 4) orelse return Error.Malformed;
    } else {
        const s = be16(self.loca, @as(usize, @intCast(g)) * 2) orelse return Error.Malformed;
        const e = be16(self.loca, @as(usize, @intCast(g)) * 2 + 2) orelse return Error.Malformed;
        start = @as(u32, s) * 2;
        end = @as(u32, e) * 2;
    }
    if (end <= start) return null;
    if (@as(u64, end) > @as(u64, self.glyf.len)) return Error.Malformed;
    return self.glyf[start..end];
}

pub fn loadOutline(self: *const Font, a: std.mem.Allocator, g: i32, budget_in: *i32) Error!Outline {
    var o = Outline{};
    errdefer o.deinit(a);
    var budget = budget_in.*;
    try self.appendGlyph(a, &o, g, 0, &budget);
    budget_in.* = budget;
    return o;
}

pub fn appendGlyph(self: *const Font, a: std.mem.Allocator, o: *Outline, g: i32, depth: i32, budget: *i32) Error!void {
    if (depth > 8) return Error.Malformed;
    const d = (try self.glyphData(g)) orelse return;
    const nc = be16(d, 0) orelse return Error.Malformed;
    if (d.len < 10) return Error.Malformed;
    if (@as(i16, @bitCast(nc)) >= 0) {
        try self.appendSimple(a, o, d, nc);
    } else {
        try self.appendComposite(a, o, d, depth, budget);
    }
}

pub fn appendSimple(self: *const Font, a: std.mem.Allocator, o: *Outline, d: []const u8, n_contours_in: u16) Error!void {
    _ = self;
    if (n_contours_in == 0) return;
    const n_contours: usize = n_contours_in;
    var pos: usize = 10;
    var ends = try a.alloc(usize, n_contours);
    defer a.free(ends);
    var prev: i32 = -1;
    for (0..n_contours) |k| {
        const e = be16(d, pos) orelse return Error.Malformed;
        pos += 2;
        if (@as(i32, e) <= prev) return Error.Malformed;
        ends[k] = e;
        prev = e;
    }
    const n_pts: usize = @intCast(prev + 1);
    if (o.pts.items.len + n_pts > 1 << 16) return Error.Malformed;
    const ins_len = be16(d, pos) orelse return Error.Malformed;
    pos += 2 + @as(usize, ins_len);
    if (pos > d.len) return Error.Malformed;

    var flags = try a.alloc(u8, n_pts);
    defer a.free(flags);
    var i: usize = 0;
    while (i < n_pts) {
        if (pos >= d.len) return Error.Malformed;
        const fl = d[pos];
        pos += 1;
        flags[i] = fl;
        i += 1;
        if (fl & 8 != 0) {
            if (pos >= d.len) return Error.Malformed;
            var rep: usize = d[pos];
            pos += 1;
            if (i + rep > n_pts) return Error.Malformed;
            while (rep > 0) : (rep -= 1) {
                flags[i] = fl;
                i += 1;
            }
        }
    }

    const xs = try a.alloc(i32, n_pts);
    defer a.free(xs);
    const ys = try a.alloc(i32, n_pts);
    defer a.free(ys);
    for (0..2) |pass| {
        var short: u8 = 2;
        var same: u8 = 16;
        const out: []i32 = if (pass == 0) xs else ys;
        if (pass == 1) {
            short = 4;
            same = 32;
        }
        var v: i32 = 0;
        for (0..n_pts) |k| {
            const fl = flags[k];
            if (fl & short != 0) {
                if (pos >= d.len) return Error.Malformed;
                var dv: i32 = d[pos];
                pos += 1;
                if (fl & same == 0) dv = -dv;
                v += dv;
            } else if (fl & same == 0) {
                const be = be16(d, pos) orelse return Error.Malformed;
                pos += 2;
                v += @as(i16, @bitCast(be));
            }
            out[k] = v;
        }
    }

    const base = o.pts.items.len;
    for (0..n_pts) |k| {
        try o.pts.append(a, .{ .x = @floatFromInt(xs[k]), .y = @floatFromInt(ys[k]), .on = flags[k] & 1 != 0 });
    }
    for (ends) |e| try o.ends.append(a, base + e);
}

pub fn appendComposite(self: *const Font, a: std.mem.Allocator, o: *Outline, d: []const u8, depth: i32, budget: *i32) Error!void {
    const ARG_WORDS: u16 = 0x0001;
    const ARG_XY: u16 = 0x0002;
    const HAVE_SCALE: u16 = 0x0008;
    const MORE: u16 = 0x0020;
    const HAVE_XY_SCALE: u16 = 0x0040;
    const HAVE_2X2: u16 = 0x0080;
    const SCALED_OFFSET: u16 = 0x0800;
    const UNSCALED_OFFSET: u16 = 0x1000;
    var pos: usize = 10;
    while (true) {
        budget.* -= 1;
        if (budget.* < 0) return Error.Malformed;
        const flags = be16(d, pos) orelse return Error.Malformed;
        const gi = be16(d, pos + 2) orelse return Error.Malformed;
        pos += 4;

        var a1: i32 = 0;
        var a2: i32 = 0;
        if (flags & ARG_WORDS != 0) {
            const w1 = be16(d, pos) orelse return Error.Malformed;
            const w2 = be16(d, pos + 2) orelse return Error.Malformed;
            pos += 4;
            if (flags & ARG_XY != 0) {
                a1 = @as(i16, @bitCast(w1));
                a2 = @as(i16, @bitCast(w2));
            } else {
                a1 = w1;
                a2 = w2;
            }
        } else {
            if (pos + 2 > d.len) return Error.Malformed;
            if (flags & ARG_XY != 0) {
                a1 = @as(i8, @bitCast(d[pos]));
                a2 = @as(i8, @bitCast(d[pos + 1]));
            } else {
                a1 = d[pos];
                a2 = d[pos + 1];
            }
            pos += 2;
        }

        var xx: f32 = 1;
        var yx: f32 = 0;
        var xy: f32 = 0;
        var yy: f32 = 1;
        const F = struct {
            fn read(dd: []const u8, pp: *usize) Error!f32 {
                const v = Font.be16(dd, pp.*) orelse return Error.Malformed;
                pp.* += 2;
                return @as(f32, @floatFromInt(@as(i16, @bitCast(v)))) / 16384;
            }
        };
        if (flags & HAVE_SCALE != 0) {
            xx = try F.read(d, &pos);
            yy = xx;
        } else if (flags & HAVE_XY_SCALE != 0) {
            xx = try F.read(d, &pos);
            yy = try F.read(d, &pos);
        } else if (flags & HAVE_2X2 != 0) {
            xx = try F.read(d, &pos);
            yx = try F.read(d, &pos);
            xy = try F.read(d, &pos);
            yy = try F.read(d, &pos);
        }

        var child = Outline{};
        defer child.deinit(a);
        try self.appendGlyph(a, &child, gi, depth + 1, budget);
        for (child.pts.items) |*p| {
            const px = xx * p.x + xy * p.y;
            const py = yx * p.x + yy * p.y;
            p.x = px;
            p.y = py;
        }
        var dx: f32 = 0;
        var dy: f32 = 0;
        if (flags & ARG_XY != 0) {
            dx = @floatFromInt(a1);
            dy = @floatFromInt(a2);
            if (flags & SCALED_OFFSET != 0 and flags & UNSCALED_OFFSET == 0) {
                const ndx = xx * dx + xy * dy;
                const ndy = yx * dx + yy * dy;
                dx = ndx;
                dy = ndy;
            }
        } else {
            const ia1: usize = @intCast(a1);
            const ia2: usize = @intCast(a2);
            if (ia1 >= o.pts.items.len or ia2 >= child.pts.items.len) return Error.Malformed;
            dx = o.pts.items[ia1].x - child.pts.items[ia2].x;
            dy = o.pts.items[ia1].y - child.pts.items[ia2].y;
        }
        if (o.pts.items.len + child.pts.items.len > 1 << 16) return Error.Malformed;
        const base = o.pts.items.len;
        for (child.pts.items) |p| try o.pts.append(a, .{ .x = p.x + dx, .y = p.y + dy, .on = p.on });
        for (child.ends.items) |e| try o.ends.append(a, base + e);

        if (flags & MORE == 0) return;
    }
}
