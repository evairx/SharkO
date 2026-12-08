//! CPU backend: rasterize into a top-down 32-bpp DIB selected into a memory DC
//! and blit only damaged rectangles to the window.
//!
//! DIB capacity is amortized (capW/capH, aligned to 256 with a quarter-growth
//! step) and preserved when it grows, so repeated resizes do not recreate a
//! kernel bitmap every frame. Damage is a hash-based multiset diff between the
//! previous and current quad sequences, with the perimeter-strip delta that
//! keeps a 1px resize from repainting the whole window.
const std = @import("std");
const w = @import("win32.zig");
const r = @import("renderer.zig");
const raster_mod = @import("raster.zig");

const irect = raster_mod.irect;

const damage_max_rects = 16;
const damage_gap = 8;
const merge_max_waste: i64 = 4096;

pub const Backend = struct {
    a: std.mem.Allocator,
    hwnd: w.HWND,
    mem_dc: w.HDC,
    mem_dc_valid: bool = true,
    bmp: ?w.HBITMAP = null,
    old_bmp: ?w.HGDIOBJ = null,

    buf: []u32 = &.{},
    px: []u32 = &.{},
    w: i32 = 0,
    h: i32 = 0,
    cap_w: i32 = 0,
    cap_h: i32 = 0,
    drawn_w: i32 = 0,
    drawn_h: i32 = 0,
    dibs: i32 = 0,
    vs: bool = true,
    inval: bool = true,
    has_surface: bool = false,
    have_old: bool = false,
    has_expose: bool = false,
    expose_rect: irect = .{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 },

    rs: raster_mod.Raster,

    prev_quads: std.ArrayListUnmanaged(f32) = .{},
    prev_hash: std.ArrayListUnmanaged(u64) = .{},
    cur_hash: std.ArrayListUnmanaged(u64) = .{},
    prev_clear: r.Color = .{},
    dmg_rects: std.ArrayListUnmanaged(irect) = .{},
    clip: std.ArrayListUnmanaged(irect) = .{},
    mp: std.AutoHashMapUnmanaged(u64, i32) = .{},
    mc: std.AutoHashMapUnmanaged(u64, i32) = .{},

    pub fn init(a: std.mem.Allocator, hwnd: w.HWND) !Backend {
        const dc = w.GetDC(hwnd) orelse return error.NoDC;
        defer _ = w.ReleaseDC(hwnd, dc);
        const mem = w.CreateCompatibleDC(dc) orelse return error.NoMemDC;
        return .{
            .a = a,
            .hwnd = hwnd,
            .mem_dc = mem,
            .rs = raster_mod.Raster.init(a),
        };
    }

    pub fn deinit(self: *Backend) void {
        if (self.mem_dc_valid) {
            if (self.old_bmp) |o| _ = w.SelectObject(self.mem_dc, o);
            if (self.bmp) |b| _ = w.DeleteObject(b);
            _ = w.DeleteDC(self.mem_dc);
        }
        self.mem_dc_valid = false;
        self.rs.deinit();
        self.prev_quads.deinit(self.a);
        self.prev_hash.deinit(self.a);
        self.cur_hash.deinit(self.a);
        self.dmg_rects.deinit(self.a);
        self.clip.deinit(self.a);
        self.mp.deinit(self.a);
        self.mc.deinit(self.a);
    }

    pub fn info(self: *const Backend) struct { api: []const u8, device: []const u8 } {
        _ = self;
        return .{ .api = "CPU (GDI)", .device = "CPU (sin GPU)" };
    }

    pub fn invalidate(self: *Backend) void {
        self.inval = true;
    }

    pub fn addExpose(self: *Backend, x0: i32, y0: i32, x1: i32, y1: i32) void {
        if (x0 >= x1 or y0 >= y1) return;
        const rc = irect{ .x0 = x0, .y0 = y0, .x1 = x1, .y1 = y1 };
        if (!self.has_expose) {
            self.expose_rect = rc;
            self.has_expose = true;
        } else {
            self.expose_rect = self.expose_rect.union_(rc);
        }
    }

    pub fn prepare(self: *Backend, width: i32, height: i32) !bool {
        if (width <= 0 or height <= 0) return false;
        if (self.bmp == null) {
            try self.reallocDIB(width, height, width, height, false);
            return true;
        }
        if (width > self.cap_w or height > self.cap_h) {
            var new_cap_w = self.cap_w;
            if (width > new_cap_w) new_cap_w = alignUp256(@max(width, self.cap_w + @divTrunc(self.cap_w, 4)));
            var new_cap_h = self.cap_h;
            if (height > new_cap_h) new_cap_h = alignUp256(@max(height, self.cap_h + @divTrunc(self.cap_h, 4)));
            try self.reallocDIB(width, height, new_cap_w, new_cap_h, self.has_surface);
            self.inval = true;
            return true;
        }
        if (width != self.w or height != self.h) {
            self.w = width;
            self.h = height;
            self.setTarget();
            self.inval = true;
        }
        return true;
    }

    fn setTarget(self: *Backend) void {
        self.px = self.buf[0..@intCast(self.cap_w * self.h)];
        self.rs.setTarget(self.buf, self.w, self.h, self.cap_w);
    }

    fn reallocDIB(self: *Backend, width: i32, height: i32, cap_w: i32, cap_h: i32, preserve: bool) !void {
        var bmi = w.BITMAPINFO{
            .bmiHeader = .{
                .biSize = @sizeOf(w.BITMAPINFOHEADER),
                .biWidth = cap_w,
                .biHeight = -cap_h,
                .biPlanes = 1,
                .biBitCount = 32,
                .biCompression = 0,
                .biSizeImage = 0,
                .biXPelsPerMeter = 0,
                .biYPelsPerMeter = 0,
                .biClrUsed = 0,
                .biClrImportant = 0,
            },
            .bmiColors = .{0},
        };
        var bits: ?*anyopaque = null;
        const bmp = w.CreateDIBSection(self.mem_dc, &bmi, w.DIB_RGB_COLORS, &bits, null, 0) orelse return error.CreateDIB;
        if (bits == null) return error.CreateDIB;
        const total: usize = @intCast(cap_w * cap_h);
        const new_buf: []u32 = @as([*]u32, @ptrCast(@alignCast(bits.?)))[0..total];

        const had_surface = preserve and self.has_surface and self.bmp != null;
        if (had_surface) {
            const copy_w = @min(self.w, width);
            const copy_h = @min(self.h, height);
            if (copy_w > 0 and copy_h > 0) {
                var y: i32 = 0;
                while (y < copy_h) : (y += 1) {
                    const src_i: usize = @intCast(y * self.cap_w);
                    const dst_i: usize = @intCast(y * cap_w);
                    @memcpy(new_buf[dst_i .. dst_i + @as(usize, @intCast(copy_w))], self.buf[src_i .. src_i + @as(usize, @intCast(copy_w))]);
                }
            }
            if (self.drawn_w > copy_w) self.drawn_w = copy_w;
            if (self.drawn_h > copy_h) self.drawn_h = copy_h;
        }

        const old = w.SelectObject(self.mem_dc, bmp);
        if (self.bmp != null) {
            _ = w.DeleteObject(self.bmp);
        } else {
            self.old_bmp = old;
        }
        self.bmp = bmp;
        self.buf = new_buf;
        self.cap_w = cap_w;
        self.cap_h = cap_h;
        self.w = width;
        self.h = height;
        self.px = self.buf[0..@intCast(cap_w * height)];
        self.dibs += 1;
        self.rs.setTarget(self.buf, width, height, cap_w);
        if (!had_surface) {
            self.inval = true;
            self.has_surface = false;
            self.have_old = false;
            self.drawn_w = 0;
            self.drawn_h = 0;
        }
    }

    pub fn canPartial(self: *const Backend) bool {
        return self.has_surface and !self.inval and self.bmp != null;
    }

    pub fn present(self: *Backend, rr: *r.Renderer) !void {
        // Close any pending draw batch.
        rr.flush();
        if (self.bmp == null) return error.NoTarget;

        var exp = irect{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 };
        if (self.has_expose) {
            exp = .{
                .x0 = @max(self.expose_rect.x0, 0),
                .y0 = @max(self.expose_rect.y0, 0),
                .x1 = @min(self.expose_rect.x1, self.w),
                .y1 = @min(self.expose_rect.y1, self.h),
            };
            self.has_expose = false;
            self.expose_rect = .{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 };
        }

        var atlas_clear = false;
        for (rr.ops.items) |o| {
            if (o.kind == .clear_atlas) {
                atlas_clear = true;
                break;
            }
        }

        self.clip.clearRetainingCapacity();
        const verts = rr.verts.items[0 .. rr.verts.items.len / r.floats_per_quad * r.floats_per_quad];

        if (rr.partial and self.canPartial() and self.w == self.drawn_w and self.h == self.drawn_h and !atlas_clear and
            (rr.partial_clips.items.len == 0 or colorEql(rr.clear, self.prev_clear)))
        {
            if (rr.partial_clips.items.len > 0) {
                self.dmg_rects.clearRetainingCapacity();
                for (rr.partial_clips.items) |c| self.dmg_rects.append(self.a, .{ .x0 = c.x0, .y0 = c.y0, .x1 = c.x1, .y1 = c.y1 }) catch {};
                self.clip = resolvePartialClips(self.a, &self.clip, &self.dmg_rects, self.w, self.h);
            }
            if (self.clip.items.len > 0 or hasAtlasOps(rr.ops.items)) {
                self.rs.imgs = rr.imgs.items;
                self.rs.frame(rr.clear, verts, rr.ops.items, rr.stage.items, self.clip.items);
                self.rs.imgs = &.{};
            }
            if (self.clip.items.len > 0) self.have_old = false;
        } else {
            self.cur_hash = hashQuads(self.a, &self.cur_hash, verts);
            const full = self.inval or !self.has_surface or !self.have_old or atlas_clear or !colorEql(rr.clear, self.prev_clear);
            if (full) {
                self.clip.append(self.a, .{ .x0 = 0, .y0 = 0, .x1 = self.w, .y1 = self.h }) catch {};
            } else if (self.w == self.drawn_w and self.h == self.drawn_h) {
                self.diff(&self.clip, self.prev_quads.items, self.prev_hash.items, verts, self.cur_hash.items, self.w, self.h);
            } else {
                const cw = @min(self.w, self.drawn_w);
                const ch = @min(self.h, self.drawn_h);
                self.diffRects(self.prev_quads.items, self.prev_hash.items, verts, self.cur_hash.items, cw, ch);
                if (self.w > self.drawn_w) self.dmg_rects.append(self.a, .{ .x0 = self.drawn_w, .y0 = 0, .x1 = self.w, .y1 = self.h }) catch {};
                if (self.h > self.drawn_h) self.dmg_rects.append(self.a, .{ .x0 = 0, .y0 = self.drawn_h, .x1 = cw, .y1 = self.h }) catch {};
                if (self.dmg_rects.items.len > 0) self.clip = mergeRects(self.a, &self.clip, &self.dmg_rects, self.w, self.h);
            }
            self.inval = false;

            if (self.clip.items.len > 0 or hasAtlasOps(rr.ops.items)) {
                self.rs.imgs = rr.imgs.items;
                self.rs.frame(rr.clear, verts, rr.ops.items, rr.stage.items, self.clip.items);
                self.rs.imgs = &.{};
            }

            self.prev_quads.clearRetainingCapacity();
            self.prev_quads.appendSlice(self.a, verts) catch {};
            const tmp = self.prev_hash;
            self.prev_hash = self.cur_hash;
            self.cur_hash = tmp;
            self.prev_clear = rr.clear;
            self.have_old = true;
            self.has_surface = true;
            self.drawn_w = self.w;
            self.drawn_h = self.h;
        }

        var px: i32 = 0;
        for (self.clip.items) |c| px += @intCast(c.area());
        rr.damaged_px = px;

        var need_exp = !exp.empty() and self.has_surface;
        if (need_exp and self.clip.items.len > 0) {
            for (self.clip.items) |c| {
                if (c.x0 <= exp.x0 and c.y0 <= exp.y0 and c.x1 >= exp.x1 and c.y1 >= exp.y1) {
                    need_exp = false;
                    break;
                }
            }
        }
        if (self.clip.items.len > 0 or need_exp) {
            const dc = w.GetDC(self.hwnd) orelse return error.NoDC;
            for (self.clip.items) |c| {
                _ = w.BitBlt(dc, c.x0, c.y0, c.x1 - c.x0, c.y1 - c.y0, self.mem_dc, c.x0, c.y0, w.SRCCOPY);
            }
            if (need_exp) {
                _ = w.BitBlt(dc, exp.x0, exp.y0, exp.x1 - exp.x0, exp.y1 - exp.y0, self.mem_dc, exp.x0, exp.y0, w.SRCCOPY);
            }
            _ = w.ReleaseDC(self.hwnd, dc);
        }

        // Compact a retained DIB that grew far beyond the current size, once
        // the modal resize loop is over.
        if (!rr.win.size_move and self.w > 0 and self.h > 0 and
            @as(i64, self.cap_w) * self.cap_h > 4 * @as(i64, self.w) * self.h and
            @as(i64, self.cap_w) * self.cap_h > 1920 * 1080)
        {
            try self.reallocDIB(self.w, self.h, self.w, self.h, true);
        }

        // DwmFlush from this thread while the window thread is blocked in
        // WM_SIZE deadlocks the drag. Vsync waits until the modal loop ends.
        if (self.vs and self.clip.items.len > 0 and !rr.win.size_move) {
            const wt = w.clockNow();
            _ = w.DwmFlush();
            rr.wait_ns += w.clockNow() - wt;
        }
    }

    pub fn setVSync(self: *Backend, on: bool) void {
        self.vs = on;
    }
    pub fn vsync(self: *const Backend) bool {
        return self.vs;
    }
    pub fn surfaces(self: *const Backend) i32 {
        return self.dibs;
    }

    // ---- damage ----

    fn diff(self: *Backend, dst: *std.ArrayListUnmanaged(irect), prev_q: []const f32, prev_h: []const u64, cur_q: []const f32, cur_h: []const u64, width: i32, height: i32) void {
        self.diffRects(prev_q, prev_h, cur_q, cur_h, width, height);
        if (self.dmg_rects.items.len == 0) return;
        const merged = mergeRects(self.a, dst, &self.dmg_rects, width, height);
        dst.* = merged;
    }

    fn emitPairOrDelta(self: *Backend, p: []const f32, c: []const f32, width: i32, height: i32) void {
        if (!self.emitRectDelta(p, c, width, height)) {
            self.appendQuadBox(p, width, height);
            self.appendQuadBox(c, width, height);
        }
    }

    fn appendQuadBox(self: *Backend, q: []const f32, width: i32, height: i32) void {
        var rc = irect{
            .x0 = @intFromFloat(@floor(q[0])),
            .y0 = @intFromFloat(@floor(q[1])),
            .x1 = @intFromFloat(@ceil(q[2])),
            .y1 = @intFromFloat(@ceil(q[3])),
        };
        rc.x0 = @max(rc.x0, 0);
        rc.y0 = @max(rc.y0, 0);
        rc.x1 = @min(rc.x1, width);
        rc.y1 = @min(rc.y1, height);
        if (!rc.empty()) self.dmg_rects.append(self.a, rc) catch {};
    }

    fn emitRectDelta(self: *Backend, p: []const f32, c: []const f32, width: i32, height: i32) bool {
        if (p[11] != 0 or c[11] != 0 or p[10] != c[10]) return false;
        var k: usize = 12;
        while (k < 24) : (k += 1) if (p[k] != c[k]) return false;
        if (!(p[2] > p[0] and p[3] > p[1] and c[2] > c[0] and c[3] > c[1])) return false;
        const pbx = (p[6] - p[4]) / (p[2] - p[0]);
        const pby = (p[7] - p[5]) / (p[3] - p[1]);
        const cbx = (c[6] - c[4]) / (c[2] - c[0]);
        const cby = (c[7] - c[5]) / (c[3] - c[1]);
        if (!(pbx > 0 and pby > 0 and pbx == cbx and pby == cby)) return false;

        const bp = quadBox(p);
        const bc = quadBox(c);
        var u = bp.union_(bc);
        u.x0 = @max(u.x0, 0);
        u.y0 = @max(u.y0, 0);
        u.x1 = @min(u.x1, width);
        u.y1 = @min(u.y1, height);
        if (u.empty()) return true;

        const max_r = @max(@max(p[12], p[13]), @max(p[14], p[15]));
        const inset = @max(max_r, p[10]) + 1;
        var com = innerConstBox(p, pbx, pby, inset).intersect(innerConstBox(c, cbx, cby, inset));
        if (com.empty()) return false;

        if (p[10] == 0 and max_r == 0 and pbx == 1 and pby == 1) {
            const left_same = p[0] == c[0] and p[4] + p[8] == c[4] + c[8];
            const right_same = p[2] == c[2] and p[6] - p[8] == c[6] - c[8];
            const top_same = p[1] == c[1] and p[5] + p[9] == c[5] + c[9];
            const bot_same = p[3] == c[3] and p[7] - p[9] == c[7] - c[9];
            if (left_same and (!right_same or p[8] == c[8])) com.x0 = @min(bp.x0, bc.x0);
            if (right_same and (!left_same or p[8] == c[8])) com.x1 = @max(bp.x1, bc.x1);
            if (top_same and (!bot_same or p[9] == c[9])) com.y0 = @min(bp.y0, bc.y0);
            if (bot_same and (!top_same or p[9] == c[9])) com.y1 = @max(bp.y1, bc.y1);
        }
        com = com.intersect(u);
        if (com.empty()) return false;

        if (com.y0 > u.y0) self.dmg_rects.append(self.a, .{ .x0 = u.x0, .y0 = u.y0, .x1 = u.x1, .y1 = com.y0 }) catch {};
        if (u.y1 > com.y1) self.dmg_rects.append(self.a, .{ .x0 = u.x0, .y0 = com.y1, .x1 = u.x1, .y1 = u.y1 }) catch {};
        if (com.x0 > u.x0) self.dmg_rects.append(self.a, .{ .x0 = u.x0, .y0 = com.y0, .x1 = com.x0, .y1 = com.y1 }) catch {};
        if (u.x1 > com.x1) self.dmg_rects.append(self.a, .{ .x0 = com.x1, .y0 = com.y0, .x1 = u.x1, .y1 = com.y1 }) catch {};
        return true;
    }

    fn diffRects(self: *Backend, prev_q: []const f32, prev_h: []const u64, cur_q: []const f32, cur_h: []const u64, width: i32, height: i32) void {
        self.dmg_rects.clearRetainingCapacity();
        const n_prev = prev_h.len;
        const n_cur = cur_h.len;
        const n_min = @min(n_prev, n_cur);
        var pre: usize = 0;
        while (pre < n_min and prev_h[pre] == cur_h[pre]) pre += 1;
        if (pre == n_prev and pre == n_cur) return;
        var suf: usize = 0;
        const rem_min = @min(n_prev - pre, n_cur - pre);
        while (suf < rem_min and prev_h[n_prev - 1 - suf] == cur_h[n_cur - 1 - suf]) suf += 1;
        var prev_end = n_prev - suf;
        var cur_end = n_cur - suf;

        const qslice = struct {
            fn f(arr: []const f32, i: usize) []const f32 {
                return arr[i * r.floats_per_quad .. (i + 1) * r.floats_per_quad];
            }
        }.f;

        if (prev_end == cur_end) {
            var i = pre;
            while (i < cur_end) : (i += 1) {
                if (prev_h[i] == cur_h[i]) continue;
                self.emitPairOrDelta(qslice(prev_q, i), qslice(cur_q, i), width, height);
            }
            return;
        }

        while (pre < prev_end and pre < cur_end) {
            if (prev_h[pre] == cur_h[pre]) {
                pre += 1;
                continue;
            }
            if (!self.emitRectDelta(qslice(prev_q, pre), qslice(cur_q, pre), width, height)) break;
            pre += 1;
        }
        while (prev_end > pre and cur_end > pre) {
            if (prev_h[prev_end - 1] == cur_h[cur_end - 1]) {
                prev_end -= 1;
                cur_end -= 1;
                continue;
            }
            if (!self.emitRectDelta(qslice(prev_q, prev_end - 1), qslice(cur_q, cur_end - 1), width, height)) break;
            prev_end -= 1;
            cur_end -= 1;
        }

        if (pre == prev_end) {
            var i = pre;
            while (i < cur_end) : (i += 1) self.appendQuadBox(cur_q[i * r.floats_per_quad ..], width, height);
            return;
        }
        if (pre == cur_end) {
            var i = pre;
            while (i < prev_end) : (i += 1) self.appendQuadBox(prev_q[i * r.floats_per_quad ..], width, height);
            return;
        }
        if (prev_end - pre == 1 and cur_end - pre == 1) {
            self.appendQuadBox(cur_q[pre * r.floats_per_quad ..], width, height);
            self.appendQuadBox(prev_q[pre * r.floats_per_quad ..], width, height);
            return;
        }

        self.mp.clearRetainingCapacity();
        self.mc.clearRetainingCapacity();
        var i = pre;
        while (i < prev_end) : (i += 1) {
            const gop = self.mp.getOrPut(self.a, prev_h[i]) catch break;
            if (!gop.found_existing) gop.value_ptr.* = 0;
            gop.value_ptr.* += 1;
        }
        i = pre;
        while (i < cur_end) : (i += 1) {
            const gop = self.mc.getOrPut(self.a, cur_h[i]) catch break;
            if (!gop.found_existing) gop.value_ptr.* = 0;
            gop.value_ptr.* += 1;
        }
        i = pre;
        while (i < cur_end) : (i += 1) {
            const x = cur_h[i];
            if (self.mp.get(x)) |v| {
                if (v > 0) {
                    self.mp.put(self.a, x, v - 1) catch {};
                    continue;
                }
            }
            self.appendQuadBox(cur_q[i * r.floats_per_quad ..], width, height);
        }
        i = pre;
        while (i < prev_end) : (i += 1) {
            const x = prev_h[i];
            if (self.mc.get(x)) |v| {
                if (v > 0) {
                    self.mc.put(self.a, x, v - 1) catch {};
                    continue;
                }
            }
            self.appendQuadBox(prev_q[i * r.floats_per_quad ..], width, height);
        }
    }
};

