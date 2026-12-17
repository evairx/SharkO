const std = @import("std");
const motor = @import("motor");
const ocean = @import("../ocean.zig");
const gpu = motor.renderer;
const wave_w = ocean.wave_w;
const wave_h = ocean.wave_h;
const wave_cells = ocean.wave_cells;
const wave_step_dt = ocean.wave_step_dt;

pub const WaterSim = struct {
    cur: []f32 = &.{},
    prev: []f32 = &.{},
    bgra: []u8 = &.{},
    img: gpu.Image = .{},
    sim_acc: f32 = 0,
    active: bool = false,

    pub fn init(self: *WaterSim, a: std.mem.Allocator) !void {
        const cur = try a.alloc(f32, wave_cells);
        errdefer a.free(cur);
        const prev = try a.alloc(f32, wave_cells);
        errdefer a.free(prev);
        const bgra = try a.alloc(u8, wave_cells * 4);
        errdefer a.free(bgra);
        @memset(cur, 0);
        @memset(prev, 0);
        fillFlatNormalMap(bgra);
        self.* = .{
            .cur = cur,
            .prev = prev,
            .bgra = bgra,
            .img = .{
                .id = 1,
                .w = @intCast(wave_w),
                .h = @intCast(wave_h),
                .bgra = bgra,
            },
            .sim_acc = 0,
            .active = false,
        };
    }

    pub fn deinit(self: *WaterSim, a: std.mem.Allocator) void {
        if (self.cur.len > 0) a.free(self.cur);
        if (self.prev.len > 0) a.free(self.prev);
        if (self.bgra.len > 0) a.free(self.bgra);
        self.* = .{};
    }

    fn fillFlatNormalMap(bgra: []u8) void {
        var i: usize = 0;
        while (i < bgra.len) : (i += 4) {
            bgra[i + 0] = 128;
            bgra[i + 1] = 128;
            bgra[i + 2] = 128;
            bgra[i + 3] = 255;
        }
    }

    pub fn injectDrop(self: *WaterSim, u: f32, v: f32, radius_cells: f32, strength: f32) void {
        if (self.cur.len == 0) return;
        const cx = std.math.clamp(u, 0.0, 1.0) * @as(f32, @floatFromInt(wave_w - 1));
        const cy = std.math.clamp(v, 0.0, 1.0) * @as(f32, @floatFromInt(wave_h - 1));
        self.stampBrush(cx, cy, radius_cells, strength, strength * 0.30);
        self.active = true;
    }

    pub fn injectStroke(self: *WaterSim, nu0: f32, nv0: f32, nu1: f32, nv1: f32, radius_cells: f32, strength: f32) void {
        if (self.cur.len == 0) return;
        const x0 = std.math.clamp(nu0, 0.0, 1.0) * @as(f32, @floatFromInt(wave_w - 1));
        const y0 = std.math.clamp(nv0, 0.0, 1.0) * @as(f32, @floatFromInt(wave_h - 1));
        const x1 = std.math.clamp(nu1, 0.0, 1.0) * @as(f32, @floatFromInt(wave_w - 1));
        const y1 = std.math.clamp(nv1, 0.0, 1.0) * @as(f32, @floatFromInt(wave_h - 1));
        const dx = x1 - x0;
        const dy = y1 - y0;
        const dist = @sqrt(dx * dx + dy * dy);
        const steps: usize = @min(@as(usize, 40), @max(@as(usize, 1), @as(usize, @intFromFloat(@ceil(dist * 1.8)))));
        const inv_steps = 1.0 / @as(f32, @floatFromInt(steps));
        const step_amp = strength * inv_steps;
        var s: usize = 1;
        while (s <= steps) : (s += 1) {
            const frac = @as(f32, @floatFromInt(s)) * inv_steps;
            self.stampBrush(x0 + dx * frac, y0 + dy * frac, radius_cells, step_amp, step_amp * 0.40);
        }
        self.active = true;
    }

    fn stampBrush(self: *WaterSim, cx: f32, cy: f32, radius: f32, cur_amp: f32, prev_amp: f32) void {
        const r_i: i32 = @intFromFloat(@ceil(radius));
        const ix_center: i32 = @intFromFloat(@round(cx));
        const iy_center: i32 = @intFromFloat(@round(cy));
        const min_x = @max(@as(i32, 2), ix_center - r_i);
        const max_x = @min(@as(i32, @intCast(wave_w - 3)), ix_center + r_i);
        const min_y = @max(@as(i32, 2), iy_center - r_i);
        const max_y = @min(@as(i32, @intCast(wave_h - 3)), iy_center + r_i);
        const inv_r = 1.0 / @max(radius, 0.5);

        var iy = min_y;
        while (iy <= max_y) : (iy += 1) {
            const dy = @as(f32, @floatFromInt(iy)) - cy;
            const row = @as(usize, @intCast(iy)) * wave_w;
            var ix = min_x;
            while (ix <= max_x) : (ix += 1) {
                const dx = @as(f32, @floatFromInt(ix)) - cx;
                const d_norm = @sqrt(dx * dx + dy * dy) * inv_r;
                if (d_norm >= 1.0) continue;
                const w_k = 0.5 * (1.0 + @cos(std.math.pi * d_norm));
                const idx = row + @as(usize, @intCast(ix));
                self.cur[idx] = std.math.clamp(self.cur[idx] + cur_amp * w_k, -1.15, 1.15);
                self.prev[idx] = std.math.clamp(self.prev[idx] + prev_amp * w_k, -1.15, 1.15);
            }
        }
    }

    pub fn update(self: *WaterSim, dt: f32) void {
        if (!self.active or self.cur.len == 0) return;
        self.sim_acc = @min(self.sim_acc + dt, wave_step_dt * 2.5);
        var stepped = false;
        while (self.sim_acc >= wave_step_dt) {
            self.sim_acc -= wave_step_dt;
            self.stepOnce();
            stepped = true;
        }
        if (!stepped) return;
        self.packNormals();
    }

    fn stepOnce(self: *WaterSim) void {
        const cur = self.cur;
        const prev = self.prev;
        const w = wave_w;
        const h = wave_h;
        var max_e: f32 = 0;

        var y: usize = 1;
        while (y < h - 1) : (y += 1) {
            const row = y * w;
            const ey = @min(y, h - 1 - y);
            var x: usize = 1;
            while (x < w - 1) : (x += 1) {
                const idx = row + x;
                const avg_card = cur[idx - 1] + cur[idx + 1] + cur[idx - w] + cur[idx + w];
                const avg_diag = cur[idx - w - 1] + cur[idx - w + 1] + cur[idx + w - 1] + cur[idx + w + 1];
                const lap = 0.20 * avg_card + 0.05 * avg_diag - cur[idx];
                const edge_dist = @min(ey, @min(x, w - 1 - x));
                const damp: f32 = if (edge_dist < 6)
                    0.885 + 0.009 * @as(f32, @floatFromInt(edge_dist))
                else
                    0.942;
                const next = std.math.clamp((2.0 * cur[idx] - prev[idx] + 0.34 * lap) * damp, -0.85, 0.85);
                prev[idx] = next;
                const a_next = @abs(next);
                if (a_next > max_e) max_e = a_next;
            }
        }

        self.cur = prev;
        self.prev = cur;

        if (max_e < 0.0005) {
            @memset(self.cur, 0);
            @memset(self.prev, 0);
            fillFlatNormalMap(self.bgra);
            self.img.id += 1;
            self.active = false;
            self.sim_acc = 0;
        }
    }

    fn packNormals(self: *WaterSim) void {
        if (!self.active) return;
        const cur = self.cur;
        const bgra = self.bgra;
        const w = wave_w;
        const h = wave_h;

        var y: usize = 1;
        while (y < h - 1) : (y += 1) {
            const row = y * w;
            var x: usize = 1;
            while (x < w - 1) : (x += 1) {
                const idx = row + x;
                const tl = cur[idx - w - 1];
                const tc = cur[idx - w];
                const tr = cur[idx - w + 1];
                const ml = cur[idx - 1];
                const mr = cur[idx + 1];
                const bl = cur[idx + w - 1];
                const bc = cur[idx + w];
                const br = cur[idx + w + 1];
                const gx = (tr + 2.0 * mr + br) - (tl + 2.0 * ml + bl);
                const gy = (bl + 2.0 * bc + br) - (tl + 2.0 * tc + tr);
                const nx = std.math.clamp(gx * 0.62, -1.0, 1.0);
                const ny = std.math.clamp(gy * 0.62, -1.0, 1.0);
                const hv = std.math.clamp(cur[idx] * 1.25, -1.0, 1.0);
                const o = idx * 4;
                bgra[o + 0] = @intFromFloat(std.math.clamp(128.0 + hv * 127.0, 0.0, 255.0));
                bgra[o + 1] = @intFromFloat(std.math.clamp(128.0 + ny * 127.0, 0.0, 255.0));
                bgra[o + 2] = @intFromFloat(std.math.clamp(128.0 + nx * 127.0, 0.0, 255.0));
                bgra[o + 3] = 255;
            }
        }
        self.img.id += 1;
    }
};
