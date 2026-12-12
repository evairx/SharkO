const std = @import("std");
const build_options = @import("build_options");
const ui = @import("../ui/ui.zig");
const store = @import("../ui/store.zig");
const element = @import("../ui/element.zig");
const interact = @import("../ui/interact.zig");
const layout = @import("../layout.zig");
const font_mod = @import("../font.zig");
const text = @import("../ui/text.zig");
const rt = @import("../ui/render_tree.zig");
const hud_mod = @import("../ui/hud.zig");
const profiler = @import("../ui/profiler.zig");
const win32 = @import("../win32.zig");
const gpu = @import("../renderer.zig");
const raster_mod = @import("../raster.zig");
const cpubackend = @import("../cpubackend.zig");
const run_mod = @import("../ui/run.zig");
const svg_mod = @import("../svg.zig");
const media_mod = @import("../media.zig");
const win_mod = @import("../window.zig");

test "reactive Store updates text without leaking or full relayout" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const windir = std.process.getEnvVarOwned(a, "WINDIR") catch try a.dupe(u8, "C:\\Windows");
    defer a.free(windir);
    const path = try std.fmt.allocPrint(a, "{s}\\Fonts\\segoeui.ttf", .{windir});
    defer a.free(path);
    const font_data = try std.fs.cwd().readFileAlloc(a, path, 64 << 20);
    defer a.free(font_data);
    var fnt = try font_mod.Font.parse(font_data);
    defer fnt.deinit();
    var ts = text.Typesetter.init(a, &fnt);
    defer ts.deinit();

    var contador = ui.stores(i32, a, 0);
    defer contador.deinit();

    const label = try ui.textStore(i32, a, &contador, "", "");
    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
        store.dirty_queue.reset();
    }
    _ = root.w(ui.px(200)).h(ui.px(100)).children(&.{label});
    rt.resolve(&ts, root, rt.default_color, rt.default_font_size);
    layout.compute(root.node, 200, 100);

    contador.set(5);

    var scratch = std.ArrayListUnmanaged(*store.Binding){};
    defer scratch.deinit(a);
    var dirty = std.ArrayListUnmanaged(store.DirtyItem){};
    defer dirty.deinit(a);

    const ch = store.flushBindingsInto(a, &ts, &scratch, &dirty);
    try std.testing.expect(ch.paint);
    try std.testing.expectEqualStrings("5", label.text);
}

test "box shadow expands visual damage bounds" {
    const a = std.testing.allocator;
    const box = try ui.div(a);
    defer {
        box.deinit();
        a.destroy(box);
    }

    _ = box.with(.{ .shadow = .{
        .offset_y = 25,
        .blur = 50,
        .spread = -12,
        .color = ui.rgba(0x40000000),
    } });
    _ = box.restyle(false, false);

    const bounds = rt.drawnRect(box, .{ .x = 10, .y = 20, .w = 100, .h = 80 }, interact.identity);
    try std.testing.expectApproxEqAbs(@as(f32, -29), bounds.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 6), bounds.y, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 178), bounds.w, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 158), bounds.h, 0.01);
}

test "display toggling reuses the existing style entry" {
    const a = std.testing.allocator;
    const button = try ui.button(a, "");
    defer {
        button.deinit();
        a.destroy(button);
    }

    const style_count = button.base.items.len;
    _ = button.display(.none);
    try std.testing.expectEqual(layout.Display.none, button.node.style.display);
    _ = button.display(.flex);
    _ = button.display(.none);
    _ = button.display(.flex);
    try std.testing.expectEqual(layout.Display.flex, button.node.style.display);
    try std.testing.expectEqual(style_count, button.base.items.len);
}

test "live style updates replace and clear the base property" {
    const a = std.testing.allocator;
    const box = try ui.div(a);
    defer {
        box.deinit();
        a.destroy(box);
    }

    const first = try box.setBaseStyle(.{ .bg = ui.rgba(0xFF112233) });
    try std.testing.expect(first.paint);
    try std.testing.expectEqual(@as(usize, 1), box.base.items.len);
    try std.testing.expectEqual(@as(u8, 0x11), @as(u8, @intFromFloat(box.bg_color.r * 255)));

    const second = try box.setBaseStyle(.{ .bg = ui.rgba(0xFF445566) });
    try std.testing.expect(second.paint);
    try std.testing.expectEqual(@as(usize, 1), box.base.items.len);
    try std.testing.expectEqual(@as(u8, 0x44), @as(u8, @intFromFloat(box.bg_color.r * 255)));

    const cleared = box.clearBaseStyle(.bg);
    try std.testing.expect(cleared.paint);
    try std.testing.expectEqual(@as(usize, 0), box.base.items.len);
    try std.testing.expectEqual(@as(f32, 0), box.bg_color.a);
}

test "display Store marks the bound element for layout" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();
    defer store.dirty_queue.reset();

    var visible = ui.stores(bool, a, false);
    defer visible.deinit();

    const model = try ui.button(a, "");
    _ = model.w(ui.px(100)).h(ui.px(32)).flexShrink(0);
    const send = try ui.button(a, "");
    _ = send.w(ui.px(32)).h(ui.px(32)).flexShrink(0);
    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(200)).h(ui.px(40)).flex().itemsCenter().gap(8).with(.{ .justify = .end })
        .children(&.{ model, send });
    try ui.displayStore(a, model, &visible, .flex, .none);
    try ui.displayStore(a, send, &visible, .flex, .none);
    layout.compute(root.node, 200, 40);
    try std.testing.expectEqual(layout.Display.none, model.node.style.display);
    try std.testing.expectEqual(layout.Display.none, send.node.style.display);

    visible.set(true);
    var dummy: u8 = 0;
    var scratch = std.ArrayListUnmanaged(*store.Binding){};
    defer scratch.deinit(a);
    var dirty = std.ArrayListUnmanaged(store.DirtyItem){};
    defer dirty.deinit(a);
    const change = store.flushBindingsInto(a, &dummy, &scratch, &dirty);
    layout.computeIncremental(root.node, 200, 40);

    try std.testing.expect(change.layout);
    try std.testing.expectEqual(layout.Display.flex, model.node.style.display);
    try std.testing.expectEqual(layout.Display.flex, send.node.style.display);
    try std.testing.expect(model.node.getRect().x < send.node.getRect().x);
    try std.testing.expectEqual(@as(usize, 2), dirty.items.len);
}

test "position Store moves an absolute layer and its children without layout" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();
    defer store.dirty_queue.reset();

    var pos = ui.stores([2]f32, a, .{ 0, 0 });
    defer pos.deinit();

    const card = try ui.div(a);
    _ = card.w(ui.px(80)).h(ui.px(40));
    const layer = try ui.div(a);
    _ = layer.absolute().left(0).top(0).wFull().hFull().flex().itemsCenter().justifyCenter().children(&.{card});
    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.relative().w(ui.px(400)).h(ui.px(200)).children(&.{layer});
    try ui.positionStore(a, layer, &pos);
    layout.compute(root.node, 400, 200);
    try std.testing.expectApproxEqAbs(@as(f32, 160), card.node.getRect().x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 400), layer.node.getRect().w, 0.01);

    pos.set(.{ -250, 0 });
    var dummy: u8 = 0;
    var scratch = std.ArrayListUnmanaged(*store.Binding){};
    defer scratch.deinit(a);
    var dirty = std.ArrayListUnmanaged(store.DirtyItem){};
    defer dirty.deinit(a);
    const change = store.flushBindingsInto(a, &dummy, &scratch, &dirty);

    try std.testing.expect(!change.layout);
    try std.testing.expect(change.paint);
    try std.testing.expectApproxEqAbs(@as(f32, -90), card.node.getRect().x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 400), layer.node.getRect().w, 0.01);

    // A later full layout keeps the layer where the store put it.
    layout.compute(root.node, 400, 200);
    try std.testing.expectApproxEqAbs(@as(f32, -90), card.node.getRect().x, 0.01);
}

test "Store bindings stay on the queue attached to their app tree" {
    const a = std.testing.allocator;
    var visible = ui.stores(bool, a, false);
    defer visible.deinit();

    var queue: store.BindingQueue = .{};
    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
        queue.reset();
        store.dirty_queue.reset();
    }

    const child = try ui.div(a);
    root.add(child);
    try ui.displayStore(a, child, &visible, .flex, .none);
    store.attachBindings(root, &queue);

    visible.set(true);
    try std.testing.expectEqual(@as(usize, 1), queue.list.items.len);
    try std.testing.expectEqual(@as(usize, 0), store.dirty_queue.list.items.len);

    var scratch = std.ArrayListUnmanaged(*store.Binding){};
    defer scratch.deinit(a);
    var dirty = std.ArrayListUnmanaged(store.DirtyItem){};
    defer dirty.deinit(a);
    var dummy: u8 = 0;
    const changed = store.flushBindingsFrom(&queue, a, &dummy, &scratch, &dirty);
    try std.testing.expect(changed.layout);
    try std.testing.expectEqual(layout.Display.flex, child.node.style.display);

    store.attachBindings(root, &store.dirty_queue);
    visible.set(false);
    try std.testing.expectEqual(@as(usize, 0), queue.list.items.len);
    try std.testing.expectEqual(@as(usize, 1), store.dirty_queue.list.items.len);
    _ = store.flushBindingsInto(a, &dummy, &scratch, &dirty);
    try std.testing.expectEqual(layout.Display.none, child.node.style.display);
}

