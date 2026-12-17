const r = @import("../renderer.zig");
const pixel = @import("pixel.zig");
const raster = @import("../raster.zig");
const clamp01 = pixel.clamp01;
const smoothstep = pixel.smoothstep;
const u8v = pixel.u8v;
const pack8 = pixel.pack8;
const mul255 = pixel.mul255;
const blend = pixel.blend;
const fillUint32 = pixel.fillUint32;
const Raster = raster.Raster;

pub fn nativeEffect(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32, mode: u8) void {
    const x0 = v[0];
    const y0 = v[1];
    const x1 = v[2];
    const y1 = v[3];
    const bx = (v[6] - v[4]) / (x1 - x0);
    const by = (v[7] - v[5]) / (y1 - y0);
    const hw = v[8];
    const hh = v[9];
    const radii = [4]f32{ v[12], v[13], v[14], v[15] };
    const fill = [4]f32{ v[16], v[17], v[18], v[19] };
    const ring_w = @max(v[10], 0.5);
    const corner = @max(@max(radii[0], radii[1]), @max(@max(radii[2], radii[3]), ring_w));

    var y = iy0;
    while (y < iy1) : (y += 1) {
        const py = @as(f32, @floatFromInt(y)) + 0.5;
        const local_y = v[5] + (py - y0) * by;
        const row = self.px[@intCast(y * self.stride + ix0)..@intCast(y * self.stride + ix1)];
        var skip_lo = row.len;
        var skip_hi = row.len;
        if (mode == 4 and bx > 0) {
            const ay = @abs(local_y) + 1;
            const lim = (if (ay <= hh - corner) hw - ring_w else if (ay <= hh - ring_w) hw - corner else 0) - 1;
            if (lim > 0) {
                const first = @as(f32, @floatFromInt(ix0)) + 0.5 - x0;
                const lo = @ceil((-lim - v[4]) / bx - first);
                const hi = @floor((lim - v[4]) / bx - first) + 1;
                const len_f: f32 = @floatFromInt(row.len);
                if (hi > lo and hi > 0 and lo < len_f) {
                    skip_lo = @intFromFloat(@max(lo, 0));
                    skip_hi = @intFromFloat(@min(hi, len_f));
                }
            }
        }
        effectRun(row[0..skip_lo], 0, v, ix0, x0, bx, local_y, radii, fill, mode);
        effectRun(row[skip_hi..], skip_hi, v, ix0, x0, bx, local_y, radii, fill, mode);
    }
}

pub fn effectRun(run: []u32, first: usize, v: []const f32, ix0: i32, x0: f32, bx: f32, local_y: f32, radii: [4]f32, fill: [4]f32, mode: u8) void {
    const hw = v[8];
    const hh = v[9];
    const dcos = v[20];
    const dsin = v[21];
    const dcos_half = v[22];
    const strength = v[23];
    for (run, first..) |*dst, i| {
        const px = @as(f32, @floatFromInt(ix0 + @as(i32, @intCast(i)))) + 0.5;
        const local_x = v[4] + (px - x0) * bx;
        const radius = if (local_y < 0)
            (if (local_x < 0) radii[0] else radii[1])
        else
            (if (local_x < 0) radii[3] else radii[2]);
        const qx = @abs(local_x) - hw + radius;
        const qy = @abs(local_y) - hh + radius;
        const outside_x = @max(qx, 0);
        const outside_y = @max(qy, 0);
        const distance = @sqrt(outside_x * outside_x + outside_y * outside_y) +
            @min(@max(qx, qy), 0) - radius;

        var opacity: f32 = 0;
        if (mode == 3 or mode == 5) {
            const radial_distance = @sqrt(
                (local_x - dcos) * (local_x - dcos) +
                    (local_y - dsin) * (local_y - dsin),
            ) / dcos_half;
            opacity = (1 - smoothstep(0, 0.7, radial_distance)) * clamp01(0.5 - distance);
            if (mode == 5) opacity *= 1 - smoothstep(0, 2.5, @abs(distance));
        } else {
            const radial_x = local_x / @max(hw, 1);
            const radial_y = local_y / @max(hh, 1);
            const radial_len = @sqrt(@max(radial_x * radial_x + radial_y * radial_y, 0.0001));
            const direction = (radial_x * dcos + radial_y * dsin) / radial_len;
            const core = smoothstep(dcos_half, 1, direction);
            const halo = smoothstep(0.78, 1, direction);
            const ring = 1 - smoothstep(0, @max(v[10], 0.5), @abs(distance));
            opacity = (0.72 * core + 0.22 * halo) * ring * strength;
        }
        if (opacity <= 0) continue;
        blend(dst, u8v(fill[0] * opacity), u8v(fill[1] * opacity), u8v(fill[2] * opacity), u8v(fill[3] * opacity));
    }
}

