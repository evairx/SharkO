const std = @import("std");
const ui = @import("../../ui/ui.zig");
const element = @import("../../ui/element.zig");
const interact = @import("../../ui/interact.zig");
const layout = @import("../../layout.zig");
const font_mod = @import("../../font.zig");
const text = @import("../../ui/text.zig");
const rt = @import("../../ui/render_tree.zig");
const gpu = @import("../../renderer.zig");
const raster_mod = @import("../../raster.zig");
const cpubackend = @import("../../cpubackend.zig");
const run_mod = @import("../../ui/run.zig");

test "positions static, relative, absolute, fixed and sticky resolve insets accurately" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const st_box = try ui.div(a);
    _ = st_box.static().top(50).left(50).w(ui.px(100)).h(ui.px(40));

    const abs_in_rel = try ui.div(a);
    _ = abs_in_rel.absolute().top(5).right(10).w(ui.px(30)).h(ui.px(20));

    const fixed_deep = try ui.div(a);
    _ = fixed_deep.fixed().bottom(16).right(20).w(ui.px(80)).h(ui.px(30));

    const rel_box = try ui.div(a);
    _ = rel_box.relative().left(10).top(15).w(ui.px(200)).h(ui.px(100)).children(&.{ abs_in_rel, fixed_deep });

    const next_flow = try ui.div(a);
    _ = next_flow.static().w(ui.px(100)).h(ui.px(30));

    const abs_thru_static = try ui.div(a);
    _ = abs_thru_static.absolute().left(0).right(0).top(0).h(ui.px(24));
    const static_wrap = try ui.div(a);
    _ = static_wrap.static().w(ui.px(100)).h(ui.px(20)).children(&.{abs_thru_static});

    const sticky_child = try ui.div(a);
    _ = sticky_child.sticky().top(20).w(ui.px(80)).h(ui.px(25));
    const sticky_box = try ui.div(a);
    _ = sticky_box.w(ui.px(200)).h(ui.px(100)).children(&.{sticky_child});

    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(800)).h(ui.px(600)).children(&.{ st_box, rel_box, next_flow, static_wrap, sticky_box });
    layout.compute(root.node, 800, 600);

    try std.testing.expectEqual(@as(f32, 0), st_box.node.getRect().x);
    try std.testing.expectEqual(@as(f32, 0), st_box.node.getRect().y);

    try std.testing.expectEqual(@as(f32, 10), rel_box.node.getRect().x);
    try std.testing.expectEqual(@as(f32, 55), rel_box.node.getRect().y);

    try std.testing.expectEqual(@as(f32, 140), next_flow.node.getRect().y);

    try std.testing.expectEqual(@as(f32, 170), abs_in_rel.node.getRect().x);
    try std.testing.expectEqual(@as(f32, 60), abs_in_rel.node.getRect().y);

    try std.testing.expectEqual(@as(f32, 700), fixed_deep.node.getRect().x);
    try std.testing.expectEqual(@as(f32, 554), fixed_deep.node.getRect().y);

    try std.testing.expectEqual(@as(f32, 0), abs_thru_static.node.getRect().x);
    try std.testing.expectEqual(@as(f32, 800), abs_thru_static.node.getRect().w);

    try std.testing.expectEqual(sticky_box.node.getRect().y + 20, sticky_child.node.getRect().y);
}

