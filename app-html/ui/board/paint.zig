const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const image = @import("image.zig");
const file = @import("file.zig");
const ui = motor.ui;
const gpu = motor.renderer;
const BoardState = state_mod.BoardState;
const Item = model.Item;
const Vec = model.Vec;

const blink_ns: i64 = 530 * std.time.ns_per_ms;
const paper: u32 = 0xFFF8FAFC;
const grid_minor: u32 = 0xFFE4ECF3;
const grid_major: u32 = 0xFFCCD9E6;
const accent: u32 = 0xFF2C7BE5;
const hint: u32 = 0xFF8A9AAD;
const hint_text = "Dibuja, escribe o arma un mapa. Elige una herramienta arriba o usa las teclas 1 a 0.";

const Clip = struct { x0: f32, y0: f32, x1: f32, y1: f32 };

const Frame = struct {
    rr: *gpu.Renderer,
    ts: *ui.Typesetter,
    s: *BoardState,
    clip: Clip,
    k: f32,
    zk: f32,

    fn sx(f: *const Frame, wx: f32) f32 {
        return f.clip.x0 + (wx - f.s.scroll_x) * f.zk;
    }

    fn sy(f: *const Frame, wy: f32) f32 {
        return f.clip.y0 + (wy - f.s.scroll_y) * f.zk;
    }

    fn sp(f: *const Frame, p: Vec) Vec {
        return .{ f.sx(p[0]), f.sy(p[1]) };
    }
};

pub fn color(argb: u32, mul: f32) gpu.Color {
    const a = @as(f32, @floatFromInt((argb >> 24) & 0xFF)) / 255 * mul;
    return .{
        .r = @as(f32, @floatFromInt((argb >> 16) & 0xFF)) / 255 * a,
        .g = @as(f32, @floatFromInt((argb >> 8) & 0xFF)) / 255 * a,
        .b = @as(f32, @floatFromInt(argb & 0xFF)) / 255 * a,
        .a = a,
    };
}

/// Emits a quad cropped to the canvas. Local coordinates are cropped by the
/// same proportion, so the shader still sees the whole shape.
fn cq(f: *const Frame, x0: f32, y0: f32, x1: f32, y1: f32, lx0: f32, ly0: f32, lx1: f32, ly1: f32, size: [4]f32, radii: [4]f32, fill: gpu.Color, border: gpu.Color, xform: [4]f32, extra: [4]f32) void {
    if (!(x1 > x0 and y1 > y0)) return;
    const cx0 = @max(x0, f.clip.x0);
    const cy0 = @max(y0, f.clip.y0);
    const cx1 = @min(x1, f.clip.x1);
    const cy1 = @min(y1, f.clip.y1);
    if (cx1 <= cx0 or cy1 <= cy0) return;
    const kx = (lx1 - lx0) / (x1 - x0);
    const ky = (ly1 - ly0) / (y1 - y0);
    f.rr.quadEx(cx0, cy0, cx1, cy1, lx0 + (cx0 - x0) * kx, ly0 + (cy0 - y0) * ky, lx0 + (cx1 - x0) * kx, ly0 + (cy1 - y0) * ky, size, radii, fill, border, xform, extra);
}

fn fillRect(f: *const Frame, x: f32, y: f32, w: f32, h: f32, col: gpu.Color) void {
    const x0 = @max(x, f.clip.x0);
    const y0 = @max(y, f.clip.y0);
    const x1 = @min(x + w, f.clip.x1);
    const y1 = @min(y + h, f.clip.y1);
    if (x1 <= x0 or y1 <= y0) return;
    f.rr.rect(x0, y0, x1 - x0, y1 - y0, 0, 0, col, .{});
}

/// Rounded rectangle with an inner border, in screen pixels.
fn boxShape(f: *const Frame, x: f32, y: f32, w: f32, h: f32, radius: f32, bw: f32, fill: gpu.Color, border: gpu.Color) void {
    if (!(w > 0 and h > 0)) return;
    const hw = w / 2;
    const hh = h / 2;
    const r = @min(radius, @min(hw, hh));
    const b = @min(bw, @min(hw, hh));
    const pad: f32 = 1;
    cq(f, x - pad, y - pad, x + w + pad, y + h + pad, -hw - pad, -hh - pad, hw + pad, hh + pad, .{ hw, hh, b, gpu.mode_rect }, .{ r, r, r, r }, fill, border, .{ 1, 0, 0, 0 }, .{ 0, 0, 0, 0 });
}

