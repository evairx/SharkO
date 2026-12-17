const std = @import("std");
const text_impl = @import("parser/text.zig");

pub const ParseError = error{
    MissingBodyTag,
    UnclosedTag,
    UnclosedComment,
    UnexpectedClosingTag,
    InvalidTag,
    OutOfMemory,
};

pub const NodeKind = enum {
    element,
    text,
};

pub const Attr = struct {
    name: []const u8,
    value: []const u8,
};

pub const Node = struct {
    kind: NodeKind,
    tag: []const u8 = "",
    text: []const u8 = "",
    attrs_start: u32 = 0,
    attrs_len: u32 = 0,
    children: std.ArrayListUnmanaged(u32) = .{},
};

pub const Document = struct {
    a: std.mem.Allocator,
    nodes: std.ArrayListUnmanaged(Node) = .{},
    attrs: std.ArrayListUnmanaged(Attr) = .{},
    owned_bufs: std.ArrayListUnmanaged([]u8) = .{},
    body_id: u32 = 0,
    title: ?[]const u8 = null,
    width: ?i32 = null,
    height: ?i32 = null,

    pub fn deinit(self: *Document) void {
        for (self.nodes.items) |*n| {
            n.children.deinit(self.a);
        }
        self.nodes.deinit(self.a);
        self.attrs.deinit(self.a);
        for (self.owned_bufs.items) |buf| {
            self.a.free(buf);
        }
        self.owned_bufs.deinit(self.a);
        self.* = undefined;
    }

    pub fn nodeAttrs(self: *const Document, id: u32) []const Attr {
        const n = self.nodes.items[id];
        return self.attrs.items[n.attrs_start .. n.attrs_start + n.attrs_len];
    }

    pub fn getAttr(self: *const Document, id: u32, name: []const u8) ?[]const u8 {
        for (self.nodeAttrs(id)) |attr| {
            if (std.mem.eql(u8, attr.name, name)) return attr.value;
        }
        return null;
    }

    pub fn ownSlice(self: *Document, s: []const u8) ![]const u8 {
        const dup = try self.a.dupe(u8, s);
        errdefer self.a.free(dup);
        try self.owned_bufs.append(self.a, dup);
        return dup;
    }

    fn ownLower(self: *Document, s: []const u8) ![]const u8 {
        const buf = try self.a.alloc(u8, s.len);
        errdefer self.a.free(buf);
        for (s, 0..) |c, i| {
            buf[i] = std.ascii.toLower(c);
        }
        try self.owned_bufs.append(self.a, buf);
        return buf;
    }

    fn addNode(self: *Document, n: Node) !u32 {
        const id: u32 = @intCast(self.nodes.items.len);
        try self.nodes.append(self.a, n);
        return id;
    }
};

pub fn parse(a: std.mem.Allocator, src: []const u8) ParseError!Document {
    var doc = Document{ .a = a };
    errdefer doc.deinit();

    var p = Parser{ .src = src, .doc = &doc };
    try p.parseDocument();
    return doc;
}