test "layout scratch survives until every window releases it" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    layout.initScratch(a);
    defer layout.deinitScratch();
    defer layout.deinitScratch();

    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    const child = try ui.div(a);
    _ = root.wFull().hFull().children(&.{child});
    _ = child.w(ui.pct(50)).h(ui.pct(50));
    layout.compute(root.node, 100, 80);
    try std.testing.expectApproxEqAbs(@as(f32, 50), child.node.getRect().w, 0.01);

    layout.deinitScratch();
    layout.compute(root.node, 120, 90);
    try std.testing.expectApproxEqAbs(@as(f32, 60), child.node.getRect().w, 0.01);
}

test "button click mutates store cleanly and interaction tracks hover/active" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    var contador = ui.stores(i32, a, 0);
    defer contador.deinit();
    var en_hover = ui.stores(bool, a, false);
    defer en_hover.deinit();
    defer store.dirty_queue.reset();

    const Actions = struct {
        fn inc(ctx: ?*anyopaque) void {
            const st: *ui.Store(i32) = @ptrCast(@alignCast(ctx.?));
            st.set(st.get() + 1);
        }

        fn hover(value: bool, ctx: ?*anyopaque) void {
            const st: *ui.Store(bool) = @ptrCast(@alignCast(ctx.?));
            st.set(value);
        }
    };

    const btn = try ui.button(a, "Click");
    _ = btn.w(ui.px(100)).h(ui.px(40)).hover_of(&.{.{ .bg = ui.rgb(0x444444) }})
        .on_click_fn(Actions.inc, &contador)
        .on_hover_fn(Actions.hover, &en_hover);
    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(200)).h(ui.px(200)).children(&.{btn});
    layout.compute(root.node, 200, 200);

    var in = interact.Interaction.init(a);
    defer in.deinit();

    // Move over button, press, release.
    _ = in.update(root, .{ .x = 50, .y = 20, .inside = true, .down = false }, 1, &.{});
    try std.testing.expect(btn.hovered);
    try std.testing.expect(en_hover.get());
    _ = in.update(root, .{ .x = 50, .y = 20, .inside = true, .down = true }, 1, &.{});
    try std.testing.expect(btn.pressed);
    _ = in.update(root, .{ .x = 50, .y = 20, .inside = true, .down = false }, 1, &.{});
    try std.testing.expectEqual(@as(i32, 1), contador.get());
    _ = in.update(root, .{ .x = 150, .y = 150, .inside = true, .down = false }, 1, &.{});
    try std.testing.expect(!en_hover.get());
}

test "pointer move callback receives local coordinates and requests paint" {
    const a = std.testing.allocator;
    const Seen = struct {
        x: f32 = -1,
        y: f32 = -1,

        fn move(x: f32, y: f32, ctx: ?*anyopaque) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.x = x;
            self.y = y;
            return true;
        }
    };
    var seen = Seen{};
    const target = try ui.div(a);
    _ = target.w(ui.px(100)).h(ui.px(40)).on_pointer_move_fn(Seen.move, &seen);
    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(200)).h(ui.px(200)).children(&.{target});
    layout.compute(root.node, 200, 200);

    var in = interact.Interaction.init(a);
    defer in.deinit();
    const changed = in.update(root, .{ .x = 50, .y = 20, .inside = true }, 1, &.{});
    try std.testing.expect(changed.paint);
    try std.testing.expectEqual(@as(f32, 50), seen.x);
    try std.testing.expectEqual(@as(f32, 20), seen.y);
}

test "hud and profiler init/toggle/deinit cleanly without leaks" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();
    defer store.dirty_queue.reset();

    const windir = std.process.getEnvVarOwned(a, "WINDIR") catch try a.dupe(u8, "C:\\Windows");
    defer a.free(windir);
    const path = try std.fmt.allocPrint(a, "{s}\\Fonts\\segoeui.ttf", .{windir});
    defer a.free(path);
    const font_data = try std.fs.cwd().readFileAlloc(a, path, 64 << 20);
    defer a.free(font_data);
    var fnt = try font_mod.Font.parse(font_data);
    defer fnt.deinit();
    var ts = text.Typesetter.init(a, &fnt);
    defer ts.deinit();

    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    const txt = try ui.textNode(a, "hola");
    _ = root.w(ui.px(400)).h(ui.px(300)).children(&.{txt});

    var hud = try hud_mod.Hud.init(a, &ts);
    defer hud.deinit();
    hud.toggle();

    var prof = try profiler.Profiler.init(a, &ts, root);
    defer prof.deinit();
    prof.toggle();
    if (build_options.devtools) {
        const CloseFlag = struct {
            closed: bool = false,
            fn close(ctx: ?*anyopaque) void {
                const self: *@This() = @ptrCast(@alignCast(ctx.?));
                self.closed = true;
            }
        };
        var close_flag = CloseFlag{};
        prof.setCloseWindow(CloseFlag.close, &close_flag);

        const panel = prof.panelRoot().?;
        rt.resolve(&ts, panel, rt.default_color, rt.default_font_size);

        var scratch = std.ArrayListUnmanaged(*store.Binding){};
        defer scratch.deinit(a);
        var dirty = std.ArrayListUnmanaged(store.DirtyItem){};
        defer dirty.deinit(a);
        _ = store.flushBindingsInto(a, &ts, &scratch, &dirty);
        layout.compute(panel.node, 420, 680);

        const list = panel.kids.items[3];
        const row_button = list.kids.items[0];
        const selected_bg = row_button.kids.items[0];
        try std.testing.expectEqual(layout.Display.none, selected_bg.node.style.display);

        var interaction = interact.Interaction.init(a);
        defer interaction.deinit();
        const row_rect = row_button.node.getRect();
        const row_x = row_rect.x + row_rect.w / 2;
        const row_y = row_rect.y + row_rect.h / 2;
        _ = interaction.update(panel, .{ .x = row_x, .y = row_y, .inside = true }, 1, &.{});
        _ = interaction.update(panel, .{ .x = row_x, .y = row_y, .inside = true, .down = true }, 1, &.{});
        _ = interaction.update(panel, .{ .x = row_x, .y = row_y, .inside = true }, 1, &.{});
        _ = store.flushBindingsInto(a, &ts, &scratch, &dirty);
        try std.testing.expectEqual(layout.Display.block, selected_bg.node.style.display);

        const close_button = panel.kids.items[0].kids.items[1];
        const close_rect = close_button.node.getRect();
        const close_x = close_rect.x + close_rect.w / 2;
        const close_y = close_rect.y + close_rect.h / 2;
        _ = interaction.update(panel, .{ .x = close_x, .y = close_y, .inside = true }, 1, &.{});
        _ = interaction.update(panel, .{ .x = close_x, .y = close_y, .inside = true, .down = true }, 1, &.{});
        _ = interaction.update(panel, .{ .x = close_x, .y = close_y, .inside = true }, 1, &.{});
        try std.testing.expect(close_flag.closed);
        _ = store.flushBindingsInto(a, &ts, &scratch, &dirty);
    }
}

test "win32 heap_allocator handles normal, over-aligned and realloc operations" {
    const a = win32.heap_allocator;

    var list = std.ArrayListUnmanaged(u32){};
    defer list.deinit(a);
    for (0..256) |i| try list.append(a, @intCast(i));
    try std.testing.expectEqual(@as(usize, 256), list.items.len);
    try std.testing.expectEqual(@as(u32, 255), list.items[255]);

    const over = try a.alignedAlloc(u8, 64, 128);
    defer a.free(over);
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(over.ptr) % 64);
    @memset(over, 0xAB);
    try std.testing.expectEqual(@as(u8, 0xAB), over[127]);
}

test "reactive Store integer formatting covers negatives and extremes" {
    const a = std.testing.allocator;
    var st = ui.stores(i32, a, -42);
    defer st.deinit();
    defer store.dirty_queue.reset();

    const lbl = try ui.textStore(i32, a, &st, "N=", "!");
    defer {
        lbl.deinit();
        a.destroy(lbl);
    }
    try std.testing.expectEqualStrings("N=-42!", lbl.text);

    var st_min = ui.stores(i32, a, std.math.minInt(i32));
    defer st_min.deinit();
    const lbl_min = try ui.textStore(i32, a, &st_min, "", "");
    defer {
        lbl_min.deinit();
        a.destroy(lbl_min);
    }
    try std.testing.expectEqualStrings("-2147483648", lbl_min.text);
}

