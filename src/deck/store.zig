const std = @import("std");
const api = @import("engine_api");
const w = @import("../win32.zig");
const model = @import("model.zig");
const json = @import("json.zig");

pub var table: ?*const api.DeckStore = null;

pub const Error = error{ Unavailable, NotFound, Failed, BadJson, OutOfMemory, PathTooLong };

pub const DeckInfo = struct {
    id: model.DeckId = .{},
    title: model.Name(128) = .{},
    updated_at: i64 = 0,
    slides: u32 = 0,
};

pub fn available() bool {
    return table != null;
}

const Collector = struct {
    a: std.mem.Allocator,
    list: std.ArrayListUnmanaged(u8) = .{},
    oom: bool = false,

    fn sink(ctx: ?*anyopaque, ptr: [*]const u8, len: usize) callconv(.c) void {
        const self: *Collector = @ptrCast(@alignCast(ctx.?));
        self.list.appendSlice(self.a, ptr[0..len]) catch {
            self.oom = true;
        };
    }

    fn deinit(self: *Collector) void {
        self.list.deinit(self.a);
    }

    fn take(self: *Collector) Error![]u8 {
        if (self.oom) return error.OutOfMemory;
        return self.list.toOwnedSlice(self.a);
    }
};

const Pair = struct {
    texts: Collector,
    skeleton: Collector,

    fn textSink(ctx: ?*anyopaque, ptr: [*]const u8, len: usize) callconv(.c) void {
        const self: *Pair = @ptrCast(@alignCast(ctx.?));
        Collector.sink(&self.texts, ptr, len);
    }

    fn skeletonSink(ctx: ?*anyopaque, ptr: [*]const u8, len: usize) callconv(.c) void {
        const self: *Pair = @ptrCast(@alignCast(ctx.?));
        Collector.sink(&self.skeleton, ptr, len);
    }
};

fn check(rc: i32) Error!void {
    return switch (rc) {
        api.store_ok => {},
        api.store_not_found => error.NotFound,
        api.store_unavailable => error.Unavailable,
        else => error.Failed,
    };
}

fn bytes(s: []const u8) api.Bytes {
    return api.Bytes.of(s);
}

fn dirUtf8(a: std.mem.Allocator, wide: []const u16) Error![]u8 {
    return std.unicode.utf16LeToUtf8Alloc(a, wide) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Failed,
    };
}

pub fn dataDirIn(a: std.mem.Allocator, local_app_data: []const u8, stem: []const u8) Error![]u8 {
    const path = try std.fs.path.join(a, &.{ local_app_data, stem, "data" });
    errdefer a.free(path);
    std.fs.cwd().makePath(path) catch return error.Failed;
    return path;
}

pub fn exportsDirIn(a: std.mem.Allocator, data_dir: []const u8) Error![]u8 {
    const path = try std.fs.path.join(a, &.{ data_dir, api.exports_dir });
    errdefer a.free(path);
    std.fs.cwd().makePath(path) catch return error.Failed;
    return path;
}

fn processDataDir(a: std.mem.Allocator) Error![]u8 {
    var local: [512]u16 = undefined;
    const ln = w.GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("LOCALAPPDATA"), &local, local.len);
    if (ln == 0 or ln >= local.len) return error.Unavailable;
    var exe: [1024]u16 = undefined;
    const en = w.GetModuleFileNameW(null, &exe, exe.len);
    if (en == 0 or en >= exe.len) return error.Unavailable;
    const local_utf8 = try dirUtf8(a, local[0..ln]);
    defer a.free(local_utf8);
    const exe_utf8 = try dirUtf8(a, exe[0..en]);
    defer a.free(exe_utf8);
    return dataDirIn(a, local_utf8, std.fs.path.stem(exe_utf8));
}

pub fn dataDir(a: std.mem.Allocator) Error![]u8 {
    if (table) |t| {
        const wide = std.mem.span(t.data_dir);
        if (wide.len != 0) return dirUtf8(a, wide);
    }
    return processDataDir(a);
}

pub fn exportsDir(a: std.mem.Allocator) Error![]u8 {
    const data = try dataDir(a);
    defer a.free(data);
    return exportsDirIn(a, data);
}

