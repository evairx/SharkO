const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const image = @import("image.zig");
const file = @import("file.zig");
const export_mod = @import("export.zig");
const library = @import("library.zig");
const anim_mod = @import("anim.zig");
const motion = @import("../../motion.zig");
const input = @import("input.zig");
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
const guide_col: u32 = 0xFFE5398C;
const hint_text = "Toca una figura arriba y aparece al centro. Arrástrala, cambia su tamaño o gírala.";

const Clip = struct { x0: f32, y0: f32, x1: f32, y1: f32 };

const Frame = struct {
    rr: *gpu.Renderer,
    ts: *ui.Typesetter,
    s: *BoardState,
    clip: Clip,
    k: f32,
    zk: f32,
    /// World point at the canvas' top-left corner (the scroll, unless this
    /// frame is moved or scaled for an animation).
    ox: f32,
    oy: f32,
    /// Opacity applied to what this frame draws.
    alpha: f32 = 1,
    /// Screen shift of the drawer while it slides.
    dx_px: f32 = 0,

    fn sx(f: *const Frame, wx: f32) f32 {
        return f.clip.x0 + (wx - f.ox) * f.zk;
    }

    fn sy(f: *const Frame, wy: f32) f32 {
        return f.clip.y0 + (wy - f.oy) * f.zk;
    }

    /// This frame moved by a world offset.
    fn moved(f: *const Frame, d: @Vector(2, f32)) Frame {
        var g = f.*;
        g.ox -= d[0];
        g.oy -= d[1];
        return g;
    }

    /// This frame scaled by `sc` around the world point `p`.
    fn scaledAbout(f: *const Frame, p: Vec, sc: f32) Frame {
        var g = f.*;
        const k = @max(sc, 0.01);
        g.zk = f.zk * k;
        g.ox = p[0] - (p[0] - f.ox) / k;
        g.oy = p[1] - (p[1] - f.oy) / k;
        return g;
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

/// A quad over the turned shape centred at (cx, cy) with half sizes
/// (hw, hh), turned by `ang`. Local coordinates stay centred so the shader
/// turns them back with xform.
fn turnedQuad(f: *const Frame, cx: f32, cy: f32, hw: f32, hh: f32, ang: f32, pad: f32, size: [4]f32, radii: [4]f32, fill: gpu.Color, border: gpu.Color, extra: [4]f32) void {
    const c = @cos(ang);
    const sn = @sin(ang);
    const ex = @abs(c) * hw + @abs(sn) * hh + pad;
    const ey = @abs(sn) * hw + @abs(c) * hh + pad;
    cq(f, cx - ex, cy - ey, cx + ex, cy + ey, -ex, -ey, ex, ey, size, radii, fill, border, .{ c, sn, 0, 0 }, extra);
}

fn turn(p: Vec, c: Vec, ang: f32) Vec {
    if (ang == 0) return p;
    return model.rotateAround(p, c, ang);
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
        s.loadFirst();
    }
    export_mod.poll(s, ts);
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
        .ox = s.scroll_x,
        .oy = s.scroll_y,
    };
    stepAnim(s);
    // Selected items still gliding to their cell are drawn in a moved frame.
    const glide = s.anim.glideOffset();
    const gf = f.moved(glide);
    const gliding = glide[0] != 0 or glide[1] != 0;
    fillRect(&f, x, y, w, h, color(paper, 1));
    drawGrid(&f);
    for (s.scene.items.items) |*it| {
        const base = if (gliding and it.selected) &gf else &f;
        if (s.anim.landScale(it.id)) |t| {
            const b = it.box();
            // Drops in from a little bigger and settles with a soft bounce.
            var lf = base.scaledAbout(.{ (b.x0 + b.x1) / 2, (b.y0 + b.y1) / 2 }, 1.14 - 0.14 * t);
            lf.alpha = std.math.clamp(t * 2.2, 0, 1);
            drawItem(&lf, it);
        } else drawItem(base, it);
    }
    drawSelection(&f, &gf);
    drawCaret(&f);
    if (s.scene.items.items.len == 0 and s.drag == .none and s.edit_id == null) drawHint(&f);
    drawDrawer(&f);
    drawToast(&f);
}