fn colorEql(a: r.Color, b: r.Color) bool {
    return a.r == b.r and a.g == b.g and a.b == b.b and a.a == b.a;
}

fn alignUp256(n: i32) i32 {
    return (n + 255) & ~@as(i32, 255);
}

fn hasAtlasOps(ops: []const r.Op) bool {
    for (ops) |o| {
        if (o.kind == .upload or o.kind == .clear_atlas) return true;
    }
    return false;
}

fn hashQuads(a: std.mem.Allocator, dst: *std.ArrayListUnmanaged(u64), verts: []const f32) std.ArrayListUnmanaged(u64) {
    dst.clearRetainingCapacity();
    var i: usize = 0;
    while (i + r.floats_per_quad <= verts.len) : (i += r.floats_per_quad) {
        const words: *align(4) const [12]u64 = @ptrCast(&verts[i]);
        var h: u64 = 14695981039346656037;
        for (words.*) |word| h = (h ^ word) *% 1099511628211;
        dst.append(a, h) catch {};
    }
    return dst.*;
}

fn quadBox(q: []const f32) irect {
    return .{
        .x0 = @intFromFloat(@floor(q[0])),
        .y0 = @intFromFloat(@floor(q[1])),
        .x1 = @intFromFloat(@ceil(q[2])),
        .y1 = @intFromFloat(@ceil(q[3])),
    };
}

