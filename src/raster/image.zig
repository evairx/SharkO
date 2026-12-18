const r = @import("../renderer.zig");
const pixel = @import("pixel.zig");
const raster = @import("../raster.zig");
const roundedMask = pixel.roundedMask;
const mul255 = pixel.mul255;
const blend = pixel.blend;
const irect = raster.irect;
const atlas_row_step = raster.atlas_row_step;
const Raster = raster.Raster;

pub fn upload(self: *Raster, o: *const r.Op, stage: []const u8) void {
    const x: i32 = @intCast(o.x);
    const y: i32 = @intCast(o.y);
    const w: i32 = @intCast(o.w);
    const h: i32 = @intCast(o.h);
    const off: usize = o.off;
    if (w <= 0 or h <= 0 or x + w > r.atlas_size or y + h > r.atlas_size or off + @as(usize, @intCast(w * h)) > stage.len) return;
    const need = y + h;
    if (need > self.atlas_rows) {
        var rows = @divTrunc(need + atlas_row_step - 1, atlas_row_step) * atlas_row_step;
        rows = @min(rows, r.atlas_size);
        const buf = self.a.alloc(u8, @as(usize, @intCast(rows * r.atlas_size))) catch return;
        @memset(buf, 0);
        if (self.atlas.len > 0) {
            @memcpy(buf[0..self.atlas.len], self.atlas);
            self.a.free(self.atlas);
        }
        self.atlas = buf;
        self.atlas_rows = rows;
    }
    var j: i32 = 0;
    while (j < h) : (j += 1) {
        const dst = @as(usize, @intCast((y + j) * r.atlas_size + x));
        const src_off = off + @as(usize, @intCast(j)) * @as(usize, @intCast(w));
        @memcpy(self.atlas[dst .. dst + @as(usize, @intCast(w))], stage[src_off .. src_off + @as(usize, @intCast(w))]);
    }
}

pub fn drawImageClip(self: *Raster, v: []const f32, img: *r.Image, c: irect) void {
    if (img.w <= 0 or img.h <= 0) return;
    const x0 = v[0];
    const y0 = v[1];
    const x1 = v[2];
    const y1 = v[3];
    if (!(x1 > x0 and y1 > y0)) return;
    const bx0 = @as(i32, @intFromFloat(@ceil(x0 - 0.5)));
    const by0 = @as(i32, @intFromFloat(@ceil(y0 - 0.5)));
    const bx1 = @as(i32, @intFromFloat(@ceil(x1 - 0.5)));
    const by1 = @as(i32, @intFromFloat(@ceil(y1 - 0.5)));
    const cx0 = @max(bx0, c.x0);
    const cy0 = @max(by0, c.y0);
    const cx1 = @min(bx1, c.x1);
    const cy1 = @min(by1, c.y1);
    if (cx0 >= cx1 or cy0 >= cy1) return;
    const mode = @as(u8, @intFromFloat(v[11]));
    const filled = img.bgra.len >= @as(usize, @intCast(img.w)) * @as(usize, @intCast(img.h)) * 4;
    if (mode == 9) {
        if (filled) self.blitImageRotated(v, img, cx0, cy0, cx1, cy1);
    } else if (mode == 11) {
        self.oceanFallback(v, cx0, cy0, cx1, cy1);
    } else if (mode == 12) {} else if (filled) {
        self.blitImage(v, img, cx0, cy0, cx1, cy1);
    }
}

