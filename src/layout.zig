const std = @import("std");
const flow = @import("layout/flow.zig");
const compute_impl = @import("layout/compute.zig");
const flex_sizing = @import("layout/flex_sizing.zig");
const flex_impl = @import("layout/flex.zig");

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

pub fn scratchAlloc() std.mem.Allocator {
    if (!scratch_ready) @panic("layout: initScratch not called");
    return scratch_state.allocator();
}

fn resetScratch() void {
    if (scratch_ready) _ = scratch_state.reset(.retain_capacity);
}

pub const vec = [2]f32;
pub const optv = [2]Opt;
pub const spacev = [2]Space;

pub const input = struct {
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
pub fn sameInput(a: input, b: input) bool {
    return sameOpt(a.known[0], b.known[0]) and sameOpt(a.known[1], b.known[1]) and
        sameOpt(a.parent[0], b.parent[0]) and sameOpt(a.parent[1], b.parent[1]) and
        sameSpace(a.avail[0], b.avail[0]) and sameSpace(a.avail[1], b.avail[1]) and
        a.indefinite[0] == b.indefinite[0] and a.indefinite[1] == b.indefinite[1] and
        a.content == b.content and a.perform == b.perform;
}

pub fn enableFlex() void {}

pub fn compute(root: *Node, width: f32, height: f32) void {
    resetScratch();
    clearCache(root);
    computeInViewport(root, width, height);
}

pub fn computeIncremental(root: *Node, width: f32, height: f32) void {
    resetScratch();
    computeInViewport(root, width, height);
}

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

const layoutSubtreeOutOfFlow = compute_impl.layoutSubtreeOutOfFlow;
const computeInViewport = compute_impl.computeInViewport;
const computeNode = compute_impl.computeNode;
const clearCache = compute_impl.clearCache;

const block = flow.block;
const roundNode = flow.roundNode;
pub const roundf = flow.roundf;

const flex = flex_impl.flex;

const justify = flex_sizing.justify;
const flexTailItem = flex_sizing.flexTailItem;
