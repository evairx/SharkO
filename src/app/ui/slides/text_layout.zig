const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const model = motor.deck.model;
const ops = motor.deck.ops;
const state = @import("state.zig");
const fontface = @import("fontface.zig");
const SlidesState = state.SlidesState;

pub const no_run: u16 = std.math.maxInt(u16);

pub const Glyph = struct {
    byte: u32 = 0,
    cp: u21 = 0,
    x: f32 = 0,
    adv: f32 = 0,
    run: u16 = 0,
};

pub const Line = struct {
    start: u32 = 0,
    end: u32 = 0,
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
    base: f32 = 0,
    first: u32 = 0,
    count: u32 = 0,
    lead: bool = false,
    number: u16 = 0,
    size: f32 = 0,
    indent: f32 = 0,
};

pub const Caret = struct { x: f32 = 0, y: f32 = 0, h: f32 = 0 };

pub const Layout = struct {
    glyphs: std.ArrayListUnmanaged(Glyph) = .{},
    lines: std.ArrayListUnmanaged(Line) = .{},
    width: f32 = 0,
    height: f32 = 0,
    revision: u64 = 0,

    pub fn deinit(self: *Layout, a: std.mem.Allocator) void {
        self.glyphs.deinit(a);
        self.lines.deinit(a);
    }
};

const Entry = struct {
    layout: Layout = .{},
    hash: u64 = 0,
    used: u64 = 0,
};

pub const Cache = struct {
    a: std.mem.Allocator = undefined,
    map: std.AutoHashMapUnmanaged(u64, *Entry) = .{},
    frame: u64 = 0,
    inited: bool = false,

    pub fn init(self: *Cache, a: std.mem.Allocator) void {
        self.* = .{ .a = a, .inited = true };
    }

    pub fn deinit(self: *Cache) void {
        if (!self.inited) return;
        self.clear();
        self.map.deinit(self.a);
        self.inited = false;
    }

    pub fn clear(self: *Cache) void {
        if (!self.inited) return;
        var it = self.map.valueIterator();
        while (it.next()) |en| {
            en.*.layout.deinit(self.a);
            self.a.destroy(en.*);
        }
        self.map.clearRetainingCapacity();
    }

    pub fn tick(self: *Cache) void {
        self.frame +%= 1;
        if (self.map.count() > 384) self.sweep();
    }

    fn sweep(self: *Cache) void {
        var old: [64]u64 = undefined;
        var n: usize = 0;
        var it = self.map.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.*.used + 240 > self.frame) continue;
            old[n] = kv.key_ptr.*;
            n += 1;
            if (n == old.len) break;
        }
        for (old[0..n]) |key| {
            if (self.map.fetchRemove(key)) |kv| {
                kv.value.layout.deinit(self.a);
                self.a.destroy(kv.value);
            }
        }
    }
};

const Target = struct { text: *const model.Text, width: f32 };

fn target(e: *const model.Element, cell: ?ops.CellRef) ?Target {
    switch (e.body) {
        .text => |*t| return .{ .text = t, .width = @max(e.w, 1) },
        .table => |*t| {
            const c = cell orelse return null;
            if (c.r >= t.rows or c.c >= t.cols) return null;
            const ce = t.cellConst(c.r, c.c);
            if (ce.merged) return null;
            const b = ops.tableCellBox(e, c.r, c.c);
            return .{ .text = &ce.text, .width = @max(b.w() - 2 * ce.pad, 1) };
        },
        else => return null,
    }
}

fn keyOf(sl: *const model.Slide, id: u32, cell: ?ops.CellRef) u64 {
    var h = std.hash.Wyhash.init(0x51de);
    h.update(sl.id.slice());
    h.update(std.mem.asBytes(&id));
    if (cell) |c| {
        const rc = [2]u32{ @intCast(c.r), @intCast(c.c) };
        h.update(std.mem.asBytes(&rc));
    }
    return h.final();
}

fn hashStyle(h: *std.hash.Wyhash, st: *const model.RunStyle) void {
    h.update(st.font.slice());
    const flags = [4]bool{ st.bold, st.italic, st.underline, st.strike };
    h.update(std.mem.asBytes(&flags));
    const nums = [3]u32{ @bitCast(st.size), st.color, @bitCast(st.spacing) };
    h.update(std.mem.asBytes(&nums));
}