pub fn blitImageRotated(self: *Raster, v: []const f32, img: *r.Image, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
    const x0 = v[0];
    const y0 = v[1];
    const x1 = v[2];
    const y1 = v[3];
    const hw = v[8];
    const hh = v[9];
    const c = v[24];
    const s = v[25];
    const alpha = v[19];
    const alpha8: u32 = @intFromFloat(@min(@max(alpha, 0), 1) * 255 + 0.5);
    const cx = x0 + (x1 - x0) * 0.5;
    const cy = y0 + (y1 - y0) * 0.5;
    const sw = img.w;
    const sh = img.h;
    const src = img.bgra;
    const src_stride: usize = @intCast(sw * 4);
    const step_x = @as(f32, @floatFromInt(sw)) / (hw * 2);
    const step_y = @as(f32, @floatFromInt(sh)) / (hh * 2);
    const max_x: i32 = sw - 1;
    const max_y: i32 = sh - 1;

    var y = iy0;
    while (y < iy1) : (y += 1) {
        const sy = @as(f32, @floatFromInt(y)) + 0.5 - cy;
        const drow = self.px[@intCast(y * self.stride)..];
        var x = ix0;
        while (x < ix1) : (x += 1) {
            const sx = @as(f32, @floatFromInt(x)) + 0.5 - cx;
            const px = c * sx + s * sy;
            const py = -s * sx + c * sy;
            if (@abs(px) > hw or @abs(py) > hh) continue;
            const fx = (px + hw) * step_x - 0.5;
            const fy = (py + hh) * step_y - 0.5;
            var xa: i32 = @intFromFloat(@floor(fx));
            var ya: i32 = @intFromFloat(@floor(fy));
            const wx = fx - @as(f32, @floatFromInt(xa));
            const wy = fy - @as(f32, @floatFromInt(ya));
            var xb = xa + 1;
            var yb = ya + 1;
            var wx2 = wx;
            var wy2 = wy;
            if (xa < 0) {
                xa = 0;
                xb = 0;
                wx2 = 0;
            } else if (xa >= max_x) {
                xa = max_x;
                xb = max_x;
                wx2 = 0;
            }
            if (ya < 0) {
                ya = 0;
                yb = 0;
                wy2 = 0;
            } else if (ya >= max_y) {
                ya = max_y;
                yb = max_y;
                wy2 = 0;
            }
            const wx8: u32 = @intFromFloat(wx2 * 256 + 0.5);
            const iwx8 = 256 - wx8;
            const wy8: u32 = @intFromFloat(wy2 * 256 + 0.5);
            const iwy8 = 256 - wy8;
            const row_a = src[@intCast(@as(usize, @intCast(ya)) * src_stride)..];
            const row_b = src[@intCast(@as(usize, @intCast(yb)) * src_stride)..];
            const oa: usize = @intCast(xa * 4);
            const ob: usize = @intCast(xb * 4);
            const bb = ((@as(u32, row_a[oa]) * iwx8 + @as(u32, row_a[ob]) * wx8) * iwy8 + (@as(u32, row_b[oa]) * iwx8 + @as(u32, row_b[ob]) * wx8) * wy8 + 32768) >> 16;
            const gg = ((@as(u32, row_a[oa + 1]) * iwx8 + @as(u32, row_a[ob + 1]) * wx8) * iwy8 + (@as(u32, row_b[oa + 1]) * iwx8 + @as(u32, row_b[ob + 1]) * wx8) * wy8 + 32768) >> 16;
            const rr = ((@as(u32, row_a[oa + 2]) * iwx8 + @as(u32, row_a[ob + 2]) * wx8) * iwy8 + (@as(u32, row_b[oa + 2]) * iwx8 + @as(u32, row_b[ob + 2]) * wx8) * wy8 + 32768) >> 16;
            var aa = ((@as(u32, row_a[oa + 3]) * iwx8 + @as(u32, row_a[ob + 3]) * wx8) * iwy8 + (@as(u32, row_b[oa + 3]) * iwx8 + @as(u32, row_b[ob + 3]) * wx8) * wy8 + 32768) >> 16;
            var rb = rr;
            var gb = gg;
            var bbb = bb;
            if (alpha8 < 255) {
                rb = mul255(rb, alpha8);
                gb = mul255(gb, alpha8);
                bbb = mul255(bbb, alpha8);
                aa = mul255(aa, alpha8);
            }
            blend(&drow[@intCast(x)], rb, gb, bbb, aa);
        }
    }
}

