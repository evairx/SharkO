const layout = @import("../layout.zig");
const compute = @import("compute.zig");
const Opt = layout.Opt;
const Space = layout.Space;
const Node = layout.Node;
const vec = layout.vec;
const optv = layout.optv;
const spacev = layout.spacev;
const input = layout.input;
const isOutOfFlow = compute.isOutOfFlow;
const applyRelativeAndSticky = compute.applyRelativeAndSticky;
const computeNode = compute.computeNode;

pub fn boxSizes(n: *Node, in: input) struct { size: optv, lo: optv, hi: optv } {
    const st = &n.style;
    const pb = st.pb();
    var size: optv = .{ .{}, .{} };
    var lo: optv = .{ .{}, .{} };
    var hi: optv = .{ .{}, .{} };
    for (0..2) |a| {
        if (!in.content) {
            lo[a] = st.minDim(a).resolve(in.parent[a]);
            hi[a] = st.maxDim(a).resolve(in.parent[a]);
            size[a] = st.dim(a).resolve(in.parent[a]);
            if (size[a].ok) size[a].v = clamp(size[a].v, lo[a], hi[a]);
        }
        if (in.known[a].ok) size[a] = in.known[a];
        if (size[a].ok) size[a].v = @max(size[a].v, pb[a]);
    }
    if (st.aspect_ratio > 0) {
        if (size[0].ok and !size[1].ok) {
            size[1] = Opt.some(clamp(size[0].v / st.aspect_ratio, lo[1], hi[1]));
        } else if (size[1].ok and !size[0].ok) {
            size[0] = Opt.some(clamp(size[1].v * st.aspect_ratio, lo[0], hi[0]));
        }
    }
    return .{ .size = size, .lo = lo, .hi = hi };
}

pub fn clamp(v_in: f32, lo: Opt, hi: Opt) f32 {
    var v = v_in;
    if (hi.ok and v > hi.v) v = hi.v;
    if (lo.ok and v < lo.v) v = lo.v;
    return v;
}

pub fn leaf(n: *Node, in: input) vec {
    const bs = boxSizes(n, in);
    const size = bs.size;
    const lo = bs.lo;
    const hi = bs.hi;
    if (size[0].ok and size[1].ok) return .{ size[0].v, size[1].v };
    const pb = n.style.pb();
    var known = optv{ .{}, .{} };
    var avail = spacev{ .{ .kind = .max_content }, .{ .kind = .max_content } };
    for (0..2) |a| {
        var av = in.avail[a];
        if (size[a].ok) {
            av = Space.definite(size[a].v);
            known[a] = Opt.some(size[a].v - pb[a]);
        }
        if (av.kind == .definite) av.v = clamp(av.v, lo[a], hi[a]) - pb[a];
        avail[a] = av;
    }
    n.stats.measures += 1;
    const m = n.measure.?(n.measure_ctx, known[0], known[1], avail[0], avail[1]);
    const measured = vec{ m.w, m.h };
    var out: vec = undefined;
    for (0..2) |a| {
        if (size[a].ok) {
            out[a] = size[a].v;
        } else {
            out[a] = @max(clamp(measured[a] + pb[a], lo[a], hi[a]), pb[a]);
        }
    }
    return out;
}

pub fn clearHiddenNode(n: *Node) void {
    n.pos = .{ 0, 0 };
    n.size = .{ 0, 0 };
    n.rect = .{};
    n.dirty = false;
    n.has_perform = false;
    n.laid_out = false;
    n.oof_cb = null;
    for (n.children.items) |c| clearHiddenNode(c);
}

