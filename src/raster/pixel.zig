const raster = @import("../raster.zig");
const irect = raster.irect;

pub fn clipsDisjoint(clips: []const irect) bool {
    if (clips.len <= 1) return true;
    if (clips.len > 16) return false;
    for (clips, 0..) |a, i| {
        for (clips[i + 1 ..]) |b| {
            if (a.x0 < b.x1 and b.x0 < a.x1 and a.y0 < b.y1 and b.y0 < a.y1) return false;
        }
    }
    return true;
}

pub fn quadCoversClip(v: []const f32, c: irect) bool {
    if (v[11] > 0.5 or v[10] != 0 or u8v(v[19]) != 255) return false;
    const x0 = v[0];
    const y0 = v[1];
    const x1 = v[2];
    const y1 = v[3];
    if (!(x1 > x0 and y1 > y0)) return false;
    const bx0 = @as(i32, @intFromFloat(@ceil(x0 - 0.5)));
    const by0 = @as(i32, @intFromFloat(@ceil(y0 - 0.5)));
    const bx1 = @as(i32, @intFromFloat(@ceil(x1 - 0.5)));
    const by1 = @as(i32, @intFromFloat(@ceil(y1 - 0.5)));
    if (c.x0 < bx0 or c.x1 > bx1 or c.y0 < by0 or c.y1 > by1) return false;
    const hw = v[8];
    const hh = v[9];
    var max_r = @max(@max(v[12], v[13]), @max(v[14], v[15]));
    if (max_r < 0) max_r = 0;
    const inset = max_r + 0.5;
    const lim_x = hw - inset;
    const lim_y = hh - inset;
    if (lim_x < 0 or lim_y < 0) return false;
    const bx = (v[6] - v[4]) / (x1 - x0);
    const by = (v[7] - v[5]) / (y1 - y0);
    const px0 = v[4] + (@as(f32, @floatFromInt(c.x0)) + 0.5 - x0) * bx;
    const px1 = v[4] + (@as(f32, @floatFromInt(c.x1 - 1)) + 0.5 - x0) * bx;
    const py0 = v[5] + (@as(f32, @floatFromInt(c.y0)) + 0.5 - y0) * by;
    const py1 = v[5] + (@as(f32, @floatFromInt(c.y1 - 1)) + 0.5 - y0) * by;
    return px0 >= -lim_x and px0 <= lim_x and px1 >= -lim_x and px1 <= lim_x and
        py0 >= -lim_y and py0 <= lim_y and py1 >= -lim_y and py1 <= lim_y;
}

pub fn roundedMask(px: f32, py: f32, hw: f32, hh: f32, tl: f32, tr: f32, br: f32, bl: f32) u32 {
    var r_l = bl;
    var r_r = br;
    var ay = py;
    if (py < 0) {
        ay = -py;
        r_l = tl;
        r_r = tr;
    }
    var rad = r_r;
    var ax = px;
    if (px < 0) {
        ax = -px;
        rad = r_l;
    }
    if (rad <= 0) return 255;
    const qx = ax - hw + rad;
    const qy = ay - hh + rad;
    if (qx <= 0 and qy <= 0) return 255;
    const oy = @max(qy, 0);
    var outside: f32 = undefined;
    if (qx > 0 and oy > 0) {
        outside = @sqrt(qx * qx + oy * oy);
    } else if (qx > 0) {
        outside = qx;
    } else {
        outside = oy;
    }
    const d = outside + @min(@max(qx, qy), 0) - rad;
    const cov = 0.5 - d;
    if (cov <= 0) return 0;
    if (cov >= 1) return 255;
    return @intFromFloat(cov * 255 + 0.5);
}

pub fn clamp01(f: f32) f32 {
    if (f < 0) return 0;
    if (f > 1) return 1;
    return f;
}

pub fn smoothstep(edge0: f32, edge1: f32, value: f32) f32 {
    const t = clamp01((value - edge0) / (edge1 - edge0));
    return t * t * (3 - 2 * t);
}

pub fn u8v(f: f32) u32 {
    if (!(f > 0)) return 0;
    if (f >= 1) return 255;
    return @intFromFloat(f * 255 + 0.5);
}

pub fn pack8(rr: u32, gg: u32, bb: u32) u32 {
    return rr << 16 | gg << 8 | bb;
}

pub fn mul255(a: u32, b: u32) u32 {
    const t = a * b + 128;
    return (t + (t >> 8)) >> 8;
}

pub fn blend(dst: *u32, sr: u32, sg: u32, sb: u32, sa: u32) void {
    if (sa >= 255) {
        dst.* = sr << 16 | sg << 8 | sb;
        return;
    }
    if (sa == 0 and (sr | sg | sb) == 0) return;
    const ia = 255 - sa;
    const d = dst.*;
    const rr = @min(sr + mul255((d >> 16) & 255, ia), 255);
    const gg = @min(sg + mul255((d >> 8) & 255, ia), 255);
    const bb = @min(sb + mul255(d & 255, ia), 255);
    dst.* = pack8(rr, gg, bb);
}

pub fn fillUint32(dst: []u32, v: u32) void {
    if (dst.len < 32) {
        @memset(dst, v);
        return;
    }
    @memset(dst[0..16], v);
    var n: usize = 16;
    while (n < dst.len) : (n *= 2) {
        @memcpy(dst[n..@min(n * 2, dst.len)], dst[0..@min(n, dst.len - n)]);
    }
}
