const std = @import("std");
const api = @import("engine_api");
const decks = @import("decks.zig");

const t = std.testing;
const B = api.Bytes.of;

const Out = struct {
    list: std.ArrayListUnmanaged(u8) = .{},
    failed: bool = false,

    fn sink(ctx: ?*anyopaque, ptr: [*]const u8, len: usize) callconv(.c) void {
        const self: *Out = @ptrCast(@alignCast(ctx.?));
        self.list.appendSlice(t.allocator, ptr[0..len]) catch {
            self.failed = true;
        };
    }

    fn deinit(self: *Out) void {
        self.list.deinit(t.allocator);
    }
};

const Dir = struct {
    path: []u8,
    wide: []u16,

    fn init(name: []const u8) !Dir {
        const tmp = try std.process.getEnvVarOwned(t.allocator, "TEMP");
        defer t.allocator.free(tmp);
        const path = try std.fmt.allocPrint(t.allocator, "{s}\\golayout-decks-{s}-{d}", .{ tmp, name, std.time.milliTimestamp() });
        errdefer t.allocator.free(path);
        try std.fs.makeDirAbsolute(path);
        const wide = try std.unicode.utf8ToUtf16LeAlloc(t.allocator, path);
        return .{ .path = path, .wide = wide };
    }

    fn deinit(self: *Dir) void {
        std.fs.deleteTreeAbsolute(self.path) catch {};
        t.allocator.free(self.path);
        t.allocator.free(self.wide);
    }
};

fn count(sql: []const u8) !i64 {
    var st = try decks.db.prepare(sql);
    defer st.done();
    _ = try st.row();
    return st.int(0);
}

fn exec(sql: [*:0]const u8) !void {
    try decks.db.exec(sql);
}

test "decks.db: not available before it is opened" {
    decks.close();
    const tb = decks.table;
    try t.expectEqual(api.store_unavailable, tb.begin());
    var out: Out = .{};
    defer out.deinit();
    try t.expectEqual(api.store_unavailable, tb.list_decks(Out.sink, &out));
    try t.expectEqual(api.store_unavailable, tb.put_deck(B("a"), B("t"), B("{}")));
}