fn contentHash(s: *SlidesState, t: *const model.Text, width: f32) u64 {
    var h = std.hash.Wyhash.init(0x7e47);
    h.update(t.text.items);
    for (t.runs.items) |*r| {
        const span = [2]u32{ r.start, r.len };
        h.update(std.mem.asBytes(&span));
        hashStyle(&h, &r.style);
    }
    hashStyle(&h, &t.base);
    const misc = [5]u32{ @intFromEnum(t.@"align"), @bitCast(t.line_height), @intFromEnum(t.list), @bitCast(width), @intFromBool(s.fonts.ready()) };
    h.update(std.mem.asBytes(&misc));
    return h.final() | 1;
}

pub fn forElement(s: *SlidesState, sl: *const model.Slide, e: *const model.Element, cell: ?ops.CellRef) ?*const Layout {
    const ts = s.ts orelse return null;
    const c = &s.painter.layouts;
    if (!c.inited) return null;
    const tg = target(e, cell) orelse return null;
    const key = keyOf(sl, e.id, cell);
    const hv = contentHash(s, tg.text, tg.width);
    const gop = c.map.getOrPut(c.a, key) catch return null;
    if (!gop.found_existing) {
        const en = c.a.create(Entry) catch {
            _ = c.map.remove(key);
            return null;
        };
        en.* = .{};
        gop.value_ptr.* = en;
    }
    const en = gop.value_ptr.*;
    en.used = c.frame;
    if (en.hash != hv) {
        build(&en.layout, c.a, s, ts, tg.text, tg.width);
        en.hash = hv;
        en.layout.revision +%= 1;
    }
    return &en.layout;
}

pub fn of(s: *SlidesState, id: u32, cell: ?ops.CellRef) ?*const Layout {
    const sl = s.slide() orelse return null;
    const e = sl.find(id) orelse return null;
    return forElement(s, sl, e, cell);
}

pub fn styleOf(t: *const model.Text, run: u16) *const model.RunStyle {
    if (run == no_run or run >= t.runs.items.len) return &t.base;
    return &t.runs.items[run].style;
}

const RunCursor = struct {
    t: *const model.Text,
    i: usize = 0,

    fn at(self: *RunCursor, byte: u32) u16 {
        const runs = self.t.runs.items;
        if (runs.len == 0) return no_run;
        if (self.i >= runs.len or runs[self.i].start > byte) self.i = 0;
        while (self.i + 1 < runs.len and byte >= runs[self.i].start + runs[self.i].len) self.i += 1;
        return @intCast(self.i);
    }
};

const FaceMemo = struct {
    run: u16 = no_run - 1,
    face: fontface.Face = .{},

    fn get(self: *FaceMemo, s: *SlidesState, t: *const model.Text, run: u16) fontface.Face {
        if (run != self.run) {
            self.run = run;
            self.face = fontface.resolve(s, styleOf(t, run));
        }
        return self.face;
    }
};

const Ctx = struct {
    out: *Layout,
    a: std.mem.Allocator,
    s: *SlidesState,
    ts: *ui.Typesetter,
    t: *const model.Text,
    width: f32,
    y: f32 = 0,
    max_w: f32 = 0,
    memo: FaceMemo = .{},
};

pub fn build(out: *Layout, a: std.mem.Allocator, s: *SlidesState, ts: *ui.Typesetter, t: *const model.Text, width: f32) void {
    out.glyphs.clearRetainingCapacity();
    out.lines.clearRetainingCapacity();
    var cx = Ctx{ .out = out, .a = a, .s = s, .ts = ts, .t = t, .width = @max(width, 1) };
    const bytes = t.text.items;
    var cur = RunCursor{ .t = t };
    var ps: usize = 0;
    var number: u16 = 0;
    while (true) {
        const pe = std.mem.indexOfScalarPos(u8, bytes, ps, '\n') orelse bytes.len;
        const listed = t.list != .none and pe > ps;
        if (listed) number +%= 1;
        paragraph(&cx, &cur, @intCast(ps), @intCast(pe), listed, number);
        if (pe >= bytes.len) break;
        ps = pe + 1;
    }
    out.width = cx.max_w;
    out.height = cx.y;
}

