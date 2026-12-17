const std = @import("std");
const element = @import("../element.zig");
const text_mod = @import("../text.zig");
const text_nav = @import("text_nav.zig");
const text_input = @import("../text_input.zig");
const wordRangeAt = text_nav.wordRangeAt;
const lineHeightFor = InputState.lineHeightFor;
const scroll_eps = text_input.scroll_eps;
const InputState = text_input.InputState;

pub fn safeLineHeight(ts: *text_mod.Typesetter, font_sz: f32) f32 {
    const lh = ts.lineHeight(font_sz);
    return if (lh > 0) lh else font_sz * 1.25;
}

pub const PointHit = struct { offset: usize, eol: bool };

pub fn pointToOffset(self: *InputState, x_log: f32, y_log: f32, ts: *text_mod.Typesetter, e: *const element.Element) PointHit {
    const m = self.currentInnerMetrics(e);
    const font_sz = if (e.used_size > 0) e.used_size else 16;
    const lh = lineHeightFor(ts, e);
    self.buildLines(ts, self.buf.items, font_sz, m.wrap_w);
    if (self.lines.items.len == 0 or self.buf.items.len == 0) return .{ .offset = 0, .eol = false };

    const rel_y = (y_log - m.origin_y) + self.scroll_y;
    const rel_x = x_log - m.origin_x;
    var line_idx: usize = 0;
    if (rel_y > 0 and lh > 0) {
        const raw_i: usize = @intFromFloat(@floor(rel_y / lh));
        line_idx = @min(raw_i, self.lines.items.len - 1);
    }
    const ln = self.lines.items[line_idx];
    const off = self.offsetFromX(ts, self.buf.items, ln, font_sz, rel_x);
    const eol = off == ln.end and off < self.buf.items.len and self.buf.items[off] != '\n';
    return .{ .offset = off, .eol = eol };
}

pub fn handlePointerDown(self: *InputState, x_log: f32, y_log: f32, shift: bool, click_count: u8, ts: *text_mod.Typesetter, e: *element.Element) bool {
    const m = self.currentInnerMetrics(e);
    const font_sz = if (e.used_size > 0) e.used_size else 16;
    const lh = lineHeightFor(ts, e);
    self.buildLines(ts, self.buf.items, font_sz, m.wrap_w);

    const total_h = @as(f32, @floatFromInt(@max(@as(usize, 1), self.lines.items.len))) * lh;
    const max_scroll = @max(0, total_h - m.inner_h);

    if (max_scroll > scroll_eps and x_log >= m.origin_x + m.inner_w - 8.0) {
        const thumb_h = @max(18.0, m.inner_h * (m.inner_h / total_h));
        const track_span = @max(1.0, m.inner_h - thumb_h);
        const thumb_y = m.origin_y + (self.scroll_y / max_scroll) * track_span;
        self.scrollbar_dragging = true;
        if (y_log >= thumb_y and y_log <= thumb_y + thumb_h) {
            self.scrollbar_drag_offset = y_log - thumb_y;
            return false;
        }
        const t = std.math.clamp((y_log - m.origin_y - thumb_h * 0.5) / track_span, 0, 1);
        self.scroll_y = t * max_scroll;
        self.scrollbar_drag_offset = thumb_h * 0.5;
        return true;
    }

    self.scrollbar_dragging = false;
    const hit = self.pointToOffset(x_log, y_log, ts, e);
    const old_caret = self.caret;
    const old_anchor = self.anchor;
    const old_eol = self.caret_eol;

    if (click_count >= 3) {
        self.anchor = 0;
        self.caret = self.buf.items.len;
        self.caret_eol = false;
    } else if (click_count == 2 and self.buf.items.len > 0) {
        const wr = wordRangeAt(self.buf.items, hit.offset);
        self.anchor = wr.start;
        self.caret = wr.end;
        self.caret_eol = false;
    } else if (shift) {
        self.caret = hit.offset;
        self.caret_eol = hit.eol;
    } else {
        self.anchor = hit.offset;
        self.caret = hit.offset;
        self.caret_eol = hit.eol;
    }
    self.ensureCaretVisible(ts, e);
    return self.caret != old_caret or self.anchor != old_anchor or self.caret_eol != old_eol;
}

pub fn handlePointerDrag(self: *InputState, x_log: f32, y_log: f32, ts: *text_mod.Typesetter, e: *element.Element) bool {
    const m = self.currentInnerMetrics(e);
    const font_sz = if (e.used_size > 0) e.used_size else 16;
    const lh = lineHeightFor(ts, e);
    self.buildLines(ts, self.buf.items, font_sz, m.wrap_w);

    const total_h = @as(f32, @floatFromInt(@max(@as(usize, 1), self.lines.items.len))) * lh;
    const max_scroll = @max(0, total_h - m.inner_h);

    if (self.scrollbar_dragging) {
        if (max_scroll <= scroll_eps) return false;
        const thumb_h = @max(18.0, m.inner_h * (m.inner_h / total_h));
        const track_span = @max(1.0, m.inner_h - thumb_h);
        const t = std.math.clamp((y_log - self.scrollbar_drag_offset - m.origin_y) / track_span, 0, 1);
        const next = t * max_scroll;
        if (next == self.scroll_y) return false;
        self.scroll_y = next;
        return true;
    }

    const prev_scroll = self.scroll_y;
    if (max_scroll > scroll_eps) {
        if (y_log < m.origin_y) {
            self.scroll_y = @max(0, self.scroll_y - lh * 0.5);
        } else if (y_log > m.origin_y + m.inner_h) {
            self.scroll_y = @min(max_scroll, self.scroll_y + lh * 0.5);
        }
    }

    const hit = self.pointToOffset(x_log, y_log, ts, e);
    if (hit.offset != self.caret or hit.eol != self.caret_eol or self.scroll_y != prev_scroll) {
        self.caret = hit.offset;
        self.caret_eol = hit.eol;
        return true;
    }
    return false;
}

pub fn handlePointerUp(self: *InputState) void {
    self.scrollbar_dragging = false;
}

pub fn handleWheel(self: *InputState, delta_notches: f32, ts: *text_mod.Typesetter, e: *element.Element) bool {
    if (delta_notches == 0) return false;
    const m = self.currentInnerMetrics(e);
    const font_sz = if (e.used_size > 0) e.used_size else 16;
    const lh = lineHeightFor(ts, e);
    self.buildLines(ts, self.buf.items, font_sz, m.wrap_w);

    const total_h = @as(f32, @floatFromInt(@max(@as(usize, 1), self.lines.items.len))) * lh;
    const max_scroll = @max(0, total_h - m.inner_h);
    if (max_scroll <= scroll_eps) return false;

    const next = std.math.clamp(self.scroll_y - delta_notches * lh * 1.5, 0, max_scroll);
    if (next == self.scroll_y) return false;
    self.scroll_y = next;
    return true;
}

pub fn handleClick(self: *InputState, x_log: f32, y_log: f32, ts: *text_mod.Typesetter, e: *element.Element) bool {
    return self.handlePointerDown(x_log, y_log, false, 1, ts, e);
}
