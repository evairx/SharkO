const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const layout = @import("layout.zig");
const state_mod = @import("state.zig");
const image = @import("image.zig");
const anim_mod = @import("anim.zig");
const ui = motor.ui;
const gpu = motor.renderer;
const DocState = state_mod.DocState;

const blink_ns: i64 = 530 * std.time.ns_per_ms;
const text_color = gpu.Color{ .r = 0.122, .g = 0.161, .b = 0.216, .a = 1 };
const hint_color = gpu.Color{ .r = 0.58, .g = 0.64, .b = 0.72, .a = 1 };
const sel_color = gpu.Color{ .r = 0.231 * 0.3, .g = 0.51 * 0.3, .b = 0.965 * 0.3, .a = 0.3 };
const caret_color = gpu.Color{ .r = 0.145, .g = 0.388, .b = 0.922, .a = 1 };
const page_color = gpu.Color{ .r = 1, .g = 1, .b = 1, .a = 1 };
const thumb_color = gpu.Color{ .r = 0.55, .g = 0.7, .b = 0.82, .a = 0.55 };
const hint_text = "Escribe aquí tu documento";

const Clip = struct { x0: f32, y0: f32, x1: f32, y1: f32 };

const Frame = struct {
    rr: *gpu.Renderer,
    ts: *ui.Typesetter,
    clip: Clip,
    zk: f32,
    left: f32,
    top: f32,
    an: *const anim_mod.Anim,
};

/// `c` faded to `a` (colors here are premultiplied).
fn faded(c: gpu.Color, a: f32) gpu.Color {
    return .{ .r = c.r * a, .g = c.g * a, .b = c.b * a, .a = c.a * a };
}

/// Screen y of document y `v` on `page`, with the page's animated shift.
fn pyp(f: *const Frame, v: f32, page: u32) f32 {
    return f.top + (v + f.an.pageDy(page)) * f.zk;
}

fn rect(f: *const Frame, x: f32, y: f32, w: f32, h: f32, col: gpu.Color) void {
    const x0 = @max(x, f.clip.x0);
    const y0 = @max(y, f.clip.y0);
    const x1 = @min(x + w, f.clip.x1);
    const y1 = @min(y + h, f.clip.y1);
    if (x1 <= x0 or y1 <= y0) return;
    f.rr.rect(x0, y0, x1 - x0, y1 - y0, 0, 0, col, .{});
}

fn px(f: *const Frame, v: f32) f32 {
    return f.left + v * f.zk;
}

fn py(f: *const Frame, v: f32) f32 {
    return f.top + v * f.zk;
}

pub fn paint(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, w: f32, h: f32, k: f32, ctx: ?*anyopaque) void {
    const s: *DocState = @ptrCast(@alignCast(ctx.?));
    if (!s.inited or !(w > 0 and h > 0 and k > 0)) return;
    s.ts = ts;
    image.takePicked(s);
    s.view_w = w / k;
    s.view_h = h / k;
    const fit = (s.view_w - 48) / layout.page_w;
    s.zoom = @round(std.math.clamp(fit, 0.4, 1.0) * 64) / 64;
    s.ensureLayout();
    if (s.lay.lines.items.len == 0) return;
    s.anim.tick(motor.win32.clockNow());
    // A removed page is taken out only once it has faded; the pages under
    // it then glide up from where they were.
    if (s.anim.removeDue(s.doc.version, s.lay.pages)) |pg| {
        if (s.removePageAt(pg)) {
            s.ensureLayout();
            s.anim.closeGap(pg);
        }
        if (s.lay.lines.items.len == 0) return;
    }
    s.anim.pages(s.lay.pages);
    s.refreshPageButtons();
    const z = s.zoom;
    if (s.reveal) {
        s.reveal = false;
        const c = s.lay.caret(s.caret);
        const vis = s.view_h / z;
        if (c.y - 24 < s.scroll) s.scroll = c.y - 24;
        if (c.y + c.h + 24 > s.scroll + vis) s.scroll = c.y + c.h + 24 - vis;
    }
    const max_scroll = @max(0, s.lay.height - s.view_h / z);
    s.scroll = std.math.clamp(s.scroll, 0, max_scroll);
    const zk = z * k;
    const f = Frame{
        .rr = rr,
        .ts = ts,
        .clip = .{ .x0 = x, .y0 = y, .x1 = x + w, .y1 = y + h },
        .zk = zk,
        .left = @round(x + (w - layout.page_w * zk) / 2),
        .top = y - s.scroll * zk,
        .an = &s.anim,
    };
    drawPages(&f, s);
    drawSelection(&f, s);
    drawText(&f, s);
    if (s.doc.blocks.items.len == 1 and s.doc.block(0).len() == 0 and !s.focused) drawHint(&f, s);
    drawCaret(&f, s);
    drawScrollbar(&f, s, max_scroll);
}