test "draggable element moves, clamps to bounds, collides with solid walls and slides" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const DragLog = struct {
        x: f32 = 0,
        y: f32 = 0,
        colliding: bool = false,
        calls: usize = 0,
        fn cb(x: f32, y: f32, col: bool, ctx: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.x = x;
            self.y = y;
            self.colliding = col;
            self.calls += 1;
        }
    };
    var dlog = DragLog{};

    const wall_v = try ui.div(a);
    _ = wall_v.pos(350, 80).w(ui.px(30)).h(ui.px(320)).bg(0x2C3E50).solid();

    const wall_h = try ui.div(a);
    _ = wall_h.pos(80, 370).w(ui.px(300)).h(ui.px(30)).bg(0x2C3E50).solid();

    const txt = try ui.textNode(a, "Arrástrame");
    const caja = try ui.div(a);
    _ = caja.w(ui.px(150)).h(ui.px(150))
        .flex().itemsCenter().justifyCenter()
        .bg(0x3498DB).colorHex(0xFFFFFF)
        .children(&.{txt})
        .draggable(.{
        .pos = ui.pos(100, 100),
        .active = &.{.{ .outline = ui.outline(2, 0x2C3E50) }},
        .on_collide = &.{.{ .bg = ui.rgb(0xE74C3C) }},
        .on_drag = DragLog.cb,
        .ctx = &dlog,
    });

    const canvas = try ui.div(a);
    defer {
        canvas.deinit();
        a.destroy(canvas);
    }
    _ = canvas.w(ui.px(1100)).h(ui.px(680)).bg(0xF0F0F0).children(&.{ wall_v, wall_h, caja });
    layout.compute(canvas.node, 1100, 680);

    try std.testing.expectEqual(@as(f32, 100), caja.node.getRect().x);
    try std.testing.expectEqual(@as(f32, 100), caja.node.getRect().y);
    try std.testing.expectEqual(@as(f32, 350), wall_v.node.getRect().x);
    try std.testing.expectEqual(@as(f32, 370), wall_h.node.getRect().y);

    var in = interact.Interaction.init(a);
    defer in.deinit();

    // 1. Hover over box -> grab cursor.
    _ = in.update(canvas, .{ .x = 150, .y = 150, .inside = true, .down = false }, 1, &.{});
    try std.testing.expectEqual(@as(@TypeOf(in.cursor), .grab), in.cursor);
    try std.testing.expectEqual(@as(f32, 0), caja.outline_width);

    // 2. Press -> grabbing cursor + active outline.
    _ = in.update(canvas, .{ .x = 150, .y = 150, .inside = true, .down = true }, 1, &.{});
    try std.testing.expectEqual(@as(@TypeOf(in.cursor), .grabbing), in.cursor);
    try std.testing.expectEqual(@as(f32, 2), caja.outline_width);
    try std.testing.expect(!caja.colliding);

    // 3. Drag freely +30px right (100 -> 130): no collision, no layout relayout needed.
    const ch_free = in.update(canvas, .{ .x = 180, .y = 150, .inside = true, .down = true }, 1, &.{});
    try std.testing.expect(ch_free.moved);
    try std.testing.expect(!ch_free.layout);
    try std.testing.expectEqual(@as(f32, 130), caja.node.getRect().x);
    try std.testing.expectEqual(@as(f32, 100), caja.node.getRect().y);
    try std.testing.expect(!caja.colliding);

    // 4. Swept fast drag right across thin 30px vertical wall (x=350): must stop at 350-150=200 and turn red!
    const ch_wall = in.update(canvas, .{ .x = 600, .y = 150, .inside = true, .down = true }, 1, &.{});
    try std.testing.expect(ch_wall.moved);
    try std.testing.expectEqual(@as(f32, 200), caja.node.getRect().x);
    try std.testing.expect(caja.colliding);
    try std.testing.expect(dlog.colliding);
    try std.testing.expectApproxEqAbs(@as(f32, 0xE7) / 255.0, caja.bg_color.r, 0.01);

    // 5. Slide down along vertical wall until hitting horizontal wall (y=370 -> 370-150=220).
    _ = in.update(canvas, .{ .x = 250, .y = 400, .inside = true, .down = true }, 1, &.{});
    try std.testing.expectEqual(@as(f32, 200), caja.node.getRect().x);
    try std.testing.expectEqual(@as(f32, 220), caja.node.getRect().y);
    try std.testing.expect(caja.colliding);

    // 6. Drag far past left window border -> clamps to x=0 and reports collision.
    _ = in.update(canvas, .{ .x = -100, .y = 200, .inside = false, .down = true }, 1, &.{});
    try std.testing.expectEqual(@as(f32, 0), caja.node.getRect().x);
    try std.testing.expect(caja.colliding);

    // 7. Release mouse -> outline & red collision clear, dragged position preserved!
    _ = in.update(canvas, .{ .x = 50, .y = 200, .inside = true, .down = false }, 1, &.{});
    try std.testing.expect(!caja.dragging);
    try std.testing.expect(!caja.colliding);
    try std.testing.expectEqual(@as(f32, 0), caja.outline_width);
    try std.testing.expectApproxEqAbs(@as(f32, 0x34) / 255.0, caja.bg_color.r, 0.01);
    try std.testing.expectEqual(@as(f32, 0), caja.node.getRect().x);
    // Child text node moved along with caja!
    try std.testing.expect(txt.node.getRect().x >= 0 and txt.node.getRect().x < 150);
    try std.testing.expect(dlog.calls >= 4);
}

test "positions static, relative, absolute, fixed and sticky resolve insets accurately" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    // Static element ignores top/left offsets and stays in flow at (0, 0).
    const st_box = try ui.div(a);
    _ = st_box.static().top(50).left(50).w(ui.px(100)).h(ui.px(40));

    // Relative element shifts by (10, 15) without moving the sibling after it,
    // and acts as containing block for its absolute child.
    const abs_in_rel = try ui.div(a);
    _ = abs_in_rel.absolute().top(5).right(10).w(ui.px(30)).h(ui.px(20));

    const fixed_deep = try ui.div(a);
    _ = fixed_deep.fixed().bottom(16).right(20).w(ui.px(80)).h(ui.px(30));

    const rel_box = try ui.div(a);
    _ = rel_box.relative().left(10).top(15).w(ui.px(200)).h(ui.px(100)).children(&.{ abs_in_rel, fixed_deep });

    // Following flow sibling starts at y = 40 + 100 = 140 (unaffected by rel_box's top(15)).
    const next_flow = try ui.div(a);
    _ = next_flow.static().w(ui.px(100)).h(ui.px(30));

    // Absolute child inside a static wrapper bypasses the wrapper and aligns to root.
    const abs_thru_static = try ui.div(a);
    _ = abs_thru_static.absolute().left(0).right(0).top(0).h(ui.px(24));
    const static_wrap = try ui.div(a);
    _ = static_wrap.static().w(ui.px(100)).h(ui.px(20)).children(&.{abs_thru_static});

    // Sticky child clamps to parent's top(20) inset.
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
    try std.testing.expectEqual(@as(f32, 55), rel_box.node.getRect().y); // 40 + 15

    // Sibling after relative keeps original flow Y = 40 + 100 = 140.
    try std.testing.expectEqual(@as(f32, 140), next_flow.node.getRect().y);

    // Absolute inside relative: x = 10 + (200 - 30 - 10) = 170, y = 55 + 5 = 60.
    try std.testing.expectEqual(@as(f32, 170), abs_in_rel.node.getRect().x);
    try std.testing.expectEqual(@as(f32, 60), abs_in_rel.node.getRect().y);

    // Fixed deeply nested inside rel_box still anchors to viewport (800x600)!
    try std.testing.expectEqual(@as(f32, 700), fixed_deep.node.getRect().x); // 800 - 80 - 20
    try std.testing.expectEqual(@as(f32, 554), fixed_deep.node.getRect().y); // 600 - 30 - 16

    // Absolute through static wrapper stretches to full root width = 800.
    try std.testing.expectEqual(@as(f32, 0), abs_thru_static.node.getRect().x);
    try std.testing.expectEqual(@as(f32, 800), abs_thru_static.node.getRect().w);

    // Sticky clamped to top(20) inside sticky_box.
    try std.testing.expectEqual(sticky_box.node.getRect().y + 20, sticky_child.node.getRect().y);
}

