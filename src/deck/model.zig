const std = @import("std");

pub const canvas_w: f32 = 1280;
pub const canvas_h: f32 = 720;
pub const max_stops = 6;
pub const max_recent_colors = 14;

pub fn Name(comptime cap: usize) type {
    return struct {
        const Self = @This();
        buf: [cap]u8 = undefined,
        len: u8 = 0,

        pub fn of(text: []const u8) Self {
            var n: Self = .{};
            n.set(text);
            return n;
        }

        pub fn set(self: *Self, text: []const u8) void {
            var n = @min(text.len, cap);
            while (n > 0 and n < text.len and (text[n] & 0xC0) == 0x80) n -= 1;
            @memcpy(self.buf[0..n], text[0..n]);
            self.len = @intCast(n);
        }

        pub fn slice(self: *const Self) []const u8 {
            return self.buf[0..self.len];
        }

        pub fn eql(self: *const Self, other: *const Self) bool {
            return std.mem.eql(u8, self.slice(), other.slice());
        }

        pub fn eqlText(self: *const Self, text: []const u8) bool {
            return std.mem.eql(u8, self.slice(), text);
        }
    };
}

pub const DeckId = Name(64);
pub const SlideId = Name(32);
pub const FontName = Name(64);
pub const AssetName = Name(48);

pub const Stop = struct {
    pos: f32 = 0,
    color: u32 = 0xFF000000,
};

pub const GradientKind = enum(u8) { linear, radial };

pub const Gradient = struct {
    kind: GradientKind = .linear,
    angle: f32 = 90,
    stops: [max_stops]Stop = [_]Stop{.{}} ** max_stops,
    count: u8 = 0,

    pub fn two(from: u32, to: u32, angle: f32) Gradient {
        var g: Gradient = .{ .angle = angle, .count = 2 };
        g.stops[0] = .{ .pos = 0, .color = from };
        g.stops[1] = .{ .pos = 1, .color = to };
        return g;
    }

    pub fn used(self: *const Gradient) []const Stop {
        return self.stops[0..@min(self.count, max_stops)];
    }
};

pub const Fill = union(enum) {
    none,
    solid: u32,
    gradient: Gradient,
};

pub const Dash = enum(u8) { solid, dash, dot };

pub const Line = struct {
    width: f32 = 0,
    color: u32 = 0xFF0F172A,
    dash: Dash = .solid,

    pub fn visible(self: Line) bool {
        return self.width > 0.05 and (self.color >> 24) != 0;
    }

    pub fn same(self: Line, o: Line) bool {
        return @abs(self.width - o.width) < 0.01 and self.color == o.color and self.dash == o.dash;
    }
};

pub const Side = enum(u2) { top, right, bottom, left };

pub const Borders = struct {
    sides: [4]Line = [_]Line{.{}} ** 4,

    pub fn all(line: Line) Borders {
        return .{ .sides = [_]Line{line} ** 4 };
    }

    pub fn side(self: *const Borders, s: Side) Line {
        return self.sides[@intFromEnum(s)];
    }

    pub fn uniform(self: *const Borders) ?Line {
        const l = self.sides[0];
        for (self.sides[1..]) |o| if (!l.same(o)) return null;
        return l;
    }

    pub fn any(self: *const Borders) bool {
        for (self.sides) |l| if (l.visible()) return true;
        return false;
    }
};

pub const Radii = struct {
    tl: f32 = 0,
    tr: f32 = 0,
    br: f32 = 0,
    bl: f32 = 0,

    pub fn all(r: f32) Radii {
        return .{ .tl = r, .tr = r, .br = r, .bl = r };
    }

    pub fn uniform(self: Radii) ?f32 {
        if (self.tl == self.tr and self.tl == self.br and self.tl == self.bl) return self.tl;
        return null;
    }

    pub fn clamped(self: Radii, w: f32, h: f32) Radii {
        var r: Radii = .{ .tl = @max(self.tl, 0), .tr = @max(self.tr, 0), .br = @max(self.br, 0), .bl = @max(self.bl, 0) };
        const sw = @max(w, 1);
        const sh = @max(h, 1);
        var f: f32 = 1;
        if (r.tl + r.tr > 0) f = @min(f, sw / (r.tl + r.tr));
        if (r.bl + r.br > 0) f = @min(f, sw / (r.bl + r.br));
        if (r.tl + r.bl > 0) f = @min(f, sh / (r.tl + r.bl));
        if (r.tr + r.br > 0) f = @min(f, sh / (r.tr + r.br));
        if (f < 1) {
            r.tl *= f;
            r.tr *= f;
            r.br *= f;
            r.bl *= f;
        }
        return r;
    }
};