fn segment(f: *const Frame, a: Vec, b: Vec, r: f32, col: gpu.Color) void {
    const pad = r + 1.5;
    const x0 = @min(a[0], b[0]) - pad;
    const y0 = @min(a[1], b[1]) - pad;
    const x1 = @max(a[0], b[0]) + pad;
    const y1 = @max(a[1], b[1]) + pad;
    cq(f, x0, y0, x1, y1, x0, y0, x1, y1, .{ 0, 0, r, gpu.mode_segment }, .{ 0, 0, 0, 0 }, col, .{}, .{ 1, 0, 0, 0 }, .{ a[0], a[1], b[0], b[1] });
}

/// Draws connected strokes, solid, dashed or dotted, carrying the dash
/// phase from one segment to the next.
const Pen = struct {
    f: *const Frame,
    r: f32,
    col: gpu.Color,
    on: f32 = 0,
    off: f32 = 0,
    dashed: bool = false,
    phase: f32 = 0,
    last: Vec = .{ 0, 0 },

    fn init(f: *const Frame, style: model.StrokeStyle, width_px: f32, col: gpu.Color) Pen {
        var p = Pen{ .f = f, .r = @max(width_px / 2, 0.5), .col = col };
        switch (style) {
            .solid => {},
            .dashed => {
                p.dashed = true;
                p.on = @max(8 * f.zk, width_px * 2);
                p.off = @max((8 + width_px / f.zk) * f.zk, width_px * 2);
            },
            .dotted => {
                p.dashed = true;
                p.on = 0;
                p.off = @max((5 + width_px / f.zk * 1.5) * f.zk, width_px * 2.5);
            },
        }
        return p;
    }

    fn moveTo(p: *Pen, at: Vec) void {
        p.last = at;
        p.phase = 0;
    }

    fn lineTo(p: *Pen, to: Vec) void {
        const a = p.last;
        p.last = to;
        if (!p.dashed) return segment(p.f, a, to, p.r, p.col);
        const dx = to[0] - a[0];
        const dy = to[1] - a[1];
        const len = @sqrt(dx * dx + dy * dy);
        if (len <= 0) return;
        const period = p.on + p.off;
        var t: f32 = 0;
        var guard: u32 = 0;
        while (t < len and guard < 4096) : (guard += 1) {
            const ph = @mod(p.phase, period);
            if (ph < p.on or (p.on == 0 and ph == 0)) {
                const run = @min(p.on - ph, len - t);
                const s0 = Vec{ a[0] + dx * t / len, a[1] + dy * t / len };
                const t1 = t + @max(run, 0);
                const s1 = Vec{ a[0] + dx * t1 / len, a[1] + dy * t1 / len };
                segment(p.f, s0, s1, p.r, p.col);
                if (run <= 0) {
                    const step = @min(p.off, len - t);
                    t += step;
                    p.phase += step;
                } else {
                    t = t1;
                    p.phase += run;
                }
            } else {
                const run = @min(period - ph, len - t);
                t += run;
                p.phase += run;
            }
        }
    }
};

pub fn paint(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, w: f32, h: f32, k: f32, ctx: ?*anyopaque) void {
    const s: *BoardState = @ptrCast(@alignCast(ctx.?));
    if (!s.inited or !(w > 0 and h > 0 and k > 0)) return;
    const first = s.ts == null;
    s.ts = ts;
    s.view_w = w / k;
    s.view_h = h / k;
    if (first) {
        s.scroll_x = -@round(s.view_w / 2 / s.grid) * s.grid;
        s.scroll_y = -@round(s.view_h / 3 / s.grid) * s.grid;
        _ = file.load(s) catch false;
        s.loaded = true;
        s.dirty = false;
        s.sync();
        s.dirty = false;
    }
    if (s.dirty and s.drag == .none) {
        s.dirty = false;
        file.save(s) catch {};
    }
    image.takePicked(s);
    const m = rr.getMouse();
    if (m.x >= x and m.y >= y and m.x <= x + w and m.y <= y + h) s.mouse = .{ (m.x - x) / k, (m.y - y) / k };
    const f = Frame{
        .rr = rr,
        .ts = ts,
        .s = s,
        .clip = .{ .x0 = x, .y0 = y, .x1 = x + w, .y1 = y + h },
        .k = k,
        .zk = s.zoom * k,
    };
    fillRect(&f, x, y, w, h, color(paper, 1));
    drawGrid(&f);
    for (s.scene.items.items) |*it| drawItem(&f, it);
    drawSelection(&f);
    drawCaret(&f);
    if (s.scene.items.items.len == 0 and s.drag == .none and s.edit_id == null) drawHint(&f);
}