fn drawPages(f: *const Frame, s: *DocState) void {
    const pw = layout.page_w * f.zk;
    const ph = layout.page_h * f.zk;
    var i: u32 = 0;
    while (i < s.lay.pages) : (i += 1) {
        const a = f.an.pageAlpha(i);
        if (a <= 0.002) continue;
        // A leaving page shrinks toward its centre.
        const sc = f.an.pageScale(i);
        const w = pw * sc;
        const h = ph * sc;
        const left = f.left + (pw - w) / 2;
        const top = pyp(f, layout.pageTop(i), i) + (ph - h) / 2;
        if (top > f.clip.y1 or top + h + 8 < f.clip.y0) continue;
        rect(f, left - 2, top + 1, w + 4, h + 5, .{ .a = 0.05 * a });
        rect(f, left - 1, top, w + 2, h + 2, .{ .a = 0.08 * a });
        rect(f, left, top, w, h, faded(page_color, a));
    }
}

fn visible(f: *const Frame, ln: layout.Line) bool {
    const top = pyp(f, ln.y, ln.page);
    return !(top > f.clip.y1 or top + ln.h * f.zk < f.clip.y0);
}

fn drawSelection(f: *const Frame, s: *DocState) void {
    if (!s.hasSel()) return;
    const r = s.sel();
    for (s.lay.lines.items) |ln| {
        if (!visible(f, ln)) continue;
        const ls = model.Pos{ .block = ln.block, .off = ln.start };
        const le = model.Pos{ .block = ln.block, .off = ln.end };
        if (le.less(r[0]) or r[1].less(ls) or (r[1].eql(ls) and ln.start != ln.end)) continue;
        const a_off: usize = if (r[0].block == ln.block and r[0].off > ln.start) r[0].off else ln.start;
        const b_off: usize = if (r[1].block == ln.block and r[1].off < ln.end) r[1].off else ln.end;
        const x0 = ln.x + s.lay.x(ln.block, a_off);
        var x1 = if (b_off == ln.end and !ln.last) ln.x + ln.w else ln.x + s.lay.x(ln.block, b_off);
        if (ln.last and r[1].block > ln.block) x1 += 6;
        if (x1 <= x0) continue;
        rect(f, px(f, x0), pyp(f, ln.y, ln.page), (x1 - x0) * f.zk, ln.h * f.zk, faded(sel_color, f.an.pageAlpha(ln.page)));
    }
}