pub fn blitImage(self: *Raster, v: []const f32, img: *r.Image, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
    const uv_x = v[4];
    const uv_y = v[5];
    const uw = v[6] - v[4];
    const vh = v[7] - v[5];
    const cropped = (uv_x != 0 or uv_y != 0 or uw != 1 or vh != 1) and uw > 0 and vh > 0;
    const dw = if (cropped) (v[2] - v[0]) / uw else v[2] - v[0];
    const dh = if (cropped) (v[3] - v[1]) / vh else v[3] - v[1];
    const x0 = if (cropped) v[0] - uv_x * dw else v[0];
    const y0 = if (cropped) v[1] - uv_y * dh else v[1];
    const sw = img.w;
    const sh = img.h;
    const src = img.bgra;
    const src_stride: usize = @intCast(sw * 4);
    const tl = v[12];
    const tr = v[13];
    const br = v[14];
    const bl = v[15];
    const rounded = tl > 0 or tr > 0 or br > 0 or bl > 0;
    const hw = dw * 0.5;
    const hh = dh * 0.5;
    const cxf = x0 + hw;
    const cyf = y0 + hh;
    const fade8: u32 = @intFromFloat(@min(@max(v[19], 0), 1) * 255 + 0.5);
    if (fade8 == 0) return;

    if (!rounded and dw == @as(f32, @floatFromInt(sw)) and dh == @as(f32, @floatFromInt(sh)) and x0 == @trunc(x0) and y0 == @trunc(y0)) {
        const ox: i32 = @intFromFloat(x0);
        const oy: i32 = @intFromFloat(y0);
        var y = iy0;
        while (y < iy1) : (y += 1) {
            const sy = y - oy;
            if (sy < 0 or sy >= sh) continue;
            const srow = src[@intCast(@as(usize, @intCast(sy)) * src_stride)..];
            const drow = self.px[@intCast(y * self.stride)..];
            var x = ix0;
            while (x < ix1) : (x += 1) {
                const sx = x - ox;
                if (sx < 0 or sx >= sw) continue;
                const o: usize = @intCast(sx * 4);
                const sb: u32 = srow[o];
                const sg: u32 = srow[o + 1];
                const sr: u32 = srow[o + 2];
                const sa: u32 = srow[o + 3];
                if (fade8 < 255) {
                    blend(&drow[@intCast(x)], mul255(sr, fade8), mul255(sg, fade8), mul255(sb, fade8), mul255(sa, fade8));
                } else {
                    blend(&drow[@intCast(x)], sr, sg, sb, sa);
                }
            }
        }
        return;
    }

    const step_x = @as(f32, @floatFromInt(sw)) / dw;
    const step_y = @as(f32, @floatFromInt(sh)) / dh;
    const max_x: i32 = sw - 1;
    const max_y: i32 = sh - 1;
    var y = iy0;
    while (y < iy1) : (y += 1) {
        const py = @as(f32, @floatFromInt(y)) + 0.5 - cyf;
        const fy = (@as(f32, @floatFromInt(y)) + 0.5 - y0) * step_y - 0.5;
        var ya: i32 = @intFromFloat(@floor(fy));
        var wy = fy - @as(f32, @floatFromInt(ya));
        var yb = ya + 1;
        if (ya < 0) {
            ya = 0;
            yb = 0;
            wy = 0;
        } else if (ya >= max_y) {
            ya = max_y;
            yb = max_y;
            wy = 0;
        }
        const wy8: u32 = @intFromFloat(wy * 256 + 0.5);
        const iwy8 = 256 - wy8;
        const row_a = src[@intCast(@as(usize, @intCast(ya)) * src_stride)..];
        const row_b = src[@intCast(@as(usize, @intCast(yb)) * src_stride)..];
        const drow = self.px[@intCast(y * self.stride)..];
        var x = ix0;
        while (x < ix1) : (x += 1) {
            var cov: u32 = 255;
            if (rounded) {
                cov = roundedMask(@as(f32, @floatFromInt(x)) + 0.5 - cxf, py, hw, hh, tl, tr, br, bl);
                if (cov == 0) continue;
            }
            if (fade8 < 255) cov = mul255(cov, fade8);
            const fx = (@as(f32, @floatFromInt(x)) + 0.5 - x0) * step_x - 0.5;
            var xa: i32 = @intFromFloat(@floor(fx));
            const wx = fx - @as(f32, @floatFromInt(xa));
            var xb = xa + 1;
            var wx2 = wx;
            if (xa < 0) {
                xa = 0;
                xb = 0;
                wx2 = 0;
            } else if (xa >= max_x) {
                xa = max_x;
                xb = max_x;
                wx2 = 0;
            }
            const wx8: u32 = @intFromFloat(wx2 * 256 + 0.5);
            const iwx8 = 256 - wx8;
            const oa: usize = @intCast(xa * 4);
            const ob: usize = @intCast(xb * 4);
            const b = ((@as(u32, row_a[oa]) * iwx8 + @as(u32, row_a[ob]) * wx8) * iwy8 + (@as(u32, row_b[oa]) * iwx8 + @as(u32, row_b[ob]) * wx8) * wy8 + 32768) >> 16;
            const g = ((@as(u32, row_a[oa + 1]) * iwx8 + @as(u32, row_a[ob + 1]) * wx8) * iwy8 + (@as(u32, row_b[oa + 1]) * iwx8 + @as(u32, row_b[ob + 1]) * wx8) * wy8 + 32768) >> 16;
            const rr = ((@as(u32, row_a[oa + 2]) * iwx8 + @as(u32, row_a[ob + 2]) * wx8) * iwy8 + (@as(u32, row_b[oa + 2]) * iwx8 + @as(u32, row_b[ob + 2]) * wx8) * wy8 + 32768) >> 16;
            var a = ((@as(u32, row_a[oa + 3]) * iwx8 + @as(u32, row_a[ob + 3]) * wx8) * iwy8 + (@as(u32, row_b[oa + 3]) * iwx8 + @as(u32, row_b[ob + 3]) * wx8) * wy8 + 32768) >> 16;
            var rrr = rr;
            var ggg = g;
            var bbb = b;
            if (cov < 255) {
                rrr = mul255(rrr, cov);
                ggg = mul255(ggg, cov);
                bbb = mul255(bbb, cov);
                a = mul255(a, cov);
            }
            blend(&drow[@intCast(x)], rrr, ggg, bbb, a);
        }
    }
}
