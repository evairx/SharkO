const std = @import("std");
const w = @import("win32.zig");
const r = @import("renderer.zig");
const raster_mod = @import("raster.zig");
const rects = @import("cpubackend/rects.zig");
const damage = @import("cpubackend/damage.zig");

const irect = raster_mod.irect;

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
        return .{ .api = "CPU (GDI)", .device = "CPU (no GPU)" };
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

    pub fn setTarget(self: *Backend) void {
        self.px = self.buf[0..@intCast(self.cap_w * self.h)];
        self.rs.setTarget(self.buf, self.w, self.h, self.cap_w);
    }

    pub fn reallocDIB(self: *Backend, width: i32, height: i32, cap_w: i32, cap_h: i32, preserve: bool) !void {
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

        if (!rr.win.size_move and self.w > 0 and self.h > 0 and
            @as(i64, self.cap_w) * self.cap_h > 4 * @as(i64, self.w) * self.h and
            @as(i64, self.cap_w) * self.cap_h > 1920 * 1080)
        {
            try self.reallocDIB(self.w, self.h, self.w, self.h, true);
        }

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

    const diff = damage.diff;
    pub const emitPairOrDelta = damage.emitPairOrDelta;
    pub const appendQuadBox = damage.appendQuadBox;
    pub const emitRectDelta = damage.emitRectDelta;
    pub const diffRects = damage.diffRects;
};

const colorEql = rects.colorEql;
const alignUp256 = rects.alignUp256;
const hasAtlasOps = rects.hasAtlasOps;
const hashQuads = rects.hashQuads;
pub const resolvePartialClips = rects.resolvePartialClips;
const mergeRects = rects.mergeRects;