pub fn glyph(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
    const x0 = v[0];
    const y0 = v[1];
    const x1 = v[2];
    const y1 = v[3];
    const bx = (v[6] - v[4]) / (x1 - x0);
    const by = (v[7] - v[5]) / (y1 - y0);
    const fr = u8v(v[16]);
    const fg = u8v(v[17]);
    const fb = u8v(v[18]);
    const fa = u8v(v[19]);
    if (fa == 0 and (fr | fg | fb) == 0) return;
    const opaque_fill = fa == 255;
    const fill32 = pack8(fr, fg, fb);

    const tx0: i32 = @intFromFloat(@floor(v[4] + (@as(f32, @floatFromInt(ix0)) + 0.5 - x0) * bx));
    const unit = bx == 1;
    const n = ix1 - ix0;
    const fast = unit and tx0 >= 0 and tx0 + n <= r.atlas_size;

    var y = iy0;
    while (y < iy1) : (y += 1) {
        const ty: i32 = @intFromFloat(@floor(v[5] + (@as(f32, @floatFromInt(y)) + 0.5 - y0) * by));
        if (ty < 0 or ty >= self.atlas_rows) continue;
        const arow = self.atlas[@intCast(ty * r.atlas_size)..@intCast((ty + 1) * r.atlas_size)];
        const drow = self.px[@intCast(y * self.stride + ix0)..@intCast(y * self.stride + ix1)];
        if (fast) {
            const cov = arow[@intCast(tx0)..@intCast(tx0 + n)];
            if (opaque_fill) {
                for (cov, 0..) |cv, i| {
                    if (cv == 0) continue;
                    if (cv == 255) {
                        drow[i] = fill32;
                    } else {
                        const cc: u32 = cv;
                        blend(&drow[i], mul255(fr, cc), mul255(fg, cc), mul255(fb, cc), cc);
                    }
                }
            } else {
                for (cov, 0..) |cv, i| {
                    if (cv == 0) continue;
                    const cc: u32 = cv;
                    blend(&drow[i], mul255(fr, cc), mul255(fg, cc), mul255(fb, cc), mul255(fa, cc));
                }
            }
            continue;
        }
        for (drow, 0..) |*d, i| {
            const tx: i32 = @intFromFloat(@floor(v[4] + (@as(f32, @floatFromInt(ix0 + @as(i32, @intCast(i)))) + 0.5 - x0) * bx));
            if (tx < 0 or tx >= r.atlas_size) continue;
            const cv: u32 = arow[@intCast(tx)];
            if (cv == 0) continue;
            blend(d, mul255(fr, cv), mul255(fg, cv), mul255(fb, cv), mul255(fa, cv));
        }
    }
}