test "z-index controls paint order, hit-test order, negative z and stacking contexts" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const top_999 = try ui.div(a);
    _ = top_999.fixed().top(0).left(0).w(ui.px(100)).h(ui.px(100)).bg(0xFF0000).z(999);

    const mid_10 = try ui.div(a);
    _ = mid_10.absolute().top(0).left(0).w(ui.px(100)).h(ui.px(100)).bg(0x00FF00).z(10);

    const low_1 = try ui.div(a);
    _ = low_1.absolute().top(0).left(0).w(ui.px(100)).h(ui.px(100)).bg(0x0000FF).z(1);

    const flow_0 = try ui.div(a);
    _ = flow_0.w(ui.px(100)).h(ui.px(100)).bg(0x888888);

    const neg_1 = try ui.div(a);
    _ = neg_1.absolute().top(0).left(0).w(ui.px(100)).h(ui.px(100)).bg(0x111111).z(-1);

    const trapped_500 = try ui.div(a);
    _ = trapped_500.absolute().top(0).left(0).w(ui.px(100)).h(ui.px(100)).bg(0xFFFF00).z(500);
    const sc_2 = try ui.div(a);
    _ = sc_2.absolute().top(0).left(0).w(ui.px(100)).h(ui.px(100)).z(2).children(&.{trapped_500});

    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(400)).h(ui.px(400)).children(&.{ top_999, mid_10, sc_2, low_1, flow_0, neg_1 });
    layout.compute(root.node, 400, 400);

    var chain = std.ArrayListUnmanaged(*element.Element){};
    defer chain.deinit(a);
    try std.testing.expect(interact.hit(root, 50, 50, interact.identity, &chain, a));
    try std.testing.expectEqual(top_999, chain.items[0]);

    _ = top_999.hiddenOf();
    chain.clearRetainingCapacity();
    try std.testing.expect(interact.hit(root, 50, 50, interact.identity, &chain, a));
    try std.testing.expectEqual(mid_10, chain.items[0]);

    _ = mid_10.hiddenOf();
    chain.clearRetainingCapacity();
    try std.testing.expect(interact.hit(root, 50, 50, interact.identity, &chain, a));
    try std.testing.expectEqual(trapped_500, chain.items[0]);

    _ = sc_2.hiddenOf();
    chain.clearRetainingCapacity();
    try std.testing.expect(interact.hit(root, 50, 50, interact.identity, &chain, a));
    try std.testing.expectEqual(low_1, chain.items[0]);

    _ = low_1.hiddenOf();
    chain.clearRetainingCapacity();
    try std.testing.expect(interact.hit(root, 50, 50, interact.identity, &chain, a));
    try std.testing.expectEqual(flow_0, chain.items[0]);

    _ = flow_0.hiddenOf();
    chain.clearRetainingCapacity();
    try std.testing.expect(interact.hit(root, 50, 50, interact.identity, &chain, a));
    try std.testing.expectEqual(neg_1, chain.items[0]);

    _ = top_999.display(.block);
    _ = mid_10.display(.block);
    _ = sc_2.display(.block);
    _ = low_1.display(.block);
    _ = flow_0.display(.block);
    layout.compute(root.node, 400, 400);

    var dummy_font = font_mod.Font{};
    var ts = text.Typesetter.init(a, &dummy_font);
    defer ts.deinit();
    var rr = gpu.Renderer.init(a);
    defer rr.deinit();
    rr.begin(400, 400, 1);
    rt.paint(&rr, &ts, root, 1);

    try std.testing.expectEqual(@as(usize, 6), rr.quads());
    const q = rr.verts.items;
    const fpq = gpu.floats_per_quad;
    try std.testing.expectApproxEqAbs(@as(f32, 0x11) / 255.0, q[0 * fpq + 16], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0x88) / 255.0, q[1 * fpq + 16], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), q[2 * fpq + 18], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), q[3 * fpq + 16], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), q[3 * fpq + 17], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), q[4 * fpq + 17], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), q[4 * fpq + 16], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), q[5 * fpq + 16], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), q[5 * fpq + 17], 0.01);
}

test "partial drag repaint is bit-identical to full-frame reference across diagonal moves" {
    const scales = [_]f32{ 1.0, 1.25, 1.5 };
    for (scales) |scale| {
        try verifyPartialDragBitIdentical(scale);
    }
}

