const std = @import("std");
const layout = @import("../layout.zig");

const TextCtx = struct { words: i32, word_w: f32, line_h: f32 };

fn textMeasure(ctx: ?*anyopaque, known_w: layout.Opt, known_h: layout.Opt, avail_w: layout.Space, _: layout.Space) layout.Size {
    const c: *const TextCtx = @ptrCast(@alignCast(ctx.?));
    const nat_w = @as(f32, @floatFromInt(c.words)) * c.word_w;
    var w = known_w.v;
    if (!known_w.ok) {
        switch (avail_w.kind) {
            .min_content => w = c.word_w,
            .max_content => w = nat_w,
            .definite => w = @min(avail_w.v, nat_w),
        }
        w = @max(w, c.word_w);
    }
    var h = known_h.v;
    if (!known_h.ok) {
        const per_line = @max(1, @as(i32, @intFromFloat(w / c.word_w)));
        const lines = @divTrunc(c.words + per_line - 1, per_line);
        h = @as(f32, @floatFromInt(lines)) * c.line_h;
    }
    return .{ .w = w, .h = h };
}

const CtxStore = struct {
    fn make(a: std.mem.Allocator, words: i32, ww: f32, lh: f32) ?*anyopaque {
        const p = a.create(TextCtx) catch @panic("oom");
        p.* = .{ .words = words, .word_w = ww, .line_h = lh };
        return @ptrCast(p);
    }
};

fn textNode(a: std.mem.Allocator, words: i32, ww: f32, lh: f32) *layout.Node {
    const n = a.create(layout.Node) catch @panic("oom");
    n.* = .{};
    n.measure = textMeasure;
    n.measure_ctx = CtxStore.make(a, words, ww, lh);
    return n;
}

fn node(a: std.mem.Allocator) *layout.Node {
    const n = a.create(layout.Node) catch @panic("oom");
    n.* = .{};
    return n;
}

fn buildTree(a: std.mem.Allocator) *layout.Node {
    const sidebar = node(a);
    sidebar.style = .{
        .display = .block,
        .width = .{ .unit = .px, .v = 240 },
        .height = .{ .unit = .percent, .v = 100 },
        .padding = .{ .top = 12, .right = 16, .bottom = 12, .left = 16 },
    };
    sidebar.addChild(a, textNode(a, 4, 32, 20));
    const btn = node(a);
    btn.style = .{
        .display = .flex,
        .align_items = .center,
        .justify = .center,
        .width = .{ .unit = .px, .v = 180 },
        .height = .{ .unit = .px, .v = 40 },
        .margin = .{ .top = 10 },
    };
    btn.addChild(a, textNode(a, 2, 28, 18));
    sidebar.addChild(a, btn);

    const Card = struct {
        fn make(al: std.mem.Allocator, w: f32, h: f32) *layout.Node {
            const c = al.create(layout.Node) catch @panic("oom");
            c.* = .{ .style = .{
                .display = .flex,
                .direction = .column,
                .justify = .space_between,
                .width = .{ .unit = .px, .v = w },
                .height = .{ .unit = .px, .v = h },
                .padding = .{ .top = 8, .right = 8, .bottom = 8, .left = 8 },
                .shrink = 1,
            } };
            c.addChild(al, textNode(al, 3, 25, 16));
            const bar = al.create(layout.Node) catch @panic("oom");
            bar.* = .{ .style = .{ .width = .{ .unit = .percent, .v = 50 }, .height = .{ .unit = .px, .v = 12 }, .shrink = 1 } };
            c.addChild(al, bar);
            return c;
        }
    };

    const inline_row = node(a);
    inline_row.style = .{ .display = .block, .padding = .{ .top = 6, .bottom = 6 } };
    inline_row.addChild(a, blk: {
        const n = textNode(a, 2, 24, 18);
        n.style = .{ .display = .@"inline", .padding = .{ .left = 6, .right = 6 }, .shrink = 1 };
        break :blk n;
    });
    inline_row.addChild(a, blk: {
        const n = textNode(a, 3, 24, 18);
        n.style = .{ .display = .@"inline", .padding = .{ .left = 6, .right = 6 }, .shrink = 1 };
        break :blk n;
    });
    inline_row.addChild(a, blk: {
        const n = node(a);
        n.style = .{ .display = .none, .width = .{ .unit = .px, .v = 50 }, .height = .{ .unit = .px, .v = 50 } };
        break :blk n;
    });

    const main_col = node(a);
    main_col.style = .{
        .display = .flex,
        .direction = .column,
        .grow = 1,
        .shrink = 1,
        .gap = .{ .w = 12, .h = 12 },
        .padding = .{ .top = 16, .right = 16, .bottom = 16, .left = 16 },
    };
    main_col.addChild(a, textNode(a, 10, 40, 22));
    const wrap = node(a);
    wrap.style = .{ .display = .flex, .wrap = true, .gap = .{ .w = 10, .h = 10 }, .justify = .space_evenly };
    wrap.addChild(a, Card.make(a, 140, 90));
    wrap.addChild(a, Card.make(a, 180, 90));
    wrap.addChild(a, Card.make(a, 120, 110));
    wrap.addChild(a, Card.make(a, 160, 80));
    main_col.addChild(a, wrap);
    main_col.addChild(a, inline_row);
    const bar_row = node(a);
    bar_row.style = .{ .display = .flex, .justify = .center, .align_items = .center, .height = .{ .unit = .px, .v = 60 } };
    bar_row.addChild(a, blk: {
        const n = node(a);
        n.style = .{ .width = .{ .unit = .percent, .v = 40 }, .height = .{ .unit = .px, .v = 30 }, .shrink = 1 };
        break :blk n;
    });
    main_col.addChild(a, bar_row);

    const root = node(a);
    root.style = .{ .display = .flex, .gap = .{ .w = 16, .h = 16 } };
    root.addChild(a, sidebar);
    root.addChild(a, main_col);
    return root;
}

