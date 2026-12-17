const std = @import("std");
const attrs_impl = @import("attrs.zig");
const path = @import("path.zig");
const svg = @import("../svg.zig");
const InheritedStyle = attrs_impl.InheritedStyle;
const applyPresentationAttrs = attrs_impl.applyPresentationAttrs;
const isSpace = attrs_impl.isSpace;
const findAttr = attrs_impl.findAttr;
const parseAttrFloat = attrs_impl.parseAttrFloat;
const parseSvgLen = attrs_impl.parseSvgLen;
const parseFloatList = attrs_impl.parseFloatList;
const addEllipse = path.addEllipse;
const addRect = path.addRect;
const PathLexer = path.PathLexer;
const parsePathData = path.parsePathData;
const Subpath = svg.Subpath;
const Shape = svg.Shape;
const SvgDoc = svg.SvgDoc;
const SvgError = svg.SvgError;

pub const Attr = struct { name: []const u8, val: []const u8 };

pub const XmlParser = struct {
    src: []const u8,
    pos: usize = 0,
    doc: *SvgDoc,

    pub fn parseRoot(self: *XmlParser) SvgError!void {
        while (self.pos < self.src.len) {
            const lt = std.mem.indexOfScalarPos(u8, self.src, self.pos, '<') orelse break;
            self.pos = lt;
            if (self.startsWith("<!--")) {
                const end = std.mem.indexOfPos(u8, self.src, self.pos + 4, "-->") orelse return SvgError.InvalidSvg;
                self.pos = end + 3;
                continue;
            }
            if (self.startsWith("<?") or self.startsWith("<!")) {
                self.skipUntilGt();
                continue;
            }
            self.pos += 1;
            const name = self.readName();
            if (std.ascii.eqlIgnoreCase(name, "svg")) {
                var base = InheritedStyle{};
                var attrs_buf: [32]Attr = undefined;
                const parsed = self.readAttrs(&attrs_buf);
                self.applySvgRootAttrs(parsed.attrs, &base);
                if (!parsed.self_closing) {
                    try self.parseChildren("svg", base);
                }
                return;
            }
            self.skipUntilGt();
        }
        return SvgError.InvalidSvg;
    }

    fn applySvgRootAttrs(self: *XmlParser, attrs: []const Attr, style: *InheritedStyle) void {
        var has_w = false;
        var has_h = false;
        var has_vb = false;
        for (attrs) |at| {
            if (std.ascii.eqlIgnoreCase(at.name, "width")) {
                if (parseSvgLen(at.val)) |v| {
                    self.doc.width = v;
                    has_w = true;
                }
            } else if (std.ascii.eqlIgnoreCase(at.name, "height")) {
                if (parseSvgLen(at.val)) |v| {
                    self.doc.height = v;
                    has_h = true;
                }
            } else if (std.ascii.eqlIgnoreCase(at.name, "viewBox")) {
                var nums: [4]f32 = undefined;
                if (parseFloatList(at.val, &nums) == 4 and nums[2] > 0 and nums[3] > 0) {
                    self.doc.vb_x = nums[0];
                    self.doc.vb_y = nums[1];
                    self.doc.vb_w = nums[2];
                    self.doc.vb_h = nums[3];
                    has_vb = true;
                }
            }
        }
        if (has_vb and !has_w) self.doc.width = self.doc.vb_w;
        if (has_vb and !has_h) self.doc.height = self.doc.vb_h;
        if (!has_vb) {
            self.doc.vb_w = self.doc.width;
            self.doc.vb_h = self.doc.height;
        }
        applyPresentationAttrs(attrs, style);
    }

    fn parseChildren(self: *XmlParser, parent_tag: []const u8, parent_style: InheritedStyle) SvgError!void {
        while (self.pos < self.src.len) {
            const lt = std.mem.indexOfScalarPos(u8, self.src, self.pos, '<') orelse return;
            self.pos = lt;
            if (self.startsWith("<!--")) {
                const end = std.mem.indexOfPos(u8, self.src, self.pos + 4, "-->") orelse return;
                self.pos = end + 3;
                continue;
            }
            if (self.startsWith("<?") or self.startsWith("<!")) {
                self.skipUntilGt();
                continue;
            }
            if (self.pos + 1 < self.src.len and self.src[self.pos + 1] == '/') {
                self.pos += 2;
                const close_name = self.readName();
                self.skipUntilGt();
                if (std.ascii.eqlIgnoreCase(close_name, parent_tag)) return;
                continue;
            }

            self.pos += 1;
            const tag = self.readName();
            if (tag.len == 0) continue;

            var attrs_buf: [32]Attr = undefined;
            const parsed = self.readAttrs(&attrs_buf);

            if (std.ascii.eqlIgnoreCase(tag, "defs") or std.ascii.eqlIgnoreCase(tag, "title") or
                std.ascii.eqlIgnoreCase(tag, "desc") or std.ascii.eqlIgnoreCase(tag, "metadata") or
                std.ascii.eqlIgnoreCase(tag, "style"))
            {
                if (!parsed.self_closing) self.skipElement(tag);
                continue;
            }

            var st = parent_style;
            applyPresentationAttrs(parsed.attrs, &st);

            if (std.ascii.eqlIgnoreCase(tag, "g") or std.ascii.eqlIgnoreCase(tag, "svg")) {
                if (!parsed.self_closing) {
                    try self.parseChildren(tag, st);
                }
                continue;
            }

            try self.emitShape(tag, parsed.attrs, st);

            if (!parsed.self_closing) {
                try self.parseChildren(tag, st);
            }
        }
    }

    fn emitShape(self: *XmlParser, tag: []const u8, attrs: []const Attr, st: InheritedStyle) SvgError!void {
        var shape = Shape{
            .fill = st.fill,
            .stroke = st.stroke,
            .stroke_width = st.stroke_width * st.xf.scaleFactor(),
            .line_cap = st.line_cap,
            .line_join = st.line_join,
            .fill_rule = st.fill_rule,
            .fill_opacity = st.fill_opacity,
            .stroke_opacity = st.stroke_opacity,
            .opacity = st.opacity,
        };
        errdefer shape.deinit(self.doc.a);

        if (std.ascii.eqlIgnoreCase(tag, "path")) {
            const d = findAttr(attrs, "d") orelse return;
            try parsePathData(self.doc.a, d, st.xf, &shape.subpaths);
        } else if (std.ascii.eqlIgnoreCase(tag, "circle")) {
            const cx = parseAttrFloat(attrs, "cx") orelse 0;
            const cy = parseAttrFloat(attrs, "cy") orelse 0;
            const r = parseAttrFloat(attrs, "r") orelse 0;
            if (r > 0) try addEllipse(self.doc.a, cx, cy, r, r, st.xf, &shape.subpaths);
        } else if (std.ascii.eqlIgnoreCase(tag, "ellipse")) {
            const cx = parseAttrFloat(attrs, "cx") orelse 0;
            const cy = parseAttrFloat(attrs, "cy") orelse 0;
            const rx = parseAttrFloat(attrs, "rx") orelse 0;
            const ry = parseAttrFloat(attrs, "ry") orelse 0;
            if (rx > 0 and ry > 0) try addEllipse(self.doc.a, cx, cy, rx, ry, st.xf, &shape.subpaths);
        } else if (std.ascii.eqlIgnoreCase(tag, "rect")) {
            const x = parseAttrFloat(attrs, "x") orelse 0;
            const y = parseAttrFloat(attrs, "y") orelse 0;
            const rw = parseAttrFloat(attrs, "width") orelse 0;
            const rh = parseAttrFloat(attrs, "height") orelse 0;
            var rx = parseAttrFloat(attrs, "rx") orelse 0;
            var ry = parseAttrFloat(attrs, "ry") orelse 0;
            if (rx > 0 and ry == 0) ry = rx;
            if (ry > 0 and rx == 0) rx = ry;
            if (rw > 0 and rh > 0) try addRect(self.doc.a, x, y, rw, rh, rx, ry, st.xf, &shape.subpaths);
        } else if (std.ascii.eqlIgnoreCase(tag, "line")) {
            const x1 = parseAttrFloat(attrs, "x1") orelse 0;
            const y1 = parseAttrFloat(attrs, "y1") orelse 0;
            const x2 = parseAttrFloat(attrs, "x2") orelse 0;
            const y2 = parseAttrFloat(attrs, "y2") orelse 0;
            var sp = Subpath{ .closed = false };
            try sp.points.append(self.doc.a, st.xf.apply(x1, y1));
            try sp.points.append(self.doc.a, st.xf.apply(x2, y2));
            try shape.subpaths.append(self.doc.a, sp);
        } else if (std.ascii.eqlIgnoreCase(tag, "polyline") or std.ascii.eqlIgnoreCase(tag, "polygon")) {
            const pts_str = findAttr(attrs, "points") orelse return;
            var sp = Subpath{ .closed = std.ascii.eqlIgnoreCase(tag, "polygon") };
            errdefer sp.points.deinit(self.doc.a);
            var num_lex = PathLexer{ .s = pts_str };
            while (num_lex.nextFloat()) |x| {
                const y = num_lex.nextFloat() orelse break;
                try sp.points.append(self.doc.a, st.xf.apply(x, y));
            }
            if (sp.points.items.len >= 2) {
                try shape.subpaths.append(self.doc.a, sp);
            } else {
                sp.points.deinit(self.doc.a);
            }
        } else {
            return;
        }

        if (shape.subpaths.items.len == 0) return;
        if (shape.fill == .none and shape.stroke == .none) {
            shape.deinit(self.doc.a);
            return;
        }
        if (shape.fill == .current_color or shape.stroke == .current_color) {
            self.doc.uses_current_color = true;
        }
        if (shape.stroke != .none and shape.stroke_width > 0) self.doc.has_stroke = true;
        try self.doc.shapes.append(self.doc.a, shape);
    }

    fn readAttrs(self: *XmlParser, buf: []Attr) struct { attrs: []const Attr, self_closing: bool } {
        var n: usize = 0;
        var self_closing = false;
        while (self.pos < self.src.len) {
            self.skipSpace();
            if (self.pos >= self.src.len) break;
            if (self.src[self.pos] == '>') {
                self.pos += 1;
                break;
            }
            if (self.startsWith("/>")) {
                self.pos += 2;
                self_closing = true;
                break;
            }
            const name = self.readAttrName();
            if (name.len == 0) {
                self.pos += 1;
                continue;
            }
            self.skipSpace();
            var val: []const u8 = "";
            if (self.pos < self.src.len and self.src[self.pos] == '=') {
                self.pos += 1;
                self.skipSpace();
                val = self.readAttrValue();
            }
            if (n < buf.len) {
                buf[n] = .{ .name = name, .val = val };
                n += 1;
            }
        }
        return .{ .attrs = buf[0..n], .self_closing = self_closing };
    }

    fn skipElement(self: *XmlParser, tag: []const u8) void {
        while (self.pos < self.src.len) {
            const lt = std.mem.indexOfScalarPos(u8, self.src, self.pos, '<') orelse {
                self.pos = self.src.len;
                return;
            };
            self.pos = lt;
            if (self.pos + 1 < self.src.len and self.src[self.pos + 1] == '/') {
                self.pos += 2;
                const name = self.readName();
                self.skipUntilGt();
                if (std.ascii.eqlIgnoreCase(name, tag)) return;
            } else {
                self.pos += 1;
            }
        }
    }

    fn readName(self: *XmlParser) []const u8 {
        const start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == ':') continue;
            break;
        }
        return self.src[start..self.pos];
    }

    fn readAttrName(self: *XmlParser) []const u8 {
        const start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (isSpace(c) or c == '=' or c == '>' or c == '/' or c == '"' or c == '\'') break;
        }
        return self.src[start..self.pos];
    }

    fn readAttrValue(self: *XmlParser) []const u8 {
        if (self.pos >= self.src.len) return "";
        const q = self.src[self.pos];
        if (q == '"' or q == '\'') {
            self.pos += 1;
            const start = self.pos;
            while (self.pos < self.src.len and self.src[self.pos] != q) : (self.pos += 1) {}
            const val = self.src[start..self.pos];
            if (self.pos < self.src.len) self.pos += 1;
            return val;
        }
        const start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (isSpace(c) or c == '>' or c == '/') break;
        }
        return self.src[start..self.pos];
    }

    fn skipSpace(self: *XmlParser) void {
        while (self.pos < self.src.len and isSpace(self.src[self.pos])) : (self.pos += 1) {}
    }

    fn skipUntilGt(self: *XmlParser) void {
        var q: u8 = 0;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (q != 0) {
                if (c == q) q = 0;
                continue;
            }
            if (c == '"' or c == '\'') q = c else if (c == '>') {
                self.pos += 1;
                return;
            }
        }
    }

    fn startsWith(self: *const XmlParser, prefix: []const u8) bool {
        return std.mem.startsWith(u8, self.src[self.pos..], prefix);
    }
};
