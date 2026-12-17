const std = @import("std");
const flow = @import("flow.zig");
const compute_impl = @import("compute.zig");
const layout = @import("../layout.zig");
const flex = @import("flex.zig");
const layoutSubtreeOutOfFlow = compute_impl.layoutSubtreeOutOfFlow;
const computeNode = compute_impl.computeNode;
const clamp = flow.clamp;
const roundNode = flow.roundNode;
const Opt = layout.Opt;
const Space = layout.Space;
const Align = layout.Align;
const Node = layout.Node;
const vec = layout.vec;
const optv = layout.optv;
const spacev = layout.spacev;
const flexItem = flex.flexItem;
const flexLine = flex.flexLine;

pub fn intrinsicMainSize(items: []flexItem, lines: []flexLine, pct: optv, avail: spacev, gap: vec, main: usize, cross: usize) f32 {
    var longest: f32 = 0;
    for (lines) |l| {
        var sum: f32 = 0;
        var i = l.start;
        while (i < l.end) : (i += 1) sum += contribution(&items[i], pct, avail, main, cross);
        longest = @max(longest, sum + gaps(gap[main], l.end - l.start));
    }
    return longest;
}

pub fn contribution(it: *flexItem, pct: optv, avail: spacev, main: usize, cross: usize) f32 {
    const cs = &it.n.style;
    var style_lo = Opt{};
    if (it.min_main_was_styled) style_lo = it.lo[main];
    const pref = it.size[main];

    var clamp_basis = it.base;
    if (main == 0 and pref.ok) clamp_basis = @max(clamp_basis, pref.v);
    var lo = @max(it.lo[main].v, style_lo.v);
    if (cs.shrink == 0) lo = @max(lo, clamp_basis);
    var hi: f32 = std.math.inf(f32);
    if (it.hi[main].ok) hi = it.hi[main].v;
    if (cs.grow == 0) hi = @min(hi, clamp_basis);

    var c: f32 = 0;
    if (pref.ok and (hi <= lo or hi <= pref.v)) {
        c = @max(@min(pref.v, hi), lo);
    } else if (hi <= lo) {
        c = lo;
    } else {
        var m: f32 = 0;
        if (pref.ok) {
            m = @max(pref.v, it.pb[main]);
        } else {
            var k = optv{ .{}, .{} };
            k[cross] = it.known_cross;
            var sp = spacev{ .{ .kind = .max_content }, .{ .kind = .max_content } };
            sp[main] = .{ .kind = avail[main].kind };
            sp[cross] = it.cross_avail;
            m = computeNode(it.n, .{ .known = k, .parent = pct, .avail = sp, .content = true })[main];
        }
        if (main == 1) m = @max(m, it.base);
        c = clamp(m, style_lo, it.hi[main]);
    }

    if (c < it.base and @max(1, cs.shrink) * (it.base - it.pb[main]) == 0) c = it.base;
    return c + it.margin_sum[main];
}

pub fn resolveFlexibleLengths(line: []flexItem, inner_main: f32, gap: f32, main: usize) void {
    var used = gaps(gap, line.len);
    for (line) |*it| used += it.hypo[main] + it.margin_sum[main];
    const growing = used < inner_main;

    for (line) |*it| {
        var factor = it.n.style.shrink;
        if (growing) factor = it.n.style.grow;
        it.frozen = factor == 0 or (growing and it.base > it.hypo[main]) or (!growing and it.base < it.hypo[main]);
        if (it.frozen) it.target[main] = it.hypo[main] else it.target[main] = it.base;
    }

    const Ctx = struct {
        fn free(line2: []flexItem, inner: f32, g: f32, mn: usize) f32 {
            var f = inner - gaps(g, line2.len);
            for (line2) |*it| f -= it.target[mn] + it.margin_sum[mn];
            return f;
        }
    };
    const initial_free = Ctx.free(line, inner_main, gap, main);

    while (true) {
        var sum_factors: f32 = 0;
        var sum_scaled: f32 = 0;
        var unfrozen: usize = 0;
        for (line) |*it| {
            if (it.frozen) continue;
            unfrozen += 1;
            if (growing) {
                sum_factors += it.n.style.grow;
            } else {
                sum_factors += it.n.style.shrink;
                sum_scaled += it.n.style.shrink * (it.base - it.pb[main]);
            }
        }
        if (unfrozen == 0) return;

        var remaining = Ctx.free(line, inner_main, gap, main);
        if (sum_factors < 1) {
            const v = initial_free * sum_factors;
            if (@abs(v) < @abs(remaining)) remaining = v;
        }

        for (line) |*it| {
            if (it.frozen or remaining == 0) continue;
            if (growing) {
                it.target[main] = it.base + remaining * it.n.style.grow / sum_factors;
            } else if (sum_scaled > 0) {
                it.target[main] = it.base + remaining * it.n.style.shrink * (it.base - it.pb[main]) / sum_scaled;
            }
        }

        var total: f32 = 0;
        for (line) |*it| {
            if (it.frozen) continue;
            const clamped = @max(clamp(it.target[main], it.lo[main], it.hi[main]), it.pb[main]);
            it.violation = clamped - it.target[main];
            it.target[main] = clamped;
            total += it.violation;
        }
        for (line) |*it| {
            if (it.frozen) continue;
            if (total == 0 or (total > 0 and it.violation > 0) or (total < 0 and it.violation < 0)) {
                it.frozen = true;
            } else {
                it.target[main] = it.base;
            }
        }
    }
}