fn verifyPartialDragBitIdentical(scale: f32) !void {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const log_w: f32 = 600;
    const log_h: f32 = 460;
    const width: i32 = @intFromFloat(@round(log_w * scale));
    const height: i32 = @intFromFloat(@round(log_h * scale));

    const wall_v = try ui.div(a);
    _ = wall_v.absolute().left(480).top(90).w(ui.px(28)).h(ui.px(320)).bg(0x2C3E50).z(15).solid();

    const wall_h = try ui.div(a);
    _ = wall_h.absolute().left(160).top(400).w(ui.px(348)).h(ui.px(28)).bg(0x2C3E50).z(15).solid();

    const card_z20 = try ui.div(a);
    _ = card_z20.w(ui.px(165)).h(ui.px(120)).z(20).rounded(8).bg(0x9B59B6)
        .draggable(.{
        .pos = ui.pos(40, 220),
        .active = &.{ .{ .z = 500 }, .{ .outline = ui.outline(2, 0x2C3E50) } },
        .on_collide = &.{.{ .bg = ui.rgb(0xE74C3C) }},
    });

    const card_z10 = try ui.div(a);
    _ = card_z10.w(ui.px(165)).h(ui.px(120)).z(10).rounded(8).bg(0x3498DB)
        .draggable(.{
        .pos = ui.pos(181, 132),
        .active = &.{ .{ .z = 500 }, .{ .outline = ui.outline(2, 0x2C3E50) } },
        .on_collide = &.{.{ .bg = ui.rgb(0xE74C3C) }},
    });

    const card_z1 = try ui.div(a);
    _ = card_z1.w(ui.px(165)).h(ui.px(120)).z(1).rounded(8).bg(0xE67E22)
        .draggable(.{
        .pos = ui.pos(315, 0),
        .active = &.{ .{ .z = 500 }, .{ .outline = ui.outline(2, 0x2C3E50) } },
        .on_collide = &.{.{ .bg = ui.rgb(0xE74C3C) }},
    });

    const canvas = try ui.div(a);
    defer {
        canvas.deinit();
        a.destroy(canvas);
    }
    _ = canvas.w(ui.px(log_w)).h(ui.px(log_h)).bg(0xF0F0F0)
        .children(&.{ wall_v, wall_h, card_z20, card_z10, card_z1 });

    var dummy_font = font_mod.Font{};
    var ts = text.Typesetter.init(a, &dummy_font);
    defer ts.deinit();
    rt.resolve(&ts, canvas, rt.default_color, rt.default_font_size);
    layout.compute(canvas.node, log_w, log_h);
    rt.syncLayoutRects(canvas, null, a);
    _ = rt.syncVisualBounds(canvas, interact.identity);

    const n_px: usize = @intCast(width * height);
    const partial_px = try a.alloc(u32, n_px);
    defer a.free(partial_px);
    const ref_px = try a.alloc(u32, n_px);
    defer a.free(ref_px);
    @memset(partial_px, 0);
    @memset(ref_px, 0);

    var rs_partial = raster_mod.Raster.init(a);
    defer rs_partial.deinit();
    rs_partial.setTarget(partial_px, width, height, width);

    var rs_ref = raster_mod.Raster.init(a);
    defer rs_ref.deinit();
    rs_ref.setTarget(ref_px, width, height, width);

    var rr = gpu.Renderer.init(a);
    defer rr.deinit();
    var rr_ref = gpu.Renderer.init(a);
    defer rr_ref.deinit();

    const clear = gpu.Color{ .r = 1, .g = 1, .b = 1, .a = 1 };
    const full_clip = [_]raster_mod.irect{.{ .x0 = 0, .y0 = 0, .x1 = width, .y1 = height }};

    rr.begin(width, height, scale);
    rr.clearColor(clear);
    rt.paint(&rr, &ts, canvas, scale);
    rr.flush();
    rs_partial.frame(clear, rr.verts.items, rr.ops.items, rr.stage.items, &full_clip);
    @memcpy(ref_px, partial_px);

    var in = interact.Interaction.init(a);
    defer in.deinit();

    var logical_clips = std.ArrayListUnmanaged(layout.Rect){};
    defer logical_clips.deinit(a);
    var dmg = std.ArrayListUnmanaged(raster_mod.irect){};
    defer dmg.deinit(a);
    var clips_out = std.ArrayListUnmanaged(raster_mod.irect){};
    defer clips_out.deinit(a);

    var dev_clips = std.ArrayListUnmanaged(gpu.ClipRect){};
    defer dev_clips.deinit(a);

    const steps = [_]gpu.Mouse{
        .{ .x = 220 * scale, .y = 180 * scale, .inside = true, .down = true },
        .{ .x = 184 * scale, .y = 145 * scale, .inside = true, .down = true },
        .{ .x = 280 * scale, .y = 120 * scale, .inside = true, .down = true },
        .{ .x = 120 * scale, .y = 260 * scale, .inside = true, .down = true },
        .{ .x = 220 * scale, .y = 420 * scale, .inside = true, .down = true },
        .{ .x = 220 * scale, .y = 420 * scale, .inside = true, .down = false },
    };

    for (steps) |m| {
        const ch = in.update(canvas, m, scale, &.{});
        if (!ch.any()) continue;

        if (ch.moved) {
            for (in.dirty.items) |d| {
                if (d.ch.moved) rt.syncLayoutRects(d.el, null, a);
            }
        }
        _ = rt.syncVisualBounds(canvas, interact.identity);

        logical_clips.clearRetainingCapacity();
        for (in.dirty.items) |d| {
            if (d.ch.moved) {
                if (d.el.prev_vis_bounds.w > 0 and d.el.prev_vis_bounds.h > 0) try logical_clips.append(a, d.el.prev_vis_bounds);
                if (d.el.vis_bounds.w > 0 and d.el.vis_bounds.h > 0) try logical_clips.append(a, d.el.vis_bounds);
            } else {
                const u = rt.unionRect(d.el.prev_vis_bounds, d.el.vis_bounds);
                if (u.w > 0 and u.h > 0) try logical_clips.append(a, u);
            }
        }

        run_mod.toDevClips(&dev_clips, a, logical_clips.items, scale, width, height);
        run_mod.fromDevClips(&logical_clips, a, dev_clips.items, scale);

        dmg.clearRetainingCapacity();
        for (dev_clips.items) |c| {
            try dmg.append(a, .{ .x0 = c.x0, .y0 = c.y0, .x1 = c.x1, .y1 = c.y1 });
        }

        rr.begin(width, height, scale);
        rr.clearColor(clear);
        rt.paintClipped(&rr, &ts, canvas, scale, interact.identity, logical_clips.items);
        rr.flush();

        clips_out.clearRetainingCapacity();
        clips_out = cpubackend.resolvePartialClips(a, &clips_out, &dmg, width, height);
        rs_partial.frame(clear, rr.verts.items, rr.ops.items, rr.stage.items, clips_out.items);

        rr_ref.begin(width, height, scale);
        rr_ref.clearColor(clear);
        rt.paint(&rr_ref, &ts, canvas, scale);
        rr_ref.flush();
        rs_ref.frame(clear, rr_ref.verts.items, rr_ref.ops.items, rr_ref.stage.items, &full_clip);

        try std.testing.expectEqualSlices(u32, ref_px, partial_px);
    }
}