test "decks.db: decks, slides, assets" {
    var dir = try Dir.init("main");
    defer dir.deinit();
    try t.expect(decks.open(dir.wide));
    defer decks.close();
    const tb = decks.table;
    try t.expectEqual(@as(i64, 1), try decks.db.userVersion());
    try t.expectEqualSlices(u16, dir.wide, std.mem.span(tb.data_dir));

    try t.expectEqual(api.store_ok, tb.begin());
    try t.expectEqual(api.store_ok, tb.put_deck(B("d1"), B("Primera \"con\" comillas\n"), B("{\"v\":1}")));
    try t.expectEqual(api.store_ok, tb.put_slide(B("d1"), B("s1"), B("[\"hola\"]"), B("{\"el\":1}")));
    try t.expectEqual(api.store_ok, tb.put_slide(B("d1"), B("s_2-x"), B("[]"), B("{}")));
    try t.expectEqual(api.store_ok, tb.commit());

    var out: Out = .{};
    defer out.deinit();
    try t.expectEqual(api.store_ok, tb.get_deck(B("d1"), Out.sink, &out));
    try t.expectEqualStrings("{\"v\":1}", out.list.items);
    out.list.clearRetainingCapacity();
    try t.expectEqual(api.store_not_found, tb.get_deck(B("nope"), Out.sink, &out));
    try t.expectEqual(api.store_failed, tb.get_deck(B("Bad Id"), Out.sink, &out));
    try t.expectEqual(@as(usize, 0), out.list.items.len);

    try t.expectEqual(api.store_ok, tb.list_decks(Out.sink, &out));
    const parsed = try std.json.parseFromSlice([]struct { id: []const u8, title: []const u8, updated_at: i64, slides: u32 }, t.allocator, out.list.items, .{});
    defer parsed.deinit();
    try t.expectEqual(@as(usize, 1), parsed.value.len);
    try t.expectEqualStrings("d1", parsed.value[0].id);
    try t.expectEqualStrings("Primera \"con\" comillas\n", parsed.value[0].title);
    try t.expectEqual(@as(u32, 2), parsed.value[0].slides);
    try t.expect(parsed.value[0].updated_at > 1_700_000_000);

    out.list.clearRetainingCapacity();
    try t.expectEqual(api.store_ok, tb.list_slides(B("d1"), Out.sink, &out));
    const slides = try std.json.parseFromSlice([]struct { id: []const u8, etag: []const u8, updated_at: i64 }, t.allocator, out.list.items, .{});
    defer slides.deinit();
    try t.expectEqual(@as(usize, 2), slides.value.len);
    try t.expectEqualStrings("s1", slides.value[0].id);
    try t.expectEqualStrings("s_2-x", slides.value[1].id);
    try t.expectEqual(@as(usize, 32), slides.value[0].etag.len);

    const Two = struct {
        texts: std.ArrayListUnmanaged(u8) = .{},
        skeleton: std.ArrayListUnmanaged(u8) = .{},
        which: u8 = 0,
    };
    var two: Two = .{};
    defer two.texts.deinit(t.allocator);
    defer two.skeleton.deinit(t.allocator);
    const sinks = struct {
        fn texts(ctx: ?*anyopaque, ptr: [*]const u8, len: usize) callconv(.c) void {
            const x: *Two = @ptrCast(@alignCast(ctx.?));
            x.texts.appendSlice(t.allocator, ptr[0..len]) catch {};
        }
        fn skeleton(ctx: ?*anyopaque, ptr: [*]const u8, len: usize) callconv(.c) void {
            const x: *Two = @ptrCast(@alignCast(ctx.?));
            x.skeleton.appendSlice(t.allocator, ptr[0..len]) catch {};
        }
    };
    try t.expectEqual(api.store_ok, tb.get_slide(B("d1"), B("s1"), sinks.texts, sinks.skeleton, &two));
    try t.expectEqualStrings("[\"hola\"]", two.texts.items);
    try t.expectEqualStrings("{\"el\":1}", two.skeleton.items);
    try t.expectEqual(api.store_not_found, tb.get_slide(B("d1"), B("zz"), sinks.texts, sinks.skeleton, &two));

    try t.expectEqual(@as(i64, 2), try count("SELECT COUNT(*) FROM skeletons WHERE deck_id='d1'"));
    try exec("UPDATE slide_content SET updated_at=5 WHERE slide_id='s1'");
    try t.expectEqual(api.store_ok, tb.put_slide(B("d1"), B("s1"), B("[\"hola\"]"), B("{\"el\":1}")));
    try t.expectEqual(@as(i64, 5), try count("SELECT updated_at FROM slide_content WHERE slide_id='s1'"));
    try t.expectEqual(api.store_ok, tb.put_slide(B("d1"), B("s1"), B("[\"adios\"]"), B("{\"el\":1}")));
    try t.expect(try count("SELECT updated_at FROM slide_content WHERE slide_id='s1'") > 5);
    try t.expectEqual(@as(i64, 2), try count("SELECT COUNT(*) FROM skeletons WHERE deck_id='d1'"));
    try t.expectEqual(api.store_ok, tb.put_slide(B("d1"), B("s1"), B("[\"adios\"]"), B("{\"el\":2}")));
    try t.expectEqual(@as(i64, 2), try count("SELECT COUNT(*) FROM skeletons WHERE deck_id='d1'"));
    try t.expectEqual(@as(i64, 1), try count("SELECT COUNT(*) FROM skeletons WHERE file LIKE 's1.%'"));
    try t.expectEqual(@as(i64, 1), try count("SELECT COUNT(*) FROM skeletons WHERE file LIKE 's_2-x.%'"));

    try t.expectEqual(api.store_ok, tb.delete_slide(B("d1"), B("s_2-x")));
    try t.expectEqual(@as(i64, 1), try count("SELECT COUNT(*) FROM slide_content"));
    try t.expectEqual(@as(i64, 1), try count("SELECT COUNT(*) FROM skeletons"));

    try t.expectEqual(api.store_failed, tb.put_slide(B("d1"), B("S1"), B("[]"), B("{}")));
    try t.expectEqual(api.store_failed, tb.put_deck(B(""), B("t"), B("{}")));

    var bin: [256]u8 = undefined;
    for (&bin, 0..) |*b, i| b.* = @intCast(i);
    try t.expectEqual(api.store_ok, tb.put_asset(B("d1"), B("logo-1.png"), B("image/png"), B(&bin)));
    var asset: Out = .{};
    defer asset.deinit();
    try t.expectEqual(api.store_ok, tb.get_asset(B("d1"), B("logo-1.png"), Out.sink, &asset));
    try t.expectEqualSlices(u8, &bin, asset.list.items);
    try t.expectEqual(api.store_not_found, tb.get_asset(B("d1"), B("other.png"), Out.sink, &asset));
    try t.expectEqual(api.store_failed, tb.put_asset(B("d1"), B("bad name"), B("x"), B("y")));
    try t.expectEqual(api.store_failed, tb.put_asset(B("d1"), B("a" ** 49), B("x"), B("y")));
    var sha: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(&bin, &sha, .{});
    const want = std.fmt.bytesToHex(sha, .lower);
    var st = try decks.db.prepare("SELECT sha256 FROM assets");
    defer st.done();
    try t.expect(try st.row());
    try t.expectEqualStrings(&want, st.bytes(0));

    try t.expectEqual(api.store_ok, tb.begin());
    try t.expectEqual(api.store_ok, tb.put_deck(B("d2"), B("Segunda"), B("{}")));
    tb.rollback();
    try t.expectEqual(api.store_not_found, tb.get_deck(B("d2"), Out.sink, &out));

    try t.expectEqual(api.store_ok, tb.put_deck(B("d1"), B("Renombrada"), B("{\"v\":2}")));
    try t.expectEqual(api.store_ok, tb.delete_deck(B("d1")));
    try t.expectEqual(@as(i64, 0), try count("SELECT COUNT(*) FROM decks"));
    try t.expectEqual(@as(i64, 0), try count("SELECT COUNT(*) FROM slide_content"));
    try t.expectEqual(@as(i64, 0), try count("SELECT COUNT(*) FROM skeletons"));
    try t.expectEqual(@as(i64, 0), try count("SELECT COUNT(*) FROM assets"));
}