fn drawGrid(f: *const Frame) void {
    const s = f.s;
    if (!s.grid_on) return;
    const g = s.grid;
    var step = g;
    var every: f32 = 5;
    if (step * f.zk < 6) {
        step = g * 5;
        every = 1;
        if (step * f.zk < 6) return;
    }
    const minor = color(grid_minor, 1);
    const major = color(grid_major, 1);
    const lw = @max(1, @round(f.k));
    const vw = (f.clip.x1 - f.clip.x0) / f.zk;
    const vh = (f.clip.y1 - f.clip.y0) / f.zk;
    var wx = @ceil(s.scroll_x / step) * step;
    while (wx <= s.scroll_x + vw) : (wx += step) {
        const is_major = every == 1 or @mod(@round(wx / g), 5) == 0;
        const px = @round(f.sx(wx));
        fillRect(f, px, f.clip.y0, lw, f.clip.y1 - f.clip.y0, if (is_major) major else minor);
    }
    var wy = @ceil(s.scroll_y / step) * step;
    while (wy <= s.scroll_y + vh) : (wy += step) {
        const is_major = every == 1 or @mod(@round(wy / g), 5) == 0;
        const py = @round(f.sy(wy));
        fillRect(f, f.clip.x0, py, f.clip.x1 - f.clip.x0, lw, if (is_major) major else minor);
    }
}

fn visible(f: *const Frame, it: *const Item) bool {
    const pad = it.style.width + 24;
    const b = it.box().grow(pad);
    return !(f.sx(b.x1) < f.clip.x0 or f.sx(b.x0) > f.clip.x1 or f.sy(b.y1) < f.clip.y0 or f.sy(b.y0) > f.clip.y1);
}