pub fn justify(line: []flexItem, mode: Align, inner_main: f32, gap: f32, main: usize) void {
    var free = inner_main - gaps(gap, line.len);
    for (line) |*it| free -= it.target[main] + it.margin_sum[main];
    const n: f32 = @floatFromInt(line.len);
    var start: f32 = 0;
    var between: f32 = 0;
    switch (mode) {
        .end => start = free,
        .center => start = free / 2,
        .space_between => if (free > 0 and line.len > 1) {
            between = free / (n - 1);
        },
        .space_around => if (free > 0) {
            between = free / n;
            start = between / 2;
        },
        .space_evenly => if (free > 0) {
            between = free / (n + 1);
            start = between;
        },
        else => {},
    }
    var pos = start;
    for (line) |*it| {
        it.offset[main] = pos + it.margin_start[main];
        pos += it.target[main] + it.margin_sum[main] + gap + between;
    }
}

pub fn gaps(gap: f32, count: usize) f32 {
    if (count < 2) return 0;
    return gap * @as(f32, @floatFromInt(count - 1));
}

pub fn flexTailItem(parent: *Node, child: *Node) bool {
    const pst = &parent.style;
    if (pst.display != .flex or pst.wrap or !parent.laid_out or !child.laid_out) return false;
    if (pst.justify != .default and pst.justify != .start) return false;
    if (parent.children.items.len == 0 or parent.children.items[parent.children.items.len - 1] != child) return false;
    const cst = &child.style;
    if (cst.grow != 0 or cst.display == .none) return false;
    const main: usize = if (pst.direction == .column) 1 else 0;
    const cross: usize = 1 - main;
    if (cst.basis.unit != .auto or cst.dim(main).unit != .auto) return false;

    const ppb = pst.pb();
    const inner_main = @max(0, parent.size[main] - ppb[main]);
    const inner_cross = @max(0, parent.size[cross] - ppb[cross]);

    const c_offset_main = child.pos[main] - pst.pbStart(main);
    if (c_offset_main + child.size[main] + cst.margin.sum(main) > inner_main + 0.01) return false;

    var alignment = cst.align_self;
    if (alignment == .default) alignment = pst.align_items;
    if (alignment == .default) alignment = .stretch;
    if (alignment != .stretch and alignment != .start) return false;

    var pct = optv{ .{}, .{} };
    for (0..2) |ax| {
        if (!parent.perform_in.indefinite[ax]) pct[ax] = Opt.some(@max(0, parent.size[ax] - ppb[ax]));
    }
    const c_cross = cst.dim(cross).resolve(pct[cross]);
    const c_lo_cross = cst.minDim(cross).resolve(pct[cross]);
    const c_hi_cross = cst.maxDim(cross).resolve(pct[cross]);
    const c_lo_main = cst.minDim(main).resolve(pct[main]);
    const c_hi_main = cst.maxDim(main).resolve(pct[main]);
    const cpb = cst.pb();

    var known_cross = Opt{};
    if (c_cross.ok) {
        known_cross = Opt.some(clamp(c_cross.v, c_lo_cross, c_hi_cross));
    } else if (alignment == .stretch) {
        known_cross = Opt.some(clamp(inner_cross - cst.margin.sum(cross), c_lo_cross, c_hi_cross));
    }
    const cross_avail = Space.definite(inner_cross - cst.margin.sum(cross));

    child.markDirty();
    var mk = optv{ .{}, .{} };
    mk[cross] = known_cross;
    var msp = spacev{ .{ .kind = .max_content }, .{ .kind = .max_content } };
    msp[main] = .{ .kind = .max_content };
    msp[cross] = cross_avail;
    const base = @max(computeNode(child, .{ .known = mk, .parent = pct, .avail = msp, .content = true })[main], cpb[main]);

    var lo_main = c_lo_main;
    if (!lo_main.ok) {
        msp[main] = .{ .kind = .min_content };
        var m = computeNode(child, .{ .known = mk, .parent = pct, .avail = msp, .content = true })[main];
        if (c_hi_main.ok) m = @min(m, c_hi_main.v);
        lo_main = Opt.some(m);
    }
    const new_main = @max(clamp(base, lo_main, c_hi_main), cpb[main]);
    if (c_offset_main + new_main + cst.margin.sum(main) > inner_main) return false;

    var hk = optv{ .{}, .{} };
    hk[main] = Opt.some(new_main);
    hk[cross] = c_cross;
    if (hk[cross].ok) hk[cross].v = clamp(hk[cross].v, c_lo_cross, c_hi_cross);
    var hsp = spacev{ .{ .kind = .max_content }, .{ .kind = .max_content } };
    hsp[main] = Space.definite(new_main);
    hsp[cross] = cross_avail;
    var indef = [2]bool{ false, false };
    indef[main] = !pct[main].ok;
    indef[cross] = !c_cross.ok and alignment != .stretch;
    const hypo_cross = computeNode(child, .{ .known = hk, .parent = pct, .avail = hsp, .indefinite = indef })[cross];

    var new_cross = hypo_cross;
    if (alignment == .stretch and !c_cross.ok) {
        new_cross = @max(clamp(inner_cross - cst.margin.sum(cross), c_lo_cross, c_hi_cross), cpb[cross]);
    }

    var pk = optv{ .{}, .{} };
    pk[main] = Opt.some(new_main);
    pk[cross] = Opt.some(new_cross);
    var psp = spacev{ .{ .kind = .max_content }, .{ .kind = .max_content } };
    psp[main] = Space.definite(new_main);
    psp[cross] = Space.definite(new_cross);
    _ = computeNode(child, .{ .known = pk, .parent = pct, .avail = psp, .indefinite = indef, .perform = true });
    roundNode(child, child.abs_parent[0], child.abs_parent[1]);
    return layoutSubtreeOutOfFlow(child);
}
