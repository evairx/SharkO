const w = @import("../../win32.zig");
const layout = @import("../../layout.zig");
const gpu = @import("../../renderer.zig");
const color = @import("../color.zig");
const element = @import("../element.zig");
const text_mod = @import("../text.zig");
const interact = @import("../interact.zig");
const text_nav = @import("text_nav.zig");
const lines_impl = @import("lines.zig");
const text_input = @import("../text_input.zig");
const countWrappedLines = lines_impl.countWrappedLines;
const roundf = text_nav.roundf;
const prevCharBoundary = text_nav.prevCharBoundary;
const lineHeightFor = InputState.lineHeightFor;
const safeLineHeight = InputState.safeLineHeight;
const water_ripple_duration_ns = text_input.water_ripple_duration_ns;
const default_scrollbar_color = text_input.default_scrollbar_color;
const scrollbar_width = text_input.scrollbar_width;
const scroll_eps = text_input.scroll_eps;
const InputState = text_input.InputState;

pub fn measure(self: *const InputState, ts: *text_mod.Typesetter, e: *const element.Element, known_w: layout.Opt, known_h: layout.Opt, avail_w: layout.Space, avail_h: layout.Space) layout.Size {
    const font_sz = if (e.used_size > 0) e.used_size else 16;
    const lh = lineHeightFor(ts, e);
    var mw = known_w.v;
    if (!known_w.ok) {
        const def_w: f32 = 220;
        mw = switch (avail_w.kind) {
            .min_content => 0,
            .definite => @min(avail_w.v, def_w),
            .max_content => def_w,
        };
    }
    var mh = known_h.v;
    if (!known_h.ok) {
        mh = switch (avail_h.kind) {
            .min_content => 0,
            else => blk: {
                if (!self.multiline) break :blk lh;
                const wrap_w = self.wrapWidth(mw);
                const lines = @max(@as(usize, self.min_rows), countWrappedLines(self, ts, self.buf.items, font_sz, wrap_w, true));
                break :blk @as(f32, @floatFromInt(lines)) * lh;
            },
        };
    }
    return .{ .w = mw, .h = mh };
}

