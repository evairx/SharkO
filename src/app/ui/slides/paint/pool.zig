const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;

pub const slots = 160;
const budget: usize = 32 * 1024 * 1024;
const idle_frames = 360;

const Slot = struct {
    key: u64 = 0,
    used: u64 = 0,
    img: gpu.Image = .{},
    buf: []u8 = &.{},
};

pub const Pool = struct {
    a: std.mem.Allocator = undefined,
    rr: ?*gpu.Renderer = null,
    items: [slots]Slot = [_]Slot{.{}} ** slots,
    frame: u64 = 0,
    bytes: usize = 0,

    pub fn init(self: *Pool, a: std.mem.Allocator) void {
        self.* = .{ .a = a };
    }

    pub fn deinit(self: *Pool) void {
        self.rr = null;
        for (&self.items) |*s| {
            if (s.buf.len > 0) self.a.free(s.buf);
            s.* = .{};
        }
        self.bytes = 0;
    }

    pub fn tick(self: *Pool, rr: *gpu.Renderer) void {
        self.rr = rr;
        self.frame +%= 1;
        for (&self.items) |*s| {
            if ((s.key != 0 or s.buf.len > 0) and s.used + idle_frames < self.frame) self.release(s);
        }
    }

    pub fn find(self: *Pool, key: u64) ?*gpu.Image {
        const gpu_on = if (self.rr) |rr| rr.gpu_active else false;
        for (&self.items) |*s| {
            if (s.key != key) continue;
            if (s.buf.len > 0) {
                if (gpu_on and s.img.uploaded and s.used != self.frame) self.dropPixels(s);
                s.used = self.frame;
                return &s.img;
            }
            if (gpu_on and s.img.uploaded) {
                s.used = self.frame;
                return &s.img;
            }
        }
        return null;
    }

    fn dropPixels(self: *Pool, s: *Slot) void {
        self.a.free(s.buf);
        self.bytes -= s.buf.len;
        s.buf = &.{};
        s.img.bgra = &.{};
    }

    pub fn alloc(self: *Pool, key: u64, w: usize, h: usize) ?struct { img: *gpu.Image, px: []u8 } {
        const need = w * h * 4;
        if (w == 0 or h == 0 or need > 32 * 1024 * 1024) return null;
        var pick: ?*Slot = null;
        for (&self.items) |*s| {
            if (s.key == 0 and s.buf.len == 0) {
                pick = s;
                break;
            }
            if (s.used == self.frame) continue;
            if (pick == null or s.used < pick.?.used) pick = s;
        }
        const s = pick orelse return null;
        while (self.bytes + need > budget) {
            const old = self.oldest(s) orelse break;
            self.release(old);
        }
        if (s.buf.len != need) {
            self.release(s);
            s.buf = self.a.alloc(u8, need) catch return null;
            self.bytes += need;
        }
        s.key = key;
        s.used = self.frame;
        s.img = .{ .id = ui.newImageId(), .w = @intCast(w), .h = @intCast(h), .bgra = s.buf };
        @memset(s.buf, 0);
        return .{ .img = &s.img, .px = s.buf };
    }

    fn oldest(self: *Pool, keep: *Slot) ?*Slot {
        var best: ?*Slot = null;
        for (&self.items) |*s| {
            if (s == keep or s.key == 0 or s.used == self.frame) continue;
            if (best == null or s.used < best.?.used) best = s;
        }
        return best;
    }

    fn release(self: *Pool, s: *Slot) void {
        if (s.key != 0 or s.buf.len > 0) {
            if (self.rr) |rr| rr.freeImage(&s.img);
        }
        if (s.buf.len > 0) {
            self.a.free(s.buf);
            self.bytes -= s.buf.len;
        }
        s.buf = &.{};
        s.img = .{};
        s.key = 0;
    }

    pub fn clear(self: *Pool) void {
        for (&self.items) |*s| {
            if (s.buf.len == 0) self.release(s) else s.key = 0;
        }
    }
};