fn drawText(f: *const Frame, s: *DocState) void {
    const ts = f.ts;
    const base_face = ts.useWeight(400);
    defer ts.restoreFace(base_face);
    var weight: u16 = 400;
    for (s.lay.lines.items) |ln| {
        if (!visible(f, ln)) continue;
        const b = s.doc.block(ln.block);
        const t = b.text.items;
        const top = pyp(f, ln.y, ln.page);
        const la = f.an.pageAlpha(ln.page);
        if (la <= 0.002) continue;
        const ink = faded(text_color, la);
        const baseline = @round(top + ln.ascent * f.zk);
        var i: usize = ln.start;
        while (i < ln.end) {
            const l = @min(model.utf8Len(t[i]), t.len - i);
            const at = b.attrs.items[i];
            const cx = px(f, ln.x + s.lay.x(ln.block, i));
            if (t[i] == model.image_char) {
                if (s.image(at.img)) |im| {
                    const iy = top + (ln.ascent - 4 - im.h) * f.zk;
                    f.rr.drawImageClippedAlpha(cx, iy, im.w * f.zk, im.h * f.zk, &im.img, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1, la);
                }
                i += l;
                continue;
            }
            if (at.weightValue() != weight) {
                weight = at.weightValue();
                _ = ts.useWeight(weight);
            }
            const size = @as(f32, @floatFromInt(at.size)) * f.zk;
            const cp = std.unicode.utf8Decode(t[i .. i + l]) catch 0xFFFD;
            const g = ts.glyphIndex(cp);
            const cg = ts.cachedStyled(f.rr, g, size, at.italic);
            if (cg.w > 0) f.rr.glyphClipped(@round(cx - cg.shift) + cg.left, baseline + cg.top, cg.region, ink, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
            if (at.underline) {
                const nx = px(f, ln.x + s.lay.x(ln.block, @min(i + l, t.len)));
                const ex = if (i + l >= ln.end and !ln.last) cx + ts.font.advance(g, size) else nx;
                const th = @max(1, @round(size / 15));
                rect(f, cx, baseline + @round(size * 0.12), ex - cx, th, ink);
            }
            i += l;
        }
    }
}

fn drawHint(f: *const Frame, s: *DocState) void {
    const ln = s.lay.lines.items[0];
    const ts = f.ts;
    const size = 16 * f.zk;
    const baseline = @round(pyp(f, ln.y, ln.page) + ln.ascent * f.zk);
    var pen = px(f, ln.x);
    var view = std.unicode.Utf8View.init(hint_text) catch return;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        const g = ts.glyphIndex(cp);
        const cg = ts.cachedStyled(f.rr, g, size, false);
        if (cg.w > 0) f.rr.glyphClipped(@round(pen - cg.shift) + cg.left, baseline + cg.top, cg.region, hint_color, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
        pen += ts.font.advance(g, size);
    }
}

fn drawCaret(f: *const Frame, s: *DocState) void {
    if (!s.focused or s.hasSel()) return;
    const c = s.lay.caret(s.caret);
    const ln = s.lay.lines.items[c.line];
    const at = s.currentAttr();
    const size: f32 = @floatFromInt(at.size);
    const ch = @min(ln.h, size * 1.25);
    const cy = ln.y + ln.ascent - size * 1.0 + s.anim.pageDy(ln.page);
    // The caret glides to its new place; it stays lit while it travels.
    const at_xy = s.anim.caretAt(.{ c.x, cy });
    const now = motor.win32.clockNow();
    if (!s.anim.caretMoving() and @mod(@divTrunc(now - s.blink_ns, blink_ns), 2) == 1) return;
    const cw = @max(1.5, @round(1.5 * f.zk));
    const sx = px(f, at_xy[0]);
    rect(f, if (s.anim.caretMoving()) sx else @round(sx), py(f, at_xy[1]), cw, ch * f.zk, faded(caret_color, s.anim.pageAlpha(ln.page)));
}

fn drawScrollbar(f: *const Frame, s: *DocState, max_scroll: f32) void {
    if (max_scroll <= 0) return;
    const view_h = f.clip.y1 - f.clip.y0;
    const total = s.lay.height * f.zk;
    const th = @max(36, view_h * view_h / total);
    const ty = f.clip.y0 + (view_h - th) * (s.scroll / max_scroll);
    const tw = 6 * f.zk / s.zoom;
    f.rr.rect(f.clip.x1 - tw - 4, ty, tw, th, tw / 2, 0, thumb_color, .{});
}
