const std = @import("std");
const flow = @import("flow.zig");
const compute_impl = @import("compute.zig");
const flex_sizing = @import("flex_sizing.zig");
const layout = @import("../layout.zig");
const isOutOfFlow = compute_impl.isOutOfFlow;
const applyRelativeAndSticky = compute_impl.applyRelativeAndSticky;
const computeNode = compute_impl.computeNode;
const boxSizes = flow.boxSizes;
const clamp = flow.clamp;
const clearHiddenNode = flow.clearHiddenNode;
const intrinsicMainSize = flex_sizing.intrinsicMainSize;
const resolveFlexibleLengths = flex_sizing.resolveFlexibleLengths;
const justify = flex_sizing.justify;
const gaps = flex_sizing.gaps;
const Opt = layout.Opt;
const SpaceKind = layout.SpaceKind;
const Space = layout.Space;
const Align = layout.Align;
const Style = layout.Style;
const Node = layout.Node;
const scratchAlloc = layout.scratchAlloc;
const vec = layout.vec;
const optv = layout.optv;
const spacev = layout.spacev;
const input = layout.input;

pub const flexItem = struct {
    n: *Node,
    size: optv = .{ .{}, .{} },
    lo: optv = .{ .{}, .{} },
    hi: optv = .{ .{}, .{} },
    pb: vec = .{ 0, 0 },
    margin_start: vec = .{ 0, 0 },
    margin_sum: vec = .{ 0, 0 },
    alignment: Align = .stretch,
    known_cross: Opt = .{},
    cross_avail: Space = .{ .kind = .max_content },
    base: f32 = 0,
    hypo: vec = .{ 0, 0 },
    target: vec = .{ 0, 0 },
    frozen: bool = false,
    violation: f32 = 0,
    offset: vec = .{ 0, 0 },
    min_main_was_styled: bool = false,
    basis_definite: bool = false,
};

pub const flexLine = struct {
    start: usize,
    end: usize,
    cross: f32 = 0,
    offset: f32 = 0,
};

pub fn flexIndefinite(it: *const flexItem, pct: optv, main: usize, cross: usize) [2]bool {
    var d = [2]bool{ false, false };
    d[main] = !pct[main].ok and !it.basis_definite;
    d[cross] = !it.size[cross].ok and it.alignment != .stretch;
    return d;
}

