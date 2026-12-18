const std = @import("std");
const builtin = @import("builtin");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const store = motor.deck.store;
const media = motor.media;

const max_entries = 40;
const min_side = 256;
const max_side = 2048;
const idle_frames = 360;
const decodes_per_frame = 3;
const trim_bytes = 4 << 20;

const Entry = struct {
    key: u64 = 0,
    side: u32 = 0,
    full: bool = false,
    used: u64 = 0,
    failed: bool = false,
    keep: bool = false,
    img: gpu.Image = .{},
    buf: []u8 = &.{},
};

pub fn sideFor(need: f32) u32 {
    var b: u32 = min_side;
    while (b < max_side and @as(f32, @floatFromInt(b)) < need) b *= 2;
    return b;
}

pub const Cache = struct {
    a: std.mem.Allocator = undefined,
    rr: ?*gpu.Renderer = null,
    items: [max_entries]Entry = [_]Entry{.{}} ** max_entries,
    frame: u64 = 0,
    decodes: u32 = 0,
    freed: usize = 0,

    pub fn init(self: *Cache, a: std.mem.Allocator) void {
        self.* = .{ .a = a };
    }

    pub fn deinit(self: *Cache) void {
        self.rr = null;
        for (&self.items) |*e| self.drop(e);
    }

    pub fn clear(self: *Cache) void {
        for (&self.items) |*e| self.drop(e);
    }

    pub fn tick(self: *Cache) void {
        self.frame +%= 1;
        self.decodes = 0;
        for (&self.items) |*e| {
            if (e.key != 0 and e.used + idle_frames < self.frame) self.drop(e);
        }
        if (self.freed >= trim_bytes and self.frame % 120 == 0) {
            self.freed = 0;
            if (builtin.os.tag == .windows) motor.win32.trimHeaps();
        }
    }

    fn release(self: *Cache, e: *Entry) void {
        self.freed += e.buf.len;
        self.a.free(e.buf);
        e.buf = &.{};
        e.img.bgra = &.{};
    }

    fn drop(self: *Cache, e: *Entry) void {
        if (e.key == 0) return;
        if (self.rr) |rr| rr.freeImage(&e.img);
        if (e.buf.len > 0) self.release(e);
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

    fn fits(e: *const Entry, want: u32) bool {
        return e.side <= want * 2 and (e.full or e.side >= want);
    }

    fn ready(self: *Cache, rr: *gpu.Renderer, e: *Entry, cpu: bool) bool {
        if (cpu) e.keep = true;
        if (e.buf.len == 0) return !cpu and rr.gpu_active and e.img.uploaded;
        if (rr.gpu_active and e.img.uploaded and !e.keep) self.release(e);
        return true;
    }

    pub fn image(self: *Cache, rr: *gpu.Renderer, deck_id: []const u8, name: []const u8, need: f32, cpu: bool) ?*gpu.Image {
        if (name.len == 0) return null;
        self.rr = rr;
        var h = std.hash.Wyhash.init(0x1a6e);
        h.update(deck_id);
        h.update("\x00");
        h.update(name);
        const key = h.final() | 1;
        const want = sideFor(need);
        var near: ?*Entry = null;
        for (&self.items) |*e| {
            if (e.key != key) continue;
            if (e.failed) {
                e.used = self.frame;
                return null;
            }
            if (!fits(e, want)) {
                if (near == null) near = e;
                continue;
            }
            if (self.ready(rr, e, cpu)) {
                e.used = self.frame;
                return &e.img;
            }
            if (e.used != self.frame) self.drop(e);
        }
        if (self.decodes >= decodes_per_frame) {
            rr.want_redraw = true;
            const n = near orelse return null;
            if (!self.ready(rr, n, cpu)) return null;
            n.used = self.frame;
            return &n.img;
        }
        self.decodes += 1;
        return self.load(key, deck_id, name, want);
    }

    fn load(self: *Cache, key: u64, deck_id: []const u8, name: []const u8, want: u32) ?*gpu.Image {
        const e = self.slot() orelse return null;
        e.key = key;
        e.used = self.frame;
        e.failed = true;
        if (!store.available()) return null;
        const bytes = (store.getAsset(self.a, deck_id, name) catch return null) orelse return null;
        defer self.a.free(bytes);
        const bmp = media.decodeRasterFit(self.a, bytes, want) catch return null;
        if (bmp.w <= 0 or bmp.h <= 0) {
            self.a.free(bmp.bgra);
            return null;
        }
        const side: u32 = @intCast(@max(bmp.w, bmp.h));
        e.side = side;
        e.full = side < want;
        e.buf = bmp.bgra;
        e.img = .{ .id = ui.newImageId(), .w = bmp.w, .h = bmp.h, .bgra = e.buf };
        e.failed = false;
        return &e.img;
    }
};