fn innerConstBox(q: []const f32, bx: f32, by: f32, inset: f32) irect {
    return .{
        .x0 = @intFromFloat(@ceil(@as(f64, q[0]) + @as(f64, @floatCast((-q[8] + inset - q[4]) / bx)) - 0.5)),
        .y0 = @intFromFloat(@ceil(@as(f64, q[1]) + @as(f64, @floatCast((-q[9] + inset - q[5]) / by)) - 0.5)),
        .x1 = @as(i32, @intFromFloat(@floor(@as(f64, q[0]) + @as(f64, @floatCast((q[8] - inset - q[4]) / bx)) - 0.5))) + 1,
        .y1 = @as(i32, @intFromFloat(@floor(@as(f64, q[1]) + @as(f64, @floatCast((q[9] - inset - q[5]) / by)) - 0.5))) + 1,
    };
}

fn near(a: irect, b: irect, gap: i32) bool {
    return a.x0 - gap < b.x1 and b.x0 - gap < a.x1 and a.y0 - gap < b.y1 and b.y0 - gap < a.y1;
}

fn touchOrOverlap(a: irect, b: irect) bool {
    return a.x0 <= b.x1 and b.x0 <= a.x1 and a.y0 <= b.y1 and b.y0 <= a.y1;
}

fn clampRects(rs: *std.ArrayListUnmanaged(irect), width: i32, height: i32) void {
    var n: usize = 0;
    for (rs.items) |r0| {
        var rr = r0;
        rr.x0 = @max(rr.x0, 0);
        rr.y0 = @max(rr.y0, 0);
        rr.x1 = @min(rr.x1, width);
        rr.y1 = @min(rr.y1, height);
        if (!rr.empty()) {
            rs.items[n] = rr;
            n += 1;
        }
    }
    rs.shrinkRetainingCapacity(n);
}