/// Steps the painted-content motion once per frame.
fn stepAnim(s: *BoardState) void {
    const an = &s.anim;
    an.tick(motor.win32.clockNow());
    var sig: u64 = 0;
    var any = false;
    for (s.scene.items.items) |*it| {
        if (!it.selected) continue;
        sig = anim_mod.mix(sig, it.id);
        any = true;
    }
    an.selection(sig, any, s.drag == .band);
    an.moveGlide(s.drag == .move, s.grid_on, s.applied);
    _ = an.land.step(an.dt);
    an.gridStep(s.grid_on, s.grid);
    an.drawerStep(s.drawer);
    // The docked panel's width on screen, so the tools sit beside it.
    const side: f32 = if (an.drawer != .none) @round(std.math.clamp(an.drawer_t.value(), 0, 1) * library.width) else 0;
    if (s.side_w.get() != side) s.side_w.set(side);
    an.primed = true;
}

fn textIn(f: *const Frame, msg: []const u8, x: f32, y: f32, size_l: f32, weight: u16, argb: u32, max_w: f32) void {
    const ts = f.ts;
    const prev = ts.useWeight(weight);
    defer ts.restoreFace(prev);
    const size = size_l * f.k;
    const m = ts.font.metrics(size);
    var shown = msg;
    // Cut long names so they stay inside their row.
    while (shown.len > 1 and ts.width(shown, size) > max_w * f.k) {
        var cut = shown.len - 1;
        while (cut > 0 and (shown[cut] & 0xC0) == 0x80) cut -= 1;
        shown = shown[0..cut];
    }
    _ = glyphRun(f, shown, f.clip.x0 + f.dx_px + x * f.k, @round(f.clip.y0 + y * f.k + m.ascent), size, color(argb, f.alpha));
}

// Side panel colours: the window pill's navy, light text.
const side_bg: u32 = 0xFF071A2B;
const side_border: u32 = 0xFF1B3E5C;
const side_text: u32 = 0xFFE8F4FA;
const side_dim: u32 = 0xFF8FB4CF;
const side_on: u32 = 0xFF134A72;
const side_tile: u32 = 0xFF0C2A44;
const side_accent: u32 = 0xFF4FB3E8;