pub fn flex(n: *Node, in: input) vec {
    const st = &n.style;
    const main: usize = if (st.direction == .column) 1 else 0;
    const cross: usize = 1 - main;
    const a = scratchAlloc();

    const bs = boxSizes(n, in);
    const size = bs.size;
    const lo = bs.lo;
    const hi = bs.hi;
    if (size[0].ok and size[1].ok and !in.perform) return .{ size[0].v, size[1].v };
    const pb = st.pb();
    const gap = vec{ st.gap.w, st.gap.h };

    var inner = optv{ .{}, .{} };
    var pct = optv{ .{}, .{} };
    var avail = spacev{ .{ .kind = .max_content }, .{ .kind = .max_content } };
    for (0..2) |ax| {
        if (size[ax].ok) {
            inner[ax] = Opt.some(@max(0, size[ax].v - pb[ax]));
            avail[ax] = Space.definite(inner[ax].v);
            if (!in.indefinite[ax]) pct[ax] = inner[ax];
        } else if (in.avail[ax].kind == .definite) {
            avail[ax] = Space.definite(@max(0, clamp(in.avail[ax].v, lo[ax], hi[ax]) - pb[ax]));
        } else {
            avail[ax] = in.avail[ax];
        }
    }

    var items = std.ArrayListUnmanaged(flexItem){};
    for (n.children.items) |c| {
        if (isOutOfFlow(c.style.position)) continue;
        if (c.style.display == .none) {
            if (in.perform) clearHiddenNode(c);
            continue;
        }
        var it = flexItem{ .n = c };
        initFlexItem(&it, c, st, inner, pct, avail, main, cross);
        items.append(a, it) catch @panic("layout: oom");
    }

    const lines = collectLines(a, items.items, st, size, lo, hi, avail, pb, gap, main);

    var inner_main = inner[main].v;
    if (!inner[main].ok) {
        var outer: f32 = 0;
        if (avail[main].kind == .definite or (st.wrap and avail[main].kind == .min_content)) {
            for (lines.items) |l| {
                var sum: f32 = 0;
                var i = l.start;
                while (i < l.end) : (i += 1) {
                    const it = &items.items[i];
                    var length = it.base;
                    if (it.min_main_was_styled) length = @max(length, it.lo[main].v);
                    if (it.hi[main].ok) length = @min(length, it.hi[main].v);
                    sum += @max(length + it.margin_sum[main], it.pb[main]);
                }
                outer = @max(outer, sum + gaps(gap[main], l.end - l.start));
            }
            outer += pb[main];
            if (lines.items.len > 1 and avail[main].kind == .definite)
                outer = @max(outer, avail[main].v + pb[main]);
        } else {
            outer = intrinsicMainSize(items.items, lines.items, pct, avail, gap, main, cross) + pb[main];
        }
        outer = @max(clamp(outer, lo[main], hi[main]), pb[main]);
        inner_main = outer - pb[main];
    }

    for (lines.items) |l| resolveFlexibleLengths(items.items[l.start..l.end], inner_main, gap[main], main);

    for (items.items) |*it| {
        var k = optv{ .{}, .{} };
        k[main] = Opt.some(it.target[main]);
        k[cross] = it.size[cross];
        if (k[cross].ok) k[cross].v = clamp(k[cross].v, it.lo[cross], it.hi[cross]);
        var sp = spacev{ .{ .kind = .max_content }, .{ .kind = .max_content } };
        sp[main] = Space.definite(it.target[main]);
        sp[cross] = it.cross_avail;
        const indef = flexIndefinite(it, pct, main, cross);
        it.hypo[cross] = computeNode(it.n, .{ .known = k, .parent = pct, .avail = sp, .indefinite = indef })[cross];
    }

    const single = !st.wrap;
    for (lines.items) |*l| {
        if (single and inner[cross].ok) {
            l.cross = inner[cross].v;
            continue;
        }
        var i = l.start;
        while (i < l.end) : (i += 1) {
            l.cross = @max(l.cross, items.items[i].hypo[cross] + items.items[i].margin_sum[cross]);
        }
        if (single) l.cross = clamp(l.cross + pb[cross], lo[cross], hi[cross]) - pb[cross];
    }
    const cross_gaps = gaps(gap[cross], lines.items.len);
    if (!single and inner[cross].ok and lines.items.len > 0) {
        var used = cross_gaps;
        for (lines.items) |l| used += l.cross;
        const free = inner[cross].v - used;
        if (free > 0) {
            for (lines.items) |*l| l.cross += free / @as(f32, @floatFromInt(lines.items.len));
        }
    }

    var inner_cross = inner[cross].v;
    if (!inner[cross].ok) {
        inner_cross = cross_gaps;
        for (lines.items) |l| inner_cross += l.cross;
        inner_cross = @max(clamp(inner_cross + pb[cross], lo[cross], hi[cross]), pb[cross]) - pb[cross];
    }

    var line_offset: f32 = 0;
    for (lines.items) |l| {
        justify(items.items[l.start..l.end], st.justify, inner_main, gap[main], main);
        var i = l.start;
        while (i < l.end) : (i += 1) {
            const it = &items.items[i];
            it.target[cross] = it.hypo[cross];
            if (it.alignment == .stretch and !it.size[cross].ok) {
                it.target[cross] = @max(clamp(l.cross - it.margin_sum[cross], it.lo[cross], it.hi[cross]), it.pb[cross]);
            }
            const free = l.cross - it.target[cross] - it.margin_sum[cross];
            var off: f32 = 0;
            switch (it.alignment) {
                .end => off = free,
                .center => off = free / 2,
                else => {},
            }
            it.offset[cross] = line_offset + off + it.margin_start[cross];
        }
        line_offset += l.cross + gap[cross];
    }

    if (in.perform) {
        for (items.items) |*it| {
            var k = optv{ .{}, .{} };
            k[main] = Opt.some(it.target[main]);
            k[cross] = Opt.some(it.target[cross]);
            var sp = spacev{ .{ .kind = .max_content }, .{ .kind = .max_content } };
            sp[main] = Space.definite(it.target[main]);
            sp[cross] = Space.definite(it.target[cross]);
            const indef = flexIndefinite(it, pct, main, cross);
            _ = computeNode(it.n, .{ .known = k, .parent = pct, .avail = sp, .indefinite = indef, .perform = true });
            it.n.pos[main] = st.pbStart(main) + it.offset[main];
            it.n.pos[cross] = st.pbStart(cross) + it.offset[cross];
        }
    }

    var out: vec = undefined;
    out[main] = inner_main + pb[main];
    out[cross] = inner_cross + pb[cross];
    if (in.perform) applyRelativeAndSticky(n, out);
    return out;
}