fn drawItem(f: *const Frame, it: *const Item) void {
    if (!visible(f, it)) return;
    const mul: f32 = if (it.erasing) 0.25 else 1;
    const st = it.style;
    const stroke = color(st.stroke, mul);
    const fill = color(st.fill, mul);
    const bw = @max(st.width * f.zk, 0.75);
    switch (it.kind) {
        .rect, .diamond, .ellipse => {
            const b = it.box();
            const x0 = f.sx(b.x0);
            const y0 = f.sy(b.y0);
            const sw = b.w() * f.zk;
            const sh = b.h() * f.zk;
            switch (it.kind) {
                .rect => {
                    const radius = if (st.round) @min(@min(b.w(), b.h()) * 0.25, 32) * f.zk else 0;
                    if (st.stroke_style == .solid) {
                        boxShape(f, x0, y0, sw, sh, radius, bw, fill, stroke);
                    } else {
                        if (st.fill != 0) boxShape(f, x0, y0, sw, sh, radius, 0, fill, .{});
                        var pen = Pen.init(f, st.stroke_style, bw, stroke);
                        pen.moveTo(.{ x0, y0 });
                        pen.lineTo(.{ x0 + sw, y0 });
                        pen.lineTo(.{ x0 + sw, y0 + sh });
                        pen.lineTo(.{ x0, y0 + sh });
                        pen.lineTo(.{ x0, y0 });
                    }
                },
                .diamond => {
                    const hw = sw / 2;
                    const hh = sh / 2;
                    const pad = bw + 1.5;
                    const cx = x0 + hw;
                    const cy = y0 + hh;
                    if (st.fill != 0) cq(f, cx - hw - pad, cy - hh - pad, cx + hw + pad, cy + hh + pad, -hw - pad, -hh - pad, hw + pad, hh + pad, .{ hw, hh, 0, gpu.mode_rhombus }, .{ 0, 0, 0, 0 }, fill, .{}, .{ 1, 0, 0, 0 }, .{ 0, 0, 0, 0 });
                    if (st.stroke_style == .solid) {
                        cq(f, cx - hw - pad, cy - hh - pad, cx + hw + pad, cy + hh + pad, -hw - pad, -hh - pad, hw + pad, hh + pad, .{ hw, hh, bw, gpu.mode_rhombus }, .{ 0, 0, 0, 0 }, stroke, .{}, .{ 1, 0, 0, 0 }, .{ 0, 0, 0, 0 });
                    } else {
                        var pen = Pen.init(f, st.stroke_style, bw, stroke);
                        pen.moveTo(.{ cx, y0 });
                        pen.lineTo(.{ x0 + sw, cy });
                        pen.lineTo(.{ cx, y0 + sh });
                        pen.lineTo(.{ x0, cy });
                        pen.lineTo(.{ cx, y0 });
                    }
                },
                else => {
                    const rx = sw / 2;
                    const ry = sh / 2;
                    const cx = x0 + rx;
                    const cy = y0 + ry;
                    const pad = bw + 1.5;
                    if (st.fill != 0 and rx > 0 and ry > 0) cq(f, cx - rx - pad, cy - ry - pad, cx + rx + pad, cy + ry + pad, -rx - pad, -ry - pad, rx + pad, ry + pad, .{ rx, ry, 0, gpu.mode_ellipse }, .{ 0, 0, 0, 0 }, fill, .{}, .{ 1, 0, 0, 0 }, .{ 0, 0, rx, ry });
                    if (st.stroke_style == .solid) {
                        cq(f, cx - rx - pad, cy - ry - pad, cx + rx + pad, cy + ry + pad, -rx - pad, -ry - pad, rx + pad, ry + pad, .{ rx, ry, bw, gpu.mode_ellipse_ring }, .{ 0, 0, 0, 0 }, stroke, .{}, .{ 1, 0, 0, 0 }, .{ 0, 0, 0, 0 });
                    } else {
                        var pen = Pen.init(f, st.stroke_style, bw, stroke);
                        const n: usize = 96;
                        pen.moveTo(.{ cx + rx, cy });
                        var i: usize = 1;
                        while (i <= n) : (i += 1) {
                            const ang = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)) * std.math.tau;
                            pen.lineTo(.{ cx + rx * @cos(ang), cy + ry * @sin(ang) });
                        }
                    }
                },
            }
        },
        .line, .arrow, .draw => {
            const pts = it.points.items;
            if (pts.len == 0) return;
            const width = if (it.kind == .draw) bw * 1.5 else bw;
            var pen = Pen.init(f, if (it.kind == .draw) .solid else st.stroke_style, width, stroke);
            pen.moveTo(f.sp(it.point(0)));
            if (pts.len == 1) pen.lineTo(f.sp(it.point(0)));
            var i: usize = 1;
            while (i < pts.len) : (i += 1) pen.lineTo(f.sp(it.point(i)));
            if (it.kind == .arrow and pts.len >= 2) arrowHead(f, it.point(pts.len - 2), it.point(pts.len - 1), st.width, width, stroke);
        },
        .text => drawText(f, it, stroke),
        .image => {
            const im = f.s.image(it.image) orelse return;
            f.rr.drawImageClipped(f.sx(it.x), f.sy(it.y), it.w * f.zk, it.h * f.zk, &im.img, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
            if (it.erasing) fillRect(f, f.sx(it.x), f.sy(it.y), it.w * f.zk, it.h * f.zk, color(0xFFFFFFFF, 0.7));
        },
    }
    if (it.kind == .image or it.kind == .rect) drawLabel(f, it, mul);
}

const label_size: f32 = 12;

/// The cell (when the grid is on) and the name the user typed, drawn in the
/// bottom-left corner of an image or a zone.
fn labelParts(s: *BoardState, it: *const Item, buf: []u8) []const u8 {
    if (!s.grid_on) return "";
    return std.fmt.bufPrint(buf, "({d},{d}) ", .{ s.cell(it.x), s.cell(it.y) }) catch "";
}