test "decks.db: data survives a reopen and put_deck keeps created_at" {
    var dir = try Dir.init("reopen");
    defer dir.deinit();
    try t.expect(decks.open(dir.wide));
    const tb = decks.table;
    try t.expectEqual(api.store_ok, tb.put_deck(B("keep"), B("A"), B("{\"x\":1}")));
    try t.expectEqual(api.store_ok, tb.put_slide(B("keep"), B("s1"), B("[]"), B("{}")));
    try exec("UPDATE decks SET created_at=7");
    try t.expectEqual(api.store_ok, tb.put_deck(B("keep"), B("B"), B("{\"x\":2}")));
    try t.expectEqual(@as(i64, 7), try count("SELECT created_at FROM decks"));
    decks.close();
    try t.expectEqual(api.store_unavailable, tb.begin());

    try t.expect(decks.open(dir.wide));
    defer decks.close();
    try t.expectEqual(@as(i64, 1), try decks.db.userVersion());
    var out: Out = .{};
    defer out.deinit();
    try t.expectEqual(api.store_ok, tb.get_deck(B("keep"), Out.sink, &out));
    try t.expectEqualStrings("{\"x\":2}", out.list.items);
    try t.expectEqual(@as(i64, 1), try count("SELECT COUNT(*) FROM slide_content"));
}