fn paragraph(cx: *Ctx, cur: *RunCursor, ps: u32, pe: u32, listed: bool, number: u16) void {
    const out = cx.out;
    const bytes = cx.t.text.items;
    const g0: u32 = @intCast(out.glyphs.items.len);
    var i: usize = ps;
    while (i < pe) {
        const l = std.unicode.utf8ByteSequenceLength(bytes[i]) catch 1;
        const n = @min(l, pe - i);
        const cp = std.unicode.utf8Decode(bytes[i .. i + n]) catch 0xFFFD;
        const run = cur.at(@intCast(i));
        const st = styleOf(cx.t, run);
        const face = cx.memo.get(cx.s, cx.t, run);
        const adv = if (cp == '\t')
            fontface.advance(cx.ts, face, ' ', st.size) * 4
        else
            fontface.advance(cx.ts, face, cp, st.size) + st.spacing;
        out.glyphs.append(cx.a, .{ .byte = @intCast(i), .cp = cp, .adv = adv, .run = run }) catch return;
        i += n;
    }
    const g1: u32 = @intCast(out.glyphs.items.len);
    const lead_run = cur.at(ps);
    const indent: f32 = if (listed) styleOf(cx.t, lead_run).size * 1.5 else 0;
    const avail = @max(cx.width - indent, 1);
    if (g0 == g1) {
        emit(cx, g0, g0, ps, pe, indent, avail, true, listed, number, lead_run);
        return;
    }
    var start = g0;
    var lead = true;
    while (start < g1) {
        const stop = wrapEnd(out.glyphs.items, start, g1, avail);
        const end_byte = if (stop < g1) out.glyphs.items[stop].byte else pe;
        emit(cx, start, stop, out.glyphs.items[start].byte, end_byte, indent, avail, stop >= g1, listed and lead, number, lead_run);
        lead = false;
        start = stop;
    }
}

fn wrapEnd(gl: []const Glyph, start: u32, end: u32, avail: f32) u32 {
    var acc: f32 = 0;
    var last_space: ?u32 = null;
    var j = start;
    while (j < end) : (j += 1) {
        const g = gl[j];
        if (g.cp == ' ' or g.cp == '\t') {
            acc += g.adv;
            last_space = j;
            continue;
        }
        if (acc + g.adv > avail and j > start) {
            if (last_space) |sp| return sp + 1;
            return j;
        }
        acc += g.adv;
    }
    return end;
}

fn emit(cx: *Ctx, a: u32, b: u32, start: u32, end: u32, indent: f32, avail: f32, last: bool, lead: bool, number: u16, empty_run: u16) void {
    const out = cx.out;
    const gl = out.glyphs.items[a..b];
    var vis = gl.len;
    while (vis > 0 and (gl[vis - 1].cp == ' ' or gl[vis - 1].cp == '\t')) vis -= 1;
    var content: f32 = 0;
    var spaces: usize = 0;
    for (gl[0..vis]) |g| {
        content += g.adv;
        if (g.cp == ' ') spaces += 1;
    }
    var size: f32 = 0;
    var asc: f32 = 0;
    var desc: f32 = 0;
    var memo_run: u16 = no_run - 1;
    if (gl.len == 0) {
        measure(cx, empty_run, &size, &asc, &desc);
    } else for (gl) |g| {
        if (g.run == memo_run) continue;
        memo_run = g.run;
        measure(cx, g.run, &size, &asc, &desc);
    }
    const lh = if (cx.t.line_height > 0.1) cx.t.line_height else 1.25;
    const h = @max(size * lh, 1);
    const free = @max(avail - content, 0);
    var off: f32 = switch (cx.t.@"align") {
        .center => free / 2,
        .right => free,
        else => 0,
    };
    if (cx.t.@"align" == .right and free == 0) off = 0;
    const extra: f32 = if (cx.t.@"align" == .justify and !last and spaces > 0) free / @as(f32, @floatFromInt(spaces)) else 0;
    var x = indent + off;
    for (out.glyphs.items[a..b], 0..) |*g, k| {
        g.x = x;
        x += g.adv;
        if (extra > 0 and k < vis and g.cp == ' ') x += extra;
    }
    const w = content + if (extra > 0) free else 0;
    out.lines.append(cx.a, .{
        .start = start,
        .end = end,
        .x = indent + off,
        .y = cx.y,
        .w = w,
        .h = h,
        .base = (h - (asc + desc)) / 2 + asc,
        .first = a,
        .count = b - a,
        .lead = lead,
        .number = number,
        .size = size,
        .indent = indent,
    }) catch return;
    cx.y += h;
    cx.max_w = @max(cx.max_w, indent + off + w);
}

