const std = @import("std");
const api = @import("engine_api");
const deck = @import("../../deck.zig");

const store = deck.store;
const model = deck.model;
const ops = deck.ops;
const t = std.testing;

const Mem = struct {
    var a: std.mem.Allocator = undefined;
    var map: std.StringHashMapUnmanaged([]u8) = .{};

    fn keyOf(buf: []u8, parts: []const []const u8) []const u8 {
        var n: usize = 0;
        for (parts) |p| {
            @memcpy(buf[n .. n + p.len], p);
            n += p.len;
            buf[n] = '|';
            n += 1;
        }
        return buf[0..n];
    }

    fn put(key: []const u8, value: []const u8) i32 {
        const v = a.dupe(u8, value) catch return api.store_failed;
        if (map.getPtr(key)) |slot| {
            a.free(slot.*);
            slot.* = v;
            return api.store_ok;
        }
        const k = a.dupe(u8, key) catch {
            a.free(v);
            return api.store_failed;
        };
        map.put(a, k, v) catch {
            a.free(k);
            a.free(v);
            return api.store_failed;
        };
        return api.store_ok;
    }

    fn get(key: []const u8, sink: api.Sink, ctx: ?*anyopaque) i32 {
        const v = map.get(key) orelse return api.store_not_found;
        sink(ctx, v.ptr, v.len);
        return api.store_ok;
    }

    fn reset() void {
        var it = map.iterator();
        while (it.next()) |e| {
            a.free(e.key_ptr.*);
            a.free(e.value_ptr.*);
        }
        map.deinit(a);
        map = .{};
    }

    fn ok() callconv(.c) i32 {
        return api.store_ok;
    }
    fn none() callconv(.c) void {}
    fn listDecks(sink: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
        const text = "[]";
        sink(ctx, text.ptr, text.len);
        return api.store_ok;
    }
    fn getDeck(id: api.Bytes, sink: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
        var buf: [256]u8 = undefined;
        return get(keyOf(&buf, &.{ "deck", id.slice() }), sink, ctx);
    }
    fn putDeck(id: api.Bytes, title: api.Bytes, body: api.Bytes) callconv(.c) i32 {
        _ = title;
        var buf: [256]u8 = undefined;
        return put(keyOf(&buf, &.{ "deck", id.slice() }), body.slice());
    }
    fn deleteDeck(id: api.Bytes) callconv(.c) i32 {
        _ = id;
        return api.store_ok;
    }
    fn listSlides(d: api.Bytes, sink: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
        _ = d;
        const text = "[]";
        sink(ctx, text.ptr, text.len);
        return api.store_ok;
    }
    fn getSlide(d: api.Bytes, s: api.Bytes, texts: api.Sink, skeleton: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
        var buf: [256]u8 = undefined;
        const r = get(keyOf(&buf, &.{ "texts", d.slice(), s.slice() }), texts, ctx);
        if (r != api.store_ok) return r;
        return get(keyOf(&buf, &.{ "skel", d.slice(), s.slice() }), skeleton, ctx);
    }
    fn putSlide(d: api.Bytes, s: api.Bytes, texts: api.Bytes, skeleton: api.Bytes) callconv(.c) i32 {
        var buf: [256]u8 = undefined;
        const r = put(keyOf(&buf, &.{ "texts", d.slice(), s.slice() }), texts.slice());
        if (r != api.store_ok) return r;
        return put(keyOf(&buf, &.{ "skel", d.slice(), s.slice() }), skeleton.slice());
    }
    fn deleteSlide(d: api.Bytes, s: api.Bytes) callconv(.c) i32 {
        _ = d;
        _ = s;
        return api.store_ok;
    }
    fn putAsset(d: api.Bytes, name: api.Bytes, mime: api.Bytes, data: api.Bytes) callconv(.c) i32 {
        _ = mime;
        var buf: [256]u8 = undefined;
        return put(keyOf(&buf, &.{ "asset", d.slice(), name.slice() }), data.slice());
    }
    fn getAsset(d: api.Bytes, name: api.Bytes, sink: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
        var buf: [256]u8 = undefined;
        return get(keyOf(&buf, &.{ "asset", d.slice(), name.slice() }), sink, ctx);
    }

    const dir = std.unicode.utf8ToUtf16LeStringLiteral("C:\\demo\\data");
    const table: api.DeckStore = .{
        .data_dir = dir,
        .begin = ok,
        .commit = ok,
        .rollback = none,
        .list_decks = listDecks,
        .get_deck = getDeck,
        .put_deck = putDeck,
        .delete_deck = deleteDeck,
        .list_slides = listSlides,
        .get_slide = getSlide,
        .put_slide = putSlide,
        .delete_slide = deleteSlide,
        .put_asset = putAsset,
        .get_asset = getAsset,
    };
};

fn sample(a: std.mem.Allocator) !model.Deck {
    var d = try ops.newDeck(a, "informe-2026", "Informe de práctica");
    errdefer d.deinit();
    const first = try ops.addSlide(a, &d, null);
    const sl = &d.slides.items[first];
    sl.bg = .{ .gradient = model.Gradient.two(0xFF0F172A, 0xFF1E3A8A, 135) };
    var style: model.RunStyle = .{ .size = 48, .bold = true, .color = 0xFFFFFFFF };
    const title = try ops.addText(a, sl, 80, 60, 900, "Informe de práctica ✓", style);
    style.size = 24;
    style.bold = false;
    try ops.applyStyle(a, &sl.find(title).?.body.text, 0, 7, .{ .italic = true });
    _ = try ops.addShape(a, sl, .hexagon, 900, 300, 200, 200, .{ .solid = 0xCC38BDF8 });
    _ = try ops.addTable(a, sl, 3, 2, 80, 300, 600, 240);
    _ = try ops.addText(a, sl, 80, 600, 600, "Segunda línea\ncon salto", style);
    _ = try ops.addSlide(a, &d, null);
    return d;
}

test "a deck saved through the store comes back identical" {
    const a = t.allocator;
    Mem.a = a;
    defer Mem.reset();
    store.table = &Mem.table;
    defer store.table = null;

    var d = try sample(a);
    defer d.deinit();
    try store.saveDeck(a, &d);

    var back = try store.loadDeck(a, d.id.slice());
    defer back.deinit();
    try t.expectEqualStrings(d.title.items, back.title.items);
    try t.expectEqual(d.slides.items.len, back.slides.items.len);

    const m1 = try deck.json.encodeManifest(a, &d);
    defer a.free(m1);
    const m2 = try deck.json.encodeManifest(a, &back);
    defer a.free(m2);
    try t.expectEqualStrings(m1, m2);
    for (d.slides.items, back.slides.items) |*s1, *s2| {
        var p1 = try deck.json.encodeSlide(a, s1);
        defer p1.deinit(a);
        var p2 = try deck.json.encodeSlide(a, s2);
        defer p2.deinit(a);
        try t.expectEqualStrings(p1.texts, p2.texts);
        try t.expectEqualStrings(p1.skeleton, p2.skeleton);
    }
}

test "assets round-trip through the store" {
    const a = t.allocator;
    Mem.a = a;
    defer Mem.reset();
    store.table = &Mem.table;
    defer store.table = null;
    try store.putAsset("informe-2026", "abc.png", "image/png", "\x89PNGdata");
    const got = (try store.getAsset(a, "informe-2026", "abc.png")).?;
    defer a.free(got);
    try t.expectEqualStrings("\x89PNGdata", got);
    try t.expect((try store.getAsset(a, "informe-2026", "missing.png")) == null);
}
