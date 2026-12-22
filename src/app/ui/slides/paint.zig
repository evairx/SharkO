const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const model = motor.deck.model;
const state = @import("state.zig");
const text_layout = @import("text_layout.zig");
const overlay = @import("overlay.zig");
const toolbar = @import("toolbar.zig");
const pool = @import("paint/pool.zig");
const raster = @import("paint/raster.zig");
const media = @import("paint/media.zig");
const element = @import("paint/element.zig");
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
    pool: pool.Pool = .{},
    media: media.Cache = .{},
    cov: std.ArrayListUnmanaged(f32) = .{},
    pts: raster.Pts = .{},

    pub fn init(self: *PaintState, a: std.mem.Allocator) !void {
        self.* = .{ .a = a };
        self.layouts.init(a);
        self.pool.init(a);
        self.media.init(a);
    }

    pub fn deinit(self: *PaintState) void {
        self.layouts.deinit();
        self.pool.deinit();
        self.media.deinit();
        self.cov.deinit(self.a);
        self.pts.deinit(self.a);
    }

    pub fn forget(self: *PaintState, s: *SlidesState) void {
        _ = s;
        self.layouts.clear();
        self.pool.clear();
        self.media.clear();
    }

    pub fn tick(self: *PaintState, rr: *gpu.Renderer) void {
        self.layouts.tick();
        self.pool.tick(rr);
        self.media.rr = rr;
        self.media.tick();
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
    s.painter.tick(rr);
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
    var sf = f;
    sf.clip = .{
        .x0 = @max(f.clip.x0, f.px(0)),
        .y0 = @max(f.clip.y0, f.py(0)),
        .x1 = @min(f.clip.x1, f.px(s.doc.canvas_w)),
        .y1 = @min(f.clip.y1, f.py(s.doc.canvas_h)),
    };
    if (sf.clip.x1 > sf.clip.x0 and sf.clip.y1 > sf.clip.y0) {
        if (s.slide()) |sl| paintLive(&sf, s, sl);
    }
    overlay.paint(&f);
    toolbar.paint(&f);
}

/// The slide in the editor: like `paintSlide`, with the elements the
/// assistant just added fading in from a little below their place.
fn paintLive(f: *const Frame, s: *SlidesState, sl: *const model.Slide) void {
    const now = motor.win32.clockNow();
    if (s.appear.n == 0 or !s.appear.active(now)) {
        s.appear.clear();
        return paintSlide(f, &s.doc, sl);
    }
    element.background(f, &s.doc, sl);
    for (sl.elements.items) |*e| {
        if (e.hidden) continue;
        const fx = s.appear.sample(s.current, e.id, now) orelse {
            element.paint(f, sl, e);
            continue;
        };
        var moved = e.*;
        moved.y += fx.dy;
        moved.opacity *= fx.alpha;
        element.paint(f, sl, &moved);
    }
    s.touch();
}

pub fn paintSlide(f: *const Frame, d: *const model.Deck, sl: *const model.Slide) void {
    element.background(f, d, sl);
    for (sl.elements.items) |*e| {
        if (!e.hidden) element.paint(f, sl, e);
    }
}

pub fn thumbnail(rr: *gpu.Renderer, ts: *ui.Typesetter, s: *SlidesState, index: usize, x: f32, y: f32, w: f32, h: f32, k: f32, clip: Clip) void {
    if (index >= s.doc.slides.items.len) return;
    if (!(w > 0 and h > 0)) return;
    s.ts = ts;
    const zoom = @min(w / s.doc.canvas_w, h / s.doc.canvas_h);
    const ox = x + (w - s.doc.canvas_w * zoom) / 2;
    const oy = y + (h - s.doc.canvas_h * zoom) / 2;
    const c = Clip{
        .x0 = @max(clip.x0, ox),
        .y0 = @max(clip.y0, oy),
        .x1 = @min(clip.x1, ox + s.doc.canvas_w * zoom),
        .y1 = @min(clip.y1, oy + s.doc.canvas_h * zoom),
    };
    if (c.x1 <= c.x0 or c.y1 <= c.y0) return;
    const f = Frame{ .rr = rr, .ts = ts, .s = s, .clip = c, .k = k, .zoom = zoom, .ox = ox, .oy = oy };
    paintSlide(&f, &s.doc, &s.doc.slides.items[index]);
}