test "z-index controls paint order, hit-test order, negative z and stacking contexts" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    // Declared in REVERSE z order: z(999), z(10), z(1), normal flow, z(-1).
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

    // Stacking context isolation: child z(500) inside z(2) stays below sibling z(10).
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

    // 1. Hit-test at (50, 50) must hit z(999) first!
    var chain = std.ArrayListUnmanaged(*element.Element){};
    defer chain.deinit(a);
    try std.testing.expect(interact.hit(root, 50, 50, interact.identity, &chain, a));
    try std.testing.expectEqual(top_999, chain.items[0]);

    // Hide z(999) -> next topmost must be mid_10 (beats sc_2's trapped z(500)!).
    _ = top_999.hiddenOf();
    chain.clearRetainingCapacity();
    try std.testing.expect(interact.hit(root, 50, 50, interact.identity, &chain, a));
    try std.testing.expectEqual(mid_10, chain.items[0]);

    // Hide mid_10 -> next must be trapped_500 inside sc_2 (z=2 beats low_1 z=1).
    _ = mid_10.hiddenOf();
    chain.clearRetainingCapacity();
    try std.testing.expect(interact.hit(root, 50, 50, interact.identity, &chain, a));
    try std.testing.expectEqual(trapped_500, chain.items[0]);

    // Hide sc_2 -> next must be low_1 (z=1 beats normal flow and z=-1).
    _ = sc_2.hiddenOf();
    chain.clearRetainingCapacity();
    try std.testing.expect(interact.hit(root, 50, 50, interact.identity, &chain, a));
    try std.testing.expectEqual(low_1, chain.items[0]);

    // Hide low_1 -> next must be normal flow_0 (beats neg_1 z=-1).
    _ = low_1.hiddenOf();
    chain.clearRetainingCapacity();
    try std.testing.expect(interact.hit(root, 50, 50, interact.identity, &chain, a));
    try std.testing.expectEqual(flow_0, chain.items[0]);

    // Hide flow_0 -> finally hits neg_1 (z=-1).
    _ = flow_0.hiddenOf();
    chain.clearRetainingCapacity();
    try std.testing.expect(interact.hit(root, 50, 50, interact.identity, &chain, a));
    try std.testing.expectEqual(neg_1, chain.items[0]);

    // 2. Verify paint order directly via Renderer quads (back-to-front: neg_1 -> flow_0 -> low_1 -> trapped_500 -> mid_10 -> top_999).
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

    // Expect 6 filled quads in exact back-to-front order:
    //   0: neg_1 (#111111)
    //   1: flow_0 (#888888)
    //   2: low_1 (#0000FF)
    //   3: trapped_500 (#FFFF00, inside sc_2 z=2)
    //   4: mid_10 (#00FF00)
    //   5: top_999 (#FF0000)
    try std.testing.expectEqual(@as(usize, 6), rr.quads());
    const q = rr.verts.items;
    const fpq = gpu.floats_per_quad;
    // Quad 0: neg_1 (r ~ 0x11/255)
    try std.testing.expectApproxEqAbs(@as(f32, 0x11) / 255.0, q[0 * fpq + 16], 0.01);
    // Quad 1: flow_0 (r ~ 0x88/255)
    try std.testing.expectApproxEqAbs(@as(f32, 0x88) / 255.0, q[1 * fpq + 16], 0.01);
    // Quad 2: low_1 (b = 1)
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), q[2 * fpq + 18], 0.01);
    // Quad 3: trapped_500 (r = 1, g = 1, b = 0)
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), q[3 * fpq + 16], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), q[3 * fpq + 17], 0.01);
    // Quad 4: mid_10 (g = 1, r = 0)
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), q[4 * fpq + 17], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), q[4 * fpq + 16], 0.01);
    // Quad 5: top_999 (r = 1, g = 0)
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

    // Exact app-zig card + wall geometry: orange card z(1) flush against wall_v at (315, 0),
    // blue card z(10) dragged diagonally past orange's bottom-left corner, purple card z(20) overlapping.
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

    // Frame 0: initial full paint into both buffers.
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

    // Drag sequence: press on card_z10 at (220, 180), then drag diagonally past
    // card_z1's bottom-left corner (where old/new bounding union pokes into card_z1!),
    // across card_z1, across card_z20, into wall_h, and release!
    const steps = [_]gpu.Mouse{
        .{ .x = 220 * scale, .y = 180 * scale, .inside = true, .down = true }, // press -> z(500) + outline
        .{ .x = 184 * scale, .y = 145 * scale, .inside = true, .down = true }, // diagonal up-left past card_z1 corner!
        .{ .x = 280 * scale, .y = 120 * scale, .inside = true, .down = true }, // over card_z1
        .{ .x = 120 * scale, .y = 260 * scale, .inside = true, .down = true }, // over card_z20
        .{ .x = 220 * scale, .y = 420 * scale, .inside = true, .down = true }, // collide wall_h
        .{ .x = 220 * scale, .y = 420 * scale, .inside = true, .down = false }, // release -> z(10), outline off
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

        // Partial repaint path.
        rr.begin(width, height, scale);
        rr.clearColor(clear);
        rt.paintClipped(&rr, &ts, canvas, scale, interact.identity, logical_clips.items);
        rr.flush();

        clips_out.clearRetainingCapacity();
        clips_out = cpubackend.resolvePartialClips(a, &clips_out, &dmg, width, height);
        rs_partial.frame(clear, rr.verts.items, rr.ops.items, rr.stage.items, clips_out.items);

        // Reference full-frame paint.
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

    // 1. Diagonal drag pair: old=[178..349, 129..255], new=[142..313, 94..220].
    //    Must NOT include the waste corner (315, 96) that overlaps a neighboring card.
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

    // Every pair of output rects must be strictly disjoint.
    for (out.items, 0..) |r1, i| {
        for (out.items[i + 1 ..]) |r2| {
            try std.testing.expect(r1.intersect(r2).empty());
        }
    }

    // Exact area match: area(A) + area(B) - area(A ∩ B), strictly less than union bounding box.
    const inter = diag_in[0].intersect(diag_in[1]);
    const expected_area = diag_in[0].area() + diag_in[1].area() - inter.area();
    var actual_area: i64 = 0;
    for (out.items) |r1| actual_area += r1.area();
    try std.testing.expectEqual(expected_area, actual_area);
    try std.testing.expect(actual_area < diag_in[0].union_(diag_in[1]).area());

    // Outside corner (315, 96) must not be covered by any output rect.
    for (out.items) |r1| {
        try std.testing.expect(!(315 >= r1.x0 and 315 < r1.x1 and 96 >= r1.y0 and 96 < r1.y1));
    }

    // 2. Pure horizontal move (dy == 0) coalesces to 1 single rect with zero waste.
    rs.clearRetainingCapacity();
    out.clearRetainingCapacity();
    try rs.appendSlice(a, &.{
        .{ .x0 = 100, .y0 = 50, .x1 = 265, .y1 = 170 },
        .{ .x0 = 120, .y0 = 50, .x1 = 285, .y1 = 170 },
    });
    out = cpubackend.resolvePartialClips(a, &out, &rs, 600, 460);
    try std.testing.expectEqual(@as(usize, 1), out.items.len);
    try std.testing.expect(out.items[0].eql(.{ .x0 = 100, .y0 = 50, .x1 = 285, .y1 = 170 }));

    // 3. >16 disjoint rects must never collapse into a bounding box covering outside pixels.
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

test "svg parser and rasterizer render microphone paths with currentColor tinting" {
    const a = std.testing.allocator;
    const mic_svg =
        \\<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round">
        \\  <path stroke="none" d="M0 0h24v24H0z" fill="none" />
        \\  <path d="M9 5a3 3 0 0 1 3 -3a3 3 0 0 1 3 3v5a3 3 0 0 1 -3 3a3 3 0 0 1 -3 -3l0 -5" />
        \\  <path d="M5 10a7 7 0 0 0 14 0" />
        \\  <path d="M8 21l8 0" />
        \\  <path d="M12 17l0 4" />
        \\</svg>
    ;

    var doc = try svg_mod.parse(a, mic_svg);
    defer doc.deinit();

    try std.testing.expectEqual(@as(f32, 20), doc.width);
    try std.testing.expectEqual(@as(f32, 20), doc.height);
    try std.testing.expectEqual(@as(f32, 24), doc.vb_w);
    try std.testing.expect(doc.uses_current_color);
    try std.testing.expectEqual(@as(usize, 4), doc.shapes.items.len);

    const buf = try a.alloc(u8, 20 * 20 * 4);
    defer a.free(buf);
    svg_mod.rasterizeInto(&doc, buf, 20, 20, .{ .r = 1, .g = 1, .b = 1, .a = 1 });

    var lit_px: usize = 0;
    var i: usize = 0;
    while (i < buf.len) : (i += 4) {
        if (buf[i + 3] > 128) {
            lit_px += 1;
            // White premultiplied BGRA must have B == G == R == A.
            try std.testing.expectEqual(buf[i + 3], buf[i]);
            try std.testing.expectEqual(buf[i + 3], buf[i + 1]);
            try std.testing.expectEqual(buf[i + 3], buf[i + 2]);
        }
    }
    try std.testing.expect(lit_px > 25);

    // Re-rasterizing with red currentColor reuses the same buffer and tints R > B.
    svg_mod.rasterizeInto(&doc, buf, 20, 20, .{ .r = 1, .g = 0, .b = 0, .a = 1 });
    var red_px: usize = 0;
    i = 0;
    while (i < buf.len) : (i += 4) {
        if (buf[i + 3] > 128) {
            red_px += 1;
            try std.testing.expect(buf[i + 2] > 128 and buf[i] == 0 and buf[i + 1] == 0);
        }
    }
    try std.testing.expectEqual(lit_px, red_px);
}

test "media decodes data-uri base64 PNG and base64 SVG without leaks" {
    const a = std.testing.allocator;
    // Valid 1x1 solid red PNG (#FF0000) in base64 data URI.
    const red_png_uri = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC";
    const loaded_png = try media_mod.loadBytes(a, red_png_uri, null);
    defer a.free(loaded_png.data);
    try std.testing.expect(!loaded_png.is_svg);

    const bmp = try media_mod.decodeRasterImage(a, loaded_png.data);
    defer a.free(bmp.bgra);
    try std.testing.expectEqual(@as(i32, 1), bmp.w);
    try std.testing.expectEqual(@as(i32, 1), bmp.h);
    // Premultiplied BGRA8 for #FF0000: B=0, G=0, R=255, A=255.
    try std.testing.expectEqual(@as(u8, 0), bmp.bgra[0]);
    try std.testing.expectEqual(@as(u8, 0), bmp.bgra[1]);
    try std.testing.expectEqual(@as(u8, 255), bmp.bgra[2]);
    try std.testing.expectEqual(@as(u8, 255), bmp.bgra[3]);

    // Data URI SVG (base64): `<svg width="16" height="16"><circle cx="8" cy="8" r="6" fill="#00ff00"/></svg>`
    const svg_uri = "data:image/svg+xml;base64,PHN2ZyB3aWR0aD0iMTYiIGhlaWdodD0iMTYiPjxjaXJjbGUgY3g9IjgiIGN5PSI4IiByPSI2IiBmaWxsPSIjMDBmZjAwIi8+PC9zdmc+";
    const loaded_svg = try media_mod.loadBytes(a, svg_uri, null);
    defer a.free(loaded_svg.data);
    try std.testing.expect(loaded_svg.is_svg);

    const img_el = try ui.image(a, red_png_uri);
    defer {
        img_el.deinit();
        a.destroy(img_el);
    }
    try std.testing.expect(img_el.media_state != null);
    try std.testing.expectEqual(@as(f32, 1), img_el.media_state.?.nat_w);
    try std.testing.expectEqual(@as(f32, 1), img_el.media_state.?.nat_h);
    try img_el.setImageSource(svg_uri);
    try std.testing.expectEqual(@as(f32, 16), img_el.media_state.?.nat_w);
    try std.testing.expectEqual(@as(f32, 16), img_el.media_state.?.nat_h);
    try img_el.setImageSource("");
    try std.testing.expectEqual(@as(f32, 0), img_el.media_state.?.nat_w);
}

test "inputText supports focus, UTF-8 typing, selection, backspace, multiline enter and paint" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const inp = try ui.inputText(a);
    _ = inp.w(ui.px(260)).h(ui.px(80)).p(8).bg(0x1D1D1D).colorHex(0xFFFFFF)
        .placeholder("Escribe...");

    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(400)).h(ui.px(200)).children(&.{inp});

    var dummy_font = font_mod.Font{};
    var ts = text.Typesetter.init(a, &dummy_font);
    defer ts.deinit();
    rt.resolve(&ts, root, rt.default_color, rt.default_font_size);
    layout.compute(root.node, 400, 200);

    var in = interact.Interaction.init(a);
    defer in.deinit();

    // Hover over input -> ibeam cursor.
    _ = in.update(root, .{ .x = 50, .y = 30, .inside = true, .down = false }, 1, &.{});
    try std.testing.expectEqual(@as(@TypeOf(in.cursor), .ibeam), in.cursor);

    // Click inside input -> focuses it.
    _ = in.update(root, .{ .x = 50, .y = 30, .inside = true, .down = true }, 1, &.{});
    try std.testing.expectEqual(inp, in.focused.?);
    try std.testing.expect(inp.input_state.?.focused);

    const is = inp.input_state.?;
    // Type "Hoñ\nA" including UTF-8 ñ (Shift+Enter inserts newline, plain Enter submits).
    try std.testing.expect(is.handleEvent(.{ .char = 'H' }, &ts, inp).paint);
    try std.testing.expect(is.handleEvent(.{ .char = 'o' }, &ts, inp).paint);
    try std.testing.expect(is.handleEvent(.{ .char = 0x00F1 }, &ts, inp).paint); // ñ
    try std.testing.expect(is.handleEvent(.{ .key = .{ .vk = win32.VK_RETURN, .shift = true } }, &ts, inp).paint);
    try std.testing.expect(is.handleEvent(.{ .char = 'A' }, &ts, inp).paint);
    try std.testing.expectEqualStrings("Ho\xc3\xb1\nA", inp.getValue());

    // Backspace deletes 'A', then '\n', then 'ñ' as a full UTF-8 codepoint.
    try std.testing.expect(is.handleEvent(.{ .key = .{ .vk = win32.VK_BACK } }, &ts, inp).paint);
    try std.testing.expect(is.handleEvent(.{ .key = .{ .vk = win32.VK_BACK } }, &ts, inp).paint);
    try std.testing.expect(is.handleEvent(.{ .key = .{ .vk = win32.VK_BACK } }, &ts, inp).paint);
    try std.testing.expectEqualStrings("Ho", inp.getValue());

    // Ctrl+A selects all and typing replaces selection.
    try std.testing.expect(is.handleEvent(.{ .key = .{ .vk = 'A', .ctrl = true } }, &ts, inp).paint);
    try std.testing.expect(is.hasSelection());
    try std.testing.expect(is.handleEvent(.{ .char = 'Z' }, &ts, inp).paint);
    try std.testing.expectEqualStrings("Z", inp.getValue());

    // Paint produces box + caret quads cleanly without leaks.
    var rr = gpu.Renderer.init(a);
    defer rr.deinit();
    rr.begin(400, 200, 1);
    rt.paint(&rr, &ts, root, 1);
    try std.testing.expect(rr.quads() >= 2);
}

