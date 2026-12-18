const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const prim = @import("prim.zig");
const shape = @import("shape.zig");
const text = @import("text.zig");
const rtext = @import("rtext.zig");
const table = @import("table.zig");
const media = @import("media.zig");
const text_layout = @import("../text_layout.zig");
const paint_mod = @import("../paint.zig");

const Frame = paint_mod.Frame;

fn reach(e: *const model.Element) f32 {
    var r = @sqrt(e.w * e.w + e.h * e.h) / 2;
    var bmax: f32 = 0;
    for (e.borders.sides) |l| {
        if (l.visible()) bmax = @max(bmax, l.width);
    }
    r += bmax;
    if (e.shadow.visible()) r += e.shadow.blur + @max(@abs(e.shadow.x), @abs(e.shadow.y));
    return r;
}

fn outside(f: *const Frame, e: *const model.Element) bool {
    if (e.body == .text) return false;
    const cx = f.px(e.x + e.w / 2);
    const cy = f.py(e.y + e.h / 2);
    const r = reach(e) * f.zoom + 2;
    return cx + r < f.clip.x0 or cx - r > f.clip.x1 or cy + r < f.clip.y0 or cy - r > f.clip.y1;
}

fn frameOnly(f: *const Frame, e: *const model.Element, alpha: f32) void {
    if (!e.borders.any()) return;
    var b = e.*;
    b.fill = .none;
    b.shadow = .{};
    shape.paintBox(f, &b, .rect, alpha);
}

fn textBody(f: *const Frame, sl: *const model.Slide, e: *const model.Element, t: *const model.Text, alpha: f32) void {
    const l = text_layout.forElement(f.s, sl, e, null) orelse return;
    if (l.lines.items.len == 0) return;
    const sh = table.shift(t.anchor, e.h, l.height);
    if (e.rot == 0) return text.paint(f, t, l, e.x, e.y + sh, alpha);
    rtext.paint(f, e, t, l, sh, alpha);
}

pub fn paint(f: *const Frame, sl: *const model.Slide, e: *const model.Element) void {
    const alpha = f.alpha * std.math.clamp(e.opacity, 0, 1);
    if (alpha <= 0.002) return;
    if (outside(f, e)) return;
    shape.shadow(f, e, alpha);
    switch (e.body) {
        .shape => |k| shape.paintBox(f, e, k, alpha),
        .text => |*t| {
            shape.paintBox(f, e, .rect, alpha);
            textBody(f, sl, e, t, alpha);
        },
        .image => |*im| {
            media.paintImage(f, e, im, alpha);
            frameOnly(f, e, alpha);
        },
        .svg => |*v| {
            shape.paintBox(f, e, .rect, alpha);
            media.paintSvg(f, e, v, alpha);
        },
        .table => |*t| {
            if (e.fill != .none) {
                var b = e.*;
                b.borders = .{};
                b.shadow = .{};
                shape.paintBox(f, &b, .rect, alpha);
            }
            table.paint(f, sl, e, t, alpha);
            frameOnly(f, e, alpha);
        },
    }
}

pub fn background(f: *const Frame, d: *const model.Deck, sl: *const model.Slide) void {
    const x = f.px(0);
    const y = f.py(0);
    const w = d.canvas_w * f.zoom;
    const h = d.canvas_h * f.zoom;
    switch (d.background(sl)) {
        .theme => prim.fillRect(f, x, y, w, h, prim.color(0xFFFFFFFF, f.alpha)),
        .solid => |c| {
            if ((c >> 24) != 0xFF) prim.fillRect(f, x, y, w, h, prim.color(0xFFFFFFFF, f.alpha));
            prim.fillRect(f, x, y, w, h, prim.color(c, f.alpha));
        },
        .gradient => |g| {
            prim.fillRect(f, x, y, w, h, prim.color(0xFFFFFFFF, f.alpha));
            const fake = model.Element{ .w = d.canvas_w, .h = d.canvas_h, .fill = .{ .gradient = g } };
            shape.paintBox(f, &fake, .rect, f.alpha);
        },
        .image => |name| {
            prim.fillRect(f, x, y, w, h, prim.color(0xFFFFFFFF, f.alpha));
            const fake = model.Element{ .w = d.canvas_w, .h = d.canvas_h, .body = .{ .image = .{ .asset = name } } };
            media.paintImage(f, &fake, &fake.body.image, f.alpha);
        },
    }
}
