const std = @import("std");
const model = @import("model.zig");
const Attr = model.Attr;
const Pos = model.Pos;

pub const page_w: f32 = 816;
pub const page_h: f32 = 1056;
pub const margin: f32 = 96;
pub const content_w: f32 = page_w - 2 * margin;
pub const page_gap: f32 = 28;
pub const top_pad: f32 = 12;
pub const bottom_pad: f32 = 40;

pub const indent_step: f32 = 36;
pub const list_pad: f32 = 28;
pub const toc_number_w: f32 = 44;

pub fn blockLeft(b: *const model.Block) f32 {
    return @as(f32, @floatFromInt(b.indent)) * indent_step + (if (b.list != .none) list_pad else 0);
}

pub fn blockAvail(b: *const model.Block) f32 {
    return content_w - blockLeft(b) - (if (b.toc > 0) toc_number_w else 0);
}

pub const Metrics = struct { ascent: f32, descent: f32 };

pub const Measure = struct {
    ctx: ?*anyopaque,
    advance: *const fn (ctx: ?*anyopaque, cp: u21, attr: Attr) f32,
    metrics: *const fn (ctx: ?*anyopaque, attr: Attr) Metrics,
    image: *const fn (ctx: ?*anyopaque, img: u16) [2]f32,
};

pub const Line = struct {
    block: u32,
    start: u32,
    end: u32,
    x: f32,
    y: f32,
    h: f32,
    ascent: f32,
    w: f32,
    page: u32,
    last: bool,
};

pub fn pageTop(page: u32) f32 {
    return top_pad + @as(f32, @floatFromInt(page)) * (page_h + page_gap);
}

fn spaceBefore(kind: model.Kind) f32 {
    return switch (kind) {
        .normal => 0,
        .h1 => 18,
        .h2 => 14,
        .h3 => 10,
    };
}

fn spaceAfter(kind: model.Kind) f32 {
    return switch (kind) {
        .normal => 10,
        else => 6,
    };
}

