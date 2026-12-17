const std = @import("std");
const build_options = @import("build_options");
const ui = @import("../../ui/ui.zig");
const store = @import("../../ui/store.zig");
const interact = @import("../../ui/interact.zig");
const layout = @import("../../layout.zig");
const font_mod = @import("../../font.zig");
const text = @import("../../ui/text.zig");
const rt = @import("../../ui/render_tree.zig");
const hud_mod = @import("../../ui/hud.zig");
const profiler = @import("../../ui/profiler.zig");
const win32 = @import("../../win32.zig");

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

    _ = in.update(canvas, .{ .x = 150, .y = 150, .inside = true, .down = false }, 1, &.{});
    try std.testing.expectEqual(@as(@TypeOf(in.cursor), .grab), in.cursor);
    try std.testing.expectEqual(@as(f32, 0), caja.outline_width);

    _ = in.update(canvas, .{ .x = 150, .y = 150, .inside = true, .down = true }, 1, &.{});
    try std.testing.expectEqual(@as(@TypeOf(in.cursor), .grabbing), in.cursor);
    try std.testing.expectEqual(@as(f32, 2), caja.outline_width);
    try std.testing.expect(!caja.colliding);

    const ch_free = in.update(canvas, .{ .x = 180, .y = 150, .inside = true, .down = true }, 1, &.{});
    try std.testing.expect(ch_free.moved);
    try std.testing.expect(!ch_free.layout);
    try std.testing.expectEqual(@as(f32, 130), caja.node.getRect().x);
    try std.testing.expectEqual(@as(f32, 100), caja.node.getRect().y);
    try std.testing.expect(!caja.colliding);

    const ch_wall = in.update(canvas, .{ .x = 600, .y = 150, .inside = true, .down = true }, 1, &.{});
    try std.testing.expect(ch_wall.moved);
    try std.testing.expectEqual(@as(f32, 200), caja.node.getRect().x);
    try std.testing.expect(caja.colliding);
    try std.testing.expect(dlog.colliding);
    try std.testing.expectApproxEqAbs(@as(f32, 0xE7) / 255.0, caja.bg_color.r, 0.01);

    _ = in.update(canvas, .{ .x = 250, .y = 400, .inside = true, .down = true }, 1, &.{});
    try std.testing.expectEqual(@as(f32, 200), caja.node.getRect().x);
    try std.testing.expectEqual(@as(f32, 220), caja.node.getRect().y);
    try std.testing.expect(caja.colliding);

    _ = in.update(canvas, .{ .x = -100, .y = 200, .inside = false, .down = true }, 1, &.{});
    try std.testing.expectEqual(@as(f32, 0), caja.node.getRect().x);
    try std.testing.expect(caja.colliding);

    _ = in.update(canvas, .{ .x = 50, .y = 200, .inside = true, .down = false }, 1, &.{});
    try std.testing.expect(!caja.dragging);
    try std.testing.expect(!caja.colliding);
    try std.testing.expectEqual(@as(f32, 0), caja.outline_width);
    try std.testing.expectApproxEqAbs(@as(f32, 0x34) / 255.0, caja.bg_color.r, 0.01);
    try std.testing.expectEqual(@as(f32, 0), caja.node.getRect().x);
    try std.testing.expect(txt.node.getRect().x >= 0 and txt.node.getRect().x < 150);
    try std.testing.expect(dlog.calls >= 4);
}
