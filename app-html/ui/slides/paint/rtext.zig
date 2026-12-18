const std = @import("std");
const motor = @import("motor");
const gpu = motor.renderer;
const model = motor.deck.model;
const fontface = @import("../fontface.zig");
const text_layout = @import("../text_layout.zig");
const raster = @import("raster.zig");
const paint_mod = @import("../paint.zig");

const Frame = paint_mod.Frame;
const Layout = text_layout.Layout;

const Target = struct {
    px: []u8,
    w: usize,
    h: usize,

    fn put(self: *const Target, x: i64, y: i64, c: raster.Px, k: f32) void {
        if (x < 0 or y < 0 or x >= @as(i64, @intCast(self.w)) or y >= @as(i64, @intCast(self.h)) or k <= 0) return;
        const i = (@as(usize, @intCast(y)) * self.w + @as(usize, @intCast(x))) * 4;
        const d = self.px[i .. i + 4];
        const inv = 1 - c.a * k;
        const vals = [4]f32{ c.b, c.g, c.r, c.a };
        for (0..4) |j| {
            const v = vals[j] * k * 255 + @as(f32, @floatFromInt(d[j])) * inv;
            d[j] = @intFromFloat(std.math.clamp(v + 0.5, 0, 255));
        }
    }

    fn rect(self: *const Target, x: f32, y: f32, w: f32, h: f32, c: raster.Px) void {
        var yy: i64 = @intFromFloat(@floor(y));
        const y1: i64 = @intFromFloat(@ceil(y + h));
        while (yy < y1) : (yy += 1) {
            var xx: i64 = @intFromFloat(@floor(x));
            const x1: i64 = @intFromFloat(@ceil(x + w));
            while (xx < x1) : (xx += 1) self.put(xx, yy, c, 1);
        }
    }
};

fn rasterGlyph(f: *const Frame, face: fontface.Face, cp: u21, size: f32) ?motor.font.Glyph {
    const a = f.s.a;
    if (face.sys) |ref| {
        const g = ref.font.glyphIndex(cp);
        if (g != 0) {
            const r = if (ref.synthetic_italic) ref.font.rasterizeOblique(a, g, size) else ref.font.rasterize(a, g, size);
            return r catch null;
        }
    }
    const prev = f.ts.useWeight(face.weight);
    defer f.ts.restoreFace(prev);
    const g = f.ts.glyphIndex(cp);
    const r = if (face.italic) f.ts.font.rasterizeOblique(a, g, size) else f.ts.font.rasterize(a, g, size);
    return r catch null;
}

fn render(f: *const Frame, tg: *const Target, t: *const model.Text, l: *const Layout, ox: f32, oy: f32) void {
    const z = f.zoom;
    var run: u16 = text_layout.no_run - 1;
    var face: fontface.Face = .{};
    var st: *const model.RunStyle = &t.base;
    for (l.lines.items) |ln| {
        const baseline = @round(oy + (ln.y + ln.base) * z);
        if (ln.lead and t.list != .none) {
            const s0 = text_layout.styleOf(t, if (ln.count > 0) l.glyphs.items[ln.first].run else text_layout.no_run);
            const sz = s0.size * z;
            tg.rect(ox + (ln.x - ln.indent) * z + sz * 0.3, baseline - sz * 0.45, sz * 0.26, sz * 0.26, raster.unpack(s0.color, 1));
        }
        for (l.glyphs.items[ln.first .. ln.first + ln.count]) |g| {
            if (g.run != run) {
                run = g.run;
                st = text_layout.styleOf(t, run);
                face = fontface.resolve(f.s, st);
            }
            const size = st.size * z;
            const c = raster.unpack(st.color, 1);
            const x = ox + g.x * z;
            if (st.underline) tg.rect(x, baseline + @round(size * 0.12), g.adv * z, @max(1, @round(size / 15)), c);
            if (st.strike) tg.rect(x, baseline - @round(size * 0.3), g.adv * z, @max(1, @round(size / 15)), c);
            if (g.cp == ' ' or g.cp == '\t') continue;
            const bm = rasterGlyph(f, face, g.cp, size) orelse continue;
            defer if (bm.alpha.len > 0) f.s.a.free(bm.alpha);
            const gx: i64 = @as(i64, @intFromFloat(@round(x - bm.shift))) + bm.left;
            const gy: i64 = @as(i64, @intFromFloat(baseline)) + bm.top;
            var yy: usize = 0;
            while (yy < bm.h) : (yy += 1) {
                var xx: usize = 0;
                while (xx < bm.w) : (xx += 1) {
                    const cov = @as(f32, @floatFromInt(bm.alpha[yy * bm.w + xx])) / 255;
                    tg.put(gx + @as(i64, @intCast(xx)), gy + @as(i64, @intCast(yy)), c, cov);
                }
            }
        }
    }
}

pub fn paint(f: *const Frame, e: *const model.Element, t: *const model.Text, l: *const Layout, shift: f32, alpha: f32) void {
    if (alpha <= 0.002) return;
    const z = f.zoom;
    const tall = @max(e.h, shift + l.height);
    const pad: f32 = 4;
    const iw: usize = @intFromFloat(@min(@ceil(e.w * z + pad * 2), 4096));
    const ih: usize = @intFromFloat(@min(@ceil(tall * z + pad * 2), 4096));
    if (iw < 2 or ih < 2) return;
    var h = std.hash.Wyhash.init(0x7e77);
    const bits = [6]u64{ @intFromPtr(l), l.revision, iw, ih, @as(u32, @bitCast(z)), @as(u32, @bitCast(shift)) };
    h.update(std.mem.asBytes(&bits));
    const key = h.final() | 1;
    const ps = &f.s.painter;
    const img = ps.pool.find(key) orelse blk: {
        const slot = ps.pool.alloc(key, iw, ih) orelse return;
        const tg = Target{ .px = slot.px, .w = iw, .h = ih };
        render(f, &tg, t, l, pad, pad + shift * z);
        break :blk slot.img;
    };
    const ang = e.rot * std.math.rad_per_deg;
    const dy = (tall - e.h) / 2 * z;
    const cx = f.px(e.x + e.w / 2) - @sin(ang) * dy;
    const cy = f.py(e.y + e.h / 2) + @cos(ang) * dy;
    const fw: f32 = @floatFromInt(iw);
    const fh: f32 = @floatFromInt(ih);
    f.rr.drawImageRotatedClipped(cx - fw / 2, cy - fh / 2, fw, fh, img, ang, alpha, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
}