fn splitOverlaps(a: std.mem.Allocator, rs: *std.ArrayListUnmanaged(irect)) void {
    var i: usize = 0;
    while (i < rs.items.len) : (i += 1) {
        var j = i + 1;
        while (j < rs.items.len) {
            const inter = rs.items[i].intersect(rs.items[j]);
            if (inter.empty()) {
                j += 1;
                continue;
            }
            if (inter.eql(rs.items[i])) {
                rs.items[i] = rs.items[j];
                rs.items[j] = rs.items[rs.items.len - 1];
                rs.shrinkRetainingCapacity(rs.items.len - 1);
                j = i + 1;
                continue;
            }
            const b = rs.items[j];
            var pieces: [4]irect = undefined;
            var np: usize = 0;
            if (inter.y0 > b.y0) {
                pieces[np] = .{ .x0 = b.x0, .y0 = b.y0, .x1 = b.x1, .y1 = inter.y0 };
                np += 1;
            }
            if (b.y1 > inter.y1) {
                pieces[np] = .{ .x0 = b.x0, .y0 = inter.y1, .x1 = b.x1, .y1 = b.y1 };
                np += 1;
            }
            if (inter.x0 > b.x0) {
                pieces[np] = .{ .x0 = b.x0, .y0 = inter.y0, .x1 = inter.x0, .y1 = inter.y1 };
                np += 1;
            }
            if (b.x1 > inter.x1) {
                pieces[np] = .{ .x0 = inter.x1, .y0 = inter.y0, .x1 = b.x1, .y1 = inter.y1 };
                np += 1;
            }
            if (np == 0) {
                rs.items[j] = rs.items[rs.items.len - 1];
                rs.shrinkRetainingCapacity(rs.items.len - 1);
                continue;
            }
            rs.items[j] = pieces[0];
            var k: usize = 1;
            while (k < np) : (k += 1) rs.append(a, pieces[k]) catch {};
            j += 1;
        }
    }
}