fn collectRects(n: *layout.Node, out: *std.ArrayListUnmanaged(layout.Rect)) void {
    out.append(std.testing.allocator, n.getRect()) catch @panic("oom");
    for (n.children.items) |c| collectRects(c, out);
}

test "compute incremental resize equals full compute" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    layout.initScratch(std.testing.allocator);
    defer layout.deinitScratch();

    const inc = buildTree(a);
    const ref_root = buildTree(a);

    const sizes = [_][2]f32{
        .{ 1100, 680 },  .{ 1104, 682 }, .{ 860, 584 },  .{ 420, 500 },
        .{ 1920, 1080 }, .{ 640, 360 },  .{ 640, 361 },  .{ 641, 361 },
        .{ 1280, 720 },  .{ 300, 400 },  .{ 1100, 680 },
    };

    layout.compute(inc, sizes[0][0], sizes[0][1]);
    for (sizes, 0..) |sz, step| {
        if (step > 0) layout.computeIncremental(inc, sz[0], sz[1]);
        layout.compute(ref_root, sz[0], sz[1]);

        var got = std.ArrayListUnmanaged(layout.Rect){};
        var want = std.ArrayListUnmanaged(layout.Rect){};
        defer got.deinit(std.testing.allocator);
        defer want.deinit(std.testing.allocator);
        collectRects(inc, &got);
        collectRects(ref_root, &want);
        try std.testing.expectEqual(want.items.len, got.items.len);
        for (got.items, want.items, 0..) |g, w, i| {
            if (g.x != w.x or g.y != w.y or g.w != w.w or g.h != w.h) {
                std.debug.print("step {d} node {d}: got {any} want {any}\n", .{ step, i, g, w });
                return error.LayoutMismatch;
            }
        }
    }
}

test "aspect ratio derives the missing height from resolved width" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    layout.initScratch(std.testing.allocator);
    defer layout.deinitScratch();

    const root = node(a);
    root.style.width = .{ .unit = .px, .v = 320 };
    root.style.height = .{ .unit = .px, .v = 240 };

    const canvas = node(a);
    canvas.style.width = .{ .unit = .percent, .v = 100 };
    canvas.style.aspect_ratio = 16.0 / 9.0;
    root.addChild(a, canvas);

    layout.compute(root, 320, 240);
    try std.testing.expectApproxEqAbs(@as(f32, 320), canvas.getRect().w, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 180), canvas.getRect().h, 0.01);
}

test "subtree relayout lays out absolute descendants revealed from display none" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    layout.initScratch(std.testing.allocator);
    defer layout.deinitScratch();

    // root > panel (fixed size, the in-place relayout boundary) > box (relative) > overlay
    // (absolute, left/right 0) > wrapping text. The overlay starts hidden.
    const root = node(a);
    root.style = .{ .display = .flex, .padding = .{ .left = 30, .top = 20 } };
    const panel = node(a);
    panel.style = .{
        .display = .flex,
        .direction = .column,
        .width = .{ .unit = .px, .v = 400 },
        .height = .{ .unit = .px, .v = 200 },
        .padding = .{ .left = 10, .top = 10, .right = 10, .bottom = 10 },
    };
    root.addChild(a, panel);
    const box = node(a);
    box.style = .{ .position = .relative, .height = .{ .unit = .px, .v = 60 } };
    panel.addChild(a, box);
    const overlay = node(a);
    overlay.style = .{ .display = .none, .position = .absolute };
    overlay.style.insets.left = layout.Opt.some(0);
    overlay.style.insets.right = layout.Opt.some(0);
    overlay.style.insets.top = layout.Opt.some(0);
    const words = textNode(a, 5, 40, 20);
    overlay.addChild(a, words);
    box.addChild(a, overlay);

    layout.compute(root, 800, 600);
    try std.testing.expectEqual(@as(f32, 0), overlay.getRect().w);

    // Reveal the overlay and relayout only the panel, as a display store does.
    overlay.style.display = .block;
    overlay.markDirty();
    box.markDirty();
    try std.testing.expect(layout.computeSubtree(panel));

    const br = box.getRect();
    const orr = overlay.getRect();
    try std.testing.expectEqual(br.x, orr.x);
    try std.testing.expectEqual(br.y, orr.y);
    try std.testing.expectEqual(br.w, orr.w);
    // Five 40 px words fit on one 380 px line.
    try std.testing.expectEqual(@as(f32, 20), words.getRect().h);

    // Same rects as a full layout of the revealed tree.
    const want_box = br;
    layout.compute(root, 800, 600);
    try std.testing.expectEqual(want_box, box.getRect());
    try std.testing.expectEqual(orr, overlay.getRect());
}