test "icon button uses its fixed outer size and keeps intrinsic SVG sizing" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const icon = try ui.svg(a, "<svg width=\"18\" height=\"18\" viewBox=\"0 0 24 24\"><path d=\"M10 14l11 -11\"/></svg>");
    const button = try ui.button(a, "");
    _ = button.with(.{ .width = ui.px(30) })
        .with(.{ .height = ui.px(30) })
        .p(6)
        .itemsCenter()
        .justifyCenter()
        .children(&.{icon});

    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(100)).h(ui.px(100)).flex().itemsCenter().justifyCenter().children(&.{button});

    var dummy_font = font_mod.Font{};
    var ts = text.Typesetter.init(a, &dummy_font);
    defer ts.deinit();
    rt.resolve(&ts, root, rt.default_color, rt.default_font_size);
    layout.compute(root.node, 100, 100);

    const button_rect = button.node.getRect();
    const icon_rect = icon.node.getRect();
    try std.testing.expectEqual(@as(f32, 30), button_rect.w);
    try std.testing.expectEqual(@as(f32, 30), button_rect.h);
    try std.testing.expectEqual(@as(f32, 18), icon_rect.w);
    try std.testing.expectEqual(@as(f32, 18), icon_rect.h);
    try std.testing.expectEqual(button_rect.x + 6, icon_rect.x);
    try std.testing.expectEqual(button_rect.y + 6, icon_rect.y);
}

test "SVG and image content contain within a stretched element" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const icon = try ui.svg(a, "<svg width=\"20\" height=\"10\" viewBox=\"0 0 20 10\"><path d=\"M0 0h20v10H0z\"/></svg>");
    _ = icon.wFull().hFull();
    const box = try ui.div(a);
    defer {
        box.deinit();
        a.destroy(box);
    }
    _ = box.w(ui.px(40)).h(ui.px(40)).flex().itemsCenter().justifyCenter().children(&.{icon});

    var dummy_font = font_mod.Font{};
    var ts = text.Typesetter.init(a, &dummy_font);
    defer ts.deinit();
    rt.resolve(&ts, box, rt.default_color, rt.default_font_size);
    layout.compute(box.node, 40, 40);
    try std.testing.expectEqual(@as(f32, 40), icon.node.getRect().w);
    try std.testing.expectEqual(@as(f32, 40), icon.node.getRect().h);

    var rr = gpu.Renderer.init(a);
    defer rr.deinit();
    rr.begin(40, 40, 1);
    rt.paint(&rr, &ts, box, 1);

    var image_quad: ?usize = null;
    for (rr.ops.items) |op| {
        if (op.kind == .image) {
            image_quad = @as(usize, op.a) * gpu.floats_per_quad;
            break;
        }
    }
    try std.testing.expect(image_quad != null);
    const quad = image_quad.?;
    try std.testing.expectEqual(@as(f32, 0), rr.verts.items[quad]);
    try std.testing.expectEqual(@as(f32, 10), rr.verts.items[quad + 1]);
    try std.testing.expectEqual(@as(f32, 40), rr.verts.items[quad + 2]);
    try std.testing.expectEqual(@as(f32, 30), rr.verts.items[quad + 3]);
}

