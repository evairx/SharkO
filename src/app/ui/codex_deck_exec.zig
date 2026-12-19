const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const args_mod = @import("codex_deck_args.zig");

pub const Args = args_mod.Args;

pub const Fail = error{ Tool, BadArg, BadJson, OutOfMemory };

pub const ImageAsset = struct {
    name: model.AssetName,
    w: f32,
    h: f32,
};

pub const Hooks = struct {
    ctx: ?*anyopaque,
    record: *const fn (?*anyopaque) void,
    changed: *const fn (?*anyopaque) void,
    fit: *const fn (?*anyopaque, *model.Element) void,
    go_to: *const fn (?*anyopaque, usize) void,
    deselect: *const fn (?*anyopaque) void,
    select: *const fn (?*anyopaque, u32) void,
    read_file: *const fn (?*anyopaque, std.mem.Allocator, []const u8) ?[]u8,
    put_image: *const fn (?*anyopaque, []const u8) ?ImageAsset,
};

pub const Exec = struct {
    a: std.mem.Allocator,
    deck: *model.Deck,
    current: *usize,
    hooks: Hooks,
    recorded: bool = false,
    dirty: bool = false,
    out: std.ArrayListUnmanaged(u8) = .{},
    msg: [240]u8 = undefined,
    msg_len: usize = 0,

    pub fn deinit(self: *Exec) void {
        self.out.deinit(self.a);
    }

    pub fn fail(self: *Exec, comptime fmt: []const u8, args: anytype) error{Tool} {
        const fallback = "tool error";
        const text = std.fmt.bufPrint(&self.msg, fmt, args) catch blk: {
            @memcpy(self.msg[0..fallback.len], fallback);
            break :blk self.msg[0..fallback.len];
        };
        self.msg_len = text.len;
        return error.Tool;
    }

    pub fn message(self: *const Exec) []const u8 {
        return self.msg[0..self.msg_len];
    }

    pub fn touch(self: *Exec) void {
        if (!self.recorded) {
            self.recorded = true;
            self.hooks.record(self.hooks.ctx);
        }
        self.dirty = true;
    }

    pub fn finish(self: *Exec) void {
        if (self.dirty) self.hooks.changed(self.hooks.ctx);
        self.dirty = false;
        self.recorded = false;
    }

    pub fn slideIndex(self: *Exec, number: ?i64) Fail!usize {
        const count = self.deck.slides.items.len;
        if (count == 0) return self.fail("the deck has no slides", .{});
        const n = number orelse return self.current.*;
        if (n < 1 or n > @as(i64, @intCast(count))) return self.fail("slide {d} does not exist (the deck has {d} slides)", .{ n, count });
        return @as(usize, @intCast(n - 1));
    }

    pub fn slideAt(self: *Exec, args: *Args) Fail!*model.Slide {
        const index = try self.slideIndex(try args.int("slide"));
        if (index != self.current.*) {
            self.hooks.go_to(self.hooks.ctx, index);
            self.current.* = index;
        }
        return &self.deck.slides.items[index];
    }

    pub fn show(self: *Exec, index: usize) void {
        self.current.* = index;
        self.hooks.deselect(self.hooks.ctx);
    }

    pub fn element(self: *Exec, sl: *model.Slide, args: *Args) Fail!*model.Element {
        const id = (try args.int("id")) orelse return self.fail("id is required", .{});
        if (id < 0 or id > std.math.maxInt(u32)) return self.fail("element {d} does not exist on this slide", .{id});
        const e = sl.find(@intCast(id)) orelse return self.fail("element {d} does not exist on slide {d}; call get_deck for the ids", .{ id, self.current.* + 1 });
        return e;
    }

    pub fn editable(self: *Exec, e: *const model.Element) Fail!void {
        if (e.locked) return self.fail("element {d} is locked by the user", .{e.id});
    }
};