pub fn block(n: *Node, in: input) vec {
    const st = &n.style;
    const bs = boxSizes(n, in);
    var size = bs.size;
    const lo = bs.lo;
    const hi = bs.hi;
    if (size[0].ok and size[1].ok and !in.perform) return .{ size[0].v, size[1].v };
    const pb = st.pb();

    if (!size[0].ok) {
        const room = in.avail[0].sub(pb[0]);
        var widest: f32 = 0;
        var run_w: f32 = 0;
        for (n.children.items) |c| {
            if (c.style.display == .none or isOutOfFlow(c.style.position)) continue;
            const m = c.style.margin.sum(0);
            const cw = computeNode(c, .{ .avail = spacev{ room.sub(m), .{ .kind = .max_content } } })[0];
            if (c.style.display == .@"inline") {
                if (room.kind == .definite and run_w > 0 and run_w + cw + m > room.v + 0.01) {
                    widest = @max(widest, run_w);
                    run_w = cw + m;
                } else {
                    run_w += cw + m;
                }
                widest = @max(widest, run_w);
            } else {
                run_w = 0;
                widest = @max(widest, cw + m);
            }
        }
        size[0] = Opt.some(@max(clamp(widest + pb[0], lo[0], hi[0]), pb[0]));
    }

    var inner = optv{ Opt.some(size[0].v - pb[0]), .{} };
    if (size[1].ok and !in.indefinite[1]) inner[1] = Opt.some(size[1].v - pb[1]);
    const content_w = @max(0, inner[0].v);
    var y = st.pbStart(1);
    var x: f32 = 0;
    var line_h: f32 = 0;
    for (n.children.items) |c| {
        const cs = &c.style;
        if (isOutOfFlow(cs.position)) continue;
        if (cs.display == .none) {
            if (in.perform) clearHiddenNode(c);
            continue;
        }
        if (cs.display == .@"inline") {
            var cw = cs.width.resolve(inner[0]);
            if (cw.ok) cw.v = clamp(cw.v, cs.min_width.resolve(inner[0]), cs.max_width.resolve(inner[0]));
            const item_avail_w = @max(0, content_w - cs.margin.sum(0));
            const cin = input{
                .known = optv{ cw, .{} },
                .parent = inner,
                .avail = spacev{ Space.definite(item_avail_w), .{ .kind = .max_content } },
                .perform = in.perform,
            };
            const sz = computeNode(c, cin);
            const outer_w = sz[0] + cs.margin.sum(0);
            const outer_h = sz[1] + cs.margin.sum(1);
            if (x > 0 and x + outer_w > content_w + 0.01) {
                y += line_h;
                x = 0;
                line_h = 0;
            }
            c.pos = vec{ st.pbStart(0) + x + cs.margin.left, y + cs.margin.top };
            x += outer_w;
            line_h = @max(line_h, outer_h);
            continue;
        }
        if (line_h > 0 or x > 0) {
            y += line_h;
            x = 0;
            line_h = 0;
        }
        var cw = cs.width.resolve(inner[0]);
        if (!cw.ok) cw = Opt.some(inner[0].v - cs.margin.sum(0));
        cw.v = clamp(cw.v, cs.min_width.resolve(inner[0]), cs.max_width.resolve(inner[0]));
        const cin = input{
            .known = optv{ cw, .{} },
            .parent = inner,
            .avail = spacev{ Space.definite(cw.v), .{ .kind = .max_content } },
            .perform = in.perform,
        };
        const ch = computeNode(c, cin)[1];
        y += cs.margin.top;
        c.pos = vec{ st.pbStart(0) + cs.margin.left, y };
        y += ch + cs.margin.bottom;
    }
    if (line_h > 0) y += line_h;

    if (!size[1].ok) {
        size[1] = Opt.some(@max(clamp(y + st.padding.bottom + st.border.bottom, lo[1], hi[1]), pb[1]));
    }
    const out = vec{ size[0].v, size[1].v };
    if (in.perform) applyRelativeAndSticky(n, out);
    return out;
}