pub fn listDecks(a: std.mem.Allocator) Error![]DeckInfo {
    const t = table orelse return error.Unavailable;
    var c: Collector = .{ .a = a };
    defer c.deinit();
    try check(t.list_decks(Collector.sink, &c));
    if (c.oom) return error.OutOfMemory;
    const Raw = struct { id: []const u8, title: []const u8 = "", updated_at: i64 = 0, slides: u32 = 0 };
    const parsed = std.json.parseFromSlice([]const Raw, a, c.list.items, .{ .ignore_unknown_fields = true }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.BadJson,
    };
    defer parsed.deinit();
    const out = try a.alloc(DeckInfo, parsed.value.len);
    for (parsed.value, out) |raw, *info| info.* = .{
        .id = model.DeckId.of(raw.id),
        .title = model.Name(128).of(raw.title),
        .updated_at = raw.updated_at,
        .slides = raw.slides,
    };
    return out;
}

pub fn loadDeck(a: std.mem.Allocator, id: []const u8) Error!model.Deck {
    const t = table orelse return error.Unavailable;
    var body: Collector = .{ .a = a };
    defer body.deinit();
    try check(t.get_deck(bytes(id), Collector.sink, &body));
    if (body.oom) return error.OutOfMemory;
    var deck = model.Deck.init(a);
    errdefer deck.deinit();
    try json.decodeManifest(a, body.list.items, &deck);
    if (deck.id.len == 0) deck.id.set(id);
    for (deck.slides.items) |*slide| {
        var pair: Pair = .{ .texts = .{ .a = a }, .skeleton = .{ .a = a } };
        defer pair.texts.deinit();
        defer pair.skeleton.deinit();
        const rc = t.get_slide(bytes(id), bytes(slide.id.slice()), Pair.textSink, Pair.skeletonSink, &pair);
        if (rc == api.store_not_found) continue;
        try check(rc);
        if (pair.texts.oom or pair.skeleton.oom) return error.OutOfMemory;
        try json.decodeSlide(a, pair.texts.list.items, pair.skeleton.list.items, slide);
    }
    return deck;
}

fn saveInner(t: *const api.DeckStore, a: std.mem.Allocator, deck: *const model.Deck) Error!void {
    const id = deck.id.slice();
    const manifest = try json.encodeManifest(a, deck);
    defer a.free(manifest);
    try check(t.put_deck(bytes(id), bytes(deck.title.items), bytes(manifest)));
    for (deck.slides.items) |*slide| {
        var parts = try json.encodeSlide(a, slide);
        defer parts.deinit(a);
        try check(t.put_slide(bytes(id), bytes(slide.id.slice()), bytes(parts.texts), bytes(parts.skeleton)));
    }
    var c: Collector = .{ .a = a };
    defer c.deinit();
    try check(t.list_slides(bytes(id), Collector.sink, &c));
    if (c.oom) return error.OutOfMemory;
    const Raw = struct { id: []const u8 };
    const parsed = std.json.parseFromSlice([]const Raw, a, c.list.items, .{ .ignore_unknown_fields = true }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.BadJson,
    };
    defer parsed.deinit();
    for (parsed.value) |raw| {
        if (deck.slideIndex(raw.id) != null) continue;
        try check(t.delete_slide(bytes(id), bytes(raw.id)));
    }
}

pub fn saveDeck(a: std.mem.Allocator, deck: *const model.Deck) Error!void {
    const t = table orelse return error.Unavailable;
    try check(t.begin());
    saveInner(t, a, deck) catch |e| {
        t.rollback();
        return e;
    };
    check(t.commit()) catch |e| {
        t.rollback();
        return e;
    };
}

pub fn deleteDeck(id: []const u8) Error!void {
    const t = table orelse return error.Unavailable;
    try check(t.delete_deck(bytes(id)));
}

pub fn putAsset(deck_id: []const u8, name: []const u8, mime: []const u8, data: []const u8) Error!void {
    const t = table orelse return error.Unavailable;
    try check(t.put_asset(bytes(deck_id), bytes(name), bytes(mime), bytes(data)));
}

pub fn getAsset(a: std.mem.Allocator, deck_id: []const u8, name: []const u8) Error!?[]u8 {
    const t = table orelse return error.Unavailable;
    var c: Collector = .{ .a = a };
    defer c.deinit();
    check(t.get_asset(bytes(deck_id), bytes(name), Collector.sink, &c)) catch |e| switch (e) {
        error.NotFound => return null,
        else => return e,
    };
    return try c.take();
}
