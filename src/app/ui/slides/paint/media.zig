const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const model = motor.deck.model;
const store = motor.deck.store;
const svg = motor.svg;
const media = motor.media;
const paint_mod = @import("../paint.zig");

const Frame = paint_mod.Frame;

const max_entries = 40;
const max_side = 2048;

const Entry = struct {
    key: u64 = 0,
    used: u64 = 0,
    failed: bool = false,
    img: gpu.Image = .{},
    buf: []u8 = &.{},
};

pub const Cache = struct {
    a: std.mem.Allocator = undefined,
    items: [max_entries]Entry = [_]Entry{.{}} ** max_entries,
    frame: u64 = 0,

    pub fn init(self: *Cache, a: std.mem.Allocator) void {
        self.* = .{ .a = a };
    }

    pub fn deinit(self: *Cache) void {
        for (&self.items) |*e| self.drop(e);
    }

    pub fn clear(self: *Cache) void {
        for (&self.items) |*e| self.drop(e);
    }

    pub fn tick(self: *Cache) void {
        self.frame +%= 1;
    }

    fn drop(self: *Cache, e: *Entry) void {
        if (e.buf.len > 0) self.a.free(e.buf);
        e.* = .{};
    }

    fn slot(self: *Cache) ?*Entry {
        var pick: ?*Entry = null;
        for (&self.items) |*e| {
            if (e.key == 0) return e;
            if (e.used == self.frame) continue;
            if (pick == null or e.used < pick.?.used) pick = e;
        }
        const p = pick orelse return null;
        self.drop(p);
        return p;
    }

    pub fn image(self: *Cache, deck_id: []const u8, name: []const u8) ?*gpu.Image {
        if (name.len == 0) return null;
        var h = std.hash.Wyhash.init(0x1a6e);
        h.update(deck_id);
        h.update("\x00");
        h.update(name);
        const key = h.final() | 1;
        for (&self.items) |*e| {
            if (e.key == key) {
                e.used = self.frame;
                if (e.failed) return null;
                return &e.img;
            }
        }
        const e = self.slot() orelse return null;
        e.key = key;
        e.used = self.frame;
        e.failed = true;
        if (!store.available()) return null;
        const bytes = (store.getAsset(self.a, deck_id, name) catch return null) orelse return null;
        defer self.a.free(bytes);
        const bmp = media.decodeRasterFit(self.a, bytes, max_side) catch return null;
        if (bmp.w <= 0 or bmp.h <= 0) {
            self.a.free(bmp.bgra);
            return null;
        }
        e.buf = bmp.bgra;
        e.img = .{ .id = ui.newImageId(), .w = bmp.w, .h = bmp.h, .bgra = e.buf };
        e.failed = false;
        return &e.img;
    }
};