fn glyphRun(f: *const Frame, text: []const u8, x: f32, baseline: f32, size: f32, col: gpu.Color) f32 {
    const ts = f.ts;
    var pen = x;
    var view = std.unicode.Utf8View.init(text) catch return pen;
    var iter = view.iterator();
    while (iter.nextCodepoint()) |cp| {
        const g = ts.glyphIndex(cp);
        const cg = ts.cachedStyled(f.rr, g, size, false);
        if (cg.w > 0) f.rr.glyphClipped(@round(pen - cg.shift) + cg.left, baseline + cg.top, cg.region, col, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
        pen += ts.font.advance(g, size);
    }
    return pen;
}

fn drawLabel(f: *const Frame, it: *const Item, mul: f32) void {
    const s = f.s;
    var buf: [48]u8 = undefined;
    const prefix = labelParts(s, it, &buf);
    const editing_this = s.edit_id != null and s.edit_id.? == it.id;
    if (prefix.len == 0 and it.text.items.len == 0 and !editing_this) return;
    const size = label_size * f.zk;
    if (size < 6) return;
    const ts = f.ts;
    const prev = ts.useWeight(700);
    defer ts.restoreFace(prev);
    const m = ts.font.metrics(size);
    const pad = 3 * f.zk;
    const tw = ts.width(prefix, size) + ts.width(it.text.items, size);
    const x0 = f.sx(it.x) + pad;
    const bottom = f.sy(it.y + it.h) - pad;
    const h = m.ascent + m.descent + 2 * f.k;
    fillRect(f, x0 - 2 * f.k, bottom - h, tw + 4 * f.k + (if (editing_this) 4 * f.k else 0), h, color(0xB0061B2E, mul));
    const baseline = @round(bottom - m.descent - f.k);
    const pen = glyphRun(f, prefix, x0, baseline, size, color(0xFFBFE2FA, mul));
    const end = glyphRun(f, it.text.items, pen, baseline, size, color(0xFFFFFFFF, mul));
    if (editing_this and s.focused) {
        const now = motor.win32.clockNow();
        if (@mod(@divTrunc(now - s.blink_ns, blink_ns), 2) == 0)
            fillRect(f, @round(end) + f.k, bottom - h + f.k, @max(1.5, @round(1.5 * f.k)), h - 2 * f.k, color(0xFFFFFFFF, 1));
    }
}

fn arrowHead(f: *const Frame, from: Vec, tip: Vec, width: f32, width_px: f32, col: gpu.Color) void {
    const dx = tip[0] - from[0];
    const dy = tip[1] - from[1];
    const len = @sqrt(dx * dx + dy * dy);
    if (len < 0.001) return;
    const head = @min(len * 0.45, 14 + width * 3);
    const ux = dx / len;
    const uy = dy / len;
    const ang: f32 = 0.45;
    const c = @cos(ang);
    const sn = @sin(ang);
    const l1 = Vec{ tip[0] - head * (ux * c - uy * sn), tip[1] - head * (uy * c + ux * sn) };
    const l2 = Vec{ tip[0] - head * (ux * c + uy * sn), tip[1] - head * (uy * c - ux * sn) };
    const r = width_px / 2;
    segment(f, f.sp(tip), f.sp(l1), r, col);
    segment(f, f.sp(tip), f.sp(l2), r, col);
}

fn drawText(f: *const Frame, it: *const Item, col: gpu.Color) void {
    const ts = f.ts;
    const prev = ts.useWeight(400);
    defer ts.restoreFace(prev);
    const size = it.style.font_size * f.zk;
    if (size < 2) return;
    const m = ts.font.metrics(size);
    const lh = m.ascent + m.descent + m.line_gap;
    var top = f.sy(it.y);
    var rest: []const u8 = it.text.items;
    while (true) {
        const nl = std.mem.indexOfScalar(u8, rest, '\n');
        const line = if (nl) |n| rest[0..n] else rest;
        const baseline = @round(top + m.ascent);
        if (top < f.clip.y1 and top + lh > f.clip.y0) {
            var pen = f.sx(it.x);
            var view = std.unicode.Utf8View.init(line) catch return;
            var iter = view.iterator();
            while (iter.nextCodepoint()) |cp| {
                const g = ts.glyphIndex(cp);
                const cg = ts.cachedStyled(f.rr, g, size, false);
                if (cg.w > 0) f.rr.glyphClipped(@round(pen - cg.shift) + cg.left, baseline + cg.top, cg.region, col, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
                pen += ts.font.advance(g, size);
                if (pen > f.clip.x1) break;
            }
        }
        top += lh;
        if (nl) |n| rest = rest[n + 1 ..] else break;
    }
}

fn outline(f: *const Frame, b: model.Box, col: gpu.Color, dashed: bool) void {
    const g = 4 / f.s.zoom;
    const x0 = @round(f.sx(b.x0 - g));
    const y0 = @round(f.sy(b.y0 - g));
    const x1 = @round(f.sx(b.x1 + g));
    const y1 = @round(f.sy(b.y1 + g));
    const lw = @max(1, @round(f.k));
    if (!dashed) {
        boxShape(f, x0, y0, x1 - x0, y1 - y0, 0, lw, .{}, col);
        return;
    }
    var pen = Pen.init(f, .dashed, lw, col);
    pen.on = 4 * f.k;
    pen.off = 4 * f.k;
    pen.moveTo(.{ x0, y0 });
    pen.lineTo(.{ x1, y0 });
    pen.lineTo(.{ x1, y1 });
    pen.lineTo(.{ x0, y1 });
    pen.lineTo(.{ x0, y0 });
}

fn handle(f: *const Frame, p: Vec, round: bool) void {
    const sz = 8 * f.k;
    const c = f.sp(p);
    const x0 = @round(c[0] - sz / 2);
    const y0 = @round(c[1] - sz / 2);
    boxShape(f, x0, y0, sz, sz, if (round) sz / 2 else 2 * f.k, @max(1, 1.5 * f.k), color(0xFFFFFFFF, 1), color(accent, 1));
}

fn drawSelection(f: *const Frame) void {
    const s = f.s;
    const col = color(accent, 1);
    const n = s.scene.selectedCount();
    if (n > 0) {
        for (s.scene.items.items) |*it| {
            if (!it.selected) continue;
            if (it.kind == .line or it.kind == .arrow) {
                if (n > 1) outline(f, it.box(), col, false);
                continue;
            }
            outline(f, it.box(), col, false);
        }
        const busy = s.drag == .move or s.drag == .band;
        if (n == 1 and !busy and s.edit_id == null) {
            const it = s.scene.firstSelected().?;
            if (it.kind == .line or it.kind == .arrow) {
                var i: usize = 0;
                while (i < it.points.items.len) : (i += 1) handle(f, it.point(i), true);
            } else if (!(it.kind == .draw and it.points.items.len < 2)) {
                const b = it.box().grow(4 / s.zoom);
                for (model.all_handles) |hd| {
                    if (it.kind == .text and hd != .nw and hd != .ne and hd != .se and hd != .sw) continue;
                    handle(f, model.handlePos(b, hd), false);
                }
            }
        } else if (n > 1) {
            if (s.scene.selectionBox()) |b| outline(f, b.grow(4 / s.zoom), col, true);
        }
    }
    if (s.band) |b| {
        const x0 = f.sx(b.x0);
        const y0 = f.sy(b.y0);
        boxShape(f, x0, y0, b.w() * f.zk, b.h() * f.zk, 0, @max(1, @round(f.k)), color(accent, 0.08), color(accent, 0.8));
    }
}

fn drawCaret(f: *const Frame) void {
    const s = f.s;
    const it = s.editing() orelse return;
    if (!s.focused or it.kind != .text) return;
    const now = motor.win32.clockNow();
    if (@mod(@divTrunc(now - s.blink_ns, blink_ns), 2) == 1) return;
    const ts = f.ts;
    const prev = ts.useWeight(400);
    defer ts.restoreFace(prev);
    const size = it.style.font_size;
    const lh = ts.lineHeight(size);
    const t = it.text.items;
    const start = if (std.mem.lastIndexOfScalar(u8, t, '\n')) |i| i + 1 else 0;
    var lines: f32 = 0;
    for (t) |c| {
        if (c == '\n') lines += 1;
    }
    const cx = it.x + ts.width(t[start..], size);
    const cy = it.y + lines * lh;
    fillRect(f, @round(f.sx(cx)) + 1, f.sy(cy), @max(1.5, @round(1.5 * f.k)), lh * f.zk, color(accent, 1));
}

fn drawHint(f: *const Frame) void {
    const ts = f.ts;
    const prev = ts.useWeight(400);
    defer ts.restoreFace(prev);
    const size = 15 * f.k;
    const tw = ts.width(hint_text, size);
    const m = ts.font.metrics(size);
    var pen = @round((f.clip.x0 + f.clip.x1 - tw) / 2);
    const baseline = @round(f.clip.y0 + (f.clip.y1 - f.clip.y0) * 0.45 + m.ascent / 2);
    const col = color(hint, 1);
    var view = std.unicode.Utf8View.init(hint_text) catch return;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        const g = ts.glyphIndex(cp);
        const cg = ts.cachedStyled(f.rr, g, size, false);
        if (cg.w > 0) f.rr.glyphClipped(@round(pen - cg.shift) + cg.left, baseline + cg.top, cg.region, col, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
        pen += ts.font.advance(g, size);
    }
}