pub const Shadow = struct {
    x: f32 = 0,
    y: f32 = 0,
    blur: f32 = 0,
    color: u32 = 0,

    pub fn visible(self: Shadow) bool {
        return (self.color >> 24) != 0;
    }
};

pub const ShapeKind = enum(u8) {
    rect,
    ellipse,
    triangle,
    right_triangle,
    diamond,
    pentagon,
    hexagon,
    octagon,
    star,
    arrow_right,
    chevron,
    heart,
    line,
};

pub const Align = enum(u8) { left, center, right, justify };
pub const Anchor = enum(u8) { top, middle, bottom };
pub const ListKind = enum(u8) { none, bullet, number, square, letter, check };

pub const RunStyle = struct {
    font: FontName = FontName.of("Lato"),
    size: f32 = 24,
    bold: bool = false,
    italic: bool = false,
    underline: bool = false,
    strike: bool = false,
    color: u32 = 0xFF0F172A,
    spacing: f32 = 0,

    pub fn same(self: *const RunStyle, o: *const RunStyle) bool {
        return self.font.eql(&o.font) and self.size == o.size and self.bold == o.bold and
            self.italic == o.italic and self.underline == o.underline and self.strike == o.strike and
            self.color == o.color and self.spacing == o.spacing;
    }
};

pub const Run = struct {
    start: u32 = 0,
    len: u32 = 0,
    style: RunStyle = .{},
};

pub const Link = struct {
    start: u32 = 0,
    len: u32 = 0,
    url: std.ArrayListUnmanaged(u8) = .{},
};

pub const Text = struct {
    text: std.ArrayListUnmanaged(u8) = .{},
    runs: std.ArrayListUnmanaged(Run) = .{},
    links: std.ArrayListUnmanaged(Link) = .{},
    @"align": Align = .left,
    anchor: Anchor = .top,
    line_height: f32 = 1.25,
    list: ListKind = .none,
    auto_height: bool = true,
    /// The box hugs its longest line and grows as text is typed (a new box,
    /// as in Canva); dragging its width turns it into a fixed width that wraps.
    auto_width: bool = false,
    base: RunStyle = .{},

    pub fn deinit(self: *Text, a: std.mem.Allocator) void {
        self.text.deinit(a);
        self.runs.deinit(a);
        for (self.links.items) |*l| l.url.deinit(a);
        self.links.deinit(a);
        self.* = undefined;
    }

    pub fn clone(self: *const Text, a: std.mem.Allocator) !Text {
        var out: Text = self.*;
        out.text = .{};
        out.runs = .{};
        out.links = .{};
        errdefer out.deinit(a);
        try out.text.appendSlice(a, self.text.items);
        try out.runs.appendSlice(a, self.runs.items);
        for (self.links.items) |l| {
            var copy: Link = .{ .start = l.start, .len = l.len };
            try copy.url.appendSlice(a, l.url.items);
            out.links.append(a, copy) catch |err| {
                copy.url.deinit(a);
                return err;
            };
        }
        return out;
    }

    pub fn str(self: *const Text) []const u8 {
        return self.text.items;
    }
};

pub const Fit = enum(u8) { cover, contain, stretch };

pub const Image = struct {
    asset: AssetName = .{},
    natural_w: f32 = 0,
    natural_h: f32 = 0,
    fit: Fit = .cover,
    focus_x: f32 = 0.5,
    focus_y: f32 = 0.5,
};