fn turned(f: *const Frame, e: *const model.Element, x: f32, y: f32, w: f32, h: f32, img: *gpu.Image, alpha: f32) void {
    const ang = e.rot * std.math.rad_per_deg;
    const ecx = e.x + e.w / 2;
    const ecy = e.y + e.h / 2;
    const dx = x + w / 2 - ecx;
    const dy = y + h / 2 - ecy;
    const c = @cos(ang);
    const s = @sin(ang);
    const cx = f.px(ecx + dx * c - dy * s);
    const cy = f.py(ecy + dx * s + dy * c);
    const pw = w * f.zoom;
    const ph = h * f.zoom;
    f.rr.drawImageRotatedClipped(cx - pw / 2, cy - ph / 2, pw, ph, img, ang, alpha, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
}

fn placeholder(f: *const Frame, e: *const model.Element, alpha: f32) void {
    const prim = @import("prim.zig");
    const cx = f.px(e.x + e.w / 2);
    const cy = f.py(e.y + e.h / 2);
    const hw = e.w * f.zoom / 2;
    const hh = e.h * f.zoom / 2;
    prim.box(f, cx, cy, hw, hh, e.rot, .{ 0, 0, 0, 0 }, @max(1, f.zoom), prim.color(0xFFE2E8F0, alpha), prim.color(0xFFCBD5E1, alpha));
    const r = @min(hw, hh) * 0.18;
    if (r > 2) prim.ellipse(f, cx, cy, r, r, 0, prim.color(0xFF94A3B8, alpha));
}

pub fn paintImage(f: *const Frame, e: *const model.Element, im: *const model.Image, alpha: f32) void {
    const ps = &f.s.painter;
    const img = ps.media.image(f.s.doc.id.slice(), im.asset.slice()) orelse return placeholder(f, e, alpha);
    const iw: f32 = @floatFromInt(img.w);
    const ih: f32 = @floatFromInt(img.h);
    if (e.w <= 0 or e.h <= 0) return;
    switch (im.fit) {
        .stretch => turned(f, e, e.x, e.y, e.w, e.h, img, alpha),
        .contain => {
            const k = @min(e.w / iw, e.h / ih);
            const w = iw * k;
            const h = ih * k;
            turned(f, e, e.x + (e.w - w) / 2, e.y + (e.h - h) / 2, w, h, img, alpha);
        },
        .cover => {
            const k = @max(e.w / iw, e.h / ih);
            const w = iw * k;
            const h = ih * k;
            const x = e.x - (w - e.w) * std.math.clamp(im.focus_x, 0, 1);
            const y = e.y - (h - e.h) * std.math.clamp(im.focus_y, 0, 1);
            if (e.rot == 0) {
                const cx0 = @max(f.px(e.x), f.clip.x0);
                const cy0 = @max(f.py(e.y), f.clip.y0);
                const cx1 = @min(f.px(e.x + e.w), f.clip.x1);
                const cy1 = @min(f.py(e.y + e.h), f.clip.y1);
                if (cx1 <= cx0 or cy1 <= cy0) return;
                f.rr.drawImageClippedAlpha(f.px(x), f.py(y), w * f.zoom, h * f.zoom, img, cx0, cy0, cx1, cy1, alpha);
                return;
            }
            const sx: usize = @intFromFloat(@max(0, (e.x - x) / k));
            const sy: usize = @intFromFloat(@max(0, (e.y - y) / k));
            const sw: usize = @intFromFloat(@max(1, @min(iw - @as(f32, @floatFromInt(sx)), e.w / k)));
            const sh: usize = @intFromFloat(@max(1, @min(ih - @as(f32, @floatFromInt(sy)), e.h / k)));
            var hs = std.hash.Wyhash.init(0xc0e7);
            const bits = [5]u64{ img.id, sx, sy, sw, sh };
            hs.update(std.mem.asBytes(&bits));
            const key = hs.final() | 1;
            const crop = ps.pool.find(key) orelse blk: {
                const s = ps.pool.alloc(key, sw, sh) orelse return;
                const src_stride: usize = @intCast(img.w * 4);
                var row: usize = 0;
                while (row < sh) : (row += 1) {
                    const so = (sy + row) * src_stride + sx * 4;
                    @memcpy(s.px[row * sw * 4 ..][0 .. sw * 4], img.bgra[so..][0 .. sw * 4]);
                }
                break :blk s.img;
            };
            turned(f, e, e.x, e.y, e.w, e.h, crop, alpha);
        },
    }
}

pub fn paintSvg(f: *const Frame, e: *const model.Element, v: *const model.Svg, alpha: f32) void {
    if (v.source.items.len == 0 or e.w <= 0 or e.h <= 0) return;
    const iw: usize = @intFromFloat(@min(@ceil(e.w * f.zoom), 2048));
    const ih: usize = @intFromFloat(@min(@ceil(e.h * f.zoom), 2048));
    if (iw < 2 or ih < 2) return;
    const ps = &f.s.painter;
    var h = std.hash.Wyhash.init(0x5e9);
    h.update(v.source.items);
    const bits = [3]u64{ v.color, iw, ih };
    h.update(std.mem.asBytes(&bits));
    const key = h.final() | 1;
    const img = ps.pool.find(key) orelse blk: {
        const s = ps.pool.alloc(key, iw, ih) orelse return;
        var doc = svg.parse(ps.a, v.source.items) catch break :blk s.img;
        defer doc.deinit();
        const c = v.color;
        const col = svg.Rgba{
            .r = @as(f32, @floatFromInt((c >> 16) & 0xFF)) / 255,
            .g = @as(f32, @floatFromInt((c >> 8) & 0xFF)) / 255,
            .b = @as(f32, @floatFromInt(c & 0xFF)) / 255,
            .a = @as(f32, @floatFromInt(c >> 24)) / 255,
        };
        svg.rasterizeInto(&doc, s.px, @intCast(iw), @intCast(ih), col, 1);
        break :blk s.img;
    };
    turned(f, e, e.x, e.y, e.w, e.h, img, alpha);
}
