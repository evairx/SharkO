const std = @import("std");
const w = @import("win32");
const api = @import("engine_api");
const db_mod = @import("db.zig");

const Sha256 = std.crypto.hash.sha2.Sha256;
const Bytes = api.Bytes;

const schema_version = 1;
const schema =
    \\PRAGMA journal_mode=WAL;
    \\PRAGMA synchronous=NORMAL;
    \\CREATE TABLE IF NOT EXISTS decks(
    \\  id TEXT PRIMARY KEY,
    \\  title TEXT NOT NULL DEFAULT '',
    \\  body TEXT NOT NULL,
    \\  etag TEXT NOT NULL,
    \\  created_at INTEGER NOT NULL,
    \\  updated_at INTEGER NOT NULL);
    \\CREATE TABLE IF NOT EXISTS slide_content(
    \\  deck_id TEXT NOT NULL,
    \\  slide_id TEXT NOT NULL,
    \\  skeleton_file TEXT NOT NULL,
    \\  texts TEXT NOT NULL,
    \\  etag TEXT NOT NULL,
    \\  updated_at INTEGER NOT NULL,
    \\  PRIMARY KEY(deck_id, slide_id));
    \\CREATE TABLE IF NOT EXISTS skeletons(
    \\  deck_id TEXT NOT NULL,
    \\  file TEXT NOT NULL,
    \\  body TEXT NOT NULL,
    \\  PRIMARY KEY(deck_id, file));
    \\CREATE TABLE IF NOT EXISTS assets(
    \\  deck_id TEXT NOT NULL,
    \\  name TEXT NOT NULL,
    \\  mime TEXT NOT NULL,
    \\  data BLOB NOT NULL,
    \\  sha256 TEXT NOT NULL,
    \\  created_at INTEGER NOT NULL,
    \\  PRIMARY KEY(deck_id, name));
;

const data_cap = 1024;

pub var db: db_mod.Db = .{};
var ready = false;
var data_dir_buf: [data_cap:0]u16 = std.mem.zeroes([data_cap:0]u16);