pub const Layout = struct {
    a: std.mem.Allocator,
    lines: std.ArrayListUnmanaged(Line) = .{},
    xs: std.ArrayListUnmanaged(f32) = .{},
    base: std.ArrayListUnmanaged(u32) = .{},
    pages: u32 = 1,
    height: f32 = 0,
    version: u64 = 0,

    pub fn deinit(self: *Layout) void {
        self.lines.deinit(self.a);
        self.xs.deinit(self.a);
        self.base.deinit(self.a);
    }

    pub fn x(self: *const Layout, block: usize, off: usize) f32 {
        return self.xs.items[self.base.items[block] + off];
    }

    pub fn build(self: *Layout, doc: *model.Doc, m: Measure) !void {
        self.lines.clearRetainingCapacity();
        self.xs.clearRetainingCapacity();
        self.base.clearRetainingCapacity();
        var page: u32 = 0;
        var y = pageTop(0) + margin;
        var first_on_page = true;
        for (doc.blocks.items, 0..) |*b, bi| {
            try self.base.append(self.a, @intCast(self.xs.items.len));
            const base: usize = self.xs.items.len;
            try self.xs.appendNTimes(self.a, 0, b.len() + 1);
            const xs = self.xs.items[base..];
            if (b.page_break and bi > 0) {
                page += 1;
                y = pageTop(page) + margin;
                first_on_page = true;
            }
            if (!first_on_page) y += spaceBefore(b.kind);
            const t = b.text.items;
            const left = blockLeft(b);
            const avail = blockAvail(b);
            const factor = model.spacings[b.spacing] / model.spacings[1];
            var start: usize = 0;
            var pen: f32 = 0;
            var brk: usize = 0;
            var pen_brk: f32 = 0;
            var i: usize = 0;
            while (true) {
                var line_end: ?usize = null;
                if (i >= t.len) {
                    line_end = t.len;
                } else {
                    const l = @min(model.utf8Len(t[i]), t.len - i);
                    const adv = charAdvance(m, t[i .. i + l], b.attrs.items[i]);
                    if (pen + adv > avail and i > start and t[i] != ' ') {
                        if (brk > start) {
                            line_end = brk;
                        } else {
                            line_end = i;
                        }
                    } else {
                        for (0..l) |j| xs[i + j] = pen;
                        pen += adv;
                        i += l;
                        if (t[i - l] == ' ') {
                            brk = i;
                            pen_brk = pen;
                        }
                        continue;
                    }
                }
                const end = line_end.?;
                const last = end >= t.len;
                if (last) xs[t.len] = pen;
                const w: f32 = if (end == i) pen else xs[end];
                var trim = end;
                while (trim > start and t[trim - 1] == ' ') trim -= 1;
                const wt = if (trim == end) w else xs[trim];
                var mt = lineMetrics(m, b, start, end);
                const extra_h = (mt[0] + mt[1]) * (factor - 1);
                mt[0] += extra_h / 2;
                mt[1] += extra_h / 2;
                if (y + mt[0] + mt[1] > pageTop(page) + page_h - margin and !first_on_page) {
                    page += 1;
                    y = pageTop(page) + margin;
                }
                const lx: f32 = left + switch (b.alignment) {
                    .left, .justify => 0,
                    .center => @max(0, (avail - wt) / 2),
                    .right => @max(0, avail - wt),
                };
                var lw = wt;
                if (b.alignment == .justify and !last and wt < avail) {
                    var spaces: usize = 0;
                    for (t[start..trim]) |c| {
                        if (c == ' ') spaces += 1;
                    }
                    if (spaces > 0) {
                        const extra = (avail - wt) / @as(f32, @floatFromInt(spaces));
                        var add: f32 = 0;
                        var k = start;
                        while (k < end) : (k += 1) {
                            xs[k] += add;
                            if (t[k] == ' ' and k < trim) add += extra;
                        }
                        lw = avail;
                    }
                }
                try self.lines.append(self.a, .{
                    .block = @intCast(bi),
                    .start = @intCast(start),
                    .end = @intCast(end),
                    .x = margin + lx,
                    .y = y,
                    .h = mt[0] + mt[1],
                    .ascent = mt[0],
                    .w = lw,
                    .page = page,
                    .last = last,
                });
                y += mt[0] + mt[1];
                first_on_page = false;
                if (last) break;
                const shift = if (end == i) pen else xs[end];
                var k = end;
                while (k < i) : (k += 1) xs[k] -= shift;
                pen -= shift;
                start = end;
                brk = start;
            }
            y += spaceAfter(b.kind);
        }
        self.pages = page + 1;
        self.height = pageTop(self.pages) - page_gap + bottom_pad;
        self.version = doc.version;
    }

    pub fn pageEmpty(self: *const Layout, page: u32) bool {
        var any = false;
        for (self.lines.items) |ln| {
            if (ln.page != page) continue;
            any = true;
            if (ln.end > ln.start) return false;
        }
        return any;
    }

    pub fn pageBlocks(self: *const Layout, page: u32) ?[2]usize {
        var first: ?usize = null;
        var last: usize = 0;
        for (self.lines.items) |ln| {
            if (ln.page != page) continue;
            if (first == null) first = ln.block;
            last = ln.block;
        }
        return if (first) |f| .{ f, last } else null;
    }

    pub fn lineOf(self: *const Layout, pos: Pos) usize {
        var lo: usize = 0;
        var hi: usize = self.lines.items.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const ln = self.lines.items[mid];
            if (ln.block < pos.block or (ln.block == pos.block and ln.end <= pos.off and !ln.last)) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        return @min(lo, self.lines.items.len - 1);
    }

    pub fn caret(self: *const Layout, pos: Pos) struct { x: f32, y: f32, h: f32, line: usize } {
        const li = self.lineOf(pos);
        const ln = self.lines.items[li];
        return .{ .x = ln.x + self.x(pos.block, pos.off), .y = ln.y, .h = ln.h, .line = li };
    }

    pub fn posInLine(self: *const Layout, doc: *model.Doc, li: usize, px: f32) Pos {
        const ln = self.lines.items[li];
        const t = doc.block(ln.block).text.items;
        const lx = px - ln.x;
        var best: usize = ln.start;
        var i: usize = ln.start;
        const stop: usize = if (ln.last) ln.end else ln.end - 1;
        while (i <= stop and i <= t.len) {
            const cur = self.x(ln.block, i);
            if (cur > lx) {
                const prev = self.x(ln.block, best);
                if (lx - prev > cur - lx) best = i;
                break;
            }
            best = i;
            if (i >= t.len) break;
            i += model.utf8Len(t[i]);
        }
        if (!ln.last and best >= ln.end) best = prev: {
            var j = ln.end - 1;
            while (j > ln.start and model.isCont(t[j])) j -= 1;
            break :prev j;
        };
        return .{ .block = ln.block, .off = best };
    }

    pub fn hit(self: *const Layout, doc: *model.Doc, px: f32, py: f32) Pos {
        var li: usize = 0;
        for (self.lines.items, 0..) |ln, i| {
            if (py >= ln.y) li = i;
            if (py < ln.y + ln.h) break;
        }
        return self.posInLine(doc, li, px);
    }
};

fn charAdvance(m: Measure, s: []const u8, attr: Attr) f32 {
    if (s[0] == model.image_char) return m.image(m.ctx, attr.img)[0];
    const cp = std.unicode.utf8Decode(s) catch 0xFFFD;
    return m.advance(m.ctx, cp, attr);
}

