//! Native UTF-8 text input / textarea widget (`ui.inputText`).
//!
//! Supports full Unicode typing (via Win32 WM_CHAR), multiline (`<textarea>`)
//! and single-line (`<input>`) modes, Enter=submit / Shift+Enter=newline,
//! automatic content-driven height growth up to `max-h-*`, vertical scrolling
//! with thin scrollbar thumb + wheel + caret auto-scroll, mouse drag / double /
//! triple / Shift+click selection, word navigation, and Windows clipboard.
const std = @import("std");
const w = @import("../win32.zig");
const win_mod = @import("../window.zig");
const layout = @import("../layout.zig");
const gpu = @import("../renderer.zig");
const color = @import("color.zig");
const element = @import("element.zig");
const text_mod = @import("text.zig");
const interact = @import("interact.zig");

pub const TextCallback = *const fn ([]const u8, ?*anyopaque) void;

pub const LineSpan = struct {
    start: usize,
    end: usize,
    width: f32,
};

const max_water_ripples = 16;
const water_ripple_duration_ns: i64 = 750 * std.time.ns_per_ms;

const LetterRipple = struct {
    byte_idx: usize = 0,
    spawn_ns: i64 = 0,
    seed: f32 = 0,
    active: bool = false,
};

const default_scrollbar_color = color.Rgba{ .r = 58.0 / 255.0, .g = 58.0 / 255.0, .b = 58.0 / 255.0, .a = 1.0 };
const scrollbar_gutter: f32 = 6.0;
const scrollbar_width: f32 = 4.0;
// Tolerance absorbing sub-pixel layout rounding (e.g. 53.04 vs 53.0) so non-overflowing
// text never acquires a tiny scroll_y or flips glyph baseline rounding by 1px.
const scroll_eps: f32 = 0.75;