/// Converts partial-frame clip rects into strictly disjoint rectangles covering
/// the exact pixel union of `rs` (clamped to viewport). Never adds outside waste
/// pixels, because `paintClipped` only recorded quads intersecting `rs`.
pub fn resolvePartialClips(a: std.mem.Allocator, dst: *std.ArrayListUnmanaged(irect), rs: *std.ArrayListUnmanaged(irect), width: i32, height: i32) std.ArrayListUnmanaged(irect) {
    clampRects(rs, width, height);

    // Coalesce touching/overlapping rects ONLY when union adds zero outside pixels
    // (e.g. axis-aligned moves, identical/contained rects, or shared full edges).
    var changed = true;
    while (changed) {
        changed = false;
        var i: usize = 0;
        while (i < rs.items.len) : (i += 1) {
            var j = i + 1;
            while (j < rs.items.len) {
                if (!touchOrOverlap(rs.items[i], rs.items[j])) {
                    j += 1;
                    continue;
                }
                const u = rs.items[i].union_(rs.items[j]);
                const inter = rs.items[i].intersect(rs.items[j]);
                const inter_area: i64 = if (!inter.empty()) inter.area() else 0;
                const waste = u.area() - rs.items[i].area() - rs.items[j].area() + inter_area;
                if (waste == 0) {
                    rs.items[i] = u;
                    rs.items[j] = rs.items[rs.items.len - 1];
                    rs.shrinkRetainingCapacity(rs.items.len - 1);
                    changed = true;
                } else {
                    j += 1;
                }
            }
        }
    }

    splitOverlaps(a, rs);
    dst.appendSlice(a, rs.items) catch {};
    return dst.*;
}