pub const Svg = struct {
    source: std.ArrayListUnmanaged(u8) = .{},
    color: u32 = 0xFF0F172A,
    /// The drawing's own line thickness (its viewBox units), set from the
    /// element bar or by the assistant; negative keeps the markup's.
    stroke_width: f32 = -1,

    pub fn strokeSet(self: *const Svg) bool {
        return self.stroke_width >= 0;
    }

    pub fn deinit(self: *Svg, a: std.mem.Allocator) void {
        self.source.deinit(a);
        self.* = undefined;
    }

    pub fn clone(self: *const Svg, a: std.mem.Allocator) !Svg {
        var out: Svg = .{ .color = self.color, .stroke_width = self.stroke_width };
        try out.source.appendSlice(a, self.source.items);
        return out;
    }
};

pub const Cell = struct {
    text: Text = .{},
    fill: u32 = 0,
    pad: f32 = 8,
    valign: Anchor = .middle,
    col_span: u8 = 1,
    row_span: u8 = 1,
    merged: bool = false,

    pub fn deinit(self: *Cell, a: std.mem.Allocator) void {
        self.text.deinit(a);
        self.* = undefined;
    }

    pub fn clone(self: *const Cell, a: std.mem.Allocator) !Cell {
        var out: Cell = self.*;
        out.text = try self.text.clone(a);
        return out;
    }
};

pub const Table = struct {
    rows: u16 = 0,
    cols: u16 = 0,
    col_w: std.ArrayListUnmanaged(f32) = .{},
    row_h: std.ArrayListUnmanaged(f32) = .{},
    cells: std.ArrayListUnmanaged(Cell) = .{},
    grid: Line = .{ .width = 1, .color = 0xFFCBD5E1 },

    pub fn cell(self: *Table, r: usize, c: usize) *Cell {
        return &self.cells.items[r * self.cols + c];
    }

    pub fn cellConst(self: *const Table, r: usize, c: usize) *const Cell {
        return &self.cells.items[r * self.cols + c];
    }

    pub fn deinit(self: *Table, a: std.mem.Allocator) void {
        self.col_w.deinit(a);
        self.row_h.deinit(a);
        for (self.cells.items) |*c| c.deinit(a);
        self.cells.deinit(a);
        self.* = undefined;
    }

    pub fn clone(self: *const Table, a: std.mem.Allocator) !Table {
        var out: Table = .{ .rows = self.rows, .cols = self.cols, .grid = self.grid };
        errdefer out.deinit(a);
        try out.col_w.appendSlice(a, self.col_w.items);
        try out.row_h.appendSlice(a, self.row_h.items);
        try out.cells.ensureTotalCapacity(a, self.cells.items.len);
        for (self.cells.items) |*c| out.cells.appendAssumeCapacity(try c.clone(a));
        return out;
    }
};

pub const Kind = enum(u8) { text, shape, image, svg, table };

pub const Body = union(Kind) {
    text: Text,
    shape: ShapeKind,
    image: Image,
    svg: Svg,
    table: Table,
};

pub const Element = struct {
    id: u32 = 0,
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
    rot: f32 = 0,
    opacity: f32 = 1,
    locked: bool = false,
    /// Turned off in the layers panel: kept in the deck, drawn nowhere.
    hidden: bool = false,
    fill: Fill = .none,
    borders: Borders = .{},
    radii: Radii = .{},
    shadow: Shadow = .{},
    body: Body = .{ .shape = .rect },

    pub fn kind(self: *const Element) Kind {
        return std.meta.activeTag(self.body);
    }

    pub fn deinit(self: *Element, a: std.mem.Allocator) void {
        switch (self.body) {
            .text => |*t| t.deinit(a),
            .svg => |*s| s.deinit(a),
            .table => |*t| t.deinit(a),
            .shape, .image => {},
        }
        self.* = undefined;
    }

    pub fn clone(self: *const Element, a: std.mem.Allocator) !Element {
        var out: Element = self.*;
        out.body = switch (self.body) {
            .text => |*t| .{ .text = try t.clone(a) },
            .svg => |*s| .{ .svg = try s.clone(a) },
            .table => |*t| .{ .table = try t.clone(a) },
            .shape => |k| .{ .shape = k },
            .image => |i| .{ .image = i },
        };
        return out;
    }

    pub fn center(self: *const Element) [2]f32 {
        return .{ self.x + self.w / 2, self.y + self.h / 2 };
    }
};