fn measure(cx: *Ctx, run: u16, size: *f32, asc: *f32, desc: *f32) void {
    const st = styleOf(cx.t, run);
    const face = cx.memo.get(cx.s, cx.t, run);
    const m = fontface.metrics(cx.ts, face, st.size);
    size.* = @max(size.*, st.size);
    asc.* = @max(asc.*, m.ascent);
    desc.* = @max(desc.*, m.descent);
}

pub fn lineOf(l: *const Layout, byte: u32) usize {
    const lines = l.lines.items;
    if (lines.len == 0) return 0;
    for (lines, 0..) |ln, i| {
        if (i + 1 >= lines.len) return i;
        if (byte < lines[i + 1].start) return i;
        _ = ln;
    }
    return lines.len - 1;
}

pub fn xIn(l: *const Layout, ln: Line, byte: u32) f32 {
    var x = ln.x;
    for (l.glyphs.items[ln.first .. ln.first + ln.count]) |g| {
        if (g.byte >= byte) return g.x;
        x = g.x + g.adv;
    }
    return x;
}

pub fn caret(l: *const Layout, byte: u32) Caret {
    if (l.lines.items.len == 0) return .{};
    const ln = l.lines.items[lineOf(l, byte)];
    return .{ .x = xIn(l, ln, byte), .y = ln.y, .h = ln.h };
}

pub fn hit(l: *const Layout, x: f32, y: f32) u32 {
    const lines = l.lines.items;
    if (lines.len == 0) return 0;
    var li = lines.len - 1;
    for (lines, 0..) |ln, i| {
        if (y < ln.y + ln.h) {
            li = i;
            break;
        }
    }
    const ln = lines[li];
    const gs = l.glyphs.items[ln.first .. ln.first + ln.count];
    for (gs) |g| {
        if (x < g.x + g.adv / 2) return g.byte;
    }
    const soft = li + 1 < lines.len and lines[li + 1].start == ln.end;
    if (soft and gs.len > 0 and gs[gs.len - 1].cp == ' ') return gs[gs.len - 1].byte;
    return ln.end;
}

/// The widest an auto-width text box grows by itself before it wraps (the
/// slide less an 80 px margin on each side).
pub const auto_max_w: f32 = model.canvas_w - 160;

/// Fits an element to its content: an auto-width text box hugs its longest
/// line (as in Canva), then an auto-height text box or a table grows to fit.
pub fn fit(s: *SlidesState, e: *model.Element) void {
    _ = fitWithin(s, e, auto_max_w);
}

/// `fit` with an auto-width box allowed to grow up to `max_w`. Returns true
/// when its text needed more than that and wraps there.
pub fn fitWithin(s: *SlidesState, e: *model.Element, max_w: f32) bool {
    const sl = s.slide() orelse return false;
    switch (e.body) {
        .text => |*t| {
            const wrapped = if (t.auto_width) fitWidth(s, sl, e, t, max_w) else false;
            if (!t.auto_height) return wrapped;
            const l = forElement(s, sl, e, null) orelse return wrapped;
            e.h = @max(l.height, 4);
            return wrapped;
        },
        .table => |*t| fitTable(s, sl, e, t),
        else => {},
    }
    return false;
}

/// The width a laid-out text needs: its longest line, trailing spaces
/// included (the caret sits after them while typing), and the biggest size
/// on it (an empty box keeps room for the caret). `wrapped` says a line
/// broke because it was too long, not at a newline.
pub const Natural = struct { w: f32 = 0, size: f32 = 0, wrapped: bool = false };

pub fn natural(l: *const Layout) Natural {
    var out: Natural = .{};
    const lines = l.lines.items;
    for (lines, 0..) |ln, i| {
        var run: f32 = ln.indent;
        for (l.glyphs.items[ln.first .. ln.first + ln.count]) |g| run += g.adv;
        out.w = @max(out.w, run);
        out.size = @max(out.size, ln.size);
        if (i + 1 < lines.len and lines[i + 1].start == ln.end) out.wrapped = true;
    }
    return out;
}