fn drawDrawer(f0: *const Frame) void {
    const s = f0.s;
    const an = &s.anim;
    if (an.drawer == .none) return;
    // A closing panel is painted as the list it was showing until it has slid out.
    const want = s.drawer;
    s.drawer = an.drawer;
    defer s.drawer = want;
    const r = library.frame(s) orelse return;
    const t = an.drawer_t.value();
    const tc = std.math.clamp(t, 0, 1);
    var fr = f0.*;
    fr.alpha = std.math.clamp(tc * 1.6, 0, 1);
    // Slides in from the left edge it is docked to, by its own width.
    fr.dx_px = -(1 - t) * r.w * f0.k;
    const f = &fr;
    if (fr.alpha <= 0.002) return;
    const k = f.k;
    const ox = f.clip.x0 + f.dx_px;
    const oy = f.clip.y0;
    const a = fr.alpha;
    boxShape(f, ox + r.x * k, oy + r.y * k, r.w * k, r.h * k, 12 * k, k, color(side_bg, a), color(side_border, a));

    // Tabs.
    const closing = want == .none;
    var ti: usize = 0;
    while (ti < 2) : (ti += 1) {
        const tr = library.tabRect(r, ti);
        const on = (ti == 0) == (s.drawer == .boards);
        const hover = !closing and tr.has(s.mouse[0], s.mouse[1]);
        if (on) {
            boxShape(f, ox + tr.x * k, oy + tr.y * k, tr.w * k, tr.h * k, 9 * k, 0, color(side_on, a), .{});
        } else if (hover) {
            boxShape(f, ox + tr.x * k, oy + tr.y * k, tr.w * k, tr.h * k, 9 * k, 0, color(0xFF0F304C, a), .{});
        }
        const label = if (ti == 0) "Páginas" else "Imágenes";
        const ts = f.ts;
        const prev = ts.useWeight(700);
        const lw = ts.width(label, 13 * k) / k;
        ts.restoreFace(prev);
        textIn(f, label, tr.x + (tr.w - lw) / 2, tr.y + 8, 13, 700, if (on) side_text else side_dim, tr.w);
    }
    const sec_y = r.y + library.tab_y + library.tab_h + 16;
    const title = if (s.drawer == .images) "Imágenes importadas" else "Páginas de este equipo";
    textIn(f, title, r.x + library.pad, sec_y, 11, 700, side_dim, r.w - 2 * library.pad);
    fillRect(f, ox + (r.x + library.pad) * k, oy + (r.y + library.title_h - 8) * k, (r.w - 2 * library.pad) * k, @max(1, @round(k)), color(side_border, a));

    const b = library.body(r);
    const n = library.count(s);

    // The highlight glides to the entry under the pointer (content coordinates).
    var target: ?[4]f32 = null;
    if (!closing and b.has(s.mouse[0], s.mouse[1])) {
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const e = library.entry(s, r, i);
            if (e.has(s.mouse[0], s.mouse[1])) {
                target = .{ e.x - r.x, e.y + s.drawer_scroll - r.y, e.w, e.h };
                break;
            }
        }
    }
    an.highlight(target);

    // Body-clipped frame for things that may sit half outside the list.
    var bf = fr;
    bf.clip = .{
        .x0 = @max(f.clip.x0, ox + b.x * k),
        .y0 = @max(f.clip.y0, oy + b.y * k),
        .x1 = @min(f.clip.x1, ox + (b.x + b.w) * k),
        .y1 = @min(f.clip.y1, oy + (b.y + b.h) * k),
    };

    // Three passes: entry backgrounds, the gliding highlight, entry content.
    var pass: u8 = 0;
    while (pass < 3) : (pass += 1) {
        if (pass == 1) {
            const ha = an.hl_a.value() * a;
            if (ha > 0.003) {
                const h = an.hl.value;
                const hx = ox + (r.x + h[0]) * k;
                const hy = oy + (r.y + h[1] - s.drawer_scroll) * k;
                if (s.drawer == .images) {
                    boxShape(&bf, hx - 2 * k, hy - 2 * k, (h[2] + 4) * k, (h[3] + 4) * k, 12 * k, 2 * k, .{}, color(side_accent, ha * 0.9));
                } else {
                    boxShape(&bf, hx, hy, h[2] * k, h[3] * k, 8 * k, 0, color(0xFF16466D, ha * 0.55), .{});
                }
            }
            continue;
        }
        var i: usize = 0;
        while (i < n) : (i += 1) {
            var e = library.entry(s, r, i);
            if (e.y + e.h < b.y or e.y > b.y + b.h) continue;
            const inside = e.y >= b.y - 0.5 and e.y + e.h <= b.y + b.h + 0.5;
            // Each entry cascades in after the panel: fades and rises.
            const p = if (closing) 1 else an.entryIn(i);
            const ea = a * p;
            if (ea <= 0.002) continue;
            e.y += (1 - p) * 12;
            var ef = fr;
            ef.alpha = ea;
            switch (s.drawer) {
                .images => {
                    const ex = ox + e.x * k;
                    const ey = oy + e.y * k;
                    if (pass == 0) {
                        if (inside) boxShape(&ef, ex, ey, e.w * k, e.h * k, 10 * k, k, color(side_tile, ea), color(side_border, ea));
                        continue;
                    }
                    if (i == 0) {
                        if (inside) {
                            textIn(&ef, "+", e.x + e.w / 2 - 7, e.y + 20, 28, 400, side_accent, 20);
                            textIn(&ef, "Importar", e.x + 24, e.y + 64, 12, 700, side_accent, e.w - 10);
                        }
                        continue;
                    }
                    const im = s.images.items[i - 1];
                    const iw: f32 = @floatFromInt(@max(im.img.w, 1));
                    const ih: f32 = @floatFromInt(@max(im.img.h, 1));
                    const hover = !closing and e.has(s.mouse[0], s.mouse[1]);
                    // The hovered picture grows a touch inside its tile.
                    const box = e.w - (if (hover) @as(f32, 8) else 12);
                    const fit = @min(box / iw, box / ih);
                    const dw = iw * fit;
                    const dh = ih * fit;
                    if (im.img.w > 1) f.rr.drawImageClippedAlpha(ex + (e.w - dw) / 2 * k, ey + (e.h - dh) / 2 * k, dw * k, dh * k, &im.img, bf.clip.x0, bf.clip.y0, bf.clip.x1, bf.clip.y1, ea);
                },
                else => {
                    if (!inside) continue;
                    const name: ?[]const u8 = if (i > 0 and s.boards != null and i - 1 < s.boards.?.len) s.boards.?[i - 1] else null;
                    const current = if (name) |nm| std.mem.eql(u8, nm, s.boardName()) else false;
                    const editing = if (name) |nm| s.renaming and std.mem.eql(u8, nm, s.renamingName()) else false;
                    if (pass == 0) {
                        if (editing) {
                            boxShape(&ef, ox + e.x * k, oy + e.y * k, e.w * k, e.h * k, 8 * k, k, color(0xFF0C2A44, ea), color(side_accent, ea));
                        } else if (current) {
                            boxShape(&ef, ox + e.x * k, oy + e.y * k, e.w * k, e.h * k, 8 * k, 0, color(side_on, ea), .{});
                        }
                        continue;
                    }
                    if (i == 0) {
                        textIn(&ef, "+  Nueva página", e.x + 10, e.y + 10, 13, 700, side_accent, e.w - 20);
                    } else if (name) |nm| {
                        if (editing) {
                            const txt = s.renameText();
                            textIn(&ef, txt, e.x + 10, e.y + 10, 13, 700, side_text, e.w - 24);
                            // Blinking caret after the typed text.
                            const since = motor.win32.clockNow() - s.blink_ns;
                            if (@mod(@divTrunc(since, 530 * std.time.ns_per_ms), 2) == 0) {
                                const ts = f.ts;
                                const prev = ts.useWeight(700);
                                const tw = @min(ts.width(txt, 13 * k) / k, e.w - 24);
                                ts.restoreFace(prev);
                                fillRect(&ef, ox + (e.x + 11 + tw) * k, oy + (e.y + 9) * k, @max(1, @round(1.5 * k)), 18 * k, color(side_text, ea));
                            }
                        } else {
                            textIn(&ef, nm, e.x + 10, e.y + 10, 13, if (current) 700 else 400, if (current) side_text else 0xFFC6DDEE, e.w - 20);
                        }
                    }
                },
            }
        }
    }
}

