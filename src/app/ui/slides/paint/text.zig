const std = @import("std");
const motor = @import("motor");
const gpu = motor.renderer;
const model = motor.deck.model;
const prim = @import("prim.zig");
const fontface = @import("../fontface.zig");
const text_layout = @import("../text_layout.zig");
const paint_mod = @import("../paint.zig");

const Frame = paint_mod.Frame;
const Layout = text_layout.Layout;

const Memo = struct {
    run: u16 = text_layout.no_run - 1,
    face: fontface.Face = .{},
    st: *const model.RunStyle = undefined,

    fn get(self: *Memo, f: *const Frame, t: *const model.Text, run: u16) void {
        if (run == self.run) return;
        self.run = run;
        self.st = text_layout.styleOf(t, run);
        self.face = fontface.resolve(f.s, self.st);
    }
};

fn maxSize(l: *const Layout) f32 {
    var m: f32 = 0;
    for (l.lines.items) |ln| m = @max(m, ln.size);
    return m;
}

pub fn paint(f: *const Frame, t: *const model.Text, l: *const Layout, ox: f32, oy: f32, alpha: f32) void {
    if (alpha <= 0.002) return;
    if (maxSize(l) * f.zoom < 5) return bars(f, t, l, ox, oy, alpha);
    var memo = Memo{};
    for (l.lines.items) |ln| {
        const top = f.py(oy + ln.y);
        if (top > f.clip.y1 or top + ln.h * f.zoom < f.clip.y0) continue;
        const baseline = @round(f.py(oy + ln.y + ln.base));
        if (ln.lead) marker(f, t, ln, &memo, ox, baseline, alpha);
        const gs = l.glyphs.items[ln.first .. ln.first + ln.count];
        for (gs, 0..) |g, i| {
            memo.get(f, t, g.run);
            const st = memo.st;
            const size = st.size * f.zoom;
            const ink = prim.color(st.color, alpha);
            const x = f.px(ox + g.x);
            if (g.cp != ' ' and g.cp != '\t') {
                const cg = fontface.glyph(f.ts, f.rr, memo.face, g.cp, size);
                if (cg.w > 0) {
                    const gx = @round(x - cg.shift) + cg.left;
                    f.rr.glyphClipped(gx, baseline + cg.top, cg.region, ink, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
                    if (cg.bold_dx > 0) f.rr.glyphClipped(gx + cg.bold_dx, baseline + cg.top, cg.region, ink, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
                }
            }
            if (st.underline or st.strike) {
                const last_vis = i + 1 >= gs.len or (i + 1 < gs.len and allSpaces(gs[i + 1 ..]));
                if (last_vis and (g.cp == ' ' or g.cp == '\t')) continue;
                const nx = if (i + 1 < gs.len) f.px(ox + gs[i + 1].x) else x + g.adv * f.zoom;
                const th = @max(1, @round(size / 15));
                if (st.underline) prim.fillRect(f, x, baseline + @round(size * 0.12), nx - x, th, ink);
                if (st.strike) prim.fillRect(f, x, baseline - @round(size * 0.3), nx - x, th, ink);
            }
        }
    }
}

fn allSpaces(gs: []const text_layout.Glyph) bool {
    for (gs) |g| if (g.cp != ' ' and g.cp != '\t') return false;
    return true;
}

fn marker(f: *const Frame, t: *const model.Text, ln: text_layout.Line, memo: *Memo, ox: f32, baseline: f32, alpha: f32) void {
    memo.get(f, t, runAt(t, ln.start));
    const st = memo.st;
    const size = st.size * f.zoom;
    const ink = prim.color(st.color, alpha);
    const x0 = f.px(ox + ln.x - ln.indent);
    const mid = baseline - size * 0.32;
    switch (t.list) {
        .none => {},
        .bullet => prim.ellipse(f, x0 + size * 0.45, mid, size * 0.14, size * 0.14, 0, ink),
        .square => prim.box(f, x0 + size * 0.45, mid, size * 0.13, size * 0.13, 0, .{ 0, 0, 0, 0 }, 0, ink, .{}),
        .check => {
            const r = @max(size * 0.06, 0.6);
            prim.segment(f, x0 + size * 0.2, mid, x0 + size * 0.38, mid + size * 0.18, r, ink);
            prim.segment(f, x0 + size * 0.38, mid + size * 0.18, x0 + size * 0.75, mid - size * 0.25, r, ink);
        },
        .number, .letter => {
            var buf: [16]u8 = undefined;
            const label = if (t.list == .number)
                std.fmt.bufPrint(&buf, "{d}.", .{ln.number}) catch return
            else
                std.fmt.bufPrint(&buf, "{c}.", .{@as(u8, 'A') + @as(u8, @intCast((ln.number -| 1) % 26))}) catch return;
            var pen = x0;
            for (label) |ch| {
                const cg = fontface.glyph(f.ts, f.rr, memo.face, ch, size);
                if (cg.w > 0) f.rr.glyphClipped(@round(pen - cg.shift) + cg.left, baseline + cg.top, cg.region, ink, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
                pen += cg.advance;
            }
        },
    }
}

fn bars(f: *const Frame, t: *const model.Text, l: *const Layout, ox: f32, oy: f32, alpha: f32) void {
    for (l.lines.items) |ln| {
        if (ln.count == 0 or ln.w <= 0) continue;
        const g = l.glyphs.items[ln.first];
        const st = text_layout.styleOf(t, g.run);
        var col = prim.color(st.color, alpha * 0.55);
        if (col.a <= 0) col = prim.color(0xFF0F172A, alpha * 0.4);
        const h = @max(st.size * f.zoom * 0.42, 0.75);
        const y = f.py(oy + ln.y + ln.base) - h;
        prim.fillRect(f, f.px(ox + ln.x), y, ln.w * f.zoom, h, col);
    }
}

fn runAt(t: *const model.Text, byte: u32) u16 {
    const runs = t.runs.items;
    if (runs.len == 0) return text_layout.no_run;
    for (runs, 0..) |r, i| {
        if (byte < r.start + r.len) return @intCast(i);
    }
    return @intCast(runs.len - 1);
}
