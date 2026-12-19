const std = @import("std");

pub const Sub = union(enum) {
    none,
    hidden,
    map: u21,
};

const Pair = struct { from: u21, to: u21 };

const typographic = [_]Pair{
    .{ .from = 0x00BF, .to = '?' },
    .{ .from = 0x00A1, .to = '!' },
    .{ .from = 0x2018, .to = '\'' },
    .{ .from = 0x2019, .to = '\'' },
    .{ .from = 0x201A, .to = ',' },
    .{ .from = 0x201B, .to = '\'' },
    .{ .from = 0x201C, .to = '"' },
    .{ .from = 0x201D, .to = '"' },
    .{ .from = 0x201E, .to = '"' },
    .{ .from = 0x201F, .to = '"' },
    .{ .from = 0x2010, .to = '-' },
    .{ .from = 0x2011, .to = '-' },
    .{ .from = 0x2012, .to = '-' },
    .{ .from = 0x2013, .to = '-' },
    .{ .from = 0x2014, .to = '-' },
    .{ .from = 0x2015, .to = '-' },
    .{ .from = 0x2212, .to = '-' },
    .{ .from = 0x2022, .to = '*' },
    .{ .from = 0x2026, .to = '.' },
    .{ .from = 0x2039, .to = '<' },
    .{ .from = 0x203A, .to = '>' },
    .{ .from = 0x00AB, .to = '<' },
    .{ .from = 0x00BB, .to = '>' },
};

pub fn isEmoji(r: u21) bool {
    return (r >= 0x1F000 and r <= 0x1FAFF) or (r >= 0x2600 and r <= 0x27BF) or (r >= 0x2B00 and r <= 0x2BFF) or r == 0x00A9 or r == 0x00AE or r == 0x203C or r == 0x2049 or r == 0x2122;
}

pub fn substitute(r: u21) Sub {
    switch (r) {
        0x00A0, 0x2000...0x200A, 0x202F, 0x205F, 0x3000 => return .{ .map = ' ' },
        0x00AD, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0xFE00...0xFE0F, 0xFEFF, 0x1F3FB...0x1F3FF, 0xE0100...0xE01EF => return .hidden,
        0xFF01...0xFF5E => return .{ .map = r - 0xFEE0 },
        else => {},
    }
    for (typographic) |p| {
        if (p.from == r) return .{ .map = p.to };
    }
    if (isEmoji(r)) return .{ .map = '?' };
    return .none;
}

test "spaces map to a plain space" {
    for ([_]u21{ 0x00A0, 0x202F, 0x2007, 0x2009, 0x3000 }) |r| {
        try std.testing.expectEqual(Sub{ .map = ' ' }, substitute(r));
    }
}

test "zero width characters and variation selectors are dropped" {
    for ([_]u21{ 0x200B, 0x200C, 0x200D, 0x2060, 0xFE0F, 0xFEFF, 0x200E }) |r| {
        try std.testing.expectEqual(Sub.hidden, substitute(r));
    }
}

test "full width ASCII forms map to ASCII" {
    try std.testing.expectEqual(Sub{ .map = '?' }, substitute(0xFF1F));
    try std.testing.expectEqual(Sub{ .map = '!' }, substitute(0xFF01));
    try std.testing.expectEqual(Sub{ .map = 'A' }, substitute(0xFF21));
    try std.testing.expectEqual(Sub{ .map = '~' }, substitute(0xFF5E));
    try std.testing.expectEqual(Sub.none, substitute(0xFF5F));
}

test "typographic characters map to ASCII lookalikes" {
    try std.testing.expectEqual(Sub{ .map = '?' }, substitute(0x00BF));
    try std.testing.expectEqual(Sub{ .map = '"' }, substitute(0x201C));
    try std.testing.expectEqual(Sub{ .map = '\'' }, substitute(0x2019));
    try std.testing.expectEqual(Sub{ .map = '-' }, substitute(0x2014));
    try std.testing.expectEqual(Sub{ .map = '.' }, substitute(0x2026));
}

test "emoji map to a question mark and plain letters are untouched" {
    try std.testing.expectEqual(Sub{ .map = '?' }, substitute(0x1F600));
    try std.testing.expectEqual(Sub.none, substitute('a'));
    try std.testing.expectEqual(Sub.none, substitute(0x00F1));
}
