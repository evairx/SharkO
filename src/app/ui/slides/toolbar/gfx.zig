const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const paint_mod = @import("../paint.zig");
const anim = @import("anim.zig");
const theme = @import("theme.zig");
const icons = @import("icons.zig");

pub const Clip = paint_mod.Clip;
pub const Icon = icons.Icon;

pub const max_hits = 224;

pub const Hit = struct { id: u32 = 0, x0: f32 = 0, y0: f32 = 0, x1: f32 = 0, y1: f32 = 0 };

pub const Hits = struct {
    list: [max_hits]Hit = [_]Hit{.{}} ** max_hits,
    n: usize = 0,

    pub fn add(self: *Hits, h: Hit) void {
        if (self.n >= max_hits) return;
        self.list[self.n] = h;
        self.n += 1;
    }

    pub fn top(self: *const Hits, x: f32, y: f32) ?Hit {
        var i = self.n;
        while (i > 0) {
            i -= 1;
            const h = self.list[i];
            if (x >= h.x0 and x < h.x1 and y >= h.y0 and y < h.y1) return h;
        }
        return null;
    }

    pub fn find(self: *const Hits, id: u32) ?Hit {
        var i = self.n;
        while (i > 0) {
            i -= 1;
            if (self.list[i].id == id) return self.list[i];
        }
        return null;
    }
};

pub const Xf = struct {
    s: f32 = 1,
    tx: f32 = 0,
    ty: f32 = 0,
    a: f32 = 1,
};

pub fn color(argb: u32, mul: f32) gpu.Color {
    const a = @as(f32, @floatFromInt((argb >> 24) & 0xFF)) / 255 * std.math.clamp(mul, 0, 1);
    return .{
        .r = @as(f32, @floatFromInt((argb >> 16) & 0xFF)) / 255 * a,
        .g = @as(f32, @floatFromInt((argb >> 8) & 0xFF)) / 255 * a,
        .b = @as(f32, @floatFromInt(argb & 0xFF)) / 255 * a,
        .a = a,
    };
}

