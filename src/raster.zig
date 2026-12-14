//! CPU rasterizer: 32-bit 0x00RRGGBB pixels, premultiplied src-over blending.
//!
//! Same math as the fragment shader's rounded-box SDF, evaluated at pixel
//! centers with ~1px AA. Optimizations kept:
//!   - opaque occlusion culling of the clear color and covered quads,
//!   - integer fast path for axis-aligned solid rectangles,
//!   - bulk fill via @memcpy-style doubling (compiles to vector stores),
//!   - optional horizontal-band parallelism for large frames.
const std = @import("std");
const r = @import("renderer.zig");

pub const irect = struct {
    x0: i32,
    y0: i32,
    x1: i32,
    y1: i32,
    pub fn empty(self: irect) bool {
        return self.x0 >= self.x1 or self.y0 >= self.y1;
    }
    pub fn area(self: irect) i64 {
        return @as(i64, self.x1 - self.x0) * @as(i64, self.y1 - self.y0);
    }
    pub fn union_(self: irect, b: irect) irect {
        return .{ .x0 = @min(self.x0, b.x0), .y0 = @min(self.y0, b.y0), .x1 = @max(self.x1, b.x1), .y1 = @max(self.y1, b.y1) };
    }
    pub fn intersect(self: irect, b: irect) irect {
        return .{ .x0 = @max(self.x0, b.x0), .y0 = @max(self.y0, b.y0), .x1 = @min(self.x1, b.x1), .y1 = @min(self.y1, b.y1) };
    }
    pub fn eql(self: irect, b: irect) bool {
        return self.x0 == b.x0 and self.y0 == b.y0 and self.x1 == b.x1 and self.y1 == b.y1;
    }
};

const atlas_row_step = 32;