pub fn draw(self: *InputState, rr: *gpu.Renderer, ts: *text_mod.Typesetter, e: *element.Element, s: f32, xf: interact.Xform) void {
    const box = e.node.getRect();
    const st = &e.node.style;
    const pad_l = st.padding.left + st.border.left;
    const pad_t = st.padding.top + st.border.top;
    const pad_r = st.padding.right + st.border.right;
    const pad_b = st.padding.bottom + st.border.bottom;
    const inner_w = box.w - pad_l - pad_r;
    const inner_h = box.h - pad_t - pad_b;
    if (inner_w <= 1 or inner_h <= 1) return;

    const font_sz = if (e.used_size > 0) e.used_size else 16;
    const lh = lineHeightFor(ts, e);
    const k = xf.k * s;
    const origin_x = box.x + pad_l;
    const origin_y = box.y + pad_t;
    const wrap_w = self.wrapWidth(inner_w);

    const is_empty = self.buf.items.len == 0;
    const display_str = if (is_empty) self.placeholder else self.buf.items;

    if (display_str.len > 0) {
        self.buildLines(ts, display_str, font_sz, wrap_w);
    } else {
        self.lines.clearRetainingCapacity();
        self.lines.append(self.a, .{ .start = 0, .end = 0, .width = 0 }) catch {};
    }

    const total_h = @as(f32, @floatFromInt(@max(@as(usize, 1), self.lines.items.len))) * lh;
    const raw_max_scroll = @max(0, total_h - inner_h);
    const max_scroll: f32 = if (raw_max_scroll <= scroll_eps) 0 else raw_max_scroll;
    if (self.scroll_y > max_scroll) self.scroll_y = max_scroll;
    if (self.scroll_y < 0) self.scroll_y = 0;

    const clip_x0 = (xf.k * origin_x + xf.tx) * s;
    const clip_y0 = (xf.k * origin_y + xf.ty) * s;
    const clip_text_x1 = (xf.k * (origin_x + wrap_w) + xf.tx) * s;
    const clip_y1 = (xf.k * (origin_y + inner_h) + xf.ty) * s;

    if (!is_empty and self.hasSelection()) {
        const s0 = self.selStart();
        const s1 = self.selEnd();
        const sel_col = (color.Rgba{
            .r = 59.0 / 255.0,
            .g = 130.0 / 255.0,
            .b = 246.0 / 255.0,
            .a = if (self.focused) 0.42 else 0.22,
        }).premul();
        for (self.lines.items, 0..) |ln, li| {
            const ly = @as(f32, @floatFromInt(li)) * lh - self.scroll_y;
            if (ly + lh <= 0) continue;
            if (ly >= inner_h) break;
            const is_hard_nl = ln.end < display_str.len and display_str[ln.end] == '\n';
            if (s1 <= ln.start) continue;
            if (s0 >= ln.end and !(ln.start == ln.end and is_hard_nl and s0 == ln.start and s1 > ln.end)) continue;
            const a0 = @max(s0, ln.start);
            const a1 = @min(s1, ln.end);
            const x0 = @min(self.textWidth(ts, display_str[ln.start..a0], font_sz), wrap_w);
            var x1 = @min(self.textWidth(ts, display_str[ln.start..a1], font_sz), wrap_w);
            if (a1 == ln.end and is_hard_nl and s1 > ln.end) x1 = @min(x1 + 5, wrap_w);
            if (x1 > x0) {
                const rx = @max(clip_x0, (xf.k * (origin_x + x0) + xf.tx) * s);
                const rx1 = @min(clip_text_x1, (xf.k * (origin_x + x1) + xf.tx) * s);
                const ry = @max(clip_y0, (xf.k * (origin_y + ly) + xf.ty) * s);
                const ry1 = @min(clip_y1, (xf.k * (origin_y + ly + lh) + xf.ty) * s);
                if (rx1 > rx and ry1 > ry) {
                    rr.rect(rx, ry, rx1 - rx, ry1 - ry, 2 * k, 0, sel_col, .{});
                }
            }
        }
    }

    if (self.underwater_effect and !is_empty) {
        const now_ns = w.clockNow();
        const pad_clip = 16.0 * k;
        const rx_min = clip_x0 - pad_clip;
        const ry_min = clip_y0 - pad_clip;
        const rx_max = clip_text_x1 + pad_clip;
        const ry_max = clip_y1 + pad_clip;
        const pulse_radius = @max(14.0, font_sz * 1.3) * k;
        for (&self.ripples) |*rp| {
            if (!rp.active) continue;
            const elapsed = now_ns - rp.spawn_ns;
            if (elapsed < 0) continue;
            if (elapsed >= water_ripple_duration_ns) {
                rp.active = false;
                continue;
            }
            const byte_pos = @min(rp.byte_idx, self.buf.items.len);
            const loc = self.caretToLine(byte_pos);
            if (loc.line >= self.lines.items.len) continue;
            const ly = @as(f32, @floatFromInt(loc.line)) * lh - self.scroll_y;
            if (ly + lh <= 0 or ly >= inner_h) continue;
            const ln = self.lines.items[loc.line];
            const end_b = @min(byte_pos, ln.end);
            const prev_b = if (end_b > ln.start) prevCharBoundary(self.buf.items, end_b) else ln.start;
            const x_prev = if (prev_b > ln.start) self.textWidth(ts, self.buf.items[ln.start..prev_b], font_sz) else 0;
            const x_end = if (end_b > ln.start) self.textWidth(ts, self.buf.items[ln.start..end_b], font_sz) else x_prev;
            const mid_x = @min((x_prev + x_end) * 0.5, wrap_w);
            const px = (xf.k * (origin_x + mid_x) + xf.tx) * s;
            const py = (xf.k * (origin_y + ly + lh * 0.5) + xf.ty) * s;
            const age_norm = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(water_ripple_duration_ns));
            rr.waterLetterPulse(px, py, pulse_radius, age_norm, rp.seed, rx_min, ry_min, rx_max, ry_max);
        }
    }

    if (display_str.len > 0) {
        var draw_col = e.used_color;
        if (is_empty) {
            if (e.placeholder_color) |pc| {
                draw_col = pc;
            } else {
                draw_col.a *= 0.45;
            }
        }
        const premul = draw_col.premul();
        for (self.lines.items, 0..) |ln, li| {
            const ly = @as(f32, @floatFromInt(li)) * lh - self.scroll_y;
            if (ly + lh <= 0) continue;
            if (ly >= inner_h) break;
            if (ln.end > ln.start) {
                const gx = (xf.k * origin_x + xf.tx) * s;
                const gy = (xf.k * (origin_y + ly) + xf.ty) * s;
                drawLine(self, rr, ts, display_str[ln.start..ln.end], font_sz, lh, gx, gy, k, premul, .{ clip_x0, clip_y0, clip_text_x1, clip_y1 }, is_empty);
            }
        }
    }

    if (self.focused) {
        const line_idx: usize = if (is_empty) 0 else self.caretToLine(self.caret).line;
        const ly = @as(f32, @floatFromInt(line_idx)) * lh - self.scroll_y;
        if (ly + lh > 0 and ly < inner_h) {
            var cx: f32 = 0;
            if (!is_empty and line_idx < self.lines.items.len) {
                const ln = self.lines.items[line_idx];
                const end = @min(self.caret, ln.end);
                if (end > ln.start) cx = self.textWidth(ts, self.buf.items[ln.start..end], font_sz);
            }
            const nat_lh = safeLineHeight(ts, font_sz);
            const half_lead = @max(0, (lh - nat_lh) * 0.5);
            const cy_top_log = origin_y + ly + half_lead + 1.0;
            const cy_bot_log = origin_y + ly + half_lead + @max(2.0, nat_lh - 2.0);
            const caret_x = roundf((xf.k * (origin_x + @min(cx, wrap_w)) + xf.tx) * s);
            const caret_y0 = roundf(@max(clip_y0, (xf.k * cy_top_log + xf.ty) * s));
            const caret_y1 = roundf(@min(clip_y1, (xf.k * cy_bot_log + xf.ty) * s));
            if (caret_y1 > caret_y0) {
                const caret_w = @max(1.5, 1.5 * k);
                rr.rect(caret_x, caret_y0, caret_w, caret_y1 - caret_y0, 0, 0, e.used_color.premul(), .{});
            }
        }
    }

    if (max_scroll > 0) {
        const thumb_h = @max(18.0, inner_h * (inner_h / total_h));
        const track_span = @max(1.0, inner_h - thumb_h);
        const thumb_y = origin_y + (self.scroll_y / max_scroll) * track_span;
        const thumb_x = origin_x + inner_w - scrollbar_width;
        const sb_col = (e.scrollbar_color orelse default_scrollbar_color).premul();
        const rx = (xf.k * thumb_x + xf.tx) * s;
        const ry = (xf.k * thumb_y + xf.ty) * s;
        rr.rect(rx, ry, scrollbar_width * k, thumb_h * k, (scrollbar_width * 0.5) * k, 0, sb_col, .{});
    }
}