test "CSS border-box, flex-1 textarea, and focus-within match browser geometry and border compositing" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const inp = try ui.inputText(a);
    _ = inp.placeholder("Escribe un mensaje...").wFull().flex1()
        .bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 })
        .colorHex(0xFFFFFF).placeholderColorHex(0x525252).fontSize(16.32);

    const icon = try ui.svg(a, "<svg width=\"20\" height=\"20\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><path d=\"M12 2v20\"/></svg>");
    const btn = try ui.button(a, "");
    _ = btn.p(6).rounded(8).colorHex(0xA3A3A3).children(&.{icon});

    const row = try ui.div(a);
    _ = row.flex().with(.{ .justify = .end }).children(&.{btn});

    const card = try ui.div(a);
    _ = card.w(ui.px(400)).h(ui.rem(6)).flexCol().with(.{ .justify = .space_between })
        .p(12).rounded(12).bg(0x1D1D1D).border(1, 0x1AFFFFFF)
        .focus_within_of(&.{.{ .border = ui.border(1, 0x40FFFFFF) }})
        .children(&.{ inp, row });

    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(500)).h(ui.px(200)).flex().justifyCenter().itemsCenter().bg(0x191919).children(&.{card});

    var dummy_font = font_mod.Font{};
    var ts = text.Typesetter.init(a, &dummy_font);
    defer ts.deinit();
    rt.resolve(&ts, root, rt.default_color, rt.default_font_size);
    layout.compute(root.node, 500, 200);

    // Card outer border-box is strictly 400x96 (border is inside, not 402x98).
    const cr = card.node.getRect();
    try std.testing.expectEqual(@as(f32, 400), cr.w);
    try std.testing.expectEqual(@as(f32, 96), cr.h);

    // Inner content area is 374x70 (1px border + 12px padding on every side).
    // Button is 32x32 (20px svg + 6px*2 padding), sitting cleanly above bottom 13px inset.
    const ir = inp.node.getRect();
    const br = btn.node.getRect();
    const sr = icon.node.getRect();
    try std.testing.expectEqual(cr.x + 13, ir.x);
    try std.testing.expectEqual(cr.y + 13, ir.y);
    try std.testing.expectEqual(@as(f32, 374), ir.w);
    try std.testing.expectEqual(@as(f32, 38), ir.h);
    try std.testing.expectEqual(@as(f32, 32), br.w);
    try std.testing.expectEqual(@as(f32, 32), br.h);
    try std.testing.expectEqual(cr.x + 400 - 13 - 32, br.x);
    try std.testing.expectEqual(cr.y + 96 - 13 - 32, br.y);
    try std.testing.expectEqual(br.y + 6, sr.y);

    // Rasterize and verify outer pixel is exact #191919 and 1px border composites white/10 over #1D1D1D (~52), not #191919 (48).
    var rr = gpu.Renderer.init(a);
    defer rr.deinit();
    rr.begin(500, 200, 1);
    rt.paint(&rr, &ts, root, 1);
    rr.flush();

    var rs = raster_mod.Raster.init(a);
    defer rs.deinit();
    const px_buf = try a.alloc(u32, 500 * 200);
    defer a.free(px_buf);
    rs.setTarget(px_buf, 500, 200, 500);
    const full_clip = [_]raster_mod.irect{.{ .x0 = 0, .y0 = 0, .x1 = 500, .y1 = 200 }};
    rs.frame(.{ .a = 1 }, rr.verts.items, rr.ops.items, rr.stage.items, &full_clip);

    const cx: usize = @intFromFloat(cr.x + 200);
    const cy: usize = @intFromFloat(cr.y);
    // Pixel immediately above card must be pure #191919 (card did NOT expand to 402x98).
    try std.testing.expectEqual(@as(u32, 0x191919), px_buf[(cy - 1) * 500 + cx]);
    // Top border pixel must composite white/10 over #1D1D1D (RGB ~52 = 0x343434).
    const top_r = (px_buf[cy * 500 + cx] >> 16) & 0xFF;
    try std.testing.expect(top_r >= 51 and top_r <= 53);
    // Interior pixel is pure #1D1D1D.
    try std.testing.expectEqual(@as(u32, 0x1D1D1D), px_buf[(cy + 1) * 500 + cx]);

    // Clicking inside textarea activates focus-within on parent card -> border brightens to white/25.
    var in = interact.Interaction.init(a);
    defer in.deinit();
    _ = in.update(root, .{ .x = ir.x + 10, .y = ir.y + 10, .inside = true, .down = true }, 1, &.{});
    try std.testing.expect(card.has_focus_within);
    try std.testing.expect(card.border_color.a > 0.24);

    // Clicking outside clears focus-within -> border returns to white/10.
    _ = in.update(root, .{ .x = 5, .y = 5, .inside = true, .down = false }, 1, &.{});
    _ = in.update(root, .{ .x = 5, .y = 5, .inside = true, .down = true }, 1, &.{});
    try std.testing.expect(!card.has_focus_within);
    try std.testing.expect(card.border_color.a < 0.12);
}

test "inputText native chat behavior: Enter submits, Shift+Enter auto-grows to maxH and scrolls, mouse drag/dblclick selects" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const windir = std.process.getEnvVarOwned(a, "WINDIR") catch try a.dupe(u8, "C:\\Windows");
    defer a.free(windir);
    const path = try std.fmt.allocPrint(a, "{s}\\Fonts\\segoeui.ttf", .{windir});
    defer a.free(path);
    const font_data = try std.fs.cwd().readFileAlloc(a, path, 64 << 20);
    defer a.free(font_data);
    var fnt = try font_mod.Font.parse(font_data);
    var ts = text.Typesetter.init(a, &fnt);
    defer ts.deinit();

    const SubmitCtx = struct {
        count: usize = 0,
        last_len: usize = 0,
        fn onSubmit(val: []const u8, ctx: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.count += 1;
            self.last_len = val.len;
        }
    };
    var sctx = SubmitCtx{};

    const inp = try ui.inputText(a);
    _ = inp.rows(1).placeholder("Escribe un mensaje...")
        .wFull().maxH(ui.px(100))
        .bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 })
        .colorHex(0xFFFFFF).placeholderColorHex(0x525252)
        .fontSize(16.32).lineHeightMul(1.625).scrollbarColorHex(0x3A3A3A)
        .on_submit_fn(SubmitCtx.onSubmit, &sctx);

    const btn = try ui.button(a, "");
    _ = btn.w(ui.px(32)).h(ui.px(32));
    const row = try ui.div(a);
    _ = row.flex().with(.{ .justify = .end }).children(&.{btn});

    const card = try ui.div(a);
    _ = card.w(ui.px(400)).minH(ui.rem(6)).flexCol().with(.{ .justify = .space_between }).gap(8)
        .p(12).rounded(12).bg(0x1D1D1D).border(1, 0x1AFFFFFF)
        .children(&.{ inp, row });

    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(500)).h(ui.px(400)).flex().justifyCenter().itemsCenter().bg(0x191919).children(&.{card});

    rt.resolve(&ts, root, rt.default_color, rt.default_font_size);
    layout.compute(root.node, 500, 400);

    // Starts at 1 row inside 96px min-height card.
    const h_initial_inp = inp.node.getRect().h;
    const h_initial_card = card.node.getRect().h;
    try std.testing.expectEqual(@as(f32, 96), h_initial_card);
    try std.testing.expect(h_initial_inp >= 25 and h_initial_inp <= 28);

    // Focus input and type "Hola mundo".
    var in = interact.Interaction.init(a);
    defer in.deinit();
    const ir0 = inp.node.getRect();
    _ = in.update(root, .{ .x = ir0.x + 5, .y = ir0.y + 5, .inside = true, .down = true }, 1, &.{});
    _ = in.update(root, .{ .x = ir0.x + 5, .y = ir0.y + 5, .inside = true, .down = false }, 1, &.{});

    const is = inp.input_state.?;
    for ("Hola mundo") |ch| {
        const c = is.handleEvent(.{ .char = ch }, &ts, inp);
        try std.testing.expect(c.paint);
        try std.testing.expect(!c.layout); // same line -> paint-only, zero relayout
    }
    try std.testing.expectEqualStrings("Hola mundo", inp.getValue());

    // Plain Enter submits and does NOT insert a newline!
    const enter_ch = is.handleEvent(.{ .key = .{ .vk = win32.VK_RETURN } }, &ts, inp);
    try std.testing.expect(!enter_ch.layout);
    try std.testing.expectEqual(@as(usize, 1), sctx.count);
    try std.testing.expectEqual(@as(usize, 10), sctx.last_len);
    try std.testing.expectEqualStrings("Hola mundo", inp.getValue());

    // Mouse drag selection from start of "Hola" to past "Hola" selects "Hola".
    const w_hola = ts.width("Hola", 16.32);
    _ = is.handlePointerDown(ir0.x + 1, ir0.y + 10, false, 1, &ts, inp);
    try std.testing.expectEqual(@as(usize, 0), is.caret);
    try std.testing.expect(!is.hasSelection());
    try std.testing.expect(is.handlePointerDrag(ir0.x + w_hola + 1, ir0.y + 10, &ts, inp));
    try std.testing.expect(is.hasSelection());
    try std.testing.expectEqualStrings("Hola", inp.getValue()[is.selStart()..is.selEnd()]);
    is.handlePointerUp();

    // Double-click inside "mundo" selects "mundo".
    const w_before_mundo = ts.width("Hola mu", 16.32);
    _ = is.handlePointerDown(ir0.x + w_before_mundo, ir0.y + 10, false, 2, &ts, inp);
    try std.testing.expectEqualStrings("mundo", inp.getValue()[is.selStart()..is.selEnd()]);

    // Triple-click selects all.
    _ = is.handlePointerDown(ir0.x + w_before_mundo, ir0.y + 10, false, 3, &ts, inp);
    try std.testing.expectEqualStrings("Hola mundo", inp.getValue()[is.selStart()..is.selEnd()]);

    // Place caret at end, then press Shift+Enter 5 times -> auto-grows up to maxH=100, then scrolls paint-only!
    _ = is.handleEvent(.{ .key = .{ .vk = win32.VK_END } }, &ts, inp);
    var line_n: usize = 0;
    while (line_n < 5) : (line_n += 1) {
        const sh_ch = is.handleEvent(.{ .key = .{ .vk = win32.VK_RETURN, .shift = true } }, &ts, inp);
        if (line_n < 3) {
            try std.testing.expect(sh_ch.layout);
        } else {
            try std.testing.expect(!sh_ch.layout);
        }
        _ = is.handleEvent(.{ .char = @intCast('2' + line_n) }, &ts, inp);
        layout.computeIncremental(root.node, 500, 400);
        is.ensureCaretVisible(&ts, inp);
    }

    // Input grew to cap (100px), card grew ONLY to exact 100 + 8(gap) + 32(btn) + 26(pb) = 166px, and scroll_y > 0.
    try std.testing.expectEqual(@as(f32, 100), inp.node.getRect().h);
    try std.testing.expectEqual(@as(f32, 166), card.node.getRect().h);
    try std.testing.expect(is.scroll_y > 0);

    // Even after 15 more Shift+Enter presses, card height stays strictly locked at 166px (never stretches!).
    var extra: usize = 0;
    while (extra < 15) : (extra += 1) {
        _ = is.handleEvent(.{ .key = .{ .vk = win32.VK_RETURN, .shift = true } }, &ts, inp);
        _ = is.handleEvent(.{ .char = 'x' }, &ts, inp);
    }
    layout.computeIncremental(root.node, 500, 400);
    is.ensureCaretVisible(&ts, inp);
    try std.testing.expectEqual(@as(f32, 100), inp.node.getRect().h);
    try std.testing.expectEqual(@as(f32, 166), card.node.getRect().h);

    // Mouse wheel scrolls up smoothly.
    const scrolled_before = is.scroll_y;
    try std.testing.expect(is.handleWheel(1.0, &ts, inp));
    try std.testing.expect(is.scroll_y < scrolled_before);

    // Paint with scrolled text + selection + scrollbar runs cleanly with zero leaks.
    var rr = gpu.Renderer.init(a);
    defer rr.deinit();
    rr.begin(500, 400, 1);
    rt.paint(&rr, &ts, root, 1);
    try std.testing.expect(rr.quads() > 5);
}

