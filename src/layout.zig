//! CSS box layout (block, flexbox and inline) computed on the CPU.
//!
//! This is a Zig port of golayout's Go layout engine. Behaviour is kept
//! identical: every node gets an absolute, pixel-rounded border box after a
//! pass, and content (text, images) is sized through a Node.measure callback.
//!
//! Temporary slices (flex items, lines) come from a scratch arena that is
//! reset at the start of each top-level compute, so a full layout does not
//! allocate from the general allocator. Node-local caches live inline in the
//! node, so nothing points into the arena after a pass returns.
const std = @import("std");

pub const Size = struct { w: f32 = 0, h: f32 = 0 };
pub const Rect = struct { x: f32 = 0, y: f32 = 0, w: f32 = 0, h: f32 = 0 };

pub const Opt = struct {
    v: f32 = 0,
    ok: bool = false,
    pub fn some(x: f32) Opt {
        return .{ .v = x, .ok = true };
    }
};

pub const SpaceKind = enum { definite, min_content, max_content };
pub const Space = struct {
    kind: SpaceKind,
    v: f32 = 0,
    pub fn definite(x: f32) Space {
        return .{ .kind = .definite, .v = x };
    }
    pub fn sub(self: Space, d: f32) Space {
        var s = self;
        if (s.kind == .definite) s.v -= d;
        return s;
    }
};

pub const Unit = enum { auto, px, percent };
pub const Dim = struct {
    unit: Unit = .auto,
    v: f32 = 0,
    pub fn resolve(self: Dim, basis: Opt) Opt {
        switch (self.unit) {
            .px => return Opt.some(self.v),
            .percent => if (basis.ok) return Opt.some(basis.v * self.v / 100),
            .auto => {},
        }
        return .{};
    }
};

pub const Edges = struct {
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,
    left: f32 = 0,
    pub fn start(self: Edges, axis: usize) f32 {
        return if (axis == 0) self.left else self.top;
    }
    pub fn sum(self: Edges, axis: usize) f32 {
        return if (axis == 0) self.left + self.right else self.top + self.bottom;
    }
};

pub const Display = enum { block, flex, none, @"inline" };
pub const Position = enum { static, relative, absolute, fixed, sticky };
pub const Direction = enum { row, column };
pub const Align = enum { default, start, end, center, stretch, space_between, space_around, space_evenly };

pub const Insets = struct {
    top: Opt = .{},
    right: Opt = .{},
    bottom: Opt = .{},
    left: Opt = .{},
};

pub const Style = struct {
    display: Display = .block,
    position: Position = .static,
    insets: Insets = .{},
    direction: Direction = .row,
    wrap: bool = false,
    justify: Align = .default,
    align_items: Align = .default,
    align_self: Align = .default,
    gap: Size = .{},

    width: Dim = .{},
    height: Dim = .{},
    min_width: Dim = .{},
    min_height: Dim = .{},
    max_width: Dim = .{},
    max_height: Dim = .{},
    aspect_ratio: f32 = 0,

    padding: Edges = .{},
    border: Edges = .{},
    margin: Edges = .{},

    grow: f32 = 0,
    shrink: f32 = 1,
    basis: Dim = .{},

    pub fn dim(self: *const Style, axis: usize) Dim {
        return if (axis == 0) self.width else self.height;
    }
    pub fn minDim(self: *const Style, axis: usize) Dim {
        return if (axis == 0) self.min_width else self.min_height;
    }
    pub fn maxDim(self: *const Style, axis: usize) Dim {
        return if (axis == 0) self.max_width else self.max_height;
    }
    pub fn pb(self: *const Style) vec {
        return .{ self.padding.sum(0) + self.border.sum(0), self.padding.sum(1) + self.border.sum(1) };
    }
    pub fn pbStart(self: *const Style, axis: usize) f32 {
        return self.padding.start(axis) + self.border.start(axis);
    }
};

pub fn defaultStyle() Style {
    return .{ .shrink = 1 };
}

pub const MeasureFn = *const fn (ctx: ?*anyopaque, knownW: Opt, knownH: Opt, availW: Space, availH: Space) Size;

pub const NodeStats = struct {
    computes: i32 = 0,
    cache_hits: i32 = 0,
    measures: i32 = 0,
};

const CacheEntry = struct { in: input, out: vec };