test "resolvePartialClips preserves exact pixel union with zero outside pixels" {
    const a = std.testing.allocator;
    const irect = raster_mod.irect;

    const diag_in = [_]irect{
        .{ .x0 = 178, .y0 = 129, .x1 = 349, .y1 = 255 },
        .{ .x0 = 142, .y0 = 94, .x1 = 313, .y1 = 220 },
    };
    var rs = std.ArrayListUnmanaged(irect){};
    defer rs.deinit(a);
    var out = std.ArrayListUnmanaged(irect){};
    defer out.deinit(a);
    try rs.appendSlice(a, &diag_in);
    out = cpubackend.resolvePartialClips(a, &out, &rs, 600, 460);

    for (out.items, 0..) |r1, i| {
        for (out.items[i + 1 ..]) |r2| {
            try std.testing.expect(r1.intersect(r2).empty());
        }
    }

    const inter = diag_in[0].intersect(diag_in[1]);
    const expected_area = diag_in[0].area() + diag_in[1].area() - inter.area();
    var actual_area: i64 = 0;
    for (out.items) |r1| actual_area += r1.area();
    try std.testing.expectEqual(expected_area, actual_area);
    try std.testing.expect(actual_area < diag_in[0].union_(diag_in[1]).area());

    for (out.items) |r1| {
        try std.testing.expect(!(315 >= r1.x0 and 315 < r1.x1 and 96 >= r1.y0 and 96 < r1.y1));
    }

    rs.clearRetainingCapacity();
    out.clearRetainingCapacity();
    try rs.appendSlice(a, &.{
        .{ .x0 = 100, .y0 = 50, .x1 = 265, .y1 = 170 },
        .{ .x0 = 120, .y0 = 50, .x1 = 285, .y1 = 170 },
    });
    out = cpubackend.resolvePartialClips(a, &out, &rs, 600, 460);
    try std.testing.expectEqual(@as(usize, 1), out.items.len);
    try std.testing.expect(out.items[0].eql(.{ .x0 = 100, .y0 = 50, .x1 = 285, .y1 = 170 }));

    rs.clearRetainingCapacity();
    out.clearRetainingCapacity();
    var k: i32 = 0;
    while (k < 20) : (k += 1) {
        try rs.append(a, .{ .x0 = k * 25, .y0 = k * 20, .x1 = k * 25 + 10, .y1 = k * 20 + 10 });
    }
    out = cpubackend.resolvePartialClips(a, &out, &rs, 600, 460);
    try std.testing.expectEqual(@as(usize, 20), out.items.len);
    var total_20: i64 = 0;
    for (out.items) |r1| total_20 += r1.area();
    try std.testing.expectEqual(@as(i64, 20 * 100), total_20);
}
