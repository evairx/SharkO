const std = @import("std");
const ui = @import("../../ui/ui.zig");
const store = @import("../../ui/store.zig");
const interact = @import("../../ui/interact.zig");
const layout = @import("../../layout.zig");
const font_mod = @import("../../font.zig");
const text = @import("../../ui/text.zig");
const rt = @import("../../ui/render_tree.zig");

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
