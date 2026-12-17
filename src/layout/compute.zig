const flow = @import("flow.zig");
const layout = @import("../layout.zig");
const flex_impl = @import("flex.zig");
const leaf = flow.leaf;
const clearHiddenNode = flow.clearHiddenNode;
const block = flow.block;
const inlineBox = flow.inlineBox;
const roundNode = flow.roundNode;
const Opt = layout.Opt;
const Space = layout.Space;
const Position = layout.Position;
const Insets = layout.Insets;
const Node = layout.Node;
const vec = layout.vec;
const optv = layout.optv;
const spacev = layout.spacev;
const input = layout.input;
const sameInput = layout.sameInput;
const flex = flex_impl.flex;

pub fn isOutOfFlow(pos: Position) bool {
    return pos == .absolute or pos == .fixed;
}

pub fn relOffset(insets: Insets) vec {
    var dx: f32 = 0;
    var dy: f32 = 0;
    if (insets.left.ok) {
        dx = insets.left.v;
    } else if (insets.right.ok) {
        dx = -insets.right.v;
    }
    if (insets.top.ok) {
        dy = insets.top.v;
    } else if (insets.bottom.ok) {
        dy = -insets.bottom.v;
    }
    return .{ dx, dy };
}

pub fn applyRelativeAndSticky(n: *Node, container_size: vec) void {
    const st = &n.style;
    for (n.children.items) |c| {
        if (c.style.display == .none or isOutOfFlow(c.style.position)) continue;
        if (c.style.position == .relative) {
            const d = relOffset(c.style.insets);
            c.pos[0] += d[0];
            c.pos[1] += d[1];
        } else if (c.style.position == .sticky) {
            const min_x = st.pbStart(0);
            const min_y = st.pbStart(1);
            const max_x = @max(min_x, container_size[0] - st.padding.right - st.border.right - c.size[0]);
            const max_y = @max(min_y, container_size[1] - st.padding.bottom - st.border.bottom - c.size[1]);
            if (c.style.insets.left.ok) c.pos[0] = @min(@max(c.pos[0], min_x + c.style.insets.left.v), max_x);
            if (c.style.insets.right.ok) c.pos[0] = @max(@min(c.pos[0], max_x - c.style.insets.right.v), min_x);
            if (c.style.insets.top.ok) c.pos[1] = @min(@max(c.pos[1], min_y + c.style.insets.top.v), max_y);
            if (c.style.insets.bottom.ok) c.pos[1] = @max(@min(c.pos[1], max_y - c.style.insets.bottom.v), min_y);
        }
    }
}

pub fn absOrigin(n: *const Node) vec {
    return .{ n.abs_parent[0] + n.pos[0], n.abs_parent[1] + n.pos[1] };
}

pub fn layoutOutOfFlowChildren(n: *Node, cb: *Node, viewport: vec) void {
    n.oof_cb = cb;
    n.oof_viewport = viewport;
    const cb_origin = absOrigin(cb);
    for (n.children.items) |c| {
        if (c.style.display == .none) {
            clearHiddenNode(c);
            continue;
        }
        if (isOutOfFlow(c.style.position)) {
            const box_origin = if (c.style.position == .fixed) vec{ 0, 0 } else cb_origin;
            const box_size = if (c.style.position == .fixed) viewport else cb.size;
            const cs = &c.style;

            var known = optv{ .{}, .{} };
            if (cs.width.unit == .auto and cs.insets.left.ok and cs.insets.right.ok) {
                known[0] = Opt.some(@max(0, box_size[0] - cs.insets.left.v - cs.insets.right.v - cs.margin.sum(0)));
            }
            if (cs.height.unit == .auto and cs.insets.top.ok and cs.insets.bottom.ok) {
                known[1] = Opt.some(@max(0, box_size[1] - cs.insets.top.v - cs.insets.bottom.v - cs.margin.sum(1)));
            }
            const pct = optv{ Opt.some(box_size[0]), Opt.some(box_size[1]) };
            const avail = spacev{ Space.definite(box_size[0]), Space.definite(box_size[1]) };
            _ = computeNode(c, .{
                .known = known,
                .parent = pct,
                .avail = avail,
                .perform = true,
            });

            var x: f32 = cs.margin.left;
            if (cs.insets.left.ok) {
                x = cs.insets.left.v + cs.margin.left;
            } else if (cs.insets.right.ok) {
                x = box_size[0] - c.size[0] - cs.insets.right.v - cs.margin.right;
            }

            var y: f32 = cs.margin.top;
            if (cs.insets.top.ok) {
                y = cs.insets.top.v + cs.margin.top;
            } else if (cs.insets.bottom.ok) {
                y = box_size[1] - c.size[1] - cs.insets.bottom.v - cs.margin.bottom;
            }

            c.pos = vec{ x, y };
            roundNode(c, box_origin[0], box_origin[1]);
            layoutOutOfFlowChildren(c, c, viewport);
        } else {
            layoutOutOfFlowChildren(c, if (c.style.position != .static) c else cb, viewport);
        }
    }
}