fn drawToast(f: *const Frame) void {
    const msg = f.s.toastText() orelse return;
    const age_ms = @as(f32, @floatFromInt(motor.win32.clockNow() - f.s.toast_at)) / std.time.ns_per_ms;
    // Pops up from below with a soft overshoot, then sinks and fades at the end.
    const in = motion.ease(.back_out_soft, age_ms / 380);
    const fade_in = motion.ease(.power2_out, age_ms / 180);
    const fade_out = motion.ease(.power2_out, (4000 - age_ms) / 320);
    const a = @min(fade_in, fade_out);
    if (a <= 0.002) return;
    const ts = f.ts;
    const prev = ts.useWeight(700);
    defer ts.restoreFace(prev);
    const size = 13 * f.k;
    const m = ts.font.metrics(size);
    const tw = ts.width(msg, size);
    const h = m.ascent + m.descent + 16 * f.k;
    const rise = ((1 - in) * 18 + (1 - fade_out) * 8) * f.k;
    const x0 = @round((f.clip.x0 + f.clip.x1) / 2 - tw / 2 - 14 * f.k);
    const y0 = @round(f.clip.y1 - 64 * f.k - h + rise);
    boxShape(f, x0, y0, tw + 28 * f.k, h, h / 2, 0, color(0xF0061B2E, a), .{});
    _ = glyphRun(f, msg, x0 + 14 * f.k, @round(y0 + 8 * f.k + m.ascent), size, color(0xFFFFFFFF, a));
}