pub const InputState = struct {
    a: std.mem.Allocator,
    buf: std.ArrayListUnmanaged(u8) = .{},
    caret: usize = 0,
    anchor: usize = 0,
    caret_eol: bool = false,
    placeholder: []const u8 = "",
    multiline: bool = true,
    min_rows: u16 = 1,
    submit_on_enter: bool = true,
    focused: bool = false,
    underwater_effect: bool = false,
    ripples: [max_water_ripples]LetterRipple = [_]LetterRipple{.{}} ** max_water_ripples,
    ripple_head: usize = 0,
    ripple_seq: u32 = 0,
    last_ripple_ns: i64 = 0,

    scroll_y: f32 = 0,
    scrollbar_dragging: bool = false,
    scrollbar_drag_offset: f32 = 0,

    on_change: ?TextCallback = null,
    change_ctx: ?*anyopaque = null,
    on_submit: ?TextCallback = null,
    submit_ctx: ?*anyopaque = null,

    // Reused wrapped-line buffer (zero allocations on hot draw frames).
    lines: std.ArrayListUnmanaged(LineSpan) = .{},

    pub fn create(a: std.mem.Allocator) !*InputState {
        const st = try a.create(InputState);
        st.* = .{ .a = a };
        return st;
    }

    pub fn deinit(self: *InputState) void {
        self.buf.deinit(self.a);
        self.lines.deinit(self.a);
    }

    pub fn getValue(self: *const InputState) []const u8 {
        return self.buf.items;
    }

    pub fn setValue(self: *InputState, s: []const u8) void {
        self.buf.clearRetainingCapacity();
        self.buf.appendSlice(self.a, s) catch {};
        self.caret = self.buf.items.len;
        self.anchor = self.caret;
        self.caret_eol = false;
        self.scroll_y = 0;
        for (&self.ripples) |*rp| rp.active = false;
    }

    pub fn hasSelection(self: *const InputState) bool {
        return self.caret != self.anchor;
    }

    pub fn selStart(self: *const InputState) usize {
        return @min(self.caret, self.anchor);
    }

    pub fn selEnd(self: *const InputState) usize {
        return @max(self.caret, self.anchor);
    }

    fn deleteSelection(self: *InputState) bool {
        if (!self.hasSelection()) return false;
        const s0 = self.selStart();
        const s1 = self.selEnd();
        const tail = self.buf.items.len - s1;
        if (tail > 0) {
            std.mem.copyForwards(u8, self.buf.items[s0 .. s0 + tail], self.buf.items[s1..]);
        }
        self.buf.shrinkRetainingCapacity(self.buf.items.len - (s1 - s0));
        self.caret = s0;
        self.anchor = s0;
        self.caret_eol = false;
        return true;
    }

    fn insertSlice(self: *InputState, bytes: []const u8) bool {
        if (bytes.len == 0) return false;
        _ = self.deleteSelection();
        const old_len = self.buf.items.len;
        self.buf.resize(self.a, old_len + bytes.len) catch return false;
        const tail = old_len - self.caret;
        if (tail > 0) {
            std.mem.copyBackwards(u8, self.buf.items[self.caret + bytes.len .. old_len + bytes.len], self.buf.items[self.caret..old_len]);
        }
        @memcpy(self.buf.items[self.caret .. self.caret + bytes.len], bytes);
        self.caret += bytes.len;
        self.anchor = self.caret;
        self.caret_eol = false;
        if (self.underwater_effect) {
            const start_idx = self.caret - bytes.len;
            const now_ns = w.clockNow();
            // Spawn 1 ripple for a single typed char (rate-limited slightly so fast
            // bursts stay crisp instead of stacking into a hazy cloud), or up to 3
            // staggered ripples for a multi-char paste.
            var char_count: usize = 0;
            var p: usize = start_idx;
            while (p < self.caret) {
                p = nextCharBoundary(self.buf.items, p);
                char_count += 1;
            }
            const min_gap_ns: i64 = 75 * std.time.ns_per_ms;
            if (char_count > 1 or now_ns - self.last_ripple_ns >= min_gap_ns) {
                self.last_ripple_ns = now_ns;
                const spawn_n: usize = @min(@max(char_count, 1), 3);
                for (0..spawn_n) |si| {
                    const frac = (@as(f32, @floatFromInt(si)) + 0.5) / @as(f32, @floatFromInt(spawn_n));
                    var target_byte = start_idx + @as(usize, @intFromFloat(@round(frac * @as(f32, @floatFromInt(bytes.len)))));
                    if (target_byte > self.caret) target_byte = self.caret;
                    while (target_byte < self.caret and (self.buf.items[target_byte] & 0xC0) == 0x80) : (target_byte += 1) {}
                    self.spawnRipple(target_byte, now_ns + @as(i64, @intCast(si)) * 55 * std.time.ns_per_ms);
                }
            }
        }
        return true;
    }

    fn spawnRipple(self: *InputState, byte_idx: usize, spawn_ns: i64) void {
        self.ripple_seq +%= 1;
        const seed = @as(f32, @floatFromInt(self.ripple_seq % 997)) * 0.1371;
        self.ripples[self.ripple_head] = .{
            .byte_idx = byte_idx,
            .spawn_ns = spawn_ns,
            .seed = seed,
            .active = true,
        };
        self.ripple_head = (self.ripple_head + 1) % max_water_ripples;
    }

    fn notifyChange(self: *InputState) void {
        if (self.on_change) |cb| cb(self.buf.items, self.change_ctx);
    }

    fn wrapWidth(self: *const InputState, inner_w: f32) f32 {
        return if (self.multiline) @max(1, inner_w - scrollbar_gutter) else @max(1, inner_w);
    }

    pub fn lineHeightFor(ts: *text_mod.Typesetter, e: *const element.Element) f32 {
        const font_sz = if (e.used_size > 0) e.used_size else 16;
        return switch (e.line_height.kind) {
            .normal => safeLineHeight(ts, font_sz),
            .mult => @max(1, font_sz * e.line_height.v),
            .px => @max(1, e.line_height.v),
        };
    }

    fn currentInnerMetrics(self: *const InputState, e: *const element.Element) struct {
        origin_x: f32,
        origin_y: f32,
        inner_w: f32,
        inner_h: f32,
        wrap_w: f32,
    } {
        const box = e.node.getRect();
        const st = &e.node.style;
        const pad_l = st.padding.left + st.border.left;
        const pad_t = st.padding.top + st.border.top;
        const inner_w = @max(1, box.w - pad_l - st.padding.right - st.border.right);
        const inner_h = @max(1, box.h - pad_t - st.padding.bottom - st.border.bottom);
        return .{
            .origin_x = box.x + pad_l,
            .origin_y = box.y + pad_t,
            .inner_w = inner_w,
            .inner_h = inner_h,
            .wrap_w = self.wrapWidth(inner_w),
        };
    }

    fn autoGrowHeight(self: *const InputState, ts: *text_mod.Typesetter, e: *const element.Element, wrap_w: f32) f32 {
        const font_sz = if (e.used_size > 0) e.used_size else 16;
        const lh = lineHeightFor(ts, e);
        const lines = @max(@as(usize, self.min_rows), countWrappedLines(ts, self.buf.items, font_sz, wrap_w, true));
        const st = &e.node.style;
        var h = @as(f32, @floatFromInt(lines)) * lh + st.padding.sum(1) + st.border.sum(1);
        if (st.min_height.unit == .px) h = @max(h, st.min_height.v);
        if (st.max_height.unit == .px) h = @min(h, st.max_height.v);
        return h;
    }

    /// Ensures the caret row is inside the visible scroll window `[scroll_y, scroll_y + inner_h]`.
    pub fn ensureCaretVisible(self: *InputState, ts: *text_mod.Typesetter, e: *const element.Element) void {
        const m = self.currentInnerMetrics(e);
        const font_sz = if (e.used_size > 0) e.used_size else 16;
        const lh = lineHeightFor(ts, e);
        self.buildLines(ts, self.buf.items, font_sz, m.wrap_w);

        const total_h = @as(f32, @floatFromInt(@max(@as(usize, 1), self.lines.items.len))) * lh;
        const max_scroll = @max(0, total_h - m.inner_h);
        if (max_scroll <= scroll_eps) {
            self.scroll_y = 0;
            return;
        }
        const line_idx: usize = if (self.buf.items.len == 0) 0 else self.caretToLine(self.caret).line;
        const caret_top = @as(f32, @floatFromInt(line_idx)) * lh;
        const caret_bot = caret_top + lh;
        if (caret_top < self.scroll_y) {
            self.scroll_y = caret_top;
        } else if (caret_bot > self.scroll_y + m.inner_h) {
            self.scroll_y = caret_bot - m.inner_h;
        }
        self.scroll_y = std.math.clamp(self.scroll_y, 0, max_scroll);
    }

    /// Processes a keyboard or text input event while focused.
    /// Returns change flags (`paint`, and `layout` if auto-growing height changed).
    pub fn handleEvent(self: *InputState, ev: win_mod.InputEvent, ts: *text_mod.Typesetter, e: *element.Element) element.Change {
        if (!self.focused) return .{};

        const auto_grow = self.multiline and e.node.style.height.unit == .auto;
        const font_sz = if (e.used_size > 0) e.used_size else 16;
        const m = self.currentInnerMetrics(e);
        const old_h: f32 = if (auto_grow) self.autoGrowHeight(ts, e, m.wrap_w) else 0;

        var edited = false;
        var visual = false;

        switch (ev) {
            .blur => {
                self.focused = false;
                self.scrollbar_dragging = false;
                return .{ .paint = true };
            },
            .char => |cp| {
                // Control characters (Ctrl+A/C/V/X, Enter, Backspace, Tab) are handled via .key.
                if (cp < 0x20 or cp == 0x7F) return .{};
                var utf8_buf: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(cp, &utf8_buf) catch return .{};
                if (self.insertSlice(utf8_buf[0..n])) {
                    self.notifyChange();
                    edited = true;
                    visual = true;
                }
            },
            .key => |ke| {
                if (ke.ctrl) {
                    switch (ke.vk) {
                        'A' => {
                            self.anchor = 0;
                            self.caret = self.buf.items.len;
                            self.caret_eol = false;
                            visual = true;
                        },
                        'C' => {
                            if (self.hasSelection()) {
                                _ = w.setClipboardUtf8(self.a, self.buf.items[self.selStart()..self.selEnd()]);
                            }
                            return .{};
                        },
                        'X' => {
                            if (self.hasSelection()) {
                                _ = w.setClipboardUtf8(self.a, self.buf.items[self.selStart()..self.selEnd()]);
                                if (self.deleteSelection()) {
                                    self.notifyChange();
                                    edited = true;
                                    visual = true;
                                }
                            }
                        },
                        'V' => {
                            const clip = w.getClipboardUtf8(self.a) orelse return .{};
                            defer self.a.free(clip);
                            var filtered = std.ArrayListUnmanaged(u8){};
                            defer filtered.deinit(self.a);
                            for (clip) |c| {
                                if (c == '\r') continue;
                                if (c == '\n' and !self.multiline) {
                                    filtered.append(self.a, ' ') catch {};
                                } else if (c >= 0x20 or c == '\n' or c == '\t') {
                                    filtered.append(self.a, c) catch {};
                                }
                            }
                            if (self.insertSlice(filtered.items)) {
                                self.notifyChange();
                                edited = true;
                                visual = true;
                            }
                        },
                        w.VK_LEFT => {
                            const nc = prevWordBoundary(self.buf.items, self.caret);
                            if (nc != self.caret or self.caret_eol or (!ke.shift and self.hasSelection())) {
                                self.caret = nc;
                                self.caret_eol = false;
                                if (!ke.shift) self.anchor = self.caret;
                                visual = true;
                            }
                        },
                        w.VK_RIGHT => {
                            const nc = nextWordBoundary(self.buf.items, self.caret);
                            if (nc != self.caret or self.caret_eol or (!ke.shift and self.hasSelection())) {
                                self.caret = nc;
                                self.caret_eol = false;
                                if (!ke.shift) self.anchor = self.caret;
                                visual = true;
                            }
                        },
                        w.VK_BACK => {
                            if (self.deleteSelection()) {
                                self.notifyChange();
                                edited = true;
                                visual = true;
                            } else if (self.caret > 0) {
                                const prev = prevWordBoundary(self.buf.items, self.caret);
                                const del_len = self.caret - prev;
                                const tail = self.buf.items.len - self.caret;
                                if (tail > 0) {
                                    std.mem.copyForwards(u8, self.buf.items[prev .. prev + tail], self.buf.items[self.caret..]);
                                }
                                self.buf.shrinkRetainingCapacity(self.buf.items.len - del_len);
                                self.caret = prev;
                                self.anchor = prev;
                                self.caret_eol = false;
                                self.notifyChange();
                                edited = true;
                                visual = true;
                            }
                        },
                        w.VK_RETURN => {
                            if (self.on_submit) |cb| {
                                const before_len = self.buf.items.len;
                                cb(self.buf.items, self.submit_ctx);
                                if (self.buf.items.len != before_len) {
                                    edited = true;
                                    visual = true;
                                }
                            }
                        },
                        else => return .{},
                    }
                } else switch (ke.vk) {
                    w.VK_BACK => {
                        if (self.deleteSelection()) {
                            self.notifyChange();
                            edited = true;
                            visual = true;
                        } else if (self.caret > 0) {
                            const prev = prevCharBoundary(self.buf.items, self.caret);
                            const del_len = self.caret - prev;
                            const tail = self.buf.items.len - self.caret;
                            if (tail > 0) {
                                std.mem.copyForwards(u8, self.buf.items[prev .. prev + tail], self.buf.items[self.caret..]);
                            }
                            self.buf.shrinkRetainingCapacity(self.buf.items.len - del_len);
                            self.caret = prev;
                            self.anchor = prev;
                            self.caret_eol = false;
                            self.notifyChange();
                            edited = true;
                            visual = true;
                        }
                    },
                    w.VK_DELETE => {
                        if (self.deleteSelection()) {
                            self.notifyChange();
                            edited = true;
                            visual = true;
                        } else if (self.caret < self.buf.items.len) {
                            const next = nextCharBoundary(self.buf.items, self.caret);
                            const del_len = next - self.caret;
                            const tail = self.buf.items.len - next;
                            if (tail > 0) {
                                std.mem.copyForwards(u8, self.buf.items[self.caret .. self.caret + tail], self.buf.items[next..]);
                            }
                            self.buf.shrinkRetainingCapacity(self.buf.items.len - del_len);
                            self.caret_eol = false;
                            self.notifyChange();
                            edited = true;
                            visual = true;
                        }
                    },
                    w.VK_RETURN => {
                        const want_newline = self.multiline and (!self.submit_on_enter or ke.shift);
                        if (want_newline) {
                            if (self.insertSlice("\n")) {
                                self.notifyChange();
                                edited = true;
                                visual = true;
                            }
                        } else if (self.on_submit) |cb| {
                            const before_len = self.buf.items.len;
                            cb(self.buf.items, self.submit_ctx);
                            if (self.buf.items.len != before_len) {
                                edited = true;
                                visual = true;
                            }
                        }
                    },
                    w.VK_LEFT => {
                        if (!ke.shift and self.hasSelection()) {
                            self.caret = self.selStart();
                            self.anchor = self.caret;
                            self.caret_eol = false;
                            visual = true;
                        } else {
                            const nc = prevCharBoundary(self.buf.items, self.caret);
                            if (nc != self.caret or self.caret_eol or (!ke.shift and self.hasSelection())) {
                                self.caret = nc;
                                self.caret_eol = false;
                                if (!ke.shift) self.anchor = self.caret;
                                visual = true;
                            }
                        }
                    },
                    w.VK_RIGHT => {
                        if (!ke.shift and self.hasSelection()) {
                            self.caret = self.selEnd();
                            self.anchor = self.caret;
                            self.caret_eol = false;
                            visual = true;
                        } else {
                            const nc = nextCharBoundary(self.buf.items, self.caret);
                            if (nc != self.caret or self.caret_eol or (!ke.shift and self.hasSelection())) {
                                self.caret = nc;
                                self.caret_eol = false;
                                if (!ke.shift) self.anchor = self.caret;
                                visual = true;
                            }
                        }
                    },
                    w.VK_HOME => {
                        self.buildLines(ts, self.buf.items, font_sz, m.wrap_w);
                        const loc = self.caretToLine(self.caret);
                        const nc = if (loc.line < self.lines.items.len) self.lines.items[loc.line].start else 0;
                        if (nc != self.caret or self.caret_eol or (!ke.shift and self.hasSelection())) {
                            self.caret = nc;
                            self.caret_eol = false;
                            if (!ke.shift) self.anchor = self.caret;
                            visual = true;
                        }
                    },
                    w.VK_END => {
                        self.buildLines(ts, self.buf.items, font_sz, m.wrap_w);
                        const loc = self.caretToLine(self.caret);
                        const nc = if (loc.line < self.lines.items.len) self.lines.items[loc.line].end else self.buf.items.len;
                        const soft_eol = nc < self.buf.items.len and self.buf.items[nc] != '\n';
                        if (nc != self.caret or self.caret_eol != soft_eol or (!ke.shift and self.hasSelection())) {
                            self.caret = nc;
                            self.caret_eol = soft_eol;
                            if (!ke.shift) self.anchor = self.caret;
                            visual = true;
                        }
                    },
                    w.VK_UP, w.VK_DOWN => {
                        visual = self.moveVertical(ke.vk == w.VK_DOWN, ke.shift, ts, e);
                    },
                    w.VK_ESCAPE => {
                        self.focused = false;
                        self.scrollbar_dragging = false;
                        return .{ .paint = true };
                    },
                    else => return .{},
                }
            },
        }

        if (!visual) return .{};

        var ch = element.Change{ .paint = true };
        if (edited and auto_grow) {
            const new_h = self.autoGrowHeight(ts, e, m.wrap_w);
            if (new_h != old_h) {
                ch.layout = true;
                e.markLayoutDirty();
            }
        }
        // When layout will grow/shrink this element on the same frame, run.zig calls
        // ensureCaretVisible immediately after relayout with the true post-layout height.
        if (!ch.layout) {
            self.ensureCaretVisible(ts, e);
        }
        return ch;
    }

    fn moveVertical(self: *InputState, down: bool, shift: bool, ts: *text_mod.Typesetter, e: *element.Element) bool {
        const m = self.currentInnerMetrics(e);
        const font_sz = if (e.used_size > 0) e.used_size else 16;
        self.buildLines(ts, self.buf.items, font_sz, m.wrap_w);
        if (self.lines.items.len <= 1) return false;

        const loc = self.caretToLine(self.caret);
        if (!down and loc.line == 0) return false;
        if (down and loc.line + 1 >= self.lines.items.len) return false;

        const cur_span = self.lines.items[loc.line];
        const x_off = ts.width(self.buf.items[cur_span.start..@min(self.caret, cur_span.end)], font_sz);
        const target_line = if (down) loc.line + 1 else loc.line - 1;
        const target_span = self.lines.items[target_line];
        const new_caret = self.offsetFromX(ts, self.buf.items, target_span, font_sz, x_off);
        const new_eol = new_caret == target_span.end and new_caret < self.buf.items.len and self.buf.items[new_caret] != '\n';
        if (new_caret == self.caret and new_eol == self.caret_eol and (shift or !self.hasSelection())) return false;
        self.caret = new_caret;
        self.caret_eol = new_eol;
        if (!shift) self.anchor = self.caret;
        return true;
    }

    fn safeLineHeight(ts: *text_mod.Typesetter, font_sz: f32) f32 {
        const lh = ts.lineHeight(font_sz);
        return if (lh > 0) lh else font_sz * 1.25;
    }

    const PointHit = struct { offset: usize, eol: bool };

    fn pointToOffset(self: *InputState, x_log: f32, y_log: f32, ts: *text_mod.Typesetter, e: *const element.Element) PointHit {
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

    /// Handles pointer press inside `e` (caret placement, Shift+click, double-click word, triple-click all, scrollbar).
    pub fn handlePointerDown(self: *InputState, x_log: f32, y_log: f32, shift: bool, click_count: u8, ts: *text_mod.Typesetter, e: *element.Element) bool {
        const m = self.currentInnerMetrics(e);
        const font_sz = if (e.used_size > 0) e.used_size else 16;
        const lh = lineHeightFor(ts, e);
        self.buildLines(ts, self.buf.items, font_sz, m.wrap_w);

        const total_h = @as(f32, @floatFromInt(@max(@as(usize, 1), self.lines.items.len))) * lh;
        const max_scroll = @max(0, total_h - m.inner_h);

        // Hit-test vertical scrollbar thumb/track when scrollable.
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

    /// Handles pointer drag while left mouse button is held from an initial click in `e`.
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

    /// Scrolls vertically on mouse wheel (`delta_notches > 0` scrolls up, `< 0` scrolls down).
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

    /// Backward-compatible single-click helper used by tests.
    pub fn handleClick(self: *InputState, x_log: f32, y_log: f32, ts: *text_mod.Typesetter, e: *element.Element) bool {
        return self.handlePointerDown(x_log, y_log, false, 1, ts, e);
    }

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
                    const lines = @max(@as(usize, self.min_rows), countWrappedLines(ts, self.buf.items, font_sz, wrap_w, true));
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

        // Device-pixel clipping bounds for scrolled text, selection, and caret.
        const clip_x0 = (xf.k * origin_x + xf.tx) * s;
        const clip_y0 = (xf.k * origin_y + xf.ty) * s;
        const clip_text_x1 = (xf.k * (origin_x + wrap_w) + xf.tx) * s;
        const clip_y1 = (xf.k * (origin_y + inner_h) + xf.ty) * s;

        // Draw selection highlight rectangles (even if focus briefly updates during drag).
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
                const x0 = @min(ts.width(display_str[ln.start..a0], font_sz), wrap_w);
                var x1 = @min(ts.width(display_str[ln.start..a1], font_sz), wrap_w);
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

        // A water ripple behind each newly typed letter.
        if (self.underwater_effect and !is_empty) {
            const now_ns = w.clockNow();
            const pad_clip = 16.0 * k;
            const rx_min = clip_x0 - pad_clip;
            const ry_min = clip_y0 - pad_clip;
            const rx_max = clip_text_x1 + pad_clip;
            const ry_max = clip_y1 + pad_clip;
            // The ring runs along the line and stays inside it and the padding around the text.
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
                const x_prev = if (prev_b > ln.start) ts.width(self.buf.items[ln.start..prev_b], font_sz) else 0;
                const x_end = if (end_b > ln.start) ts.width(self.buf.items[ln.start..end_b], font_sz) else x_prev;
                const mid_x = @min((x_prev + x_end) * 0.5, wrap_w);
                const px = (xf.k * (origin_x + mid_x) + xf.tx) * s;
                const py = (xf.k * (origin_y + ly + lh * 0.5) + xf.ty) * s;
                const age_norm = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(water_ripple_duration_ns));
                rr.waterLetterPulse(px, py, pulse_radius, age_norm, rp.seed, rx_min, ry_min, rx_max, ry_max);
            }
        }

        // Draw visible text lines (or placeholder) with CSS half-leading and exact pixel clipping.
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
                    ts.drawLineClipped(rr, display_str[ln.start..ln.end], font_sz, lh, gx, gy, k, premul, clip_x0, clip_y0, clip_text_x1, clip_y1);
                }
            }
        }

        // Draw caret bar when focused, pixel-aligned inside the line height.
        if (self.focused) {
            const line_idx: usize = if (is_empty) 0 else self.caretToLine(self.caret).line;
            const ly = @as(f32, @floatFromInt(line_idx)) * lh - self.scroll_y;
            if (ly + lh > 0 and ly < inner_h) {
                var cx: f32 = 0;
                if (!is_empty and line_idx < self.lines.items.len) {
                    const ln = self.lines.items[line_idx];
                    const end = @min(self.caret, ln.end);
                    if (end > ln.start) cx = ts.width(self.buf.items[ln.start..end], font_sz);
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

        // Draw thin vertical scrollbar thumb when content overflows `inner_h`.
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

    /// O(N) CSS `pre-wrap` + `overflow-wrap: break-word` line wrapper.
    /// Trailing spaces hang at the end of a line instead of yanking the preceding
    /// word down or opening a blank line when pressing Space near the right margin.
    fn buildLines(self: *InputState, ts: *text_mod.Typesetter, s: []const u8, font_sz: f32, max_w: f32) void {
        self.lines.clearRetainingCapacity();
        var pos: usize = 0;
        while (pos <= s.len) {
            const nl = std.mem.indexOfScalarPos(u8, s, pos, '\n') orelse s.len;
            const para = s[pos..nl];
            if (!self.multiline or para.len == 0) {
                self.lines.append(self.a, .{ .start = pos, .end = nl, .width = ts.width(para, font_sz) }) catch {};
            } else {
                var ls = pos;
                var i = pos;
                var w_line: f32 = 0;
                var seen_non_space = false;
                var break_after_space: ?usize = null;
                var w_at_break: f32 = 0;
                while (i < nl) {
                    const next = nextCharBoundary(s, i);
                    const cp = decodeCodepoint(s, i, next);
                    const adv = ts.charAdvance(cp, font_sz);
                    const is_sp = isSpaceByte(s[i]);
                    if (is_sp) {
                        w_line += adv;
                        if (seen_non_space or w_line > max_w) {
                            break_after_space = next;
                            w_at_break = w_line;
                        }
                        i = next;
                        continue;
                    }
                    if (w_line + adv > max_w and i > ls) {
                        if (break_after_space) |sp_end| {
                            if (sp_end > ls) {
                                self.lines.append(self.a, .{ .start = ls, .end = sp_end, .width = w_at_break }) catch {};
                                ls = sp_end;
                                w_line = if (i > ls) ts.width(s[ls..i], font_sz) else 0;
                                seen_non_space = i > ls;
                                break_after_space = null;
                                w_at_break = 0;
                                continue;
                            }
                        }
                        self.lines.append(self.a, .{ .start = ls, .end = i, .width = w_line }) catch {};
                        ls = i;
                        w_line = 0;
                        seen_non_space = false;
                        break_after_space = null;
                        w_at_break = 0;
                        continue;
                    }
                    w_line += adv;
                    seen_non_space = true;
                    i = next;
                }
                self.lines.append(self.a, .{ .start = ls, .end = nl, .width = w_line }) catch {};
            }
            if (nl == s.len) break;
            pos = nl + 1;
        }
    }

    pub fn caretToLine(self: *const InputState, offset: usize) struct { line: usize } {
        var match: ?usize = null;
        for (self.lines.items, 0..) |ln, i| {
            if (offset >= ln.start and offset <= ln.end) {
                if (self.caret_eol) return .{ .line = i };
                match = i;
            }
        }
        if (match) |m| return .{ .line = m };
        return .{ .line = if (self.lines.items.len > 0) self.lines.items.len - 1 else 0 };
    }

    fn offsetFromX(self: *const InputState, ts: *text_mod.Typesetter, s: []const u8, ln: LineSpan, font_sz: f32, target_x: f32) usize {
        _ = self;
        if (target_x <= 0 or ln.start >= ln.end) return ln.start;
        var prev_w: f32 = 0;
        var i = ln.start;
        while (i < ln.end) {
            const next = nextCharBoundary(s, i);
            const w_next = prev_w + ts.charAdvance(decodeCodepoint(s, i, next), font_sz);
            const mid = (prev_w + w_next) * 0.5;
            if (target_x < mid) return i;
            prev_w = w_next;
            i = next;
        }
        return ln.end;
    }
};

/// Counts wrapped visual lines in O(N) without mutating state or allocating memory.
/// Matches `InputState.buildLines` break points exactly.
fn countWrappedLines(ts: *text_mod.Typesetter, s: []const u8, font_sz: f32, max_w: f32, multiline: bool) usize {
    if (s.len == 0) return 1;
    if (!multiline) return 1;
    var count: usize = 0;
    var pos: usize = 0;
    while (pos <= s.len) {
        const nl = std.mem.indexOfScalarPos(u8, s, pos, '\n') orelse s.len;
        const para = s[pos..nl];
        if (para.len == 0) {
            count += 1;
        } else {
            var ls = pos;
            var i = pos;
            var w_line: f32 = 0;
            var seen_non_space = false;
            var break_after_space: ?usize = null;
            while (i < nl) {
                const next = nextCharBoundary(s, i);
                const cp = decodeCodepoint(s, i, next);
                const adv = ts.charAdvance(cp, font_sz);
                if (isSpaceByte(s[i])) {
                    w_line += adv;
                    if (seen_non_space or w_line > max_w) {
                        break_after_space = next;
                    }
                    i = next;
                    continue;
                }
                if (w_line + adv > max_w and i > ls) {
                    count += 1;
                    if (break_after_space) |sp_end| {
                        if (sp_end > ls) {
                            ls = sp_end;
                            w_line = if (i > ls) ts.width(s[ls..i], font_sz) else 0;
                            seen_non_space = i > ls;
                            break_after_space = null;
                            continue;
                        }
                    }
                    ls = i;
                    w_line = 0;
                    seen_non_space = false;
                    break_after_space = null;
                    continue;
                }
                w_line += adv;
                seen_non_space = true;
                i = next;
            }
            count += 1;
        }
        if (nl == s.len) break;
        pos = nl + 1;
    }
    return @max(1, count);
}

fn decodeCodepoint(s: []const u8, i: usize, next: usize) u21 {
    return std.unicode.utf8Decode(s[i..next]) catch ' ';
}

fn roundf(v: f32) f32 {
    return if (v < 0) -@trunc(-v + 0.5) else @trunc(v + 0.5);
}

fn isWordByte(b: u8) bool {
    return std.ascii.isAlphanumeric(b) or b == '_' or b >= 0x80;
}

fn isSpaceByte(b: u8) bool {
    return b == ' ' or b == '\t';
}

fn wordRangeAt(s: []const u8, pos_in: usize) struct { start: usize, end: usize } {
    if (s.len == 0) return .{ .start = 0, .end = 0 };
    const idx = if (pos_in >= s.len) prevCharBoundary(s, s.len) else pos_in;
    const ch = s[idx];
    if (ch == '\n') return .{ .start = idx, .end = nextCharBoundary(s, idx) };
    if (isWordByte(ch)) {
        var a = idx;
        while (a > 0) {
            const p = prevCharBoundary(s, a);
            if (!isWordByte(s[p])) break;
            a = p;
        }
        var b = nextCharBoundary(s, idx);
        while (b < s.len and isWordByte(s[b])) : (b = nextCharBoundary(s, b)) {}
        return .{ .start = a, .end = b };
    }
    if (isSpaceByte(ch)) {
        var a = idx;
        while (a > 0 and isSpaceByte(s[a - 1])) : (a -= 1) {}
        var b = idx + 1;
        while (b < s.len and isSpaceByte(s[b])) : (b += 1) {}
        return .{ .start = a, .end = b };
    }
    return .{ .start = idx, .end = nextCharBoundary(s, idx) };
}

fn prevWordBoundary(s: []const u8, pos: usize) usize {
    if (pos == 0) return 0;
    var i = prevCharBoundary(s, pos);
    while (i > 0 and !isWordByte(s[i])) {
        if (s[i] == '\n') return i;
        i = prevCharBoundary(s, i);
    }
    while (i > 0) {
        const p = prevCharBoundary(s, i);
        if (!isWordByte(s[p])) break;
        i = p;
    }
    return i;
}

fn nextWordBoundary(s: []const u8, pos: usize) usize {
    if (pos >= s.len) return s.len;
    var i = pos;
    while (i < s.len and isWordByte(s[i])) : (i = nextCharBoundary(s, i)) {}
    while (i < s.len and !isWordByte(s[i])) {
        if (s[i] == '\n') {
            if (i == pos) return i + 1;
            break;
        }
        i = nextCharBoundary(s, i);
    }
    return i;
}

fn prevCharBoundary(s: []const u8, pos: usize) usize {
    if (pos == 0) return 0;
    var i = pos - 1;
    while (i > 0 and (s[i] & 0xC0) == 0x80) : (i -= 1) {}
    return i;
}

fn nextCharBoundary(s: []const u8, pos: usize) usize {
    if (pos >= s.len) return s.len;
    const len = std.unicode.utf8ByteSequenceLength(s[pos]) catch 1;
    return @min(pos + len, s.len);
}