pub fn layoutSubtreeOutOfFlow(n: *Node) bool {
    const cb = n.oof_cb orelse return false;
    layoutOutOfFlowChildren(n, cb, n.oof_viewport);
    return true;
}

pub fn computeInViewport(root: *Node, width: f32, height: f32) void {
    const viewport = spacev{ Space.definite(width), Space.definite(height) };
    var known = optv{ .{}, .{} };
    if (root.style.width.unit == .auto) known[0] = Opt.some(width);
    if (root.style.height.unit == .auto) known[1] = Opt.some(height);
    computeRoot(root, known, viewport);
}

pub fn computeRoot(root: *Node, known: optv, avail_in: spacev) void {
    var parent = optv{ .{}, .{} };
    var avail = avail_in;
    for (0..2) |a| {
        if (avail[a].kind == .definite) parent[a] = Opt.some(avail[a].v);
        avail[a] = avail[a].sub(root.style.margin.sum(a));
    }
    _ = computeNode(root, .{ .known = known, .parent = parent, .avail = avail, .perform = true });
    root.pos = vec{ root.style.margin.left, root.style.margin.top };
    roundNode(root, 0, 0);
    const vp = vec{
        if (avail_in[0].kind == .definite) avail_in[0].v else root.size[0],
        if (avail_in[1].kind == .definite) avail_in[1].v else root.size[1],
    };
    layoutOutOfFlowChildren(root, root, vp);
}

pub fn computeNode(n: *Node, in: input) vec {
    if (n.style.display == .none) {
        if (in.perform) clearHiddenNode(n);
        return .{ 0, 0 };
    }
    if (!n.dirty) {
        if (in.perform) {
            if (n.has_perform and sameInput(n.perform_in, in)) {
                n.stats.cache_hits += 1;
                return n.perform_out;
            }
        } else {
            var i: usize = 0;
            while (i < n.cache_len) : (i += 1) {
                if (sameInput(n.cache[i].in, in)) {
                    n.stats.cache_hits += 1;
                    return n.cache[i].out;
                }
            }
        }
    }
    n.stats.computes += 1;
    var out: vec = undefined;
    if (n.measure != null) {
        out = leaf(n, in);
    } else if (n.style.display == .flex) {
        out = flex(n, in);
    } else if (n.style.display == .@"inline") {
        out = inlineBox(n, in);
    } else {
        out = block(n, in);
    }
    n.dirty = false;
    if (in.perform) {
        n.size = out;
        n.has_perform = true;
        n.laid_out = true;
        n.perform_in = in;
        n.perform_out = out;
    } else {
        if (n.cache_len >= 8) {
            var i: usize = 0;
            while (i < 7) : (i += 1) n.cache[i] = n.cache[i + 1];
            n.cache[7] = .{ .in = in, .out = out };
        } else {
            n.cache[n.cache_len] = .{ .in = in, .out = out };
            n.cache_len += 1;
        }
    }
    return out;
}

pub fn clearCache(n: *Node) void {
    n.dirty = true;
    n.has_perform = false;
    n.laid_out = false;
    n.cache_len = 0;
    for (n.children.items) |c| clearCache(c);
}