/// One line of text, with the atoms drawn by the app between the runs of
/// letters (device px).
fn drawLine(self: *const InputState, rr: *gpu.Renderer, ts: *text_mod.Typesetter, str: []const u8, font_sz: f32, lh: f32, gx: f32, gy: f32, k: f32, col: gpu.Color, clip: [4]f32, placeholder: bool) void {
    const at = self.atoms orelse return ts.drawLineClipped(rr, str, font_sz, lh, gx, gy, k, col, clip[0], clip[1], clip[2], clip[3]);
    if (placeholder) return ts.drawLineClipped(rr, str, font_sz, lh, gx, gy, k, col, clip[0], clip[1], clip[2], clip[3]);
    var x = gx;
    var run: usize = 0;
    var i: usize = 0;
    while (i < str.len) {
        const next = text_nav.nextCharBoundary(str, i);
        const cp = text_nav.decodeCodepoint(str, i, next);
        if (text_input.atomIndex(cp)) |idx| {
            if (i > run) {
                ts.drawLineClipped(rr, str[run..i], font_sz, lh, x, gy, k, col, clip[0], clip[1], clip[2], clip[3]);
                x += ts.width(str[run..i], font_sz * k);
            }
            const aw = at.width(at.ctx, ts, idx, font_sz) * k;
            if (x < clip[2] and x + aw > clip[0]) at.paint(at.ctx, rr, ts, idx, x, gy, aw, lh * k, font_sz, k, clip);
            x += aw;
            run = next;
        }
        i = next;
    }
    if (run < str.len) ts.drawLineClipped(rr, str[run..], font_sz, lh, x, gy, k, col, clip[0], clip[1], clip[2], clip[3]);
}