pub const G = struct {
    rr: *gpu.Renderer,
    ts: *ui.Typesetter,
    cache: *icons.Cache,
    hits: *Hits,
    x0: f32,
    y0: f32,
    k: f32,
    clip: Clip,
    now: i64,
    mouse: [2]f32,
    xf: Xf = .{},

    pub fn push(g: *G, fx: anim.Fx, px: f32, py: f32) Xf {
        const prev = g.xf;
        const s1 = fx.scale;
        const t1x = px * (1 - s1) + fx.dx;
        const t1y = py * (1 - s1) + fx.dy;
        g.xf = .{
            .s = s1 * prev.s,
            .tx = t1x * prev.s + prev.tx,
            .ty = t1y * prev.s + prev.ty,
            .a = prev.a * fx.opacity,
        };
        return prev;
    }

    pub fn pop(g: *G, prev: Xf) void {
        g.xf = prev;
    }

    pub fn clipTo(g: *G, x: f32, y: f32, w: f32, h: f32) Clip {
        const prev = g.clip;
        g.clip = .{
            .x0 = @max(prev.x0, g.X(x)),
            .y0 = @max(prev.y0, g.Y(y)),
            .x1 = @min(prev.x1, g.X(x + w)),
            .y1 = @min(prev.y1, g.Y(y + h)),
        };
        return prev;
    }

    pub fn unclip(g: *G, prev: Clip) void {
        g.clip = prev;
    }

    pub fn lx(g: *const G, x: f32) f32 {
        return x * g.xf.s + g.xf.tx;
    }

    pub fn ly(g: *const G, y: f32) f32 {
        return y * g.xf.s + g.xf.ty;
    }

    pub fn X(g: *const G, x: f32) f32 {
        return g.x0 + g.lx(x) * g.k;
    }

    pub fn Y(g: *const G, y: f32) f32 {
        return g.y0 + g.ly(y) * g.k;
    }

    pub fn L(g: *const G, v: f32) f32 {
        return v * g.xf.s * g.k;
    }

    pub fn hit(g: *G, id: u32, x: f32, y: f32, w: f32, h: f32) void {
        if (g.xf.a < 0.05) return;
        const cx0 = (g.clip.x0 - g.x0) / g.k;
        const cy0 = (g.clip.y0 - g.y0) / g.k;
        const cx1 = (g.clip.x1 - g.x0) / g.k;
        const cy1 = (g.clip.y1 - g.y0) / g.k;
        const r = Hit{
            .id = id,
            .x0 = @max(g.lx(x), cx0),
            .y0 = @max(g.ly(y), cy0),
            .x1 = @min(g.lx(x + w), cx1),
            .y1 = @min(g.ly(y + h), cy1),
        };
        if (r.x1 <= r.x0 or r.y1 <= r.y0) return;
        g.hits.add(r);
    }

    pub fn inside(g: *const G, x: f32, y: f32, w: f32, h: f32) bool {
        const mx = g.mouse[0];
        const my = g.mouse[1];
        return mx >= g.lx(x) and mx < g.lx(x + w) and my >= g.ly(y) and my < g.ly(y + h);
    }

    pub fn col(g: *const G, argb: u32) gpu.Color {
        return color(argb, g.xf.a);
    }

    fn quad(g: *const G, x0: f32, y0: f32, x1: f32, y1: f32, l0x: f32, l0y: f32, l1x: f32, l1y: f32, size: [4]f32, radii: [4]f32, fill: gpu.Color, border: gpu.Color, xform: [4]f32, extra: [4]f32) void {
        if (!(x1 > x0 and y1 > y0)) return;
        const cx0 = @max(x0, g.clip.x0);
        const cy0 = @max(y0, g.clip.y0);
        const cx1 = @min(x1, g.clip.x1);
        const cy1 = @min(y1, g.clip.y1);
        if (cx1 <= cx0 or cy1 <= cy0) return;
        const kx = (l1x - l0x) / (x1 - x0);
        const ky = (l1y - l0y) / (y1 - y0);
        g.rr.quadEx(cx0, cy0, cx1, cy1, l0x + (cx0 - x0) * kx, l0y + (cy0 - y0) * ky, l0x + (cx1 - x0) * kx, l0y + (cy1 - y0) * ky, size, radii, fill, border, xform, extra);
    }

    fn radiiPx(g: *const G, r: [4]f32, hw: f32, hh: f32) [4]f32 {
        const lim = @min(hw, hh);
        return .{ @min(g.L(r[0]), lim), @min(g.L(r[1]), lim), @min(g.L(r[2]), lim), @min(g.L(r[3]), lim) };
    }

    pub fn box(g: *const G, x: f32, y: f32, w: f32, h: f32, r: [4]f32, fill: u32, border: u32, bw: f32) void {
        if (!(w > 0 and h > 0) or g.xf.a <= 0.002) return;
        const px0 = g.X(x);
        const py0 = g.Y(y);
        const hw = g.L(w) / 2;
        const hh = g.L(h) / 2;
        const b = @min(g.L(bw), @min(hw, hh));
        const pad: f32 = 1;
        g.quad(px0 - pad, py0 - pad, px0 + 2 * hw + pad, py0 + 2 * hh + pad, -hw - pad, -hh - pad, hw + pad, hh + pad, .{ hw, hh, b, gpu.mode_rect }, g.radiiPx(r, hw, hh), g.col(fill), g.col(border), .{ 1, 0, 0, 0 }, .{ 0, 0, 0, 0 });
    }

    pub fn rect(g: *const G, x: f32, y: f32, w: f32, h: f32, r: f32, fill: u32) void {
        g.box(x, y, w, h, .{ r, r, r, r }, fill, 0, 0);
    }

    pub fn frame(g: *const G, x: f32, y: f32, w: f32, h: f32, r: f32, fill: u32, border: u32, bw: f32) void {
        g.box(x, y, w, h, .{ r, r, r, r }, fill, border, bw);
    }

    pub fn shadow(g: *const G, x: f32, y: f32, w: f32, h: f32, r: f32, sh: theme.Shadow) void {
        if (g.xf.a <= 0.002) return;
        const hw = g.L(w) / 2;
        const hh = g.L(h) / 2;
        const blur = g.L(sh.blur);
        const sigma = @max(blur / 2, 0.5);
        const pad = blur * 1.5 + 2;
        const cx = g.X(x) + hw;
        const cy = g.Y(y) + hh + g.L(sh.y);
        const rr = @min(g.L(r), @min(hw, hh));
        g.quad(cx - hw - pad, cy - hh - pad, cx + hw + pad, cy + hh + pad, -hw - pad, -hh - pad, hw + pad, hh + pad, .{ hw, hh, 0, gpu.mode_shadow }, .{ rr, rr, rr, rr }, g.col(sh.color), .{}, .{ 1, 0, 0, 0 }, .{ sigma, 0, 0, 0 });
        g.frame(x - 1, y - 1, w + 2, h + 2, r + 1, 0, sh.ring, 1);
    }

    pub fn linear(g: *const G, x: f32, y: f32, w: f32, h: f32, r: [4]f32, from: u32, to: u32, css_deg: f32) void {
        if (!(w > 0 and h > 0) or g.xf.a <= 0.002) return;
        const hw = g.L(w) / 2;
        const hh = g.L(h) / 2;
        const ang = (css_deg - 90) * std.math.rad_per_deg;
        const dx = @cos(ang);
        const dy = @sin(ang);
        const ext = @abs(dx) * hw + @abs(dy) * hh;
        const px0 = g.X(x);
        const py0 = g.Y(y);
        g.quad(px0 - 1, py0 - 1, px0 + 2 * hw + 1, py0 + 2 * hh + 1, -hw - 1, -hh - 1, hw + 1, hh + 1, .{ hw, hh, 0, gpu.mode_linear_gradient }, g.radiiPx(r, hw, hh), g.col(from), g.col(to), .{ 1, 0, 0, 0 }, .{ dx, dy, @max(ext, 0.0001), 0 });
    }

    pub fn circle(g: *const G, cx: f32, cy: f32, r: f32, fill: u32) void {
        g.box(cx - r, cy - r, 2 * r, 2 * r, .{ r, r, r, r }, fill, 0, 0);
    }

    pub fn disc(g: *const G, cx: f32, cy: f32, r: f32, fill: u32, border: u32, bw: f32) void {
        g.box(cx - r, cy - r, 2 * r, 2 * r, .{ r, r, r, r }, fill, border, bw);
    }

    pub fn line(g: *const G, ax: f32, ay: f32, bx: f32, by: f32, width: f32, c: u32) void {
        if (g.xf.a <= 0.002) return;
        const r = g.L(width) / 2;
        const pa = [2]f32{ g.X(ax), g.Y(ay) };
        const pb = [2]f32{ g.X(bx), g.Y(by) };
        const pad = r + 1.5;
        const x0 = @min(pa[0], pb[0]) - pad;
        const y0 = @min(pa[1], pb[1]) - pad;
        const x1 = @max(pa[0], pb[0]) + pad;
        const y1 = @max(pa[1], pb[1]) + pad;
        g.quad(x0, y0, x1, y1, x0, y0, x1, y1, .{ 0, 0, r, gpu.mode_segment }, .{ 0, 0, 0, 0 }, g.col(c), .{}, .{ 1, 0, 0, 0 }, .{ pa[0], pa[1], pb[0], pb[1] });
    }

    pub fn textW(g: *const G, msg: []const u8, size: f32, weight: u16) f32 {
        const prev = g.ts.useWeight(weight);
        defer g.ts.restoreFace(prev);
        return g.ts.width(msg, size * g.k) / g.k;
    }

    pub fn metrics(g: *const G, size: f32, weight: u16) [2]f32 {
        const prev = g.ts.useWeight(weight);
        defer g.ts.restoreFace(prev);
        const m = g.ts.font.metrics(size * g.k);
        return .{ m.ascent / g.k, m.descent / g.k };
    }

    pub fn text(g: *const G, msg: []const u8, x: f32, cy: f32, size: f32, weight: u16, c: u32) void {
        if (g.xf.a <= 0.002 or msg.len == 0) return;
        const ts = g.ts;
        const prev = ts.useWeight(weight);
        defer ts.restoreFace(prev);
        const px_size = size * g.k * g.xf.s;
        const m = ts.font.metrics(px_size);
        const baseline = @round(g.Y(cy) - (m.ascent + m.descent) / 2 + m.ascent);
        var pen = g.X(x);
        const tint = g.col(c);
        var view = std.unicode.Utf8View.init(msg) catch return;
        var iter = view.iterator();
        while (iter.nextCodepoint()) |cp| {
            const gi = ts.glyphIndex(cp);
            const cg = ts.cachedStyled(g.rr, gi, px_size, false);
            if (cg.w > 0) g.rr.glyphClipped(@round(pen - cg.shift) + cg.left, baseline + cg.top, cg.region, tint, g.clip.x0, g.clip.y0, g.clip.x1, g.clip.y1);
            pen += ts.font.advance(gi, px_size);
        }
    }

    pub fn fit(g: *const G, msg: []const u8, size: f32, weight: u16, max_w: f32) usize {
        if (g.textW(msg, size, weight) <= max_w) return msg.len;
        const ell = g.textW("\u{2026}", size, weight);
        var n = msg.len;
        while (n > 0) {
            n -= 1;
            while (n > 0 and (msg[n] & 0xC0) == 0x80) n -= 1;
            if (g.textW(msg[0..n], size, weight) + ell <= max_w) return n;
        }
        return 0;
    }

    pub fn textFit(g: *const G, msg: []const u8, x: f32, cy: f32, size: f32, weight: u16, c: u32, max_w: f32) f32 {
        const n = g.fit(msg, size, weight, max_w);
        g.text(msg[0..n], x, cy, size, weight, c);
        var w = g.textW(msg[0..n], size, weight);
        if (n < msg.len) {
            g.text("\u{2026}", x + w, cy, size, weight, c);
            w += g.textW("\u{2026}", size, weight);
        }
        return w;
    }

    pub fn icon(g: *const G, ic: Icon, x: f32, y: f32, size: f32, c: u32) void {
        g.iconTurned(ic, x, y, size, c, 0);
    }

    pub fn iconTurned(g: *const G, ic: Icon, x: f32, y: f32, size: f32, c: u32, deg: f32) void {
        if (g.xf.a <= 0.002) return;
        const img = g.cache.get(g.rr, ic, size * g.k, c) orelse return;
        const w = g.L(size);
        if (deg == 0) {
            g.rr.drawImageClippedAlpha(g.X(x), g.Y(y), w, w, img, g.clip.x0, g.clip.y0, g.clip.x1, g.clip.y1, g.xf.a);
            return;
        }
        g.rr.drawImageRotatedClipped(g.X(x), g.Y(y), w, w, img, deg * std.math.rad_per_deg, g.xf.a, g.clip.x0, g.clip.y0, g.clip.x1, g.clip.y1);
    }

    pub fn checker(g: *const G, x: f32, y: f32, w: f32, h: f32, r: f32, tile: f32) void {
        if (g.xf.a <= 0.002) return;
        const img = g.cache.checker(w * g.k, h * g.k, tile / 2 * g.k, r * g.k, theme.dim, theme.soft) orelse return;
        g.image(img, x, y, w, h);
    }

    pub fn hue(g: *const G, x: f32, y: f32, w: f32, h: f32) void {
        if (g.xf.a <= 0.002) return;
        const img = g.cache.hueBar(w * g.k, h * g.k) orelse return;
        g.image(img, x, y, w, h);
    }

    pub fn image(g: *const G, img: *gpu.Image, x: f32, y: f32, w: f32, h: f32) void {
        if (g.xf.a <= 0.002) return;
        g.rr.drawImageClippedAlpha(g.X(x), g.Y(y), g.L(w), g.L(h), img, g.clip.x0, g.clip.y0, g.clip.x1, g.clip.y1, g.xf.a);
    }
};

test "nested transforms compose like css" {
    var hits: Hits = .{};
    hits.add(.{ .id = 7, .x0 = 0, .y0 = 0, .x1 = 10, .y1 = 10 });
    hits.add(.{ .id = 9, .x0 = 5, .y0 = 5, .x1 = 20, .y1 = 20 });
    try std.testing.expectEqual(@as(u32, 9), hits.top(6, 6).?.id);
    try std.testing.expectEqual(@as(u32, 7), hits.top(2, 2).?.id);
    try std.testing.expect(hits.top(30, 30) == null);
}