pub const Background = union(enum) {
    theme,
    solid: u32,
    gradient: Gradient,
    image: AssetName,
};

pub const Slide = struct {
    id: SlideId = .{},
    bg: Background = .theme,
    elements: std.ArrayListUnmanaged(Element) = .{},
    next_id: u32 = 1,

    pub fn deinit(self: *Slide, a: std.mem.Allocator) void {
        for (self.elements.items) |*e| e.deinit(a);
        self.elements.deinit(a);
        self.* = undefined;
    }

    pub fn clone(self: *const Slide, a: std.mem.Allocator) !Slide {
        var out: Slide = .{ .id = self.id, .bg = self.bg, .next_id = self.next_id };
        errdefer out.deinit(a);
        try out.elements.ensureTotalCapacity(a, self.elements.items.len);
        for (self.elements.items) |*e| out.elements.appendAssumeCapacity(try e.clone(a));
        return out;
    }

    pub fn find(self: *Slide, id: u32) ?*Element {
        for (self.elements.items) |*e| if (e.id == id) return e;
        return null;
    }

    pub fn indexOf(self: *const Slide, id: u32) ?usize {
        for (self.elements.items, 0..) |*e, i| if (e.id == id) return i;
        return null;
    }

    pub fn newId(self: *Slide) u32 {
        const id = self.next_id;
        self.next_id += 1;
        return id;
    }
};

pub const Theme = struct {
    bg: u32 = 0xFFFFFFFF,
    ink: u32 = 0xFF0F172A,
    font: FontName = FontName.of("Lato"),
};

pub const RecentColors = struct {
    items: [max_recent_colors]u32 = [_]u32{0} ** max_recent_colors,
    len: u8 = 0,

    pub fn slice(self: *const RecentColors) []const u32 {
        return self.items[0..self.len];
    }

    /// Puts an opaque color first, moving it up if it was already in the list.
    /// Returns false when the list did not change.
    pub fn remember(self: *RecentColors, c: u32) bool {
        const v = c | 0xFF000000;
        if (self.len > 0 and self.items[0] == v) return false;
        var i: usize = 0;
        while (i < self.len and self.items[i] != v) i += 1;
        if (i == self.len) {
            if (self.len < max_recent_colors) self.len += 1;
            i = self.len - 1;
        }
        while (i > 0) : (i -= 1) self.items[i] = self.items[i - 1];
        self.items[0] = v;
        return true;
    }
};

pub const Deck = struct {
    a: std.mem.Allocator,
    id: DeckId = .{},
    title: std.ArrayListUnmanaged(u8) = .{},
    version: u32 = 0,
    canvas_w: f32 = canvas_w,
    canvas_h: f32 = canvas_h,
    theme: Theme = .{},
    slides: std.ArrayListUnmanaged(Slide) = .{},
    next_slide: u32 = 1,
    recent_colors: RecentColors = .{},

    pub fn init(a: std.mem.Allocator) Deck {
        return .{ .a = a };
    }

    pub fn deinit(self: *Deck) void {
        self.title.deinit(self.a);
        for (self.slides.items) |*s| s.deinit(self.a);
        self.slides.deinit(self.a);
        self.* = undefined;
    }

    pub fn clone(self: *const Deck, a: std.mem.Allocator) !Deck {
        var out: Deck = .{
            .a = a,
            .id = self.id,
            .version = self.version,
            .canvas_w = self.canvas_w,
            .canvas_h = self.canvas_h,
            .theme = self.theme,
            .next_slide = self.next_slide,
            .recent_colors = self.recent_colors,
        };
        errdefer out.deinit();
        try out.title.appendSlice(a, self.title.items);
        try out.slides.ensureTotalCapacity(a, self.slides.items.len);
        for (self.slides.items) |*s| out.slides.appendAssumeCapacity(try s.clone(a));
        return out;
    }

    pub fn setTitle(self: *Deck, text: []const u8) !void {
        self.title.clearRetainingCapacity();
        try self.title.appendSlice(self.a, text);
    }

    pub fn newSlideId(self: *Deck) SlideId {
        var buf: [16]u8 = undefined;
        while (true) {
            const text = std.fmt.bufPrint(&buf, "s{d}", .{self.next_slide}) catch unreachable;
            self.next_slide += 1;
            if (self.slideIndex(text) == null) return SlideId.of(text);
        }
    }

    pub fn slideIndex(self: *const Deck, id: []const u8) ?usize {
        for (self.slides.items, 0..) |*s, i| if (s.id.eqlText(id)) return i;
        return null;
    }

    pub fn background(self: *const Deck, slide: *const Slide) Background {
        return switch (slide.bg) {
            .theme => .{ .solid = self.theme.bg },
            else => slide.bg,
        };
    }
};

