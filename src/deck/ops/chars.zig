fn isCont(c: u8) bool {
    return (c & 0xC0) == 0x80;
}

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t';
}

fn isWord(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c >= 0x80 or c == '_';
}

pub fn snapBack(text: []const u8, i: u32) u32 {
    var p: usize = @min(i, text.len);
    while (p > 0 and p < text.len and isCont(text[p])) p -= 1;
    return @intCast(p);
}

pub fn snapForward(text: []const u8, i: u32) u32 {
    var p: usize = @min(i, text.len);
    while (p < text.len and isCont(text[p])) p += 1;
    return @intCast(p);
}

pub fn nextChar(text: []const u8, i: u32) u32 {
    var p: usize = @min(i, text.len);
    if (p >= text.len) return @intCast(text.len);
    p += 1;
    while (p < text.len and isCont(text[p])) p += 1;
    return @intCast(p);
}

pub fn prevChar(text: []const u8, i: u32) u32 {
    var p: usize = @min(i, text.len);
    if (p == 0) return 0;
    p -= 1;
    while (p > 0 and isCont(text[p])) p -= 1;
    return @intCast(p);
}

pub fn wordStart(text: []const u8, i: u32) u32 {
    var p: usize = @min(i, text.len);
    const from = p;
    while (p > 0 and isSpace(text[p - 1])) p -= 1;
    if (p > 0 and text[p - 1] == '\n') return @intCast(if (p == from) p - 1 else p);
    if (p == 0) return 0;
    if (isWord(text[p - 1])) {
        while (p > 0 and isWord(text[p - 1])) p -= 1;
    } else {
        while (p > 0 and !isWord(text[p - 1]) and !isSpace(text[p - 1]) and text[p - 1] != '\n') p -= 1;
    }
    return @intCast(p);
}

pub fn wordEnd(text: []const u8, i: u32) u32 {
    var p: usize = @min(i, text.len);
    const from = p;
    while (p < text.len and isSpace(text[p])) p += 1;
    if (p < text.len and text[p] == '\n') return @intCast(if (p == from) p + 1 else p);
    if (p >= text.len) return @intCast(text.len);
    if (isWord(text[p])) {
        while (p < text.len and isWord(text[p])) p += 1;
    } else {
        while (p < text.len and !isWord(text[p]) and !isSpace(text[p]) and text[p] != '\n') p += 1;
    }
    return @intCast(p);
}

pub fn paragraphStart(text: []const u8, i: u32) u32 {
    var p: usize = @min(i, text.len);
    while (p > 0 and text[p - 1] != '\n') p -= 1;
    return @intCast(p);
}

pub fn paragraphEnd(text: []const u8, i: u32) u32 {
    var p: usize = @min(i, text.len);
    while (p < text.len and text[p] != '\n') p += 1;
    return @intCast(p);
}