pub fn rect(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
    const x0 = v[0];
    const y0 = v[1];
    const x1 = v[2];
    const y1 = v[3];
    const bx = (v[6] - v[4]) / (x1 - x0);
    const by = (v[7] - v[5]) / (y1 - y0);
    const hw = v[8];
    const hh = v[9];
    const bw = v[10];
    const tl = v[12];
    const tr = v[13];
    const br = v[14];
    const bl = v[15];
    const fill = [4]f32{ v[16], v[17], v[18], v[19] };
    const bord = [4]f32{ v[20], v[21], v[22], v[23] };
    const fill8 = [4]u32{ u8v(fill[0]), u8v(fill[1]), u8v(fill[2]), u8v(fill[3]) };

    if (tl == 0 and tr == 0 and br == 0 and bl == 0 and bw == 0 and bx == 1 and by == 1) {
        const rx0 = x0 - v[4] - hw;
        const ry0 = y0 - v[5] - hh;
        const rx1 = rx0 + 2 * hw;
        const ry1 = ry0 + 2 * hh;
        if (x0 <= rx0 and rx1 <= x1 and y0 <= ry0 and ry1 <= y1 and
            rx0 == @trunc(rx0) and ry0 == @trunc(ry0) and rx1 == @trunc(rx1) and ry1 == @trunc(ry1))
        {
            const sx0 = @max(ix0, @as(i32, @intFromFloat(rx0)));
            const sy0 = @max(iy0, @as(i32, @intFromFloat(ry0)));
            const sx1 = @min(ix1, @as(i32, @intFromFloat(rx1)));
            const sy1 = @min(iy1, @as(i32, @intFromFloat(ry1)));
            if (sx0 >= sx1 or sy0 >= sy1) return;
            if (fill8[3] == 255) {
                const c = pack8(fill8[0], fill8[1], fill8[2]);
                var y = sy0;
                while (y < sy1) : (y += 1) {
                    fillUint32(self.px[@intCast(y * self.stride + sx0)..@intCast(y * self.stride + sx1)], c);
                }
                return;
            }
            if (fill8[3] == 0 and (fill8[0] | fill8[1] | fill8[2]) == 0) return;
            const sr = fill8[0];
            const sg = fill8[1];
            const sb = fill8[2];
            const ia: u32 = 255 - fill8[3];
            var y = sy0;
            while (y < sy1) : (y += 1) {
                const row = self.px[@intCast(y * self.stride + sx0)..@intCast(y * self.stride + sx1)];
                for (row) |*d| {
                    const dv = d.*;
                    const rr = @min(sr + mul255((dv >> 16) & 255, ia), 255);
                    const gg = @min(sg + mul255((dv >> 8) & 255, ia), 255);
                    const bb = @min(sb + mul255(dv & 255, ia), 255);
                    d.* = pack8(rr, gg, bb);
                }
            }
            return;
        }
    }

    const row_edge = hh - bw - 0.5;

    var y = iy0;
    while (y < iy1) : (y += 1) {
        const py = v[5] + (@as(f32, @floatFromInt(y)) + 0.5 - y0) * by;
        var ay = py;
        var r_l = bl;
        var r_r = br;
        if (py < 0) {
            ay = -py;
            r_l = tl;
            r_r = tr;
        }
        const qy_l = ay - hh + r_l;
        const qy_r = ay - hh + r_r;

        var ext_l = hw - r_l + @min(qy_l, 0);
        var ext_r = hw - r_r + @min(qy_r, 0);
        var sc = [4]u32{ 0, 0, 0, 0 };
        if (ay <= row_edge) {
            ext_l = @max(ext_l, @min(hw - r_l, hw - bw - 0.5));
            ext_r = @max(ext_r, @min(hw - r_r, hw - bw - 0.5));
            sc = fill8;
        } else {
            const dd = ay - hh;
            const outer = clamp01(0.5 - dd);
            const inner = clamp01(0.5 - (dd + bw));
            const bm = outer - inner;
            for (0..4) |k| sc[k] = u8v(fill[k] * inner + bord[k] * bm);
        }

        const row = self.px[@intCast(y * self.stride)..@intCast(y * self.stride + self.w)];
        var sl = ix1;
        var sr2 = ix1;
        if (ext_l >= 0 and ext_r >= 0) {
            const lo = @as(f64, x0) + @as(f64, @floatCast((-ext_l - v[4]) / bx)) - 0.5;
            const hi = @as(f64, x0) + @as(f64, @floatCast((ext_r - v[4]) / bx)) - 0.5;
            const l = @max(@as(i32, @intFromFloat(@ceil(lo))), ix0);
            const rr = @min(@as(i32, @intFromFloat(@floor(hi))) + 1, ix1);
            if (l < rr) {
                if (sc[3] == 0 and (sc[0] | sc[1] | sc[2]) == 0) {
                    self.rectPixels(row, v, bx, ay, r_l, r_r, ix0, l, hw, hh, bw, fill, bord);
                    self.rectPixels(row, v, bx, ay, r_l, r_r, rr, ix1, hw, hh, bw, fill, bord);
                    continue;
                }
                sl = l;
                sr2 = rr;
            }
        }
        if (sl >= sr2) {
            self.rectPixels(row, v, bx, ay, r_l, r_r, ix0, ix1, hw, hh, bw, fill, bord);
            continue;
        }
        self.rectPixels(row, v, bx, ay, r_l, r_r, ix0, sl, hw, hh, bw, fill, bord);
        const span = row[@intCast(sl)..@intCast(sr2)];
        if (sc[3] == 255) {
            fillUint32(span, pack8(sc[0], sc[1], sc[2]));
        } else {
            for (span) |*d| blend(d, sc[0], sc[1], sc[2], sc[3]);
        }
        self.rectPixels(row, v, bx, ay, r_l, r_r, sr2, ix1, hw, hh, bw, fill, bord);
    }
}

pub fn rectPixels(self: *Raster, row: []u32, v: []const f32, bx: f32, ay: f32, r_l: f32, r_r: f32, xa: i32, xb: i32, hw: f32, hh: f32, bw: f32, fill: [4]f32, bord: [4]f32) void {
    _ = self;
    if (xa >= xb) return;
    const x0 = v[0];
    var x = xa;
    while (x < xb) : (x += 1) {
        var px = v[4] + (@as(f32, @floatFromInt(x)) + 0.5 - x0) * bx;
        var rad = r_r;
        if (px < 0) {
            px = -px;
            rad = r_l;
        }
        const qx = px - hw + rad;
        const qy = ay - hh + rad;
        const oy = @max(qy, 0);
        var outside: f32 = undefined;
        if (qx > 0 and oy > 0) {
            outside = @sqrt(qx * qx + oy * oy);
        } else if (qx > 0) {
            outside = qx;
        } else {
            outside = oy;
        }
        const inside = @min(@max(qx, qy), 0);
        const d = outside + inside - rad;
        var outer = 0.5 - d;
        if (outer <= 0) continue;
        if (outer > 1) outer = 1;
        const inner = clamp01(0.5 - (d + bw));
        const bm = outer - inner;
        const sa = u8v(fill[3] * inner + bord[3] * bm);
        blend(&row[@intCast(x)], u8v(fill[0] * inner + bord[0] * bm), u8v(fill[1] * inner + bord[1] * bm), u8v(fill[2] * inner + bord[2] * bm), sa);
    }
}
