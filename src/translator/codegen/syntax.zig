const std = @import("std");

pub fn sanitizeId(a: std.mem.Allocator, raw: []const u8) !?[]u8 {
    var buf = std.ArrayListUnmanaged(u8){};
    errdefer buf.deinit(a);
    for (raw) |c| {
        if (std.ascii.isAlphanumeric(c)) {
            try buf.append(a, std.ascii.toLower(c));
        } else if (c == '_' or c == '-') {
            if (buf.items.len > 0 and buf.items[buf.items.len - 1] != '_') {
                try buf.append(a, '_');
            }
        }
    }
    while (buf.items.len > 0 and buf.items[buf.items.len - 1] == '_') {
        _ = buf.pop();
    }
    if (buf.items.len == 0) {
        buf.deinit(a);
        return null;
    }
    if (std.ascii.isDigit(buf.items[0])) {
        try buf.insertSlice(a, 0, "id_");
    }
    if (!isValidIdent(buf.items) or std.mem.eql(u8, buf.items, "root") or std.mem.eql(u8, buf.items, "a") or std.mem.eql(u8, buf.items, "ui") or std.mem.eql(u8, buf.items, "w")) {
        try buf.appendSlice(a, "_el");
    }
    const owned = try buf.toOwnedSlice(a);
    return owned;
}

pub fn isValidIdent(s: []const u8) bool {
    if (s.len == 0 or !std.ascii.isAlphabetic(s[0])) return false;
    for (s) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    }
    const keywords = [_][]const u8{
        "align",     "allowzero", "and",         "anyframe", "anytype",  "asm",         "break",    "catch",
        "comptime",  "const",     "continue",    "defer",    "else",     "enum",        "errdefer", "error",
        "export",    "extern",    "false",       "fn",       "for",      "if",          "inline",   "noalias",
        "nosuspend", "null",      "opaque",      "or",       "orelse",   "packed",      "pub",      "resume",
        "return",    "struct",    "suspend",     "switch",   "test",     "threadlocal", "true",     "try",
        "undefined", "union",     "unreachable", "var",      "volatile", "while",
    };
    for (keywords) |kw| {
        if (std.mem.eql(u8, s, kw)) return false;
    }
    return true;
}

pub fn writeFloat(w: anytype, v: f32) !void {
    const rounded = @round(v);
    if (@abs(v - rounded) < 0.0005 and @abs(rounded) < 1e7) {
        const iv: i32 = @intFromFloat(rounded);
        try w.print("{d}", .{iv});
        return;
    }
    var buf: [32]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, "{d:.4}", .{v}) catch return w.print("{d}", .{v});
    var end = s.len;
    while (end > 0 and s[end - 1] == '0') end -= 1;
    if (end > 0 and s[end - 1] == '.') end -= 1;
    try w.writeAll(s[0..end]);
}

pub fn writeZigString(w: anytype, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |c| {
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            else => {
                if (c < 0x20 or c == 0x7F) {
                    try w.print("\\x{X:0>2}", .{c});
                } else {
                    try w.writeByte(c);
                }
            },
        }
    }
    try w.writeByte('"');
}