const Parser = struct {
    src: []const u8,
    pos: usize = 0,
    doc: *Document,

    fn parseDocument(self: *Parser) ParseError!void {
        while (self.pos < self.src.len) {
            const lt = std.mem.indexOfScalarPos(u8, self.src, self.pos, '<') orelse break;
            self.pos = lt;

            if (self.startsWith("<!--")) {
                try self.skipComment();
                continue;
            }
            if (self.startsWithIgnoreCase("<!doctype") or self.startsWith("<!") or self.startsWith("<?")) {
                self.skipUntilGt();
                continue;
            }
            if (self.pos + 1 < self.src.len and self.src[self.pos + 1] == '/') {
                self.skipUntilGt();
                continue;
            }

            const saved = self.pos;
            self.pos += 1;
            const raw_tag = self.readName();
            if (raw_tag.len == 0) {
                self.pos = saved + 1;
                continue;
            }

            if (std.ascii.eqlIgnoreCase(raw_tag, "title")) {
                self.skipUntilGt();
                const text_start = self.pos;
                if (self.findClosingTag("title")) |end_pos| {
                    const raw_title = self.src[text_start..end_pos];
                    const decoded = try decodeEntitiesAndCollapse(self.doc, raw_title, true);
                    if (decoded.len > 0) self.doc.title = decoded;
                    self.pos = end_pos;
                    self.skipUntilGt();
                }
                continue;
            }

            if (std.ascii.eqlIgnoreCase(raw_tag, "script") or std.ascii.eqlIgnoreCase(raw_tag, "style")) {
                self.skipUntilGt();
                if (self.findClosingTag(raw_tag)) |end_pos| {
                    self.pos = end_pos;
                    self.skipUntilGt();
                }
                continue;
            }

            if (std.ascii.eqlIgnoreCase(raw_tag, "body")) {
                const body_id = try self.parseElementAfterName("body", saved);
                self.doc.body_id = body_id;
                if (self.doc.getAttr(body_id, "data-title")) |t| {
                    if (t.len > 0) self.doc.title = t;
                }
                if (self.doc.getAttr(body_id, "data-width")) |ws| {
                    self.doc.width = std.fmt.parseInt(i32, ws, 10) catch null;
                }
                if (self.doc.getAttr(body_id, "data-height")) |hs| {
                    self.doc.height = std.fmt.parseInt(i32, hs, 10) catch null;
                }
                return;
            }

            self.skipUntilGt();
        }

        return ParseError.MissingBodyTag;
    }

    fn parseElementAfterName(self: *Parser, tag_lower: []const u8, open_lt: usize) ParseError!u32 {
        const attrs_start: u32 = @intCast(self.doc.attrs.items.len);
        var self_closing = false;

        while (true) {
            self.skipSpace();
            if (self.pos >= self.src.len) return ParseError.UnclosedTag;
            if (self.src[self.pos] == '>') {
                self.pos += 1;
                break;
            }
            if (self.startsWith("/>")) {
                self.pos += 2;
                self_closing = true;
                break;
            }

            const raw_attr = self.readAttrName();
            if (raw_attr.len == 0) return ParseError.InvalidTag;
            const attr_name = try self.doc.ownLower(raw_attr);

            self.skipSpace();
            var attr_val: []const u8 = "";
            if (self.pos < self.src.len and self.src[self.pos] == '=') {
                self.pos += 1;
                self.skipSpace();
                attr_val = try self.readAttrValue();
            }
            try self.doc.attrs.append(self.doc.a, .{ .name = attr_name, .value = attr_val });
        }

        const attrs_len: u32 = @intCast(self.doc.attrs.items.len - attrs_start);

        if (std.mem.eql(u8, tag_lower, "svg")) {
            if (!self_closing) {
                try self.skipToMatchingClose("svg");
            }
            const raw_svg = self.src[open_lt..self.pos];
            const compact = try compactSvgMarkup(self.doc, raw_svg);
            return self.doc.addNode(.{
                .kind = .element,
                .tag = tag_lower,
                .text = compact,
                .attrs_start = attrs_start,
                .attrs_len = attrs_len,
            });
        }

        const node_id = try self.doc.addNode(.{
            .kind = .element,
            .tag = tag_lower,
            .attrs_start = attrs_start,
            .attrs_len = attrs_len,
        });

        if (self_closing or isVoidTag(tag_lower)) {
            return node_id;
        }

        while (self.pos < self.src.len) {
            if (self.src[self.pos] == '<') {
                if (self.startsWith("<!--")) {
                    try self.skipComment();
                    continue;
                }
                if (self.pos + 1 < self.src.len and self.src[self.pos + 1] == '/') {
                    self.pos += 2;
                    self.skipSpace();
                    const close_name = self.readName();
                    self.skipSpace();
                    if (self.pos < self.src.len and self.src[self.pos] == '>') {
                        self.pos += 1;
                    } else {
                        return ParseError.InvalidTag;
                    }
                    if (!std.ascii.eqlIgnoreCase(close_name, tag_lower)) {
                        return ParseError.UnexpectedClosingTag;
                    }
                    return node_id;
                }
                if (self.startsWith("<!") or self.startsWith("<?")) {
                    self.skipUntilGt();
                    continue;
                }

                const child_lt = self.pos;
                self.pos += 1;
                const child_raw = self.readName();
                if (child_raw.len == 0) return ParseError.InvalidTag;

                if (std.ascii.eqlIgnoreCase(child_raw, "script") or std.ascii.eqlIgnoreCase(child_raw, "style")) {
                    self.skipUntilGt();
                    if (self.findClosingTag(child_raw)) |end_pos| {
                        self.pos = end_pos;
                        self.skipUntilGt();
                    }
                    continue;
                }

                const child_tag = try self.doc.ownLower(child_raw);
                const child_id = try self.parseElementAfterName(child_tag, child_lt);
                try self.doc.nodes.items[node_id].children.append(self.doc.a, child_id);
            } else {
                const start = self.pos;
                const next_lt = std.mem.indexOfScalarPos(u8, self.src, self.pos, '<') orelse self.src.len;
                self.pos = next_lt;
                const raw_text = self.src[start..next_lt];
                const preserve = std.mem.eql(u8, tag_lower, "pre") or std.mem.eql(u8, tag_lower, "textarea");
                const clean = if (preserve)
                    try decodeEntitiesOnly(self.doc, raw_text)
                else
                    try decodeEntitiesAndCollapse(self.doc, raw_text, false);

                if (clean.len > 0) {
                    const text_id = try self.doc.addNode(.{
                        .kind = .text,
                        .text = clean,
                    });
                    try self.doc.nodes.items[node_id].children.append(self.doc.a, text_id);
                }
            }
        }

        return ParseError.UnclosedTag;
    }

    fn skipToMatchingClose(self: *Parser, tag: []const u8) ParseError!void {
        var depth: usize = 1;
        while (self.pos < self.src.len and depth > 0) {
            const lt = std.mem.indexOfScalarPos(u8, self.src, self.pos, '<') orelse return ParseError.UnclosedTag;
            self.pos = lt;
            if (self.startsWith("<!--")) {
                try self.skipComment();
                continue;
            }
            if (self.pos + 1 < self.src.len and self.src[self.pos + 1] == '/') {
                self.pos += 2;
                self.skipSpace();
                const cname = self.readName();
                self.skipUntilGt();
                if (std.ascii.eqlIgnoreCase(cname, tag)) {
                    depth -= 1;
                }
                continue;
            }
            self.pos += 1;
            const oname = self.readName();
            if (std.ascii.eqlIgnoreCase(oname, tag)) {
                var q: u8 = 0;
                var self_close = false;
                while (self.pos < self.src.len) : (self.pos += 1) {
                    const c = self.src[self.pos];
                    if (q != 0) {
                        if (c == q) q = 0;
                        continue;
                    }
                    if (c == '"' or c == '\'') q = c else if (c == '>') {
                        self_close = self.pos > 0 and self.src[self.pos - 1] == '/';
                        self.pos += 1;
                        break;
                    }
                }
                if (!self_close) depth += 1;
            } else {
                self.skipUntilGt();
            }
        }
        if (depth != 0) return ParseError.UnclosedTag;
    }

    fn readName(self: *Parser) []const u8 {
        const start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == ':') continue;
            break;
        }
        return self.src[start..self.pos];
    }

    fn readAttrName(self: *Parser) []const u8 {
        const start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (isSpace(c) or c == '=' or c == '>' or c == '/' or c == '"' or c == '\'') break;
        }
        return self.src[start..self.pos];
    }

    fn readAttrValue(self: *Parser) ParseError![]const u8 {
        if (self.pos >= self.src.len) return "";
        const q = self.src[self.pos];
        if (q == '"' or q == '\'') {
            self.pos += 1;
            const start = self.pos;
            while (self.pos < self.src.len and self.src[self.pos] != q) : (self.pos += 1) {}
            if (self.pos >= self.src.len) return ParseError.UnclosedTag;
            const raw = self.src[start..self.pos];
            self.pos += 1;
            return decodeEntitiesOnly(self.doc, raw);
        }
        const start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (isSpace(c) or c == '>' or c == '/') break;
        }
        return decodeEntitiesOnly(self.doc, self.src[start..self.pos]);
    }

    fn skipSpace(self: *Parser) void {
        while (self.pos < self.src.len and isSpace(self.src[self.pos])) : (self.pos += 1) {}
    }

    fn skipComment(self: *Parser) ParseError!void {
        const end = std.mem.indexOfPos(u8, self.src, self.pos + 4, "-->") orelse return ParseError.UnclosedComment;
        self.pos = end + 3;
    }

    fn skipUntilGt(self: *Parser) void {
        var quote: u8 = 0;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (quote != 0) {
                if (c == quote) quote = 0;
                continue;
            }
            if (c == '"' or c == '\'') {
                quote = c;
            } else if (c == '>') {
                self.pos += 1;
                return;
            }
        }
    }

    fn findClosingTag(self: *const Parser, tag: []const u8) ?usize {
        var i = self.pos;
        while (i + 2 + tag.len < self.src.len) : (i += 1) {
            if (self.src[i] == '<' and self.src[i + 1] == '/') {
                const candidate = self.src[i + 2 .. i + 2 + tag.len];
                if (std.ascii.eqlIgnoreCase(candidate, tag)) {
                    const after = i + 2 + tag.len;
                    if (after < self.src.len and (self.src[after] == '>' or isSpace(self.src[after]))) {
                        return i;
                    }
                }
            }
        }
        return null;
    }

    fn startsWith(self: *const Parser, prefix: []const u8) bool {
        return std.mem.startsWith(u8, self.src[self.pos..], prefix);
    }

    fn startsWithIgnoreCase(self: *const Parser, prefix: []const u8) bool {
        if (self.src.len - self.pos < prefix.len) return false;
        return std.ascii.eqlIgnoreCase(self.src[self.pos .. self.pos + prefix.len], prefix);
    }
};

const compactSvgMarkup = text_impl.compactSvgMarkup;
const isSpace = text_impl.isSpace;
const isVoidTag = text_impl.isVoidTag;
const decodeEntitiesOnly = text_impl.decodeEntitiesOnly;
const decodeEntitiesAndCollapse = text_impl.decodeEntitiesAndCollapse;