pub fn validId(id: []const u8) bool {
    if (id.len == 0 or id.len > 64) return false;
    for (id, 0..) |c, i| {
        const ok = (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or (i > 0 and (c == '-' or c == '_'));
        if (!ok) return false;
    }
    return true;
}

fn foldLatin(second: u8) u8 {
    return switch (second) {
        0x80...0x85, 0xA0...0xA5 => 'a',
        0x88...0x8B, 0xA8...0xAB => 'e',
        0x8C...0x8F, 0xAC...0xAF => 'i',
        0x92...0x96, 0xB2...0xB6 => 'o',
        0x99...0x9C, 0xB9...0xBC => 'u',
        0x91, 0xB1 => 'n',
        0x87, 0xA7 => 'c',
        else => ' ',
    };
}

pub fn slugify(out: []u8, title: []const u8) []const u8 {
    var n: usize = 0;
    var dash = false;
    var i: usize = 0;
    while (i < title.len) : (i += 1) {
        if (n >= out.len) break;
        var c = title[i];
        if (c == 0xC3 and i + 1 < title.len) {
            i += 1;
            c = foldLatin(title[i]);
        }
        const lower = std.ascii.toLower(c);
        if ((lower >= 'a' and lower <= 'z') or (lower >= '0' and lower <= '9')) {
            if (dash and n > 0 and n < out.len) {
                out[n] = '-';
                n += 1;
                if (n >= out.len) break;
            }
            out[n] = lower;
            n += 1;
            dash = false;
        } else dash = true;
    }
    if (n == 0) {
        const fallback = "presentacion";
        const m = @min(fallback.len, out.len);
        @memcpy(out[0..m], fallback[0..m]);
        return out[0..m];
    }
    return out[0..n];
}

pub fn outline(kind: ShapeKind, out: *[24][2]f32) []const [2]f32 {
    const pts: []const [2]f32 = switch (kind) {
        .rect, .ellipse, .line => &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } },
        .triangle => &.{ .{ 0.5, 0 }, .{ 1, 1 }, .{ 0, 1 } },
        .right_triangle => &.{ .{ 0, 0 }, .{ 1, 1 }, .{ 0, 1 } },
        .diamond => &.{ .{ 0.5, 0 }, .{ 1, 0.5 }, .{ 0.5, 1 }, .{ 0, 0.5 } },
        .arrow_right => &.{ .{ 0, 0.25 }, .{ 0.6, 0.25 }, .{ 0.6, 0 }, .{ 1, 0.5 }, .{ 0.6, 1 }, .{ 0.6, 0.75 }, .{ 0, 0.75 } },
        .chevron => &.{ .{ 0, 0 }, .{ 0.7, 0 }, .{ 1, 0.5 }, .{ 0.7, 1 }, .{ 0, 1 }, .{ 0.3, 0.5 } },
        .pentagon, .hexagon, .octagon, .star, .heart => blk: {
            var n: usize = 0;
            switch (kind) {
                .pentagon, .hexagon, .octagon => {
                    const sides: usize = switch (kind) {
                        .pentagon => 5,
                        .hexagon => 6,
                        else => 8,
                    };
                    const start: f32 = switch (kind) {
                        .pentagon => -std.math.pi / 2.0,
                        .hexagon => 0,
                        else => std.math.pi / 8.0,
                    };
                    for (0..sides) |i| {
                        const t = start + @as(f32, @floatFromInt(i)) * 2 * std.math.pi / @as(f32, @floatFromInt(sides));
                        out[n] = .{ 0.5 + 0.5 * @cos(t), 0.5 + 0.5 * @sin(t) };
                        n += 1;
                    }
                },
                .star => {
                    for (0..10) |i| {
                        const t = -std.math.pi / 2.0 + @as(f32, @floatFromInt(i)) * std.math.pi / 5.0;
                        const r: f32 = if (i % 2 == 0) 0.5 else 0.2;
                        out[n] = .{ 0.5 + r * @cos(t), 0.5 + r * @sin(t) + 0.03 };
                        n += 1;
                    }
                },
                else => {
                    for (0..24) |i| {
                        const t = @as(f32, @floatFromInt(i)) * 2 * std.math.pi / 24.0;
                        const x = 16 * std.math.pow(f32, @sin(t), 3);
                        const y = 13 * @cos(t) - 5 * @cos(2 * t) - 2 * @cos(3 * t) - @cos(4 * t);
                        out[n] = .{ 0.5 + x / 34.0, 0.45 - y / 32.0 };
                        n += 1;
                    }
                },
            }
            var x0: f32 = 1;
            var y0: f32 = 1;
            var x1: f32 = 0;
            var y1: f32 = 0;
            for (out[0..n]) |p| {
                x0 = @min(x0, p[0]);
                y0 = @min(y0, p[1]);
                x1 = @max(x1, p[0]);
                y1 = @max(y1, p[1]);
            }
            for (out[0..n]) |*p| p.* = .{ (p[0] - x0) / @max(x1 - x0, 1e-6), (p[1] - y0) / @max(y1 - y0, 1e-6) };
            break :blk out[0..n];
        },
    };
    if (pts.ptr != @as([*]const [2]f32, out)) @memcpy(out[0..pts.len], pts);
    return out[0..pts.len];
}