fn lineMetrics(m: Measure, b: *model.Block, start: usize, end: usize) [2]f32 {
    var top: f32 = 0;
    var bot: f32 = 0;
    var any = false;
    var i = start;
    while (i < end) : (i += 1) {
        const c = b.text.items[i];
        if (model.isCont(c)) continue;
        const at = b.attrs.items[i];
        if (c == model.image_char) {
            const sz = m.image(m.ctx, at.img);
            top = @max(top, sz[1] + 4);
            bot = @max(bot, 6);
        } else {
            const mt = m.metrics(m.ctx, at);
            const lead = (mt.ascent + mt.descent) * 0.1;
            top = @max(top, mt.ascent + lead);
            bot = @max(bot, mt.descent + lead);
        }
        any = true;
    }
    if (!any) {
        const at = if (start < b.len()) b.attrs.items[start] else if (start > 0) b.attrs.items[start - 1] else model.kindAttr(b.kind);
        const mt = m.metrics(m.ctx, at);
        const lead = (mt.ascent + mt.descent) * 0.1;
        return .{ mt.ascent + lead, mt.descent + lead };
    }
    return .{ top, bot };
}

fn testAdvance(_: ?*anyopaque, _: u21, attr: Attr) f32 {
    return @as(f32, @floatFromInt(attr.size)) * 0.5;
}

fn testMetrics(_: ?*anyopaque, attr: Attr) Metrics {
    const s: f32 = @floatFromInt(attr.size);
    return .{ .ascent = s * 0.8, .descent = s * 0.2 };
}

fn testImage(_: ?*anyopaque, _: u16) [2]f32 {
    return .{ 100, 50 };
}

const test_measure = Measure{ .ctx = null, .advance = testAdvance, .metrics = testMetrics, .image = testImage };

test "wrap and caret" {
    const a = std.testing.allocator;
    var d = try model.Doc.init(a);
    defer d.deinit();
    var words: [120]u8 = undefined;
    for (&words, 0..) |*c, i| c.* = if (i % 6 == 5) ' ' else 'a';
    _ = try d.insertPlain(.{}, &words, .{});
    _ = try d.insertPlain(d.endPos(), "\nfin", .{});
    var lay = Layout{ .a = a };
    defer lay.deinit();
    try lay.build(&d, test_measure);
    try std.testing.expectEqual(@as(usize, 3), lay.lines.items.len);
    const l0 = lay.lines.items[0];
    try std.testing.expect(l0.w <= content_w);
    try std.testing.expectEqual(@as(u32, 78), l0.end);
    const c = lay.caret(.{ .block = 0, .off = 78 });
    try std.testing.expectEqual(@as(usize, 1), c.line);
    try std.testing.expectEqual(margin, c.x);
    const back = lay.hit(&d, margin + 9, lay.lines.items[1].y + 2);
    try std.testing.expectEqual(@as(usize, 79), back.off);
    const endc = lay.caret(.{ .block = 1, .off = 3 });
    try std.testing.expectEqual(margin + 24, endc.x);
}

test "long word breaks by letter" {
    const a = std.testing.allocator;
    var d = try model.Doc.init(a);
    defer d.deinit();
    const long = "b" ** 100;
    _ = try d.insertPlain(.{}, long, .{});
    var lay = Layout{ .a = a };
    defer lay.deinit();
    try lay.build(&d, test_measure);
    try std.testing.expectEqual(@as(usize, 2), lay.lines.items.len);
    try std.testing.expectEqual(@as(u32, 78), lay.lines.items[0].end);
    try std.testing.expectEqual(@as(f32, 0), lay.x(0, 78));
    try std.testing.expectEqual(@as(f32, 8), lay.x(0, 79));
    try std.testing.expectEqual(@as(f32, 22 * 8), lay.x(0, 100));
}

test "pagination" {
    const a = std.testing.allocator;
    var d = try model.Doc.init(a);
    defer d.deinit();
    var p = model.Pos{};
    for (0..60) |_| p = try d.insertPlain(p, "linea\n", .{});
    var lay = Layout{ .a = a };
    defer lay.deinit();
    try lay.build(&d, test_measure);
    try std.testing.expect(lay.pages >= 2);
    for (lay.lines.items) |ln| {
        try std.testing.expect(ln.y + ln.h <= pageTop(ln.page) + page_h - margin + 0.01);
    }
}

test "page break starts a new page" {
    const a = std.testing.allocator;
    var d = try model.Doc.init(a);
    defer d.deinit();
    const p = try d.insertPlain(.{}, "uno", .{});
    _ = try d.insertPageBreak(p);
    _ = try d.appendPage();
    var lay = Layout{ .a = a };
    defer lay.deinit();
    try lay.build(&d, test_measure);
    try std.testing.expectEqual(@as(u32, 3), lay.pages);
    try std.testing.expect(!lay.pageEmpty(0));
    try std.testing.expect(lay.pageEmpty(2));
    const r = lay.pageBlocks(2).?;
    try std.testing.expectEqual(@as(usize, 2), r[0]);
}