pub fn inlineBox(n: *Node, in: input) vec {
    const st = &n.style;
    const bs = boxSizes(n, in);
    var size = bs.size;
    const lo = bs.lo;
    const hi = bs.hi;
    if (size[0].ok and size[1].ok and !in.perform) return .{ size[0].v, size[1].v };
    const pb = st.pb();
    var avail_w = in.avail[0].sub(pb[0]);
    if (size[0].ok) {
        avail_w = Space.definite(@max(0, size[0].v - pb[0]));
    } else if (avail_w.kind == .definite) {
        avail_w.v = @max(0, clamp(avail_w.v + pb[0], lo[0], hi[0]) - pb[0]);
    }
    var pct = optv{ .{}, .{} };
    if (size[0].ok and !in.indefinite[0]) pct[0] = Opt.some(@max(0, size[0].v - pb[0]));
    if (size[1].ok and !in.indefinite[1]) pct[1] = Opt.some(@max(0, size[1].v - pb[1]));

    var x: f32 = 0;
    var y: f32 = 0;
    var line_h: f32 = 0;
    var max_w: f32 = 0;
    for (n.children.items) |c| {
        const cs = &c.style;
        if (isOutOfFlow(cs.position)) continue;
        if (cs.display == .none) {
            if (in.perform) clearHiddenNode(c);
            continue;
        }
        const m_w = cs.margin.sum(0);
        const m_h = cs.margin.sum(1);
        var cw = cs.width.resolve(pct[0]);
        if (cw.ok) cw.v = clamp(cw.v, cs.min_width.resolve(pct[0]), cs.max_width.resolve(pct[0]));
        var item_avail = avail_w.sub(m_w);
        if (item_avail.kind == .definite and item_avail.v < 0) item_avail.v = 0;
        const sz = computeNode(c, .{
            .known = optv{ cw, .{} },
            .parent = pct,
            .avail = spacev{ item_avail, .{ .kind = .max_content } },
            .perform = in.perform,
        });
        const outer_w = sz[0] + m_w;
        const outer_h = sz[1] + m_h;
        if (cs.display != .@"inline" and cs.display != .none and (x > 0 or line_h > 0)) {
            max_w = @max(max_w, x);
            y += line_h;
            x = 0;
            line_h = 0;
        } else if (avail_w.kind == .definite and x > 0 and x + outer_w > avail_w.v + 0.01) {
            max_w = @max(max_w, x);
            y += line_h;
            x = 0;
            line_h = 0;
        }
        c.pos = vec{ st.pbStart(0) + x + cs.margin.left, st.pbStart(1) + y + cs.margin.top };
        if (cs.display != .@"inline" and cs.display != .none) {
            x = outer_w;
            line_h = outer_h;
            max_w = @max(max_w, x);
            y += line_h;
            x = 0;
            line_h = 0;
        } else {
            x += outer_w;
            line_h = @max(line_h, outer_h);
        }
    }
    if (x > 0 or line_h > 0) {
        max_w = @max(max_w, x);
        y += line_h;
    }

    if (!size[0].ok) size[0] = Opt.some(@max(clamp(max_w + pb[0], lo[0], hi[0]), pb[0]));
    if (!size[1].ok) size[1] = Opt.some(@max(clamp(y + pb[1], lo[1], hi[1]), pb[1]));
    const out = vec{ size[0].v, size[1].v };
    if (in.perform) applyRelativeAndSticky(n, out);
    return out;
}

pub fn roundNode(n: *Node, parent_x: f32, parent_y: f32) void {
    n.abs_parent = vec{ parent_x, parent_y };
    if (n.style.display == .none) {
        n.rect = .{};
        return;
    }
    const x = parent_x + n.pos[0];
    const y = parent_y + n.pos[1];
    const rx = roundf(x);
    const ry = roundf(y);
    n.rect = .{ .x = rx, .y = ry, .w = roundf(x + n.size[0]) - rx, .h = roundf(y + n.size[1]) - ry };
    for (n.children.items) |c| {
        if (c.style.position == .fixed) continue;
        roundNode(c, x, y);
    }
}

pub fn roundf(v: f32) f32 {
    return if (v < 0) -@trunc(-v + 0.5) else @trunc(v + 0.5);
}
