pub const symbol = "engine_api";
pub const GetApiFn = *const fn () callconv(.c) *const Api;

pub const LogFn = *const fn (text: [*]const u8, len: usize) callconv(.c) void;
pub const StatusFn = *const fn (status: Status) callconv(.c) void;

pub const Status = enum(u32) {
    downloading = 1,
    _,
};

pub const max_cache_ttl_s: u32 = 60 * 60;

pub const Config = extern struct {
    size: u32 = @sizeOf(Config),
    root: [*:0]const u16,
    host: [*:0]const u8,
    env: [*:0]const u8,
    app_name: [*:0]const u8,
    exe_contract: u16,
    update_enabled: u8,
    exe_replaced: u8,
    cache_ttl_s: u32,
    log: ?LogFn,
    exe_version: [*:0]const u8,
    status: ?StatusFn = null,
};

pub const Action = enum(u32) {
    load = 0,
    apply = 1,
    wait = 2,
    restart = 3,
    _,
};

pub const Plan = extern struct {
    action: Action = .load,
    exe_required: u8 = 0,
    offline: u8 = 0,
    _pad: [2]u8 = .{ 0, 0 },
    retry_s: u32 = 30,
    version: [24]u8 = [_]u8{0} ** 24,
};

pub const Api = extern struct {
    size: u32 = @sizeOf(Api),
    contract: u16,
    _pad: u16 = 0,
    open: *const fn (cfg: *const Config) callconv(.c) i32,
    startup: *const fn (plan: *Plan) callconv(.c) void,
    watch: *const fn () callconv(.c) void,
    close: *const fn () callconv(.c) void,
    peek: *const fn (plan: *Plan) callconv(.c) void,
    decks: ?*const DeckStore = null,
    /// Release version this engine.dll was built for ("0.1.0-canary.31"). Engines up to
    /// 0.1.0-canary.30 have no such field: the exe treats them as older than itself.
    version: ?[*:0]const u8 = null,

    pub const v2_size: u32 = @offsetOf(Api, "decks");

    pub fn hasDecks(self: *const Api) bool {
        return self.size >= @offsetOf(Api, "decks") + @sizeOf(?*const DeckStore);
    }

    pub fn versionText(self: *const Api) ?[]const u8 {
        if (self.size < @offsetOf(Api, "version") + @sizeOf(?[*:0]const u8)) return null;
        const v = self.version orelse return null;
        return @import("std").mem.span(v);
    }
};

pub const Bytes = extern struct {
    ptr: [*]const u8,
    len: usize,

    pub fn of(s: []const u8) Bytes {
        return .{ .ptr = s.ptr, .len = s.len };
    }

    pub fn slice(self: Bytes) []const u8 {
        return self.ptr[0..self.len];
    }
};

pub const Sink = *const fn (ctx: ?*anyopaque, ptr: [*]const u8, len: usize) callconv(.c) void;

pub const store_ok: i32 = 0;
pub const store_not_found: i32 = 1;
pub const store_unavailable: i32 = 2;
pub const store_failed: i32 = 3;

pub const decks_file = "decks.db";

pub const DeckStore = extern struct {
    size: u32 = @sizeOf(DeckStore),
    schema: u32 = 0,
    data_dir: [*:0]const u16,
    begin: *const fn () callconv(.c) i32,
    commit: *const fn () callconv(.c) i32,
    rollback: *const fn () callconv(.c) void,
    list_decks: *const fn (sink: Sink, ctx: ?*anyopaque) callconv(.c) i32,
    get_deck: *const fn (id: Bytes, sink: Sink, ctx: ?*anyopaque) callconv(.c) i32,
    put_deck: *const fn (id: Bytes, title: Bytes, body: Bytes) callconv(.c) i32,
    delete_deck: *const fn (id: Bytes) callconv(.c) i32,
    list_slides: *const fn (deck: Bytes, sink: Sink, ctx: ?*anyopaque) callconv(.c) i32,
    get_slide: *const fn (deck: Bytes, slide: Bytes, texts: Sink, skeleton: Sink, ctx: ?*anyopaque) callconv(.c) i32,
    put_slide: *const fn (deck: Bytes, slide: Bytes, texts: Bytes, skeleton: Bytes) callconv(.c) i32,
    delete_slide: *const fn (deck: Bytes, slide: Bytes) callconv(.c) i32,
    put_asset: *const fn (deck: Bytes, name: Bytes, mime: Bytes, data: Bytes) callconv(.c) i32,
    get_asset: *const fn (deck: Bytes, name: Bytes, sink: Sink, ctx: ?*anyopaque) callconv(.c) i32,
};

pub fn mutexName(comptime app_name: []const u8) []const u8 {
    return "Local\\" ++ app_name ++ "-update";
}

pub const engine_file = "engine.dll";
pub const core_file = "core.dll";
pub const pak_file = "assets.pak";
pub const exe_file = "app.exe";
pub const manifest_file = "manifest";

pub const Entry = struct {
    present: bool = false,
    size: u64 = 0,
    sha: [32]u8 = [_]u8{0} ** 32,
};

pub fn parseEntry(value: []const u8) ?Entry {
    const std = @import("std");
    const sp = std.mem.indexOfScalar(u8, value, ' ') orelse return null;
    const size = std.fmt.parseInt(u64, value[0..sp], 10) catch return null;
    const hex = std.mem.trim(u8, value[sp + 1 ..], " \r");
    if (hex.len != 64) return null;
    var e: Entry = .{ .present = true, .size = size };
    _ = std.fmt.hexToBytes(&e.sha, hex) catch return null;
    return e;
}
