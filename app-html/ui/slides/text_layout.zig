const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const model = motor.deck.model;
const ops = motor.deck.ops;
const state = @import("state.zig");
const SlidesState = state.SlidesState;

pub const Glyph = struct {
    byte: u32 = 0,
    cp: u21 = 0,
    x: f32 = 0,
    adv: f32 = 0,
    run: u16 = 0,
};

pub const Line = struct {
    start: u32 = 0,
    end: u32 = 0,
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
    base: f32 = 0,
    first: u32 = 0,
    count: u32 = 0,
};

pub const Caret = struct { x: f32 = 0, y: f32 = 0, h: f32 = 0 };

pub const Layout = struct {
    glyphs: std.ArrayListUnmanaged(Glyph) = .{},
    lines: std.ArrayListUnmanaged(Line) = .{},
    width: f32 = 0,
    height: f32 = 0,
    revision: u64 = 0,

    pub fn deinit(self: *Layout, a: std.mem.Allocator) void {
        self.glyphs.deinit(a);
        self.lines.deinit(a);
    }
};

pub const Cache = struct {
    a: std.mem.Allocator = undefined,

    pub fn init(self: *Cache, a: std.mem.Allocator) void {
        self.* = .{ .a = a };
    }

    pub fn deinit(self: *Cache) void {
        _ = self;
    }

    pub fn clear(self: *Cache) void {
        _ = self;
    }
};

pub fn of(s: *SlidesState, id: u32, cell: ?ops.CellRef) ?*const Layout {
    _ = s;
    _ = id;
    _ = cell;
    return null;
}

pub fn build(out: *Layout, a: std.mem.Allocator, s: *SlidesState, ts: *ui.Typesetter, t: *const model.Text, width: f32) void {
    _ = out;
    _ = a;
    _ = s;
    _ = ts;
    _ = t;
    _ = width;
}

pub fn caret(l: *const Layout, byte: u32) Caret {
    _ = l;
    _ = byte;
    return .{};
}

pub fn hit(l: *const Layout, x: f32, y: f32) u32 {
    _ = l;
    _ = x;
    _ = y;
    return 0;
}

pub fn lineOf(l: *const Layout, byte: u32) usize {
    _ = l;
    _ = byte;
    return 0;
}

pub fn fitHeight(s: *SlidesState, e: *model.Element) void {
    _ = s;
    _ = e;
}