pub const Node = struct {
    style: Style = defaultStyle(),
    children: std.ArrayListUnmanaged(*Node) = .{},

    measure: ?MeasureFn = null,
    measure_ctx: ?*anyopaque = null,

    pos: vec = .{ 0, 0 },
    size: vec = .{ 0, 0 },
    abs_parent: vec = .{ 0, 0 },
    rect: Rect = .{},
    cache: [8]CacheEntry = undefined,
    cache_len: u8 = 0,
    dirty: bool = false,
    has_perform: bool = false,
    laid_out: bool = false,
    perform_in: input = .{},
    perform_out: vec = .{ 0, 0 },
    /// Containing block of this node's absolute descendants and the viewport, recorded by
    /// the last out-of-flow pass so an in-place subtree relayout can repeat it from here.
    oof_cb: ?*Node = null,
    oof_viewport: vec = .{ 0, 0 },
    stats: NodeStats = .{},

    pub fn init(child_alloc: std.mem.Allocator) Node {
        _ = child_alloc;
        return .{};
    }

    pub fn addChild(self: *Node, a: std.mem.Allocator, c: *Node) void {
        self.children.append(a, c) catch @panic("layout: out of memory");
    }

    pub fn markDirty(self: *Node) void {
        self.dirty = true;
        self.has_perform = false;
        self.cache_len = 0;
    }

    pub fn clearDirty(self: *Node) void {
        if (self.laid_out) {
            self.dirty = false;
            self.has_perform = true;
        }
    }

    pub fn hasLayout(self: *const Node) bool {
        return self.laid_out;
    }
    pub fn getRect(self: *const Node) Rect {
        return self.rect;
    }
    pub fn getSize(self: *const Node) Size {
        return .{ .w = self.size[0], .h = self.size[1] };
    }
};

// ---- scratch arena for temporaries ----

var scratch_state: std.heap.ArenaAllocator = undefined;
var scratch_ready = false;
var scratch_users: usize = 0;
var scratch_mutex: std.Thread.Mutex = .{};

pub fn initScratch(backing: std.mem.Allocator) void {
    scratch_mutex.lock();
    defer scratch_mutex.unlock();
    if (scratch_users == 0) {
        scratch_state = std.heap.ArenaAllocator.init(backing);
        scratch_ready = true;
    }
    scratch_users += 1;
}

pub fn deinitScratch() void {
    scratch_mutex.lock();
    defer scratch_mutex.unlock();
    if (scratch_users == 0) return;
    scratch_users -= 1;
    if (scratch_users == 0 and scratch_ready) {
        scratch_state.deinit();
        scratch_ready = false;
    }
}

fn scratchAlloc() std.mem.Allocator {
    if (!scratch_ready) @panic("layout: initScratch not called");
    return scratch_state.allocator();
}

fn resetScratch() void {
    if (scratch_ready) _ = scratch_state.reset(.retain_capacity);
}

pub const vec = [2]f32;
const optv = [2]Opt;
const spacev = [2]Space;

const input = struct {
    known: optv = .{ .{}, .{} },
    parent: optv = .{ .{}, .{} },
    avail: spacev = .{ .{ .kind = .max_content }, .{ .kind = .max_content } },
    indefinite: [2]bool = .{ false, false },
    content: bool = false,
    perform: bool = false,
};

fn sameOpt(a: Opt, b: Opt) bool {
    return a.ok == b.ok and (!a.ok or a.v == b.v);
}
fn sameSpace(a: Space, b: Space) bool {
    return a.kind == b.kind and (a.kind != .definite or a.v == b.v);
}
fn sameInput(a: input, b: input) bool {
    return sameOpt(a.known[0], b.known[0]) and sameOpt(a.known[1], b.known[1]) and
        sameOpt(a.parent[0], b.parent[0]) and sameOpt(a.parent[1], b.parent[1]) and
        sameSpace(a.avail[0], b.avail[0]) and sameSpace(a.avail[1], b.avail[1]) and
        a.indefinite[0] == b.indefinite[0] and a.indefinite[1] == b.indefinite[1] and
        a.content == b.content and a.perform == b.perform;
}

pub fn enableFlex() void {}

// ---- public entry points ----

/// Lays out the tree inside a viewport. The root fills the viewport on any
/// axis where its style leaves the size auto.
pub fn compute(root: *Node, width: f32, height: f32) void {
    resetScratch();
    clearCache(root);
    computeInViewport(root, width, height);
}

pub fn computeIncremental(root: *Node, width: f32, height: f32) void {
    resetScratch();
    computeInViewport(root, width, height);
}

/// Lays out only the subtree rooted at n using its cached constraints, absolute
/// descendants included. Returns false if n has no layout yet, if its border-box
/// size changed, or if no out-of-flow pass has reached n.
pub fn computeSubtree(n: *Node) bool {
    if (!n.laid_out) return false;
    resetScratch();
    const in = n.perform_in;
    const old_size = n.perform_out;
    n.markDirty();
    const out = computeNode(n, in);
    if (out[0] != old_size[0] or out[1] != old_size[1]) return false;
    roundNode(n, n.abs_parent[0], n.abs_parent[1]);
    return layoutSubtreeOutOfFlow(n);
}

pub fn computeFlexTailItem(parent: *Node, child: *Node) bool {
    resetScratch();
    return flexTailItem(parent, child);
}

/// Moves an already laid-out absolute or fixed node in place without re-running
/// parent layout. Shifts the node and all descendant pixel-rounded rects in O(subtree).
pub fn moveAbsolute(n: *Node, x: f32, y: f32) void {
    if (n.style.position != .fixed) n.style.position = .absolute;
    n.style.insets.left = Opt.some(x);
    n.style.insets.top = Opt.some(y);
    n.style.insets.right = .{};
    n.style.insets.bottom = .{};
    n.pos = .{ x, y };
    if (n.laid_out) {
        roundNode(n, n.abs_parent[0], n.abs_parent[1]);
    }
}

