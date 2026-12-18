const std = @import("std");
const api = @import("engine_api");
const deck = @import("../../deck.zig");

const store = deck.store;
const model = deck.model;
const t = std.testing;

const Fake = struct {
    var log_buf: [1024]u8 = undefined;
    var log_len: usize = 0;
    var fail_on: []const u8 = "";
    var existing: []const u8 = "[]";
    var asset: ?[]const u8 = null;
    var deck_body: []const u8 = "";

    const data_dir = std.unicode.utf8ToUtf16LeStringLiteral("C:\\apps\\demo\\data");

    fn reset() void {
        log_len = 0;
        fail_on = "";
        existing = "[]";
        asset = null;
        deck_body = "";
    }

    fn log() []const u8 {
        return log_buf[0..log_len];
    }

    fn note(op: []const u8, arg: []const u8) i32 {
        const text = std.fmt.bufPrint(log_buf[log_len..], "{s}:{s};", .{ op, arg }) catch return api.store_failed;
        log_len += text.len;
        if (std.mem.eql(u8, fail_on, op)) return api.store_failed;
        return api.store_ok;
    }

    fn begin() callconv(.c) i32 {
        return note("begin", "");
    }
    fn commit() callconv(.c) i32 {
        return note("commit", "");
    }
    fn rollback() callconv(.c) void {
        _ = note("rollback", "");
    }
    fn listDecks(sink: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
        const text = "[{\"id\":\"b\",\"title\":\"Dos \\\"x\\\"\",\"updated_at\":20,\"slides\":3},{\"id\":\"a\",\"title\":\"Uno\",\"updated_at\":10,\"slides\":0}]";
        sink(ctx, text.ptr, text.len);
        return api.store_ok;
    }
    fn getDeck(id: api.Bytes, sink: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
        if (!std.mem.eql(u8, id.slice(), "known")) return api.store_not_found;
        sink(ctx, deck_body.ptr, deck_body.len);
        return api.store_ok;
    }
    fn putDeck(id: api.Bytes, title: api.Bytes, body: api.Bytes) callconv(.c) i32 {
        _ = body;
        var buf: [128]u8 = undefined;
        return note("put_deck", std.fmt.bufPrint(&buf, "{s}/{s}", .{ id.slice(), title.slice() }) catch "");
    }
    fn deleteDeck(id: api.Bytes) callconv(.c) i32 {
        return note("delete_deck", id.slice());
    }
    fn listSlides(d: api.Bytes, sink: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
        _ = d;
        sink(ctx, existing.ptr, existing.len);
        return api.store_ok;
    }
    fn getSlide(d: api.Bytes, s: api.Bytes, texts: api.Sink, skeleton: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
        _ = d;
        _ = s;
        _ = texts;
        _ = skeleton;
        _ = ctx;
        return api.store_not_found;
    }
    fn putSlide(d: api.Bytes, s: api.Bytes, texts: api.Bytes, skeleton: api.Bytes) callconv(.c) i32 {
        _ = d;
        _ = texts;
        _ = skeleton;
        return note("put_slide", s.slice());
    }
    fn deleteSlide(d: api.Bytes, s: api.Bytes) callconv(.c) i32 {
        _ = d;
        return note("delete_slide", s.slice());
    }
    fn putAsset(d: api.Bytes, name: api.Bytes, mime: api.Bytes, data: api.Bytes) callconv(.c) i32 {
        _ = d;
        _ = mime;
        _ = data;
        return note("put_asset", name.slice());
    }
    fn getAsset(d: api.Bytes, name: api.Bytes, sink: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
        _ = d;
        _ = name;
        const data = asset orelse return api.store_not_found;
        sink(ctx, data.ptr, data.len);
        return api.store_ok;
    }

    const vtable: api.DeckStore = .{
        .data_dir = data_dir,
        .begin = begin,
        .commit = commit,
        .rollback = rollback,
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

    fn install() void {
        reset();
        store.table = &vtable;
    }
};

fn sampleDeck() !model.Deck {
    var d = model.Deck.init(t.allocator);
    errdefer d.deinit();
    d.id = model.DeckId.of("d1");
    try d.setTitle("Mi deck");
    try d.slides.append(t.allocator, .{ .id = model.SlideId.of("s1") });
    try d.slides.append(t.allocator, .{ .id = model.SlideId.of("s2") });
    return d;
}

test "store without a table is unavailable" {
    store.table = null;
    try t.expect(!store.available());
    try t.expectError(error.Unavailable, store.listDecks(t.allocator));
    try t.expectError(error.Unavailable, store.loadDeck(t.allocator, "x"));
    try t.expectError(error.Unavailable, store.deleteDeck("x"));
    try t.expectError(error.Unavailable, store.getAsset(t.allocator, "x", "y"));
    var d = try sampleDeck();
    defer d.deinit();
    try t.expectError(error.Unavailable, store.saveDeck(t.allocator, &d));
}

test "saveDeck runs begin, put_deck, put_slide, commit" {
    Fake.install();
    defer store.table = null;
    var d = try sampleDeck();
    defer d.deinit();
    try store.saveDeck(t.allocator, &d);
    try t.expectEqualStrings("begin:;put_deck:d1/Mi deck;put_slide:s1;put_slide:s2;commit:;", Fake.log());
}

test "saveDeck deletes slides that are no longer in the deck" {
    Fake.install();
    defer store.table = null;
    Fake.existing = "[{\"id\":\"s1\",\"etag\":\"e\",\"updated_at\":1},{\"id\":\"old\",\"etag\":\"e\",\"updated_at\":1},{\"id\":\"s2\",\"etag\":\"e\",\"updated_at\":1}]";
    var d = try sampleDeck();
    defer d.deinit();
    try store.saveDeck(t.allocator, &d);
    try t.expectEqualStrings("begin:;put_deck:d1/Mi deck;put_slide:s1;put_slide:s2;delete_slide:old;commit:;", Fake.log());
}

test "saveDeck rolls back when a step fails" {
    Fake.install();
    defer store.table = null;
    Fake.fail_on = "put_slide";
    var d = try sampleDeck();
    defer d.deinit();
    try t.expectError(error.Failed, store.saveDeck(t.allocator, &d));
    try t.expectEqualStrings("begin:;put_deck:d1/Mi deck;put_slide:s1;rollback:;", Fake.log());

    Fake.reset();
    Fake.fail_on = "commit";
    try t.expectError(error.Failed, store.saveDeck(t.allocator, &d));
    try t.expectEqualStrings("begin:;put_deck:d1/Mi deck;put_slide:s1;put_slide:s2;commit:;rollback:;", Fake.log());

    Fake.reset();
    Fake.fail_on = "begin";
    try t.expectError(error.Failed, store.saveDeck(t.allocator, &d));
    try t.expectEqualStrings("begin:;", Fake.log());
}

test "listDecks parses the engine's JSON" {
    Fake.install();
    defer store.table = null;
    const list = try store.listDecks(t.allocator);
    defer t.allocator.free(list);
    try t.expectEqual(@as(usize, 2), list.len);
    try t.expectEqualStrings("b", list[0].id.slice());
    try t.expectEqualStrings("Dos \"x\"", list[0].title.slice());
    try t.expectEqual(@as(i64, 20), list[0].updated_at);
    try t.expectEqual(@as(u32, 3), list[0].slides);
    try t.expectEqualStrings("a", list[1].id.slice());
}

test "loadDeck maps a missing deck to NotFound and bad JSON to BadJson" {
    Fake.install();
    defer store.table = null;
    try t.expectError(error.NotFound, store.loadDeck(t.allocator, "unknown"));
    Fake.deck_body = "not json at all";
    try t.expectError(error.BadJson, store.loadDeck(t.allocator, "known"));
}

test "assets: put, found and not found" {
    Fake.install();
    defer store.table = null;
    try store.putAsset("d1", "a.png", "image/png", "xyz");
    try t.expectEqualStrings("put_asset:a.png;", Fake.log());
    try t.expect((try store.getAsset(t.allocator, "d1", "a.png")) == null);
    Fake.asset = "abc";
    const got = (try store.getAsset(t.allocator, "d1", "a.png")).?;
    defer t.allocator.free(got);
    try t.expectEqualStrings("abc", got);
    Fake.fail_on = "delete_deck";
    try t.expectError(error.Failed, store.deleteDeck("d1"));
}

test "dataDir comes from the table and exportsDir is created under it" {
    Fake.install();
    defer store.table = null;
    const dir = try store.dataDir(t.allocator);
    defer t.allocator.free(dir);
    try t.expectEqualStrings("C:\\apps\\demo\\data", dir);
}

test "fallback folders are created from a given base" {
    const tmp = std.process.getEnvVarOwned(t.allocator, "TEMP") catch return error.SkipZigTest;
    defer t.allocator.free(tmp);
    const base = try std.fmt.allocPrint(t.allocator, "{s}\\golayout-store-test-{d}", .{ tmp, std.time.milliTimestamp() });
    defer t.allocator.free(base);
    defer std.fs.deleteTreeAbsolute(base) catch {};
    const data = try store.dataDirIn(t.allocator, base, "demo");
    defer t.allocator.free(data);
    try t.expect(std.mem.endsWith(u8, data, "demo\\data"));
    const exports = try store.exportsDirIn(t.allocator, data);
    defer t.allocator.free(exports);
    try t.expect(std.mem.endsWith(u8, exports, "data\\exports"));
    var d = try std.fs.openDirAbsolute(exports, .{});
    d.close();
}