test "inputText smooth typing: hanging trailing spaces, paint-only scroll past maxH, caret affinity, and partial repaint parity" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const Helpers = struct {
        fn canPartial(_: ?*anyopaque) bool {
            return true;
        }
        fn step(alloc: std.mem.Allocator, app: *run_mod.App, rr: *gpu.Renderer, rs: *raster_mod.Raster, w_px: i32, h_px: i32, m: gpu.Mouse) !void {
            rr.begin(w_px, h_px, 1.0);
            rr.mouse = m;
            rr.clearColor(.{ .r = 1, .g = 1, .b = 1, .a = 1 });
            run_mod.frameImpl(app, rr);
            rr.flush();
            const verts = rr.verts.items[0 .. rr.verts.items.len / gpu.floats_per_quad * gpu.floats_per_quad];
            if (rr.partial) {
                var dmg = std.ArrayListUnmanaged(raster_mod.irect){};
                defer dmg.deinit(alloc);
                var clips = std.ArrayListUnmanaged(raster_mod.irect){};
                defer clips.deinit(alloc);
                for (rr.partial_clips.items) |c| try dmg.append(alloc, .{ .x0 = c.x0, .y0 = c.y0, .x1 = c.x1, .y1 = c.y1 });
                clips = cpubackend.resolvePartialClips(alloc, &clips, &dmg, w_px, h_px);
                if (clips.items.len > 0) {
                    rs.imgs = rr.imgs.items;
                    rs.frame(rr.clear, verts, rr.ops.items, rr.stage.items, clips.items);
                    rs.imgs = &.{};
                }
            } else {
                const full = [_]raster_mod.irect{.{ .x0 = 0, .y0 = 0, .x1 = w_px, .y1 = h_px }};
                rs.imgs = rr.imgs.items;
                rs.frame(rr.clear, verts, rr.ops.items, rr.stage.items, &full);
                rs.imgs = &.{};
            }
        }
    };

    const inp = try ui.inputText(a);
    _ = inp.rows(1).placeholder("Escribe un mensaje...")
        .wFull().maxH(ui.px(80))
        .bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 })
        .colorHex(0xFFFFFF).placeholderColorHex(0x525252)
        .fontSize(16.32).lineHeightMul(1.625).scrollbarColorHex(0x3A3A3A);

    const btn = try ui.button(a, "");
    _ = btn.w(ui.px(32)).h(ui.px(32));
    const row = try ui.div(a);
    _ = row.flex().with(.{ .justify = .end }).children(&.{btn});
    const card = try ui.div(a);
    _ = card.w(ui.px(400)).minH(ui.rem(6)).flexCol().with(.{ .justify = .space_between }).gap(8)
        .p(12).rounded(12).bg(0x1D1D1D).border(1, 0x1AFFFFFF)
        .children(&.{ inp, row });
    const wrap = try ui.div(a);
    _ = wrap.wFull().hScreen().flex().justifyCenter().itemsCenter().bg(0x191919).children(&.{card});
    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.wFull().hScreen().children(&.{wrap});

    var app = try run_mod.App.init(a, root, "smooth-typing", 500, 300);
    defer app.deinit();
    app.in = interact.Interaction.init(a);
    defer app.in.deinit();
    rt.resolve(&app.ts, app.root, rt.default_color, rt.default_font_size);
    app.hud = try hud_mod.Hud.init(a, &app.ts);
    defer app.hud.deinit();
    app.prof = try profiler.Profiler.init(a, &app.ts, app.root);
    defer app.prof.deinit();

    const W: i32 = 500;
    const H: i32 = 300;
    var rr = gpu.Renderer.init(a);
    defer rr.deinit();
    rr.can_partial_fn = Helpers.canPartial;

    var rs = raster_mod.Raster.init(a);
    defer rs.deinit();
    const px_partial = try a.alloc(u32, @intCast(W * H));
    defer a.free(px_partial);
    @memset(px_partial, 0);
    rs.setTarget(px_partial, W, H, W);

    try Helpers.step(a, &app, &rr, &rs, W, H, .{});
    const ir0 = inp.node.getRect();
    const m_dn = gpu.Mouse{ .x = ir0.x + 8, .y = ir0.y + 8, .inside = true, .down = true };
    const m_up = gpu.Mouse{ .x = ir0.x + 8, .y = ir0.y + 8, .inside = true, .down = false };
    try Helpers.step(a, &app, &rr, &rs, W, H, m_dn);
    try Helpers.step(a, &app, &rr, &rs, W, H, m_up);

    const is = inp.input_state.?;

    // 1. Fill line 1 right up to the right edge, then press Space three times:
    //    trailing spaces MUST hang on line 1 (no premature word yank, no card jump, no scroll jump).
    const near_edge = "Hola mundo esto es una prueba de escritura larga";
    for (near_edge) |ch| {
        try app.pending_inputs.append(a, .{ .char = ch });
        try Helpers.step(a, &app, &rr, &rs, W, H, m_up);
    }
    try std.testing.expectEqual(@as(usize, 1), is.lines.items.len);
    try std.testing.expectEqual(@as(f32, 96), card.node.getRect().h);

    for (0..3) |_| {
        try app.pending_inputs.append(a, .{ .char = ' ' });
        try Helpers.step(a, &app, &rr, &rs, W, H, m_up);
        try std.testing.expectEqual(@as(usize, 1), is.lines.items.len);
        try std.testing.expectEqual(@as(f32, 96), card.node.getRect().h);
        try std.testing.expectEqual(@as(f32, 0), is.scroll_y);
    }

    // Typing the next non-space character wraps ONLY the new character onto line 2; "larga" stays on line 1.
    try app.pending_inputs.append(a, .{ .char = 'p' });
    try Helpers.step(a, &app, &rr, &rs, W, H, m_up);
    try std.testing.expectEqual(@as(usize, 2), is.lines.items.len);
    try std.testing.expectEqualStrings("Hola mundo esto es una prueba de escritura larga   ", is.buf.items[is.lines.items[0].start..is.lines.items[0].end]);
    try std.testing.expectEqualStrings("p", is.buf.items[is.lines.items[1].start..is.lines.items[1].end]);
    try std.testing.expectEqual(@as(f32, 0), is.scroll_y);

    // 2. Continue typing across 5 lines (past maxH=80) and verify scrolling + no layout churn past cap.
    const rest = "ara ver exactamente que al escribir muchas palabras y espacios seguidos todo fluye parejo sin saltos ni parpadeos incluso pasando el limite vertical del textarea";
    for (rest) |ch| {
        try app.pending_inputs.append(a, .{ .char = ch });
        try Helpers.step(a, &app, &rr, &rs, W, H, m_up);
    }
    try std.testing.expect(is.lines.items.len >= 5);
    try std.testing.expectEqual(@as(f32, 80), inp.node.getRect().h);
    try std.testing.expect(is.scroll_y > 20);

    // Pressing Shift+Enter once capped at maxH=80 must be paint-only (zero relayout, single clip on input).
    try app.pending_inputs.append(a, .{ .key = .{ .vk = win32.VK_RETURN, .shift = true } });
    try Helpers.step(a, &app, &rr, &rs, W, H, m_up);
    try std.testing.expectEqual(@as(usize, 0), app.geom_changed.items.len);
    try std.testing.expect(rr.partial);
    try std.testing.expectEqual(@as(usize, 1), rr.partial_clips.items.len);

    // 3. Partial-repaint buffer must be bit-identical to a fresh full-frame rasterization.
    var ts_ref = text.Typesetter.init(a, app.fnt);
    defer ts_ref.deinit();
    var rr_ref = gpu.Renderer.init(a);
    defer rr_ref.deinit();
    rr_ref.begin(W, H, 1.0);
    rr_ref.clearColor(.{ .r = 1, .g = 1, .b = 1, .a = 1 });
    rt.paint(&rr_ref, &ts_ref, app.root, 1.0);
    rr_ref.flush();
    const ref_verts = rr_ref.verts.items[0 .. rr_ref.verts.items.len / gpu.floats_per_quad * gpu.floats_per_quad];
    var rs_ref = raster_mod.Raster.init(a);
    defer rs_ref.deinit();
    const px_full = try a.alloc(u32, @intCast(W * H));
    defer a.free(px_full);
    @memset(px_full, 0);
    rs_ref.setTarget(px_full, W, H, W);
    const full = [_]raster_mod.irect{.{ .x0 = 0, .y0 = 0, .x1 = W, .y1 = H }};
    rs_ref.imgs = rr_ref.imgs.items;
    rs_ref.frame(rr_ref.clear, ref_verts, rr_ref.ops.items, rr_ref.stage.items, &full);
    rs_ref.imgs = &.{};
    try std.testing.expectEqualSlices(u32, px_full, px_partial);

    // 4. Mid-word soft-wrap boundary: Left from first char of L1 stays at L1 start (caret_eol=false).
    _ = is.handleEvent(.{ .key = .{ .vk = 'A', .ctrl = true } }, &app.ts, inp);
    for (0..45) |_| {
        try app.pending_inputs.append(a, .{ .char = 'a' });
        try Helpers.step(a, &app, &rr, &rs, W, H, m_up);
    }
    try std.testing.expectEqual(@as(usize, 2), is.lines.items.len);
    const wrap_idx = is.lines.items[1].start;
    try std.testing.expectEqual(wrap_idx + 1, is.caret);
    try app.pending_inputs.append(a, .{ .key = .{ .vk = win32.VK_LEFT } });
    try Helpers.step(a, &app, &rr, &rs, W, H, m_up);
    try std.testing.expectEqual(wrap_idx, is.caret);
    try std.testing.expect(!is.caret_eol);
    try std.testing.expectEqual(@as(usize, 1), is.caretToLine(is.caret).line);
}