fn isOutOfFlow(pos: Position) bool {
    return pos == .absolute or pos == .fixed;
}

fn relOffset(insets: Insets) vec {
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

fn applyRelativeAndSticky(n: *Node, container_size: vec) void {
    const st = &n.style;
    for (n.children.items) |c| {
        if (c.style.display == .none or isOutOfFlow(c.style.position)) continue;
        if (c.style.position == .relative) {
            const d = relOffset(c.style.insets);
            c.pos[0] += d[0];
            c.pos[1] += d[1];
        } else if (c.style.position == .sticky) {
            // Clamp within the parent's content box honoring top/left/right/bottom insets.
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

fn absOrigin(n: *const Node) vec {
    return .{ n.abs_parent[0] + n.pos[0], n.abs_parent[1] + n.pos[1] };
}

/// Lays out the absolute and fixed descendants of `n`; `cb` is the containing block of its
/// absolute children.
fn layoutOutOfFlowChildren(n: *Node, cb: *Node, viewport: vec) void {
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

/// Repeats the out-of-flow pass for a subtree just laid out in place. False when the subtree
/// has not been through one yet, so the caller falls back to a root layout.
fn layoutSubtreeOutOfFlow(n: *Node) bool {
    const cb = n.oof_cb orelse return false;
    layoutOutOfFlowChildren(n, cb, n.oof_viewport);
    return true;
}

fn computeInViewport(root: *Node, width: f32, height: f32) void {
    const viewport = spacev{ Space.definite(width), Space.definite(height) };
    var known = optv{ .{}, .{} };
    if (root.style.width.unit == .auto) known[0] = Opt.some(width);
    if (root.style.height.unit == .auto) known[1] = Opt.some(height);
    computeRoot(root, known, viewport);
}

fn computeRoot(root: *Node, known: optv, avail_in: spacev) void {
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

fn computeNode(n: *Node, in: input) vec {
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

fn clearCache(n: *Node) void {
    n.dirty = true;
    n.has_perform = false;
    n.laid_out = false;
    n.cache_len = 0;
    for (n.children.items) |c| clearCache(c);
}

fn boxSizes(n: *Node, in: input) struct { size: optv, lo: optv, hi: optv } {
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

fn clamp(v_in: f32, lo: Opt, hi: Opt) f32 {
    var v = v_in;
    if (hi.ok and v > hi.v) v = hi.v;
    if (lo.ok and v < lo.v) v = lo.v;
    return v;
}

fn leaf(n: *Node, in: input) vec {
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

fn clearHiddenNode(n: *Node) void {
    n.pos = .{ 0, 0 };
    n.size = .{ 0, 0 };
    n.rect = .{};
    n.dirty = false;
    n.has_perform = false;
    n.laid_out = false;
    n.oof_cb = null;
    for (n.children.items) |c| clearHiddenNode(c);
}

// ---- block ----

fn block(n: *Node, in: input) vec {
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

// ---- inline ----

fn inlineBox(n: *Node, in: input) vec {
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

// ---- round ----

fn roundNode(n: *Node, parent_x: f32, parent_y: f32) void {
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

// ---- flex (used by UI containers) ----

const flexItem = struct {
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

const flexLine = struct {
    start: usize,
    end: usize,
    cross: f32 = 0,
    offset: f32 = 0,
};

fn flexIndefinite(it: *const flexItem, pct: optv, main: usize, cross: usize) [2]bool {
    var d = [2]bool{ false, false };
    d[main] = !pct[main].ok and !it.basis_definite;
    d[cross] = !it.size[cross].ok and it.alignment != .stretch;
    return d;
}

fn flex(n: *Node, in: input) vec {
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

fn initFlexItem(it: *flexItem, c: *Node, st: *const Style, inner: optv, pct: optv, avail: spacev, main: usize, cross: usize) void {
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

fn collectLines(a: std.mem.Allocator, items: []flexItem, st: *const Style, size: optv, lo: optv, hi: optv, avail: spacev, pb: vec, gap: vec, main: usize) std.ArrayListUnmanaged(flexLine) {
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

fn intrinsicMainSize(items: []flexItem, lines: []flexLine, pct: optv, avail: spacev, gap: vec, main: usize, cross: usize) f32 {
    var longest: f32 = 0;
    for (lines) |l| {
        var sum: f32 = 0;
        var i = l.start;
        while (i < l.end) : (i += 1) sum += contribution(&items[i], pct, avail, main, cross);
        longest = @max(longest, sum + gaps(gap[main], l.end - l.start));
    }
    return longest;
}

fn contribution(it: *flexItem, pct: optv, avail: spacev, main: usize, cross: usize) f32 {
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

fn resolveFlexibleLengths(line: []flexItem, inner_main: f32, gap: f32, main: usize) void {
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

fn justify(line: []flexItem, mode: Align, inner_main: f32, gap: f32, main: usize) void {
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

fn gaps(gap: f32, count: usize) f32 {
    if (count < 2) return 0;
    return gap * @as(f32, @floatFromInt(count - 1));
}

// ---- flex tail item (in-place last-child update) ----

fn flexTailItem(parent: *Node, child: *Node) bool {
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