pub fn argbToRgbHex(c: u32, out: *[6]u8) []const u8 {
    const hex = "0123456789ABCDEF";
    const rgb = c & 0xFFFFFF;
    var i: usize = 0;
    while (i < 6) : (i += 1) {
        const shift: u5 = @intCast(20 - i * 4);
        out[i] = hex[(rgb >> shift) & 0xF];
    }
    return out[0..6];
}

pub fn alphaOf(c: u32) f32 {
    return @as(f32, @floatFromInt(c >> 24)) / 255.0;
}

test "outline of every shape stays in the unit box" {
    var buf: [24][2]f32 = undefined;
    inline for (@typeInfo(ShapeKind).@"enum".fields) |f| {
        const pts = outline(@enumFromInt(f.value), &buf);
        try std.testing.expect(pts.len >= 3);
        for (pts) |p| {
            try std.testing.expect(p[0] >= -1e-4 and p[0] <= 1 + 1e-4);
            try std.testing.expect(p[1] >= -1e-4 and p[1] <= 1 + 1e-4);
        }
    }
}

test "deck clone is deep and frees cleanly" {
    const a = std.testing.allocator;
    var d = Deck.init(a);
    defer d.deinit();
    try d.setTitle("Prueba");
    var s: Slide = .{ .id = d.newSlideId() };
    var t: Text = .{};
    try t.text.appendSlice(a, "Hola");
    try t.runs.append(a, .{ .start = 0, .len = 4 });
    try s.elements.append(a, .{ .id = s.newId(), .w = 100, .h = 40, .body = .{ .text = t } });
    try d.slides.append(a, s);
    var c = try d.clone(a);
    defer c.deinit();
    try std.testing.expectEqualStrings("Hola", c.slides.items[0].elements.items[0].body.text.str());
    try std.testing.expectEqualStrings("s1", c.slides.items[0].id.slice());
}

test "slugify keeps lowercase ascii words joined by dashes" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("informe-de-practica-2026", slugify(&buf, "Informe de práctica 2026"));
    try std.testing.expect(validId(slugify(&buf, "  ")));
}
