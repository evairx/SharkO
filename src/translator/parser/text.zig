const std = @import("std");
const parser = @import("../parser.zig");
const Document = parser.Document;

pub fn compactSvgMarkup(doc: *Document, raw: []const u8) ![]const u8 {
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(doc.a);

    var quote: u8 = 0;
    var pending_space = false;
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        const c = raw[i];
        if (quote != 0) {
            if (c == quote) quote = 0;
            if (c == '\r' or c == '\n' or c == '\t') {
                try out.append(doc.a, ' ');
            } else {
                try out.append(doc.a, c);
            }
            continue;
        }
        if (isSpace(c)) {
            pending_space = true;
            continue;
        }
        if (pending_space and out.items.len > 0 and out.items[out.items.len - 1] != '>' and c != '<' and c != '>') {
            try out.append(doc.a, ' ');
        }
        pending_space = false;
        if (c == '"' or c == '\'') quote = c;
        try out.append(doc.a, c);
    }

    const slice = try out.toOwnedSlice(doc.a);
    errdefer doc.a.free(slice);
    try doc.owned_bufs.append(doc.a, slice);
    return slice;
}

pub fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n';
}

pub fn isVoidTag(tag: []const u8) bool {
    const voids = [_][]const u8{
        "area",  "base", "br",   "col",   "embed",  "hr",    "img",
        "input", "link", "meta", "param", "source", "track", "wbr",
    };
    for (voids) |v| {
        if (std.mem.eql(u8, tag, v)) return true;
    }
    return false;
}

pub fn decodeEntitiesOnly(doc: *Document, raw: []const u8) ![]const u8 {
    if (std.mem.indexOfScalar(u8, raw, '&') == null) {
        return doc.ownSlice(raw);
    }
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(doc.a);

    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] == '&') {
            if (decodeOneEntity(raw[i..])) |res| {
                try out.appendSlice(doc.a, res.bytes[0..res.len]);
                i += res.consumed;
                continue;
            }
        }
        try out.append(doc.a, raw[i]);
        i += 1;
    }

    const slice = try out.toOwnedSlice(doc.a);
    errdefer doc.a.free(slice);
    try doc.owned_bufs.append(doc.a, slice);
    return slice;
}

pub fn decodeEntitiesAndCollapse(doc: *Document, raw: []const u8, trim_both: bool) ![]const u8 {
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(doc.a);

    var i: usize = 0;
    var in_space = false;
    var started = false;

    while (i < raw.len) {
        if (isSpace(raw[i])) {
            in_space = true;
            i += 1;
            continue;
        }
        if (in_space and started) {
            try out.append(doc.a, ' ');
        }
        in_space = false;
        started = true;

        if (raw[i] == '&') {
            if (decodeOneEntity(raw[i..])) |res| {
                try out.appendSlice(doc.a, res.bytes[0..res.len]);
                i += res.consumed;
                continue;
            }
        }
        try out.append(doc.a, raw[i]);
        i += 1;
    }

    _ = trim_both;
    const trimmed = std.mem.trim(u8, out.items, " ");
    if (trimmed.len == 0) {
        out.deinit(doc.a);
        return "";
    }
    const owned = try doc.ownSlice(trimmed);
    out.deinit(doc.a);
    return owned;
}

pub const EntityResult = struct {
    bytes: [4]u8 = undefined,
    len: usize = 0,
    consumed: usize = 0,
};

pub fn decodeOneEntity(s: []const u8) ?EntityResult {
    const semi = std.mem.indexOfScalar(u8, s, ';') orelse return null;
    if (semi < 2 or semi > 12) return null;
    const name = s[1..semi];
    var res = EntityResult{ .consumed = semi + 1 };

    if (std.mem.eql(u8, name, "amp")) {
        res.bytes[0] = '&';
        res.len = 1;
        return res;
    }
    if (std.mem.eql(u8, name, "lt")) {
        res.bytes[0] = '<';
        res.len = 1;
        return res;
    }
    if (std.mem.eql(u8, name, "gt")) {
        res.bytes[0] = '>';
        res.len = 1;
        return res;
    }
    if (std.mem.eql(u8, name, "quot")) {
        res.bytes[0] = '"';
        res.len = 1;
        return res;
    }
    if (std.mem.eql(u8, name, "apos")) {
        res.bytes[0] = '\'';
        res.len = 1;
        return res;
    }
    if (std.mem.eql(u8, name, "nbsp")) {
        res.bytes[0] = ' ';
        res.len = 1;
        return res;
    }
    if (name.len >= 2 and name[0] == '#') {
        const cp: u21 = if (name[1] == 'x' or name[1] == 'X')
            std.fmt.parseInt(u21, name[2..], 16) catch return null
        else
            std.fmt.parseInt(u21, name[1..], 10) catch return null;
        const n = std.unicode.utf8Encode(cp, &res.bytes) catch return null;
        res.len = n;
        return res;
    }
    return null;
}
