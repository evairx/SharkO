const std = @import("std");
const text_mod = @import("../text.zig");
const text_nav = @import("text_nav.zig");
const text_input = @import("../text_input.zig");
const decodeCodepoint = text_nav.decodeCodepoint;
const isSpaceByte = text_nav.isSpaceByte;
const nextCharBoundary = text_nav.nextCharBoundary;
const LineSpan = text_input.LineSpan;
const InputState = text_input.InputState;

pub fn buildLines(self: *InputState, ts: *text_mod.Typesetter, s: []const u8, font_sz: f32, max_w: f32) void {
    self.lines.clearRetainingCapacity();
    var pos: usize = 0;
    while (pos <= s.len) {
        const nl = std.mem.indexOfScalarPos(u8, s, pos, '\n') orelse s.len;
        const para = s[pos..nl];
        if (!self.multiline or para.len == 0) {
            self.lines.append(self.a, .{ .start = pos, .end = nl, .width = self.textWidth(ts, para, font_sz) }) catch {};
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
                const adv = self.advance(ts, cp, font_sz);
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
                            w_line = if (i > ls) self.textWidth(ts, s[ls..i], font_sz) else 0;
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

pub fn offsetFromX(self: *const InputState, ts: *text_mod.Typesetter, s: []const u8, ln: LineSpan, font_sz: f32, target_x: f32) usize {
    if (target_x <= 0 or ln.start >= ln.end) return ln.start;
    var prev_w: f32 = 0;
    var i = ln.start;
    while (i < ln.end) {
        const next = nextCharBoundary(s, i);
        const w_next = prev_w + self.advance(ts, decodeCodepoint(s, i, next), font_sz);
        const mid = (prev_w + w_next) * 0.5;
        if (target_x < mid) return i;
        prev_w = w_next;
        i = next;
    }
    return ln.end;
}

pub fn countWrappedLines(self: *const InputState, ts: *text_mod.Typesetter, s: []const u8, font_sz: f32, max_w: f32, multiline: bool) usize {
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
                const adv = self.advance(ts, cp, font_sz);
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
                            w_line = if (i > ls) self.textWidth(ts, s[ls..i], font_sz) else 0;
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
