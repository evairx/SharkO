const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const model = motor.deck.model;
const state = @import("state.zig");
const text_layout = @import("text_layout.zig");
const overlay = @import("overlay.zig");
const toolbar = @import("toolbar.zig");
const SlidesState = state.SlidesState;

pub const Clip = struct { x0: f32, y0: f32, x1: f32, y1: f32 };

pub const Frame = struct {
    rr: *gpu.Renderer,
    ts: *ui.Typesetter,
    s: *SlidesState,
    clip: Clip,
    k: f32,
    zoom: f32,
    ox: f32,
    oy: f32,
    alpha: f32 = 1,

    pub fn px(f: *const Frame, sx: f32) f32 {
        return f.ox + sx * f.zoom;
    }

    pub fn py(f: *const Frame, sy: f32) f32 {
        return f.oy + sy * f.zoom;
    }
};

pub const PaintState = struct {
    a: std.mem.Allocator = undefined,
    layouts: text_layout.Cache = .{},

    pub fn init(self: *PaintState, a: std.mem.Allocator) !void {
        self.* = .{ .a = a };
        self.layouts.init(a);
    }

    pub fn deinit(self: *PaintState) void {
        self.layouts.deinit();
    }

    pub fn forget(self: *PaintState, s: *SlidesState) void {
        _ = s;
        self.layouts.clear();
    }
};

pub fn paint(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, w: f32, h: f32, k: f32, ctx: ?*anyopaque) void {
    const s: *SlidesState = @ptrCast(@alignCast(ctx.?));
    if (!s.inited or !(w > 0 and h > 0 and k > 0)) return;
    s.ts = ts;
    s.view.w = w / k;
    s.view.h = h / k;
    s.view.k = k;
    s.view.fit(s.doc.canvas_w, s.doc.canvas_h);
    const f = Frame{
        .rr = rr,
        .ts = ts,
        .s = s,
        .clip = .{ .x0 = x, .y0 = y, .x1 = x + w, .y1 = y + h },
        .k = k,
        .zoom = s.view.zoom * k,
        .ox = x + s.view.ox * k,
        .oy = y + s.view.oy * k,
    };
    if (s.slide()) |sl| paintSlide(&f, &s.doc, sl);
    overlay.paint(&f);
    toolbar.place(s);
}

pub fn paintSlide(f: *const Frame, d: *const model.Deck, sl: *const model.Slide) void {
    _ = d;
    _ = sl;
    f.rr.rect(f.px(0), f.py(0), f.s.doc.canvas_w * f.zoom, f.s.doc.canvas_h * f.zoom, 0, 0, .{ .r = 1, .g = 1, .b = 1, .a = 1 }, .{});
}

pub fn thumbnail(rr: *gpu.Renderer, ts: *ui.Typesetter, s: *SlidesState, index: usize, x: f32, y: f32, w: f32, h: f32, k: f32, clip: Clip) void {
    if (index >= s.doc.slides.items.len) return;
    const zoom = @min(w / s.doc.canvas_w, h / s.doc.canvas_h);
    const f = Frame{ .rr = rr, .ts = ts, .s = s, .clip = clip, .k = k, .zoom = zoom, .ox = x, .oy = y };
    paintSlide(&f, &s.doc, &s.doc.slides.items[index]);
}