/// Clips, merges (only when the wasted bounding-box area is small, so L-shaped
/// resize strips survive), splits overlaps into disjoint strips and collapses
/// beyond damage_max_rects. Mirrors golayout's mergeRects.
fn mergeRects(a: std.mem.Allocator, dst: *std.ArrayListUnmanaged(irect), rs: *std.ArrayListUnmanaged(irect), width: i32, height: i32) std.ArrayListUnmanaged(irect) {
    clampRects(rs, width, height);

    var changed = true;
    while (changed) {
        changed = false;
        var i: usize = 0;
        while (i < rs.items.len) : (i += 1) {
            var j = i + 1;
            while (j < rs.items.len) {
                if (!near(rs.items[i], rs.items[j], damage_gap)) {
                    j += 1;
                    continue;
                }
                const u = rs.items[i].union_(rs.items[j]);
                const inter = rs.items[i].intersect(rs.items[j]);
                var inter_area: i64 = 0;
                if (!inter.empty()) inter_area = inter.area();
                const waste = u.area() - rs.items[i].area() - rs.items[j].area() + inter_area;
                if (waste <= merge_max_waste) {
                    rs.items[i] = u;
                    rs.items[j] = rs.items[rs.items.len - 1];
                    rs.shrinkRetainingCapacity(rs.items.len - 1);
                    changed = true;
                } else {
                    j += 1;
                }
            }
        }
    }

    splitOverlaps(a, rs);

    if (rs.items.len > damage_max_rects) {
        var u = rs.items[0];
        for (rs.items[1..]) |rr| u = u.union_(rr);
        rs.clearRetainingCapacity();
        rs.append(a, u) catch {};
    }

    dst.appendSlice(a, rs.items) catch {};
    return dst.*;
}