fn drawGrid(f: *const Frame) void {
    const s = f.s;
    // Fades in and out; a new cell size springs from the old one.
    const ga = std.math.clamp(s.anim.grid_a.value(), 0, 1);
    if (ga <= 0.003) return;
    const g = @max(s.anim.grid_g.value(), 2);
    var step = g;
    var every: f32 = 5;
    if (step * f.zk < 6) {
        step = g * 5;
        every = 1;
        if (step * f.zk < 6) return;
    }
    const minor = color(grid_minor, ga);
    const major = color(grid_major, ga);
    const lw = @max(1, @round(f.k));
    const vw = (f.clip.x1 - f.clip.x0) / f.zk;
    const vh = (f.clip.y1 - f.clip.y0) / f.zk;
    var wx = @ceil(f.ox / step) * step;
    while (wx <= f.ox + vw) : (wx += step) {
        const is_major = every == 1 or @mod(@round(wx / g), 5) == 0;
        const px = @round(f.sx(wx));
        fillRect(f, px, f.clip.y0, lw, f.clip.y1 - f.clip.y0, if (is_major) major else minor);
    }
    var wy = @ceil(f.oy / step) * step;
    while (wy <= f.oy + vh) : (wy += step) {
        const is_major = every == 1 or @mod(@round(wy / g), 5) == 0;
        const py = @round(f.sy(wy));
        fillRect(f, f.clip.x0, py, f.clip.x1 - f.clip.x0, lw, if (is_major) major else minor);
    }
}

fn visible(f: *const Frame, it: *const Item) bool {
    const pad = it.style.width + 24;
    const b = it.bounds().grow(pad);
    return !(f.sx(b.x1) < f.clip.x0 or f.sx(b.x0) > f.clip.x1 or f.sy(b.y1) < f.clip.y0 or f.sy(b.y0) > f.clip.y1);
}