pub const Raster = struct {
    a: std.mem.Allocator,

    px: []u32 = &.{},
    w: i32 = 0,
    h: i32 = 0,
    stride: i32 = 0,

    atlas: []u8 = &.{},
    atlas_rows: i32 = 0,

    imgs: []const *r.Image = &.{},

    clips: std.ArrayListUnmanaged(irect) = .{},
    bands: std.ArrayListUnmanaged(irect) = .{},

    pub fn init(a: std.mem.Allocator) Raster {
        return .{ .a = a };
    }
    pub fn deinit(self: *Raster) void {
        self.clips.deinit(self.a);
        self.bands.deinit(self.a);
        if (self.atlas.len > 0) self.a.free(self.atlas);
    }

    pub fn setTarget(self: *Raster, px: []u32, w: i32, h: i32, stride: i32) void {
        var hh = h;
        if (w > 0 and stride > 0 and px.len > 0) {
            const max_h = @divTrunc(@as(i64, @intCast(px.len)) - w, stride) + 1;
            if (hh > max_h) hh = @intCast(@max(max_h, 0));
        }
        self.px = px;
        self.w = w;
        self.h = hh;
        self.stride = stride;
    }

    pub fn frame(self: *Raster, clear: r.Color, verts: []const f32, ops: []const r.Op, stage: []const u8, clip: []const irect) void {
        self.clips.clearRetainingCapacity();
        for (clip) |c| {
            var cc = c;
            cc.x0 = @max(cc.x0, 0);
            cc.y0 = @max(cc.y0, 0);
            cc.x1 = @min(cc.x1, self.w);
            cc.y1 = @min(cc.y1, self.h);
            if (cc.x0 < cc.x1 and cc.y0 < cc.y1) self.clips.append(self.a, cc) catch {};
        }

        var has_clear_atlas = false;
        for (ops) |o| {
            if (o.kind == .clear_atlas) {
                has_clear_atlas = true;
                break;
            }
        }
        if (has_clear_atlas) {
            self.frameSequential(clear, verts, ops, stage);
            return;
        }

        for (ops) |*o| {
            if (o.kind == .upload) self.upload(o, stage);
        }
        if (self.clips.items.len == 0) return;

        var total: i64 = 0;
        for (self.clips.items) |c| total += c.area();
        const nproc = std.Thread.getCpuCount() catch 1;
        if (total < 262_144 or nproc <= 1 or !clipsDisjoint(self.clips.items)) {
            for (self.clips.items) |c| self.drawClip(clear, verts, ops, c);
            return;
        }

        self.buildBands(total, @intCast(@min(nproc, 6)));
        if (self.bands.items.len <= 1) {
            for (self.clips.items) |c| self.drawClip(clear, verts, ops, c);
            return;
        }
        self.runParallel(clear, verts, ops);
    }

    fn runParallel(self: *Raster, clear: r.Color, verts: []const f32, ops: []const r.Op) void {
        // Split bands across the calling thread and a small fixed pool. Band
        // writes are row-disjoint, so no locking is needed on the pixels.
        const nthreads: usize = @intCast(@min(@as(i32, @intCast(std.Thread.getCpuCount() catch 1)), 6));
        const total = self.bands.items.len;
        var next = std.atomic.Value(usize).init(0);
        const Job = struct {
            rs: *Raster,
            clear: r.Color,
            verts: []const f32,
            ops: []const r.Op,
            next: *std.atomic.Value(usize),
            total: usize,
            fn run(j: *@This()) void {
                while (true) {
                    const i = j.next.fetchAdd(1, .monotonic);
                    if (i >= j.total) break;
                    j.rs.drawClip(j.clear, j.verts, j.ops, j.rs.bands.items[i]);
                }
            }
        };
        var job = Job{ .rs = self, .clear = clear, .verts = verts, .ops = ops, .next = &next, .total = total };
        var threads: [5]?std.Thread = .{ null, null, null, null, null };
        var spawned: usize = 0;
        while (spawned + 1 < nthreads and spawned < threads.len) : (spawned += 1) {
            threads[spawned] = std.Thread.spawn(.{}, Job.run, .{&job}) catch break;
        }
        job.run();
        for (threads[0..spawned]) |t| if (t) |th| th.join();
    }

    fn buildBands(self: *Raster, total: i64, workers: i32) void {
        self.bands.clearRetainingCapacity();
        const target_bands = workers * 3;
        for (self.clips.items) |c| {
            const hh = c.y1 - c.y0;
            const ww = c.x1 - c.x0;
            const c_bands: i32 = @intCast(@max(1, @divTrunc(target_bands * (ww * hh) + @as(i32, @intCast(@divTrunc(total, 2))), @as(i32, @intCast(total)))));
            const band_h = @max(16, @divTrunc(@divTrunc(hh, c_bands) + 15, 16) * 16);
            var y = c.y0;
            while (y < c.y1) {
                var ny = (y + band_h + 15) & ~@as(i32, 15);
                if (ny > c.y1 or c.y1 - ny < 16) ny = c.y1;
                self.bands.append(self.a, .{ .x0 = c.x0, .y0 = y, .x1 = c.x1, .y1 = ny }) catch {};
                y = ny;
            }
        }
    }

    fn frameSequential(self: *Raster, clear: r.Color, verts: []const f32, ops: []const r.Op, stage: []const u8) void {
        if (self.clips.items.len > 0) {
            const cv = pack8(u8v(clear.r), u8v(clear.g), u8v(clear.b));
            for (self.clips.items) |c| {
                var y = c.y0;
                while (y < c.y1) : (y += 1) {
                    fillUint32(self.px[@intCast(y * self.stride + c.x0)..@intCast(y * self.stride + c.x1)], cv);
                }
            }
        }
        for (ops) |*o| {
            switch (o.kind) {
                .draw => {
                    if (self.clips.items.len == 0) continue;
                    const first: usize = o.a;
                    const n: usize = o.b;
                    var q = first;
                    while (q < first + n) : (q += 1) {
                        const base = q * r.floats_per_quad;
                        if (base + r.floats_per_quad > verts.len) break;
                        self.quad(verts[base .. base + r.floats_per_quad]);
                    }
                },
                .upload => self.upload(o, stage),
                .clear_atlas => {
                    if (self.atlas.len > 0) @memset(self.atlas, 0);
                },
                .image => {
                    if (self.clips.items.len == 0 or o.b >= self.imgs.len) continue;
                    const base = @as(usize, o.a) * r.floats_per_quad;
                    if (base + r.floats_per_quad > verts.len) continue;
                    for (self.clips.items) |c| self.drawImageClip(verts[base .. base + r.floats_per_quad], self.imgs[o.b], c);
                },
                .mesh => {},
                .backdrop => {
                    const base = @as(usize, o.a) * r.floats_per_quad;
                    if (base + r.floats_per_quad <= verts.len) self.quad(verts[base .. base + r.floats_per_quad]);
                },
            }
        }
    }

    fn drawClip(self: *Raster, clear: r.Color, verts: []const f32, ops: []const r.Op, c: irect) void {
        var start_op: usize = 0;
        var start_q: usize = 0;
        const occ = findOccluder(ops, verts, c);
        const occluded = occ != null;
        if (occ) |o| {
            start_op = o.op;
            start_q = o.q;
        } else {
            const cv = pack8(u8v(clear.r), u8v(clear.g), u8v(clear.b));
            var y = c.y0;
            while (y < c.y1) : (y += 1) {
                fillUint32(self.px[@intCast(y * self.stride + c.x0)..@intCast(y * self.stride + c.x1)], cv);
            }
        }
        const n_quads = verts.len / r.floats_per_quad;
        var i = start_op;
        while (i < ops.len) : (i += 1) {
            const o = &ops[i];
            switch (o.kind) {
                .draw => {
                    const first: usize = o.a;
                    const n: usize = o.b;
                    const end = @min(first + n, n_quads);
                    var q = if (occluded and i == start_op) start_q else first;
                    while (q < end) : (q += 1) {
                        const base = q * r.floats_per_quad;
                        self.quadClip(verts[base .. base + r.floats_per_quad], c);
                    }
                },
                .image => {
                    if (o.b >= self.imgs.len) continue;
                    const base = @as(usize, o.a) * r.floats_per_quad;
                    if (base + r.floats_per_quad > verts.len) continue;
                    self.drawImageClip(verts[base .. base + r.floats_per_quad], self.imgs[o.b], c);
                },
                .backdrop => {
                    const base = @as(usize, o.a) * r.floats_per_quad;
                    if (base + r.floats_per_quad > verts.len) continue;
                    self.quadClip(verts[base .. base + r.floats_per_quad], c);
                },
                else => {},
            }
        }
    }

    const Occ = struct { op: usize, q: usize };
    fn findOccluder(ops: []const r.Op, verts: []const f32, c: irect) ?Occ {
        const n_quads = verts.len / r.floats_per_quad;
        var i: usize = ops.len;
        while (i > 0) {
            i -= 1;
            const o = &ops[i];
            if (o.kind != .draw) continue;
            const first: usize = o.a;
            const end = @min(first + @as(usize, o.b), n_quads);
            var q = end;
            while (q > first) {
                q -= 1;
                const base = q * r.floats_per_quad;
                if (quadCoversClip(verts[base .. base + r.floats_per_quad], c)) return .{ .op = i, .q = q };
            }
        }
        return null;
    }

    fn quad(self: *Raster, v: []const f32) void {
        const x0 = v[0];
        const y0 = v[1];
        const x1 = v[2];
        const y1 = v[3];
        if (!(x1 > x0 and y1 > y0)) return;
        const bx0 = @as(i32, @intFromFloat(@ceil(x0 - 0.5)));
        const by0 = @as(i32, @intFromFloat(@ceil(y0 - 0.5)));
        const bx1 = @as(i32, @intFromFloat(@ceil(x1 - 0.5)));
        const by1 = @as(i32, @intFromFloat(@ceil(y1 - 0.5)));
        const mode = @as(u8, @intFromFloat(v[11]));
        for (self.clips.items) |c| {
            const cx0 = @max(bx0, c.x0);
            const cy0 = @max(by0, c.y0);
            const cx1 = @min(bx1, c.x1);
            const cy1 = @min(by1, c.y1);
            if (cx0 >= cx1 or cy0 >= cy1) continue;
            if (mode == 1) {
                self.glyph(v, cx0, cy0, cx1, cy1);
            } else if (mode == 3 or mode == 4 or mode == 5) {
                self.nativeEffect(v, cx0, cy0, cx1, cy1, mode);
            } else if (mode == 6 or mode == 7) {
                self.gradient(v, cx0, cy0, cx1, cy1, mode);
            } else if (mode == 8) {
                self.circle(v, cx0, cy0, cx1, cy1);
            } else if (mode == 10) {
                self.ellipse(v, cx0, cy0, cx1, cy1);
            } else if (mode == 11) {
                self.oceanFallback(v, cx0, cy0, cx1, cy1);
            } else if (mode == 12 or mode == 15 or mode == 16) {
                // GPU-only fluid/underwater shaders; skipped on frame 0 CPU fallback.
            } else if (mode == 14) {
                self.boxShadow(v, cx0, cy0, cx1, cy1);
            } else {
                self.rect(v, cx0, cy0, cx1, cy1);
            }
        }
    }

    fn quadClip(self: *Raster, v: []const f32, c: irect) void {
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
        if (mode == 1) {
            self.glyph(v, cx0, cy0, cx1, cy1);
        } else if (mode == 3 or mode == 4 or mode == 5) {
            self.nativeEffect(v, cx0, cy0, cx1, cy1, mode);
        } else if (mode == 6 or mode == 7) {
            self.gradient(v, cx0, cy0, cx1, cy1, mode);
        } else if (mode == 8) {
            self.circle(v, cx0, cy0, cx1, cy1);
        } else if (mode == 10) {
            self.ellipse(v, cx0, cy0, cx1, cy1);
        } else if (mode == 11) {
            self.oceanFallback(v, cx0, cy0, cx1, cy1);
        } else if (mode == 12 or mode == 15 or mode == 16) {
            // GPU-only fluid/underwater shaders.
        } else if (mode == 14) {
            self.boxShadow(v, cx0, cy0, cx1, cy1);
        } else {
            self.rect(v, cx0, cy0, cx1, cy1);
        }
    }

    fn erfApprox1(x: f32) f32 {
        const s: f32 = if (x < 0) -1.0 else 1.0;
        const a = @abs(x);
        var t = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
        t *= t;
        return s - s / (t * t);
    }

    fn boxShadow(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
        const x0 = v[0];
        const y0 = v[1];
        const x1 = v[2];
        const y1 = v[3];
        const px0 = v[4];
        const py0 = v[5];
        const px1 = v[6];
        const py1 = v[7];
        const hw = v[8];
        const hh = v[9];
        const tl = v[12];
        const tr = v[13];
        const br = v[14];
        const bl = v[15];
        const fr = v[16];
        const fg = v[17];
        const fb = v[18];
        const fa = v[19];
        const sigma = @max(v[28], 0.5);
        const inv_sqrt2_sigma = 0.70710678 / sigma;
        const inv_2sigma2 = 1.0 / (2.0 * sigma * sigma);
        const inv_norm = 1.0 / (2.50662827 * sigma);
        const sx = (px1 - px0) / (x1 - x0);
        const sy = (py1 - py0) / (y1 - y0);

        var y = iy0;
        while (y < iy1) : (y += 1) {
            const py = py0 + (@as(f32, @floatFromInt(y)) + 0.5 - y0) * sy;
            const low = py - hh;
            const high = py + hh;
            const start = std.math.clamp(-3.0 * sigma, low, high);
            const end = std.math.clamp(3.0 * sigma, low, high);
            const span = end - start;
            if (span <= 0) continue;
            const step = span / 8.0;
            const drow = self.px[@intCast(y * self.stride)..];
            var x = ix0;
            while (x < ix1) : (x += 1) {
                const px = px0 + (@as(f32, @floatFromInt(x)) + 0.5 - x0) * sx;
                const corner_raw = if (py < 0) (if (px < 0) tl else tr) else (if (px < 0) bl else br);
                const c = @min(corner_raw, @min(hw, hh));
                var sy_off = start + step * 0.5;
                var val: f32 = 0;
                for (0..8) |_| {
                    const yy = py - sy_off;
                    const delta = @min(hh - c - @abs(yy), 0.0);
                    const curved = hw - c + @sqrt(@max(0.0, c * c - delta * delta));
                    const int_a = 0.5 + 0.5 * erfApprox1((px - curved) * inv_sqrt2_sigma);
                    const int_b = 0.5 + 0.5 * erfApprox1((px + curved) * inv_sqrt2_sigma);
                    const g = @exp(-(sy_off * sy_off) * inv_2sigma2) * inv_norm;
                    val += (int_b - int_a) * g * step;
                    sy_off += step;
                }
                const cov = clamp01(val);
                if (cov <= 0.001) continue;
                const sr = u8v(fr * cov);
                const sg = u8v(fg * cov);
                const sb = u8v(fb * cov);
                const sa = u8v(fa * cov);
                if (sa == 0) continue;
                blend(&drow[@intCast(x)], sr, sg, sb, sa);
            }
        }
    }

    /// CPU stand-in for the `mode_ocean` water shader, drawn before Direct3D 11 is ready and on
    /// machines without it. Same camera and water colours, held still: the lit surface overhead
    /// with its caustic network, the light shafts and the haze over the seafloor. Each pixel
    /// depends only on its position, so partial repaints match; it runs eight pixels at a time
    /// with a polynomial sine and no per-pixel branch.
    fn oceanFallback(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
        const x0 = v[0];
        const y0 = v[1];
        const w = @max(v[2] - x0, 1.0);
        const h = @max(v[3] - y0, 1.0);
        // World units from the view centre to its side edge, per unit of distance.
        const half_span = w / h * ocean_tan_half_fov;
        const lanes = OceanV{ 0, 1, 2, 3, 4, 5, 6, 7 };
        const ndc_step: OceanV = @splat(2.0 / w);
        const one: OceanV = @splat(1.0);
        const zero: OceanV = @splat(0.0);

        var y = iy0;
        while (y < iy1) : (y += 1) {
            const vy = clamp01((@as(f32, @floatFromInt(y)) + 0.5 - y0) / h);
            const ray_y = (1.0 - vy * 2.0) * ocean_tan_half_fov;

            // 1. Water colour by view elevation, lit from above, plus the mean ambient shimmer.
            var base = oceanDepthColor(vy);
            const glow = @exp(-vy * 3.4);
            const shimmer = 0.035 * @exp(-vy * 2.15);
            base[0] += 0.040 * glow + 0.18 * shimmer;
            base[1] += 0.20 * glow + 0.62 * shimmer;
            base[2] += 0.30 * glow + 0.84 * shimmer;

            // 2. The underside of the surface: its even sheet of light goes in the row colour,
            // the swell and the caustic network vary along the row.
            var surf_dist: f32 = 0;
            var surf_vis: f32 = 0;
            if (ray_y > 0) {
                surf_dist = ocean_surface_height / ray_y;
                surf_vis = @exp(-surf_dist / 8.5) * smoothstep(0.0, 0.05, ray_y);
                const sheet = 0.30 + 0.30 * smoothstep(0.02, 0.30, ray_y);
                base[0] += 0.16 * sheet * surf_vis;
                base[1] += 0.50 * sheet * surf_vis;
                base[2] += 0.70 * sheet * surf_vis;
            }
            const surf_on = surf_vis > 0.003;

            // 3. Light shafts crossing this row: centre, half width and strength in pixels.
            var shaft_cx: [ocean_shafts.len]f32 = undefined;
            var shaft_inv_hw: [ocean_shafts.len]f32 = undefined;
            var shaft_lo: [ocean_shafts.len]f32 = undefined;
            var shaft_hi: [ocean_shafts.len]f32 = undefined;
            var shaft_amp: [ocean_shafts.len]f32 = undefined;
            for (ocean_shafts, 0..) |sh, i| {
                const hy = ray_y * sh.dist;
                const below = ocean_surface_height - hy;
                const in_water = below >= 0 and hy >= -ocean_floor_depth;
                const px_per_unit = 0.5 * w / (sh.dist * half_span);
                const hw_px = sh.half_width * px_per_unit;
                // Columns lean a little as they descend, as in the shader.
                const cx = (1.0 + (sh.x - below * 0.24) / (sh.dist * half_span)) * 0.5 * w;
                shaft_cx[i] = cx;
                shaft_inv_hw[i] = 1.0 / hw_px;
                shaft_lo[i] = cx - 2.0 * hw_px;
                shaft_hi[i] = cx + 2.0 * hw_px;
                shaft_amp[i] = if (in_water) sh.strength * 0.25 * @exp(-below * 0.30) * @exp(-sh.dist / 15.0) else 0;
            }

            // 5. The seafloor shows through a lot of water: the row fades toward the sand colour.
            var floor_mix: f32 = 0;
            if (ray_y < 0) floor_mix = @exp(-(ocean_floor_depth / -ray_y) / 8.0);
            const keep: OceanV = @splat(1.0 - floor_mix);
            const ground_r: OceanV = @splat(0.034 * floor_mix);
            const ground_g: OceanV = @splat(0.131 * floor_mix);
            const ground_b: OceanV = @splat(0.205 * floor_mix);

            // 6. Vignette, split into row and column terms.
            const dv = vy - 0.42;
            const vig_row: OceanV = @splat(dv * dv);

            const base_r: OceanV = @splat(base[0]);
            const base_g: OceanV = @splat(base[1]);
            const base_b: OceanV = @splat(base[2]);
            const surf_x: OceanV = @splat(half_span * surf_dist);
            const surf_vis_v: OceanV = @splat(surf_vis);
            const row_start: usize = @intCast(y * self.stride);

            var x = ix0;
            while (x < ix1) : (x += 8) {
                const px_x = @as(OceanV, @splat(@as(f32, @floatFromInt(x)) + 0.5 - x0)) + lanes;
                const ndc = px_x * ndc_step - one;
                var cr = base_r;
                var cg = base_g;
                var cb = base_b;

                if (surf_on) {
                    const sx = ndc * surf_x;
                    const sz = surf_dist;
                    const warp = fastSin8(sx * @as(OceanV, @splat(0.8)) + @as(OceanV, @splat(0.6 * sz + 1.3))) * @as(OceanV, @splat(0.45));
                    const q = sx + warp;
                    const wave = fastSin8(q * @as(OceanV, @splat(3.1)) + @as(OceanV, @splat(0.9 * sz))) +
                        fastSin8(q * @as(OceanV, @splat(-1.7)) + @as(OceanV, @splat(2.6 * sz + 2.1))) +
                        fastSin8(q * @as(OceanV, @splat(-1.4)) + @as(OceanV, @splat(-2.9 * sz + 4.0)));
                    var ridge = @max(one - @abs(wave) * @as(OceanV, @splat(0.42)), zero);
                    ridge = ridge * ridge;
                    ridge = ridge * ridge;
                    const swell = fastSin8(sx * @as(OceanV, @splat(0.62)) + @as(OceanV, @splat(0.35 * sz))) * surf_vis_v;
                    ridge *= surf_vis_v;
                    cr += swell * @as(OceanV, @splat(0.016)) + ridge * @as(OceanV, @splat(0.186));
                    cg += swell * @as(OceanV, @splat(0.050)) + ridge * @as(OceanV, @splat(0.484));
                    cb += swell * @as(OceanV, @splat(0.070)) + ridge * @as(OceanV, @splat(0.595));
                }

                const chunk_lo = @as(f32, @floatFromInt(x)) - x0;
                const chunk_hi = chunk_lo + 8.0;
                var light: OceanV = zero;
                for (0..ocean_shafts.len) |i| {
                    if (shaft_amp[i] <= 0.002 or shaft_hi[i] < chunk_lo or shaft_lo[i] > chunk_hi) continue;
                    const dx = (px_x - @as(OceanV, @splat(shaft_cx[i]))) * @as(OceanV, @splat(shaft_inv_hw[i]));
                    var bump = @max(one - dx * dx * @as(OceanV, @splat(0.25)), zero);
                    bump = bump * bump;
                    bump = bump * bump;
                    light += bump * @as(OceanV, @splat(shaft_amp[i]));
                }
                cr += light * @as(OceanV, @splat(0.20));
                cg += light * @as(OceanV, @splat(0.66));
                cb += light * @as(OceanV, @splat(0.84));

                cr = cr * keep + ground_r;
                cg = cg * keep + ground_g;
                cb = cb * keep + ground_b;

                const hx = ndc * @as(OceanV, @splat(0.5 * 1.15));
                const vig = one - (hx * hx + vig_row) * @as(OceanV, @splat(0.22));
                const packed_px = packOcean8(cr * vig, cg * vig, cb * vig);

                const start = row_start + @as(usize, @intCast(x));
                const n: usize = @intCast(@min(ix1 - x, 8));
                if (n == 8) {
                    self.px[start..][0..8].* = packed_px;
                } else {
                    const arr: [8]u32 = packed_px;
                    @memcpy(self.px[start..][0..n], arr[0..n]);
                }
            }
        }
    }

    fn ellipse(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
        const x0 = v[0];
        const y0 = v[1];
        const x1 = v[2];
        const y1 = v[3];
        const bx = (v[6] - v[4]) / (x1 - x0);
        const by = (v[7] - v[5]) / (y1 - y0);
        const fill = [4]f32{ v[16], v[17], v[18], v[19] };
        if (u8v(fill[3]) == 0 and (u8v(fill[0]) | u8v(fill[1]) | u8v(fill[2])) == 0) return;
        const c = v[24];
        const s = v[25];
        const rx = @max(v[30], 0.0001);
        const ry = @max(v[31], 0.0001);
        const aa = 1.0 / rx;
        const ab = 1.0 / ry;
        const inv_rx2 = aa * aa;
        const inv_ry2 = ab * ab;

        var y = iy0;
        while (y < iy1) : (y += 1) {
            const py = v[5] + (@as(f32, @floatFromInt(y)) + 0.5 - y0) * by;
            const row = self.px[@intCast(y * self.stride + ix0)..@intCast(y * self.stride + ix1)];
            for (row, 0..) |*dst, i| {
                const px = v[4] + (@as(f32, @floatFromInt(ix0 + @as(i32, @intCast(i)))) + 0.5 - x0) * bx;
                const lx = c * px + s * py;
                const ly = -s * px + c * py;
                const nx = lx * aa;
                const ny = ly * ab;
                const d = @sqrt(nx * nx + ny * ny);
                const opacity = if (d < 0.001) @as(f32, 1.0) else blk: {
                    const gx = lx * inv_rx2;
                    const gy = ly * inv_ry2;
                    const grad = @max(@sqrt(gx * gx + gy * gy), 1e-6);
                    const dist_px = (d - 1.0) * d / grad;
                    break :blk clamp01(0.5 - dist_px);
                };
                if (opacity <= 0) continue;
                blend(dst, u8v(fill[0] * opacity), u8v(fill[1] * opacity), u8v(fill[2] * opacity), u8v(fill[3] * opacity));
            }
        }
    }

    fn circle(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
        const x0 = v[0];
        const y0 = v[1];
        const x1 = v[2];
        const y1 = v[3];
        const bx = (v[6] - v[4]) / (x1 - x0);
        const by = (v[7] - v[5]) / (y1 - y0);
        const half_thick = v[10] * 0.5;
        const fill = [4]f32{ v[16], v[17], v[18], v[19] };
        if (u8v(fill[3]) == 0 and (u8v(fill[0]) | u8v(fill[1]) | u8v(fill[2])) == 0) return;
        const cx = v[28];
        const cy = v[29];
        const radius = v[30];

        var y = iy0;
        while (y < iy1) : (y += 1) {
            const py = v[5] + (@as(f32, @floatFromInt(y)) + 0.5 - y0) * by;
            const dy = py - cy;
            const dyy = dy * dy;
            const row = self.px[@intCast(y * self.stride + ix0)..@intCast(y * self.stride + ix1)];
            for (row, 0..) |*dst, i| {
                const px = v[4] + (@as(f32, @floatFromInt(ix0 + @as(i32, @intCast(i)))) + 0.5 - x0) * bx;
                const dx = px - cx;
                const dist = @sqrt(dx * dx + dyy);
                const signed = @abs(dist - radius) - half_thick;
                const opacity = clamp01(0.5 - signed);
                if (opacity <= 0) continue;
                blend(dst, u8v(fill[0] * opacity), u8v(fill[1] * opacity), u8v(fill[2] * opacity), u8v(fill[3] * opacity));
            }
        }
    }

    fn gradient(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32, mode: u8) void {
        const x0 = v[0];
        const y0 = v[1];
        const x1 = v[2];
        const y1 = v[3];
        const bx = (v[6] - v[4]) / (x1 - x0);
        const by = (v[7] - v[5]) / (y1 - y0);
        const hw = v[8];
        const hh = v[9];
        const radii = [4]f32{ v[12], v[13], v[14], v[15] };
        const from = [4]f32{ v[16], v[17], v[18], v[19] };
        const to = [4]f32{ v[20], v[21], v[22], v[23] };
        const ax = v[28];
        const ay = v[29];
        const extent = @max(v[30], 0.0001);

        var y = iy0;
        while (y < iy1) : (y += 1) {
            const py = v[5] + (@as(f32, @floatFromInt(y)) + 0.5 - y0) * by;
            const row = self.px[@intCast(y * self.stride + ix0)..@intCast(y * self.stride + ix1)];
            for (row, 0..) |*dst, i| {
                const px = v[4] + (@as(f32, @floatFromInt(ix0 + @as(i32, @intCast(i)))) + 0.5 - x0) * bx;
                const radius = if (py < 0)
                    (if (px < 0) radii[0] else radii[1])
                else
                    (if (px < 0) radii[3] else radii[2]);
                const qx = @abs(px) - hw + radius;
                const qy = @abs(py) - hh + radius;
                const outside_x = @max(qx, 0);
                const outside_y = @max(qy, 0);
                const distance = @sqrt(outside_x * outside_x + outside_y * outside_y) +
                    @min(@max(qx, qy), 0) - radius;
                const alpha = clamp01(0.5 - distance);
                if (alpha <= 0) continue;
                var t: f32 = undefined;
                if (mode == 6) {
                    t = (px * ax + py * ay) / extent * 0.5 + 0.5;
                } else {
                    // Elliptical, optionally rotated radial distance.
                    const dx = px - ax;
                    const dy = py - ay;
                    const ry = if (v[31] > 0) v[31] else extent;
                    const c = v[24];
                    const s = v[25];
                    const lx = c * dx + s * dy;
                    const ly = -s * dx + c * dy;
                    const nx = lx / extent;
                    const ny = ly / ry;
                    t = @sqrt(nx * nx + ny * ny);
                }
                t = clamp01(t);
                const cr = from[0] + (to[0] - from[0]) * t;
                const cg = from[1] + (to[1] - from[1]) * t;
                const cb = from[2] + (to[2] - from[2]) * t;
                const ca = from[3] + (to[3] - from[3]) * t;
                blend(dst, u8v(cr * alpha), u8v(cg * alpha), u8v(cb * alpha), u8v(ca * alpha));
            }
        }
    }

    fn nativeEffect(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32, mode: u8) void {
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
        // An edge glow (mode 4) only lights pixels within `ring_w` of the border; deeper in
        // the box |distance| >= ring_w, its opacity is exactly zero and the row skips them.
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
                // One local unit of margin keeps rounding at the span ends on the lit side.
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

    fn effectRun(run: []u32, first: usize, v: []const f32, ix0: i32, x0: f32, bx: f32, local_y: f32, radii: [4]f32, fill: [4]f32, mode: u8) void {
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

    fn glyph(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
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

    fn rect(self: *Raster, v: []const f32, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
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

    fn rectPixels(self: *Raster, row: []u32, v: []const f32, bx: f32, ay: f32, r_l: f32, r_r: f32, xa: i32, xb: i32, hw: f32, hh: f32, bw: f32, fill: [4]f32, bord: [4]f32) void {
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

    fn upload(self: *Raster, o: *const r.Op, stage: []const u8) void {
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

    fn drawImageClip(self: *Raster, v: []const f32, img: *r.Image, c: irect) void {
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
        if (mode == 9) {
            self.blitImageRotated(v, img, cx0, cy0, cx1, cy1);
        } else if (mode == 11) {
            self.oceanFallback(v, cx0, cy0, cx1, cy1);
        } else if (mode == 12) {
            // GPU-only specular water ripple overlay.
        } else {
            self.blitImage(v, img, cx0, cy0, cx1, cy1);
        }
    }

    fn blitImageRotated(self: *Raster, v: []const f32, img: *r.Image, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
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
                // Inverse rotation of the sample point into the sprite frame.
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

    fn blitImage(self: *Raster, v: []const f32, img: *r.Image, ix0: i32, iy0: i32, ix1: i32, iy1: i32) void {
        const x0 = v[0];
        const y0 = v[1];
        const x1 = v[2];
        const y1 = v[3];
        const dw = x1 - x0;
        const dh = y1 - y0;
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
        // Fill alpha fades the whole image (element opacity); 255 keeps the exact old path.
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
};

fn clipsDisjoint(clips: []const irect) bool {
    if (clips.len <= 1) return true;
    if (clips.len > 16) return false;
    for (clips, 0..) |a, i| {
        for (clips[i + 1 ..]) |b| {
            if (a.x0 < b.x1 and b.x0 < a.x1 and a.y0 < b.y1 and b.y0 < a.y1) return false;
        }
    }
    return true;
}

fn quadCoversClip(v: []const f32, c: irect) bool {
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

fn roundedMask(px: f32, py: f32, hw: f32, hh: f32, tl: f32, tr: f32, br: f32, bl: f32) u32 {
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

fn clamp01(f: f32) f32 {
    if (f < 0) return 0;
    if (f > 1) return 1;
    return f;
}

// The ocean scene of `mode_ocean` (shaders/dx11/d3d11.hlsl): camera, surface and seafloor.
const ocean_tan_half_fov: f32 = 0.30934;
const ocean_surface_height: f32 = 2.4;
const ocean_floor_depth: f32 = 4.0;

const OceanV = @Vector(8, f32);

/// Light shafts of the still CPU ocean: distance ahead, place across, half width, strength.
const ocean_shafts = [_]struct { dist: f32, x: f32, half_width: f32, strength: f32 }{
    .{ .dist = 6.5, .x = -2.6, .half_width = 0.30, .strength = 0.9 },
    .{ .dist = 8.0, .x = -0.6, .half_width = 0.22, .strength = 0.7 },
    .{ .dist = 7.0, .x = 1.9, .half_width = 0.34, .strength = 1.0 },
    .{ .dist = 11.0, .x = -4.4, .half_width = 0.20, .strength = 0.6 },
    .{ .dist = 12.5, .x = 0.9, .half_width = 0.25, .strength = 0.75 },
    .{ .dist = 10.0, .x = 4.2, .half_width = 0.28, .strength = 0.8 },
    .{ .dist = 15.0, .x = -1.8, .half_width = 0.22, .strength = 0.55 },
};

/// Water colour by view elevation `y` (0 top, 1 bottom), as `oceanDepthColor` in the shader.
fn oceanDepthColor(y: f32) [3]f32 {
    const top = [3]f32{ 0.056, 0.335, 0.525 };
    const mid = [3]f32{ 0.022, 0.155, 0.285 };
    const bot = [3]f32{ 0.008, 0.054, 0.120 };
    var out: [3]f32 = undefined;
    if (y < 0.44) {
        const k = smoothstep(0.0, 0.44, y);
        for (0..3) |i| out[i] = top[i] + (mid[i] - top[i]) * k;
    } else {
        const k = smoothstep(0.44, 1.0, y);
        for (0..3) |i| out[i] = mid[i] + (bot[i] - mid[i]) * k;
    }
    return out;
}

/// Sine to within 0.001: a parabola through the half period, refined once.
fn fastSin8(x: OceanV) OceanV {
    const tau: OceanV = @splat(std.math.tau);
    const a = x - @round(x * @as(OceanV, @splat(1.0 / std.math.tau))) * tau;
    const y = a * @as(OceanV, @splat(4.0 / std.math.pi)) - a * @abs(a) * @as(OceanV, @splat(4.0 / (std.math.pi * std.math.pi)));
    return (y * @abs(y) - y) * @as(OceanV, @splat(0.225)) + y;
}

/// Eight 0..1 colours to 0x00RRGGBB pixels.
fn packOcean8(cr: OceanV, cg: OceanV, cb: OceanV) @Vector(8, u32) {
    const zero: OceanV = @splat(0.0);
    const one: OceanV = @splat(1.0);
    const k: OceanV = @splat(255.0);
    const half: OceanV = @splat(0.5);
    const r8: @Vector(8, u32) = @intFromFloat(@min(@max(cr, zero), one) * k + half);
    const g8: @Vector(8, u32) = @intFromFloat(@min(@max(cg, zero), one) * k + half);
    const b8: @Vector(8, u32) = @intFromFloat(@min(@max(cb, zero), one) * k + half);
    return r8 * @as(@Vector(8, u32), @splat(65536)) + g8 * @as(@Vector(8, u32), @splat(256)) + b8;
}

fn smoothstep(edge0: f32, edge1: f32, value: f32) f32 {
    const t = clamp01((value - edge0) / (edge1 - edge0));
    return t * t * (3 - 2 * t);
}

pub fn u8v(f: f32) u32 {
    if (!(f > 0)) return 0;
    if (f >= 1) return 255;
    return @intFromFloat(f * 255 + 0.5);
}

fn pack8(rr: u32, gg: u32, bb: u32) u32 {
    return rr << 16 | gg << 8 | bb;
}

fn mul255(a: u32, b: u32) u32 {
    const t = a * b + 128;
    return (t + (t >> 8)) >> 8;
}

fn blend(dst: *u32, sr: u32, sg: u32, sb: u32, sa: u32) void {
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

/// Fills dst with v; large spans use doubling so the backend emits wide stores.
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