/// 24-bit BMP whose left `split` columns are red and the rest blue.
fn splitBmp(a: std.mem.Allocator, width: u32, height: u32, split: u32) ![]u8 {
    const row = (width * 3 + 3) & ~@as(u32, 3);
    const size = 54 + row * height;
    const bytes = try a.alloc(u8, size);
    @memset(bytes, 0);
    bytes[0] = 'B';
    bytes[1] = 'M';
    std.mem.writeInt(u32, bytes[2..6], size, .little);
    std.mem.writeInt(u32, bytes[10..14], 54, .little);
    std.mem.writeInt(u32, bytes[14..18], 40, .little);
    std.mem.writeInt(i32, bytes[18..22], @intCast(width), .little);
    std.mem.writeInt(i32, bytes[22..26], @intCast(height), .little);
    std.mem.writeInt(u16, bytes[26..28], 1, .little);
    std.mem.writeInt(u16, bytes[28..30], 24, .little);
    for (0..height) |y| {
        for (0..width) |x| {
            const o = 54 + y * row + x * 3;
            if (x < split) bytes[o + 2] = 255 else bytes[o] = 255;
        }
    }
    return bytes;
}

fn expectPixel(bgra: []const u8, side: usize, x: usize, y: usize, want: [4]u8) !void {
    const o = (y * side + x) * 4;
    try std.testing.expectEqualSlices(u8, &want, bgra[o .. o + 4]);
}

test "image thumbnail: centre square crop, exact box filter, no upscaling" {
    const a = std.testing.allocator;
    const red = [4]u8{ 0, 0, 255, 255 };
    const blue = [4]u8{ 255, 0, 0, 255 };

    // 64x32 split at x = 32: the centre square spans x 16..48, so half red, half blue.
    const wide = try splitBmp(a, 64, 32, 32);
    defer a.free(wide);
    const thumb = try media_mod.decodeRasterThumbnail(a, wide, 8);
    defer a.free(thumb.bgra);
    try std.testing.expectEqual(@as(i32, 8), thumb.w);
    try std.testing.expectEqual(@as(i32, 8), thumb.h);
    for (0..8) |y| {
        for (0..8) |x| try expectPixel(thumb.bgra, 8, x, y, if (x < 4) red else blue);
    }

    // 30x30 down to 4: each output pixel covers 7.5 source pixels; coverage weights still
    // sum to exactly one pixel, so pure colours stay pure.
    const square = try splitBmp(a, 30, 30, 15);
    defer a.free(square);
    const frac = try media_mod.decodeRasterThumbnail(a, square, 4);
    defer a.free(frac.bgra);
    for (0..4) |y| {
        for (0..4) |x| try expectPixel(frac.bgra, 4, x, y, if (x < 2) red else blue);
    }

    // A 6x10 image is cropped to 6x6 and never scaled up.
    const small = try splitBmp(a, 6, 10, 3);
    defer a.free(small);
    const kept = try media_mod.decodeRasterThumbnail(a, small, 64);
    defer a.free(kept.bgra);
    try std.testing.expectEqual(@as(i32, 6), kept.w);
    try std.testing.expectEqual(@as(i32, 6), kept.h);
}

test "image element thumbnail keeps only the small square in memory" {
    const a = std.testing.allocator;
    const bmp = try splitBmp(a, 400, 300, 200);
    defer a.free(bmp);
    const b64_len = std.base64.standard.Encoder.calcSize(bmp.len);
    const uri = try a.alloc(u8, "data:image/bmp;base64,".len + b64_len);
    defer a.free(uri);
    @memcpy(uri[0.."data:image/bmp;base64,".len], "data:image/bmp;base64,");
    _ = std.base64.standard.Encoder.encode(uri["data:image/bmp;base64,".len..], bmp);

    const img = try ui.image(a, "");
    defer {
        img.deinit();
        a.destroy(img);
    }
    try img.setImageThumbnail(uri, 64);
    const ms = img.media_state.?;
    try std.testing.expectEqual(@as(f32, 64), ms.nat_w);
    try std.testing.expectEqual(@as(f32, 64), ms.nat_h);
    try std.testing.expectEqual(@as(usize, 64 * 64 * 4), ms.owned_bgra.len);

    try img.setImageThumbnail("", 64);
    try std.testing.expectEqual(@as(usize, 0), ms.owned_bgra.len);
}

test "image thumbnail decoded on a worker thread is shown by the element without leaks" {
    const a = std.testing.allocator;
    const bmp = try splitBmp(a, 400, 300, 200);
    defer a.free(bmp);
    const b64_len = std.base64.standard.Encoder.calcSize(bmp.len);
    const uri = try a.alloc(u8, "data:image/bmp;base64,".len + b64_len);
    defer a.free(uri);
    @memcpy(uri[0.."data:image/bmp;base64,".len], "data:image/bmp;base64,");
    _ = std.base64.standard.Encoder.encode(uri["data:image/bmp;base64,".len..], bmp);

    const Worker = struct {
        fn run(allocator: std.mem.Allocator, source: []const u8, out: *anyerror!ui.PreparedImage) void {
            out.* = ui.prepareImageThumbnail(allocator, source, 64);
        }
    };
    var result: anyerror!ui.PreparedImage = error.NotRun;
    const thread = try std.Thread.spawn(.{}, Worker.run, .{ a, uri, &result });
    thread.join();
    var prepared = try result;
    defer prepared.deinit();
    try std.testing.expect(prepared.decoded());

    // Before it is shown the element is untouched; after, it shows the same square
    // `setImageThumbnail` would, and the prepared value is left empty.
    const img = try ui.image(a, "");
    defer {
        img.deinit();
        a.destroy(img);
    }
    const ms = img.media_state.?;
    try std.testing.expectEqual(@as(f32, 0), ms.nat_w);
    try img.setImagePrepared(&prepared);
    try std.testing.expectEqual(@as(f32, 64), ms.nat_w);
    try std.testing.expectEqual(@as(f32, 64), ms.nat_h);
    try std.testing.expectEqual(@as(usize, 64 * 64 * 4), ms.owned_bgra.len);
    try std.testing.expect(!prepared.decoded());

    // A file that is not an image decodes to nothing.
    var not_image = try ui.prepareImageThumbnail(a, "data:text/plain;base64,aGVsbG8=", 64);
    defer not_image.deinit();
    try std.testing.expect(!not_image.decoded());
}