fn drawItem(f: *const Frame, it: *const Item) void {
    if (!visible(f, it)) return;
    const mul: f32 = (if (it.erasing) @as(f32, 0.25) else 1) * f.alpha * std.math.clamp(it.style.opacity, 0, 1);
    if (mul <= 0.001) return;
    const st = it.style;
    const stroke = color(st.stroke, mul);
    const fill = color(st.fill, mul);
    const bw = @max(st.width * f.zk, 0.75);
    const ang: f32 = if (it.canRotate()) it.rot else 0;
    switch (it.kind) {
        .rect, .diamond, .ellipse => {
            const b = it.box();
            const x0 = f.sx(b.x0);
            const y0 = f.sy(b.y0);
            const sw = b.w() * f.zk;
            const sh = b.h() * f.zk;
            const hw = sw / 2;
            const hh = sh / 2;
            const cx = x0 + hw;
            const cy = y0 + hh;
            const ctr = Vec{ cx, cy };
            switch (it.kind) {
                .rect => {
                    const radius = @min(it.cornerRadius() * f.zk, @min(hw, hh));
                    const solid = st.stroke_style == .solid;
                    if (ang == 0) {
                        if (solid) {
                            boxShape(f, x0, y0, sw, sh, radius, bw, fill, stroke);
                        } else if (st.fill != 0) boxShape(f, x0, y0, sw, sh, radius, 0, fill, .{});
                    } else if (hw > 0 and hh > 0) {
                        const bwc = if (solid) @min(bw, @min(hw, hh)) else 0;
                        turnedQuad(f, cx, cy, hw, hh, ang, 1.5, .{ hw, hh, bwc, gpu.mode_rect_rotated }, .{ radius, radius, radius, radius }, fill, if (solid) stroke else .{}, .{ 0, 0, 0, 0 });
                    }
                    if (!solid) {
                        var pen = Pen.init(f, st.stroke_style, bw, stroke);
                        pen.moveTo(turn(.{ x0, y0 }, ctr, ang));
                        pen.lineTo(turn(.{ x0 + sw, y0 }, ctr, ang));
                        pen.lineTo(turn(.{ x0 + sw, y0 + sh }, ctr, ang));
                        pen.lineTo(turn(.{ x0, y0 + sh }, ctr, ang));
                        pen.lineTo(turn(.{ x0, y0 }, ctr, ang));
                    }
                },
                .diamond => {
                    const pad = bw + 1.5;
                    if (st.fill != 0) turnedQuad(f, cx, cy, hw, hh, ang, pad, .{ hw, hh, 0, gpu.mode_rhombus }, .{ 0, 0, 0, 0 }, fill, .{}, .{ 0, 0, 0, 0 });
                    if (st.stroke_style == .solid) {
                        turnedQuad(f, cx, cy, hw, hh, ang, pad, .{ hw, hh, bw, gpu.mode_rhombus }, .{ 0, 0, 0, 0 }, stroke, .{}, .{ 0, 0, 0, 0 });
                    } else {
                        var pen = Pen.init(f, st.stroke_style, bw, stroke);
                        pen.moveTo(turn(.{ cx, y0 }, ctr, ang));
                        pen.lineTo(turn(.{ x0 + sw, cy }, ctr, ang));
                        pen.lineTo(turn(.{ cx, y0 + sh }, ctr, ang));
                        pen.lineTo(turn(.{ x0, cy }, ctr, ang));
                        pen.lineTo(turn(.{ cx, y0 }, ctr, ang));
                    }
                },
                else => {
                    const rx = hw;
                    const ry = hh;
                    const pad = bw + 1.5;
                    if (st.fill != 0 and rx > 0 and ry > 0) turnedQuad(f, cx, cy, rx, ry, ang, pad, .{ rx, ry, 0, gpu.mode_ellipse }, .{ 0, 0, 0, 0 }, fill, .{}, .{ 0, 0, rx, ry });
                    if (st.stroke_style == .solid) {
                        turnedQuad(f, cx, cy, rx, ry, ang, pad, .{ rx, ry, bw, gpu.mode_ellipse_ring }, .{ 0, 0, 0, 0 }, stroke, .{}, .{ 0, 0, 0, 0 });
                    } else {
                        var pen = Pen.init(f, st.stroke_style, bw, stroke);
                        const n: usize = 96;
                        pen.moveTo(turn(.{ cx + rx, cy }, ctr, ang));
                        var i: usize = 1;
                        while (i <= n) : (i += 1) {
                            const a = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)) * std.math.tau;
                            pen.lineTo(turn(.{ cx + rx * @cos(a), cy + ry * @sin(a) }, ctr, ang));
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
            if (ang == 0) {
                f.rr.drawImageClippedAlpha(f.sx(it.x), f.sy(it.y), it.w * f.zk, it.h * f.zk, &im.img, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1, mul);
            } else {
                f.rr.drawImageRotatedClipped(f.sx(it.x), f.sy(it.y), it.w * f.zk, it.h * f.zk, &im.img, ang, mul, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
            }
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
    const corner = f.sp(it.toWorld(.{ it.x, it.y + it.h }));
    const x0 = corner[0] + pad;
    const bottom = corner[1] - pad;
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

/// `extra` screen pixels of breathing room on top of the usual gap: the
/// outline starts wide and closes in on the shape as the selection appears.
fn outline(f: *const Frame, b: model.Box, col: gpu.Color, dashed: bool, extra: f32) void {
    const g = 4 / f.s.zoom + extra / f.zk;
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

/// `grow` scales the handle (it pops in with a little overshoot).
fn handle(f: *const Frame, p: Vec, round: bool, grow: f32, a: f32) void {
    const sz = 8 * f.k * grow;
    if (sz < 0.5) return;
    const c = f.sp(p);
    const settled = grow == 1;
    const x0 = if (settled) @round(c[0] - sz / 2) else c[0] - sz / 2;
    const y0 = if (settled) @round(c[1] - sz / 2) else c[1] - sz / 2;
    boxShape(f, x0, y0, sz, sz, if (round) sz / 2 else 2 * f.k * grow, @max(1, 1.5 * f.k), color(0xFFFFFFFF, a), color(accent, a));
}

/// The frame of one item, turned with it.
fn itemOutline(f: *const Frame, it: *const Item, col: gpu.Color, extra: f32) void {
    if (it.rot == 0 or !it.canRotate()) return outline(f, it.box(), col, false, extra);
    const b = it.box().grow(4 / f.s.zoom + extra / f.zk);
    var pen = Pen.init(f, .solid, @max(1, @round(f.k)), col);
    pen.moveTo(f.sp(it.toWorld(.{ b.x0, b.y0 })));
    pen.lineTo(f.sp(it.toWorld(.{ b.x1, b.y0 })));
    pen.lineTo(f.sp(it.toWorld(.{ b.x1, b.y1 })));
    pen.lineTo(f.sp(it.toWorld(.{ b.x0, b.y1 })));
    pen.lineTo(f.sp(it.toWorld(.{ b.x0, b.y0 })));
}

fn drawGuides(f: *const Frame) void {
    const s = f.s;
    const col = color(guide_col, 1);
    const lw = @max(1, @round(f.k));
    if (s.guide_x) |gx| fillRect(f, @round(f.sx(gx)), f.clip.y0, lw, f.clip.y1 - f.clip.y0, col);
    if (s.guide_y) |gy| fillRect(f, f.clip.x0, @round(f.sy(gy)), f.clip.x1 - f.clip.x0, lw, col);
}

fn drawHover(f: *const Frame) void {
    const s = f.s;
    if (s.tool != .select or s.drag != .none or s.edit_id != null) return;
    const p = s.toWorld(s.mouse[0], s.mouse[1]);
    const it = s.scene.topAt(p[0], p[1], 4 / s.zoom) orelse return;
    if (it.selected) return;
    if (it.kind == .line or it.kind == .arrow or it.kind == .draw) {
        const pts = it.points.items;
        if (pts.len == 0) return;
        var pen = Pen.init(f, .solid, @max(1.5, 1.5 * f.k), color(accent, 0.7));
        pen.moveTo(f.sp(it.point(0)));
        var i: usize = 1;
        while (i < pts.len) : (i += 1) pen.lineTo(f.sp(it.point(i)));
        return;
    }
    itemOutline(f, it, color(accent, 0.6), 0);
}

/// `f` is the plain frame; `gf` the one selected items glide in.
fn drawSelection(f: *const Frame, gf: *const Frame) void {
    const s = f.s;
    // One spring drives the whole entrance: outline fades in while closing
    // in from 9 px out, handles pop from a third of their size.
    const t = s.anim.sel.value();
    const tc = std.math.clamp(t, 0, 1);
    const a = tc * tc * (3 - 2 * tc);
    const extra = (1 - tc) * 9 * f.k;
    const grow = std.math.clamp(0.3 + 0.7 * t, 0, 1.4);
    const col = color(accent, a);
    drawHover(f);
    const n = s.scene.selectedCount();
    if (n > 0) {
        for (s.scene.items.items) |*it| {
            if (!it.selected) continue;
            if (it.kind == .line or it.kind == .arrow) {
                if (n > 1) outline(gf, it.bounds(), col, false, extra);
                continue;
            }
            itemOutline(gf, it, col, extra);
        }
        const busy = s.drag == .move or s.drag == .band or s.drag == .rotate;
        if (n == 1 and !busy and s.edit_id == null) {
            const it = s.scene.firstSelected().?;
            if (it.kind == .line or it.kind == .arrow) {
                var i: usize = 0;
                while (i < it.points.items.len) : (i += 1) handle(gf, it.point(i), true, grow, a);
            } else if (!(it.kind == .draw and it.points.items.len < 2)) {
                const b = it.box().grow(4 / s.zoom);
                if (it.canRotate()) {
                    const top = gf.sp(it.toWorld(.{ (b.x0 + b.x1) / 2, b.y0 }));
                    const knob = gf.sp(it.toWorld(input.knobPos(s, b)));
                    segment(gf, top, knob, @max(0.5, 0.5 * f.k), col);
                    handle(gf, it.toWorld(input.knobPos(s, b)), true, grow * 1.1, a);
                }
                for (model.all_handles) |hd| {
                    if (it.kind == .text and hd != .nw and hd != .ne and hd != .se and hd != .sw) continue;
                    handle(gf, it.toWorld(model.handlePos(b, hd)), false, grow, a);
                }
            }
        } else if (n > 1) {
            if (s.scene.selectionBox()) |b| outline(gf, b.grow(4 / s.zoom), col, true, extra);
        }
    }
    drawGuides(f);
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