pub var table: api.DeckStore = .{
    .schema = schema_version,
    .data_dir = &data_dir_buf,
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

pub fn open(data_dir: []const u16) bool {
    if (ready) return true;
    if (data_dir.len + 10 >= data_cap) return false;
    @memcpy(data_dir_buf[0..data_dir.len], data_dir);
    data_dir_buf[data_dir.len] = 0;
    var path: [data_cap:0]u16 = undefined;
    const file = std.unicode.utf8ToUtf16LeStringLiteral("\\" ++ api.decks_file);
    @memcpy(path[0..data_dir.len], data_dir);
    @memcpy(path[data_dir.len..][0..file.len], file);
    const n = data_dir.len + file.len;
    var utf8: [4 * data_cap:0]u8 = undefined;
    const len = std.unicode.utf16LeToUtf8(&utf8, path[0..n]) catch return false;
    utf8[len] = 0;
    prepareDb(@ptrCast(&utf8)) catch {
        db.close();
        return false;
    };
    ready = true;
    return true;
}

fn prepareDb(path: [*:0]const u8) db_mod.Error!void {
    try db.openFile(path);
    const v = try db.userVersion();
    try db.exec(schema);
    if (v < schema_version) try db.exec(std.fmt.comptimePrint("PRAGMA user_version={d};", .{schema_version}));
}

pub fn close() void {
    if (!ready) return;
    ready = false;
    db.close();
}

fn nowSeconds() i64 {
    var ft: w.FILETIME = undefined;
    w.GetSystemTimePreciseAsFileTime(&ft);
    const ticks = (@as(i64, ft.dwHighDateTime) << 32) | ft.dwLowDateTime;
    return @divTrunc(ticks - 116444736000000000, 10_000_000);
}

fn validId(id: []const u8) bool {
    if (id.len == 0 or id.len > 64) return false;
    for (id, 0..) |c, i| {
        const ok = (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or (i > 0 and (c == '-' or c == '_'));
        if (!ok) return false;
    }
    return true;
}

fn validAsset(name: []const u8) bool {
    if (name.len == 0 or name.len > 48) return false;
    for (name) |c| {
        const ok = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '.' or c == '_' or c == '-';
        if (!ok) return false;
    }
    return true;
}

fn begin() callconv(.c) i32 {
    if (!ready) return api.store_unavailable;
    db.exec("BEGIN IMMEDIATE") catch return api.store_failed;
    return api.store_ok;
}

fn commit() callconv(.c) i32 {
    if (!ready) return api.store_unavailable;
    db.exec("COMMIT") catch return api.store_failed;
    return api.store_ok;
}

fn rollback() callconv(.c) void {
    if (!ready) return;
    db.exec("ROLLBACK") catch {};
}

fn writeEscaped(out: *std.ArrayList(u8), s: []const u8) !void {
    for (s) |c| switch (c) {
        '"' => try out.appendSlice("\\\""),
        '\\' => try out.appendSlice("\\\\"),
        '\n' => try out.appendSlice("\\n"),
        '\r' => try out.appendSlice("\\r"),
        '\t' => try out.appendSlice("\\t"),
        0...8, 11, 12, 14...31 => try out.writer().print("\\u{x:0>4}", .{c}),
        else => try out.append(c),
    };
}

fn writeString(out: *std.ArrayList(u8), s: []const u8) !void {
    try out.append('"');
    try writeEscaped(out, s);
    try out.append('"');
}

fn listDecks(sink: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
    if (!ready) return api.store_unavailable;
    var st = db.prepare("SELECT d.id, d.title, d.updated_at, (SELECT COUNT(*) FROM slide_content c WHERE c.deck_id = d.id) " ++
        "FROM decks d ORDER BY d.updated_at DESC, d.id") catch return api.store_failed;
    defer st.done();
    var out = std.ArrayList(u8).init(std.heap.page_allocator);
    defer out.deinit();
    build: {
        out.append('[') catch break :build;
        var first = true;
        while (true) {
            const more = st.row() catch return api.store_failed;
            if (!more) break;
            if (!first) out.append(',') catch break :build;
            first = false;
            out.appendSlice("{\"id\":") catch break :build;
            writeString(&out, st.bytes(0)) catch break :build;
            out.appendSlice(",\"title\":") catch break :build;
            writeString(&out, st.bytes(1)) catch break :build;
            out.writer().print(",\"updated_at\":{d},\"slides\":{d}}}", .{ st.int(2), st.int(3) }) catch break :build;
        }
        out.append(']') catch break :build;
        sink(ctx, out.items.ptr, out.items.len);
        return api.store_ok;
    }
    return api.store_failed;
}

fn getDeck(id: Bytes, sink: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
    if (!ready) return api.store_unavailable;
    if (!validId(id.slice())) return api.store_failed;
    var st = db.prepare("SELECT body FROM decks WHERE id=?1") catch return api.store_failed;
    defer st.done();
    st.text(1, id.slice()) catch return api.store_failed;
    const found = st.row() catch return api.store_failed;
    if (!found) return api.store_not_found;
    const body = st.bytes(0);
    sink(ctx, body.ptr, body.len);
    return api.store_ok;
}

fn hex16(parts: []const []const u8) [32]u8 {
    var h = Sha256.init(.{});
    for (parts) |p| h.update(p);
    const d = h.finalResult();
    return std.fmt.bytesToHex(d[0..16].*, .lower);
}

fn putDeck(id: Bytes, title: Bytes, body: Bytes) callconv(.c) i32 {
    if (!ready) return api.store_unavailable;
    if (!validId(id.slice())) return api.store_failed;
    const etag = hex16(&.{body.slice()});
    var st = db.prepare("INSERT INTO decks(id, title, body, etag, created_at, updated_at) VALUES(?1, ?2, ?3, ?4, ?5, ?5) " ++
        "ON CONFLICT(id) DO UPDATE SET title=excluded.title, body=excluded.body, etag=excluded.etag, updated_at=excluded.updated_at") catch return api.store_failed;
    defer st.done();
    st.text(1, id.slice()) catch return api.store_failed;
    st.text(2, title.slice()) catch return api.store_failed;
    st.text(3, body.slice()) catch return api.store_failed;
    st.text(4, &etag) catch return api.store_failed;
    st.int64(5, nowSeconds()) catch return api.store_failed;
    st.run() catch return api.store_failed;
    return api.store_ok;
}

fn runWith(sql: []const u8, a: []const u8, b: ?[]const u8) bool {
    var st = db.prepare(sql) catch return false;
    defer st.done();
    st.text(1, a) catch return false;
    if (b) |t| st.text(2, t) catch return false;
    st.run() catch return false;
    return true;
}

fn deleteSkeletons(deck: []const u8, slide: []const u8, keep: []const u8) bool {
    var st = db.prepare("DELETE FROM skeletons WHERE deck_id=?1 AND file<>?2 AND substr(file, 1, ?3)=?4") catch return false;
    defer st.done();
    var prefix: [80]u8 = undefined;
    const p = std.fmt.bufPrint(&prefix, "{s}.", .{slide}) catch return false;
    st.text(1, deck) catch return false;
    st.text(2, keep) catch return false;
    st.int64(3, @intCast(p.len)) catch return false;
    st.text(4, p) catch return false;
    st.run() catch return false;
    return true;
}

fn deleteDeck(id: Bytes) callconv(.c) i32 {
    if (!ready) return api.store_unavailable;
    if (!validId(id.slice())) return api.store_failed;
    if (!runWith("DELETE FROM slide_content WHERE deck_id=?1", id.slice(), null)) return api.store_failed;
    if (!runWith("DELETE FROM skeletons WHERE deck_id=?1", id.slice(), null)) return api.store_failed;
    if (!runWith("DELETE FROM assets WHERE deck_id=?1", id.slice(), null)) return api.store_failed;
    if (!runWith("DELETE FROM decks WHERE id=?1", id.slice(), null)) return api.store_failed;
    return api.store_ok;
}

fn listSlides(deck: Bytes, sink: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
    if (!ready) return api.store_unavailable;
    if (!validId(deck.slice())) return api.store_failed;
    var st = db.prepare("SELECT slide_id, etag, updated_at FROM slide_content WHERE deck_id=?1 ORDER BY rowid") catch return api.store_failed;
    defer st.done();
    st.text(1, deck.slice()) catch return api.store_failed;
    var out = std.ArrayList(u8).init(std.heap.page_allocator);
    defer out.deinit();
    build: {
        out.append('[') catch break :build;
        var first = true;
        while (true) {
            const more = st.row() catch return api.store_failed;
            if (!more) break;
            if (!first) out.append(',') catch break :build;
            first = false;
            out.appendSlice("{\"id\":") catch break :build;
            writeString(&out, st.bytes(0)) catch break :build;
            out.appendSlice(",\"etag\":") catch break :build;
            writeString(&out, st.bytes(1)) catch break :build;
            out.writer().print(",\"updated_at\":{d}}}", .{st.int(2)}) catch break :build;
        }
        out.append(']') catch break :build;
        sink(ctx, out.items.ptr, out.items.len);
        return api.store_ok;
    }
    return api.store_failed;
}

fn getSlide(deck: Bytes, slide: Bytes, texts: api.Sink, skeleton: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
    if (!ready) return api.store_unavailable;
    if (!validId(deck.slice()) or !validId(slide.slice())) return api.store_failed;
    var st = db.prepare("SELECT c.texts, s.body FROM slide_content c JOIN skeletons s ON s.deck_id=c.deck_id AND s.file=c.skeleton_file " ++
        "WHERE c.deck_id=?1 AND c.slide_id=?2") catch return api.store_failed;
    defer st.done();
    st.text(1, deck.slice()) catch return api.store_failed;
    st.text(2, slide.slice()) catch return api.store_failed;
    const found = st.row() catch return api.store_failed;
    if (!found) return api.store_not_found;
    const t = st.bytes(0);
    texts(ctx, t.ptr, t.len);
    const s = st.bytes(1);
    skeleton(ctx, s.ptr, s.len);
    return api.store_ok;
}

fn putSlide(deck: Bytes, slide: Bytes, texts: Bytes, skeleton: Bytes) callconv(.c) i32 {
    if (!ready) return api.store_unavailable;
    const d = deck.slice();
    const s = slide.slice();
    if (!validId(d) or !validId(s)) return api.store_failed;
    var sha: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(skeleton.slice(), &sha, .{});
    const short = std.fmt.bytesToHex(sha[0..5].*, .lower);
    var file_buf: [96]u8 = undefined;
    const file = std.fmt.bufPrint(&file_buf, "{s}.{s}.json", .{ s, short }) catch return api.store_failed;
    const etag = hex16(&.{ file, "\x00", texts.slice() });

    {
        var st = db.prepare("SELECT etag FROM slide_content WHERE deck_id=?1 AND slide_id=?2") catch return api.store_failed;
        defer st.done();
        st.text(1, d) catch return api.store_failed;
        st.text(2, s) catch return api.store_failed;
        const found = st.row() catch return api.store_failed;
        if (found and std.mem.eql(u8, st.bytes(0), &etag)) return api.store_ok;
    }
    {
        var st = db.prepare("INSERT INTO skeletons(deck_id, file, body) VALUES(?1, ?2, ?3) ON CONFLICT(deck_id, file) DO UPDATE SET body=excluded.body") catch return api.store_failed;
        defer st.done();
        st.text(1, d) catch return api.store_failed;
        st.text(2, file) catch return api.store_failed;
        st.text(3, skeleton.slice()) catch return api.store_failed;
        st.run() catch return api.store_failed;
    }
    {
        var st = db.prepare("INSERT INTO slide_content(deck_id, slide_id, skeleton_file, texts, etag, updated_at) VALUES(?1, ?2, ?3, ?4, ?5, ?6) " ++
            "ON CONFLICT(deck_id, slide_id) DO UPDATE SET skeleton_file=excluded.skeleton_file, texts=excluded.texts, etag=excluded.etag, updated_at=excluded.updated_at") catch return api.store_failed;
        defer st.done();
        st.text(1, d) catch return api.store_failed;
        st.text(2, s) catch return api.store_failed;
        st.text(3, file) catch return api.store_failed;
        st.text(4, texts.slice()) catch return api.store_failed;
        st.text(5, &etag) catch return api.store_failed;
        st.int64(6, nowSeconds()) catch return api.store_failed;
        st.run() catch return api.store_failed;
    }
    if (!deleteSkeletons(d, s, file)) return api.store_failed;
    return api.store_ok;
}

fn deleteSlide(deck: Bytes, slide: Bytes) callconv(.c) i32 {
    if (!ready) return api.store_unavailable;
    if (!validId(deck.slice()) or !validId(slide.slice())) return api.store_failed;
    if (!runWith("DELETE FROM slide_content WHERE deck_id=?1 AND slide_id=?2", deck.slice(), slide.slice())) return api.store_failed;
    if (!deleteSkeletons(deck.slice(), slide.slice(), "")) return api.store_failed;
    return api.store_ok;
}

fn putAsset(deck: Bytes, name: Bytes, mime: Bytes, data: Bytes) callconv(.c) i32 {
    if (!ready) return api.store_unavailable;
    if (!validId(deck.slice()) or !validAsset(name.slice())) return api.store_failed;
    var sha: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(data.slice(), &sha, .{});
    const hex = std.fmt.bytesToHex(sha, .lower);
    var st = db.prepare("INSERT INTO assets(deck_id, name, mime, data, sha256, created_at) VALUES(?1, ?2, ?3, ?4, ?5, ?6) " ++
        "ON CONFLICT(deck_id, name) DO UPDATE SET mime=excluded.mime, data=excluded.data, sha256=excluded.sha256") catch return api.store_failed;
    defer st.done();
    st.text(1, deck.slice()) catch return api.store_failed;
    st.text(2, name.slice()) catch return api.store_failed;
    st.text(3, mime.slice()) catch return api.store_failed;
    st.blob(4, data.slice()) catch return api.store_failed;
    st.text(5, &hex) catch return api.store_failed;
    st.int64(6, nowSeconds()) catch return api.store_failed;
    st.run() catch return api.store_failed;
    return api.store_ok;
}

fn getAsset(deck: Bytes, name: Bytes, sink: api.Sink, ctx: ?*anyopaque) callconv(.c) i32 {
    if (!ready) return api.store_unavailable;
    if (!validId(deck.slice()) or !validAsset(name.slice())) return api.store_failed;
    var st = db.prepare("SELECT data FROM assets WHERE deck_id=?1 AND name=?2") catch return api.store_failed;
    defer st.done();
    st.text(1, deck.slice()) catch return api.store_failed;
    st.text(2, name.slice()) catch return api.store_failed;
    const found = st.row() catch return api.store_failed;
    if (!found) return api.store_not_found;
    const data = st.bytes(0);
    sink(ctx, data.ptr, data.len);
    return api.store_ok;
}

test {
    _ = @import("decks_test.zig");
}
