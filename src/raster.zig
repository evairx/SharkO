const std = @import("std");
const r = @import("renderer.zig");
const pixel = @import("raster/pixel.zig");
const image = @import("raster/image.zig");
const fill_impl = @import("raster/fill.zig");
const shapes = @import("raster/shapes.zig");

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

pub const atlas_row_step = 32;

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

    pub fn runParallel(self: *Raster, clear: r.Color, verts: []const f32, ops: []const r.Op) void {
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

    pub fn buildBands(self: *Raster, total: i64, workers: i32) void {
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

    pub fn frameSequential(self: *Raster, clear: r.Color, verts: []const f32, ops: []const r.Op, stage: []const u8) void {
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

    pub fn drawClip(self: *Raster, clear: r.Color, verts: []const f32, ops: []const r.Op, c: irect) void {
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

    const quad = shapes.quad;
    const quadClip = shapes.quadClip;
    const erfApprox1 = shapes.erfApprox1;
    pub const boxShadow = shapes.boxShadow;
    pub const oceanFallback = shapes.oceanFallback;
    pub const ellipse = shapes.ellipse;
    pub const circle = shapes.circle;
    pub const gradient = shapes.gradient;

    pub const nativeEffect = fill_impl.nativeEffect;
    const effectRun = fill_impl.effectRun;
    pub const glyph = fill_impl.glyph;
    pub const rect = fill_impl.rect;
    pub const rectPixels = fill_impl.rectPixels;

    const upload = image.upload;
    const drawImageClip = image.drawImageClip;
    pub const blitImageRotated = image.blitImageRotated;
    pub const blitImage = image.blitImage;
};

const clipsDisjoint = pixel.clipsDisjoint;
const quadCoversClip = pixel.quadCoversClip;
pub const u8v = pixel.u8v;
const pack8 = pixel.pack8;
pub const fillUint32 = pixel.fillUint32;