pub fn initFlexItem(it: *flexItem, c: *Node, st: *const Style, inner: optv, pct: optv, avail: spacev, main: usize, cross: usize) void {
    const cs = &c.style;
    it.n = c;
    it.pb = cs.pb();
    for (0..2) |ax| {
        it.size[ax] = cs.dim(ax).resolve(pct[ax]);
        it.lo[ax] = cs.minDim(ax).resolve(pct[ax]);
        it.hi[ax] = cs.maxDim(ax).resolve(pct[ax]);
        it.margin_start[ax] = cs.margin.start(ax);
        it.margin_sum[ax] = cs.margin.sum(ax);
    }
    it.alignment = cs.align_self;
    if (it.alignment == .default) it.alignment = st.align_items;
    if (it.alignment == .default) it.alignment = .stretch;

    it.known_cross = it.size[cross];
    if (it.known_cross.ok) {
        it.known_cross.v = clamp(it.known_cross.v, it.lo[cross], it.hi[cross]);
    } else if (it.alignment == .stretch and !st.wrap and inner[cross].ok) {
        it.known_cross = Opt.some(clamp(inner[cross].v - it.margin_sum[cross], it.lo[cross], it.hi[cross]));
    }
    it.cross_avail = avail[cross].sub(it.margin_sum[cross]);

    const Measure = struct {
        fn measure(cnode: *Node, it2: *const flexItem, pc: optv, av: spacev, main2: usize, cross2: usize, kind: SpaceKind) f32 {
            _ = av;
            var k = optv{ .{}, .{} };
            k[cross2] = it2.known_cross;
            var sp = spacev{ .{ .kind = .max_content }, .{ .kind = .max_content } };
            sp[main2] = .{ .kind = kind };
            sp[cross2] = it2.cross_avail;
            if (!k[cross2].ok and it2.hi[cross2].ok and sp[cross2].kind != .min_content) {
                const cap = @max(it2.hi[cross2].v, it2.pb[cross2]);
                sp[cross2] = Space.definite(if (sp[cross2].kind == .definite) @min(sp[cross2].v, cap) else cap);
            }
            return computeNode(cnode, .{ .known = k, .parent = pc, .avail = sp, .content = true })[main2];
        }
    };

    var basis = cs.basis.resolve(pct[main]);
    if (cs.basis.unit == .auto) basis = it.size[main];
    it.basis_definite = basis.ok;
    if (basis.ok) {
        it.base = basis.v;
    } else {
        const kind: SpaceKind = if (avail[main].kind == .min_content) .min_content else .max_content;
        it.base = Measure.measure(c, it, pct, avail, main, cross, kind);
    }
    it.base = @max(it.base, it.pb[main]);

    it.min_main_was_styled = it.lo[main].ok;
    if (!it.lo[main].ok) {
        var m = Measure.measure(c, it, pct, avail, main, cross, .min_content);
        if (it.size[main].ok) m = @min(m, it.size[main].v);
        if (it.hi[main].ok) m = @min(m, it.hi[main].v);
        it.lo[main] = Opt.some(m);
    }
    it.hypo[main] = @max(clamp(it.base, it.lo[main], it.hi[main]), it.pb[main]);
}

pub fn collectLines(a: std.mem.Allocator, items: []flexItem, st: *const Style, size: optv, lo: optv, hi: optv, avail: spacev, pb: vec, gap: vec, main: usize) std.ArrayListUnmanaged(flexLine) {
    var lines = std.ArrayListUnmanaged(flexLine){};
    if (!st.wrap) {
        lines.append(a, .{ .start = 0, .end = items.len }) catch @panic("layout: oom");
        return lines;
    }
    var room = avail[main];
    if (!size[main].ok) {
        if (hi[main].ok) {
            var limit = hi[main].v - pb[main];
            if (room.kind == .definite) limit = @min(limit, room.v);
            if (lo[main].ok) limit = @max(limit, lo[main].v - pb[main]);
            room = Space.definite(limit);
        } else if (main == 1 and room.kind == .definite) {
            room = .{ .kind = .max_content };
        }
    }
    switch (room.kind) {
        .max_content => lines.append(a, .{ .start = 0, .end = items.len }) catch @panic("layout: oom"),
        .min_content => {
            for (0..items.len) |i| lines.append(a, .{ .start = i, .end = i + 1 }) catch @panic("layout: oom");
        },
        .definite => {
            var start: usize = 0;
            var length: f32 = 0;
            for (0..items.len) |i| {
                const outer = items[i].hypo[main] + items[i].margin_sum[main];
                if (i > start and length + gap[main] + outer > room.v) {
                    lines.append(a, .{ .start = start, .end = i }) catch @panic("layout: oom");
                    start = i;
                    length = outer;
                    continue;
                }
                if (i > start) length += gap[main];
                length += outer;
            }
            lines.append(a, .{ .start = start, .end = items.len }) catch @panic("layout: oom");
        },
    }
    return lines;
}