/// The box width for a natural width: 2 px of slack so the same glyphs never
/// wrap, at least room for the caret, at most `max_w`.
pub fn hugWidth(n: Natural, max_w: f32) f32 {
    const least = @max(n.size * 0.6, 4);
    return @min(@max(@ceil(n.w) + 2, least), @max(max_w, least));
}

fn fitWidth(s: *SlidesState, sl: *const model.Slide, e: *model.Element, t: *const model.Text, max_w: f32) bool {
    const old_w = e.w;
    e.w = @max(max_w, 1);
    const l = forElement(s, sl, e, null) orelse {
        e.w = old_w;
        return false;
    };
    const n = natural(l);
    const nw = hugWidth(n, max_w);
    // The edge the text is aligned to stays put: a left text grows to the
    // right, a centered one on both sides, a right one to the left.
    switch (t.@"align") {
        .center => e.x += (old_w - nw) / 2,
        .right => e.x += old_w - nw,
        else => {},
    }
    e.w = nw;
    return n.wrapped;
}

fn fitTable(s: *SlidesState, sl: *const model.Slide, e: *model.Element, t: *model.Table) void {
    if (t.rows == 0 or t.cols == 0) return;
    var sw: f32 = 0;
    for (t.col_w.items) |v| sw += v;
    var sh: f32 = 0;
    for (t.row_h.items) |v| sh += v;
    if (sw <= 0 or sh <= 0) return;
    const kw = e.w / sw;
    const kh = e.h / sh;
    for (t.col_w.items) |*v| v.* *= kw;
    for (t.row_h.items) |*v| v.* *= kh;
    for (0..t.rows) |r| {
        var need: f32 = 0;
        for (0..t.cols) |c| {
            const ce = t.cellConst(r, c);
            if (ce.merged or ce.row_span > 1) continue;
            const l = forElement(s, sl, e, .{ .r = r, .c = c }) orelse continue;
            need = @max(need, l.height + 2 * ce.pad);
        }
        if (need > t.row_h.items[r]) t.row_h.items[r] = need;
    }
    ops.tableFit(e);
}

test "a soft-wrapped line ends at its own last glyph" {
    const a = std.testing.allocator;
    var l: Layout = .{};
    defer l.deinit(a);
    try l.glyphs.appendSlice(a, &.{
        .{ .byte = 0, .cp = 'a', .x = 0, .adv = 10 },
        .{ .byte = 1, .cp = ' ', .x = 10, .adv = 5 },
        .{ .byte = 2, .cp = 'b', .x = 0, .adv = 10 },
    });
    try l.lines.appendSlice(a, &.{
        .{ .start = 0, .end = 2, .first = 0, .count = 2 },
        .{ .start = 2, .end = 3, .first = 2, .count = 1, .y = 20 },
    });
    try std.testing.expectEqual(@as(f32, 15), xIn(&l, l.lines.items[0], 2));
    try std.testing.expectEqual(@as(f32, 0), xIn(&l, l.lines.items[1], 2));
}

test "an auto-width box hugs its longest line, keeps room for the caret and stops at the cap" {
    const a = std.testing.allocator;
    var l: Layout = .{};
    defer l.deinit(a);
    try l.glyphs.appendSlice(a, &.{
        .{ .byte = 0, .cp = 'H', .x = 0, .adv = 20.4 },
        .{ .byte = 1, .cp = 'i', .x = 20.4, .adv = 8 },
        .{ .byte = 2, .cp = ' ', .x = 28.4, .adv = 9 },
        .{ .byte = 4, .cp = 'X', .x = 0, .adv = 22 },
    });
    try l.lines.appendSlice(a, &.{
        .{ .start = 0, .end = 3, .first = 0, .count = 3, .size = 36 },
        .{ .start = 4, .end = 5, .first = 3, .count = 1, .size = 36 },
    });
    const n = natural(&l);
    try std.testing.expectApproxEqAbs(@as(f32, 37.4), n.w, 0.001);
    try std.testing.expect(!n.wrapped);
    try std.testing.expectEqual(@as(f32, 40), hugWidth(n, 1120));
    try std.testing.expectEqual(@as(f32, 30), hugWidth(n, 30));
    try std.testing.expectApproxEqAbs(@as(f32, 21.6), hugWidth(.{ .w = 0, .size = 36 }, 1120), 0.001);
    l.lines.items[1].start = 3;
    try std.testing.expect(natural(&l).wrapped);
}
