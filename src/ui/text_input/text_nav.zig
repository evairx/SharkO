const std = @import("std");

pub fn decodeCodepoint(s: []const u8, i: usize, next: usize) u21 {
    return std.unicode.utf8Decode(s[i..next]) catch ' ';
}

pub fn roundf(v: f32) f32 {
    return if (v < 0) -@trunc(-v + 0.5) else @trunc(v + 0.5);
}

pub fn isWordByte(b: u8) bool {
    return std.ascii.isAlphanumeric(b) or b == '_' or b >= 0x80;
}

pub fn isSpaceByte(b: u8) bool {
    return b == ' ' or b == '\t';
}

pub fn wordRangeAt(s: []const u8, pos_in: usize) struct { start: usize, end: usize } {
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

pub fn prevWordBoundary(s: []const u8, pos: usize) usize {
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

pub fn nextWordBoundary(s: []const u8, pos: usize) usize {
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

pub fn prevCharBoundary(s: []const u8, pos: usize) usize {
    if (pos == 0) return 0;
    var i = pos - 1;
    while (i > 0 and (s[i] & 0xC0) == 0x80) : (i -= 1) {}
    return i;
}

pub fn nextCharBoundary(s: []const u8, pos: usize) usize {
    if (pos >= s.len) return s.len;
    const len = std.unicode.utf8ByteSequenceLength(s[pos]) catch 1;
    return @min(pos + len, s.len);
}
