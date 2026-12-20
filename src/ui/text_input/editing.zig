const std = @import("std");
const w = @import("../../win32.zig");
const win_mod = @import("../../window.zig");
const element = @import("../element.zig");
const text_mod = @import("../text.zig");
const text_nav = @import("text_nav.zig");
const text_input = @import("../text_input.zig");
const prevWordBoundary = text_nav.prevWordBoundary;
const nextWordBoundary = text_nav.nextWordBoundary;
const prevCharBoundary = text_nav.prevCharBoundary;
const nextCharBoundary = text_nav.nextCharBoundary;
const max_water_ripples = text_input.max_water_ripples;
const InputState = text_input.InputState;

pub fn deleteSelection(self: *InputState) bool {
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

pub fn insertSlice(self: *InputState, bytes: []const u8) bool {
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

pub fn spawnRipple(self: *InputState, byte_idx: usize, spawn_ns: i64) void {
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

pub fn notifyChange(self: *InputState) void {
    if (self.on_change) |cb| cb(self.buf.items, self.change_ctx);
}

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
                        if (self.on_paste) |take| {
                            if (take(self.paste_ctx)) return .{};
                        }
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
    if (!ch.layout) {
        self.ensureCaretVisible(ts, e);
    }
    return ch;
}

pub fn moveVertical(self: *InputState, down: bool, shift: bool, ts: *text_mod.Typesetter, e: *element.Element) bool {
    const m = self.currentInnerMetrics(e);
    const font_sz = if (e.used_size > 0) e.used_size else 16;
    self.buildLines(ts, self.buf.items, font_sz, m.wrap_w);
    if (self.lines.items.len <= 1) return false;

    const loc = self.caretToLine(self.caret);
    if (!down and loc.line == 0) return false;
    if (down and loc.line + 1 >= self.lines.items.len) return false;

    const cur_span = self.lines.items[loc.line];
    const x_off = self.textWidth(ts, self.buf.items[cur_span.start..@min(self.caret, cur_span.end)], font_sz);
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
