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

/// How a generated picture becomes a layer: `subject` loses the flat
/// backdrop around it and its empty margins; `effect` (particles, light,
/// haze or ink painted on black or white) keeps its whole size and turns its
/// backdrop's shades into transparency.
pub const Cut = enum { subject, effect };

pub const Hooks = struct {
    ctx: ?*anyopaque,
    record: *const fn (?*anyopaque) void,
    changed: *const fn (?*anyopaque) void,
    fit: *const fn (?*anyopaque, *model.Element) void,
    /// `fit` with an auto-width text box allowed to grow up to the width
    /// given; true when the text needed more and wraps there.
    fit_within: *const fn (?*anyopaque, *model.Element, f32) bool,
    go_to: *const fn (?*anyopaque, usize) void,
    deselect: *const fn (?*anyopaque) void,
    select: *const fn (?*anyopaque, u32) void,
    read_file: *const fn (?*anyopaque, std.mem.Allocator, []const u8) ?[]u8,
    put_image: *const fn (?*anyopaque, []const u8) ?ImageAsset,
    /// One step back or forward in the editor's history, like the top bar's
    /// buttons; false when there is nothing to undo or redo.
    undo: *const fn (?*anyopaque) bool = noStep,
    redo: *const fn (?*anyopaque) bool = noStep,
    /// An element the assistant just added: the editor fades it in.
    appeared: *const fn (?*anyopaque, u32) void = noAppear,
    /// A PNG of one slide (0-based) as the editor draws it; null when it
    /// cannot be made.
    snapshot: *const fn (?*anyopaque, std.mem.Allocator, usize) ?[]u8 = noSnapshot,
    /// Appends the Windows font families as JSON strings separated by
    /// commas; false while Windows' fonts are still being read.
    write_fonts: *const fn (?*anyopaque, std.mem.Allocator, *std.ArrayListUnmanaged(u8)) error{OutOfMemory}!bool = noFonts,
    /// A generated picture made into a transparent layer (see `Cut`), as
    /// PNG bytes owned by the allocator; null keeps the picture as it is.
    cut_out: *const fn (?*anyopaque, std.mem.Allocator, []const u8, Cut) ?[]u8 = noCutOut,
};

fn noSnapshot(_: ?*anyopaque, _: std.mem.Allocator, _: usize) ?[]u8 {
    return null;
}

fn noFonts(_: ?*anyopaque, _: std.mem.Allocator, _: *std.ArrayListUnmanaged(u8)) error{OutOfMemory}!bool {
    return true;
}

fn noStep(_: ?*anyopaque) bool {
    return false;
}

fn noAppear(_: ?*anyopaque, _: u32) void {}

fn noCutOut(_: ?*anyopaque, _: std.mem.Allocator, _: []const u8, _: Cut) ?[]u8 {
    return null;
}

/// A selected element: its 0-based slide and its id.
pub const Scoped = struct { slide: usize, id: u32 };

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
    /// The elements the user handed over with the message (Asistente): when
    /// any, the turn may change only these existing elements.
    scope: []const Scoped = &.{},
    /// The files the user attached in this chat: the only files a tool may
    /// read by path (a picture for a slide). Agents reach no other file.
    attached: []const []const u8 = &.{},
    /// The folders where the agent's own image tool saved this chat's
    /// pictures (Antigravity's generate_image): a picture file straight
    /// inside one of them may be placed too.
    generated: []const []const u8 = &.{},

    pub fn deinit(self: *Exec) void {
        self.out.deinit(self.a);
    }

    /// True when the user attached this file in the chat (same path, case
    /// and slash direction ignored, as Windows does).
    pub fn isAttached(self: *const Exec, path: []const u8) bool {
        return self.isUserAttached(path) or self.isGenerated(path);
    }

    /// True for a file the user attached in this chat.
    pub fn isUserAttached(self: *const Exec, path: []const u8) bool {
        for (self.attached) |file| {
            if (samePath(file, path)) return true;
        }
        return false;
    }

    /// True for a picture file (PNG or JPEG) right inside one of the
    /// folders of `generated`.
    pub fn isGenerated(self: *const Exec, path: []const u8) bool {
        if (!isPictureName(path)) return false;
        const dir = std.fs.path.dirnameWindows(path) orelse return false;
        for (self.generated) |folder| {
            if (samePath(std.mem.trimRight(u8, folder, "\\/"), dir)) return true;
        }
        return false;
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

    /// Each tool call that changes the deck is its own step in the editor's
    /// history, so undo (the user's or the assistant's) goes back one edit
    /// at a time, not one whole batch.
    pub fn nextCall(self: *Exec) void {
        self.recorded = false;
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
        if (index != self.current.*) self.hooks.go_to(self.hooks.ctx, index);
        self.current.* = index;
        self.hooks.deselect(self.hooks.ctx);
    }

    pub fn element(self: *Exec, sl: *model.Slide, args: *Args) Fail!*model.Element {
        const id = (try args.int("id")) orelse return self.fail("id is required", .{});
        if (id < 0 or id > std.math.maxInt(u32)) return self.fail("element {d} does not exist on this slide", .{id});
        const e = sl.find(@intCast(id)) orelse return self.fail("element {d} does not exist on slide {d}; call get_deck for the ids", .{ id, self.current.* + 1 });
        if (!self.inScope(self.current.*, e.id)) return self.fail("the user selected the elements to edit with this message; element {d} on slide {d} is not one of them, so leave it as it is", .{ e.id, self.current.* + 1 });
        return e;
    }

    /// True when the turn has no selected elements, or (slide, id) is one.
    pub fn inScope(self: *const Exec, slide: usize, id: u32) bool {
        if (self.scope.len == 0) return true;
        for (self.scope) |r| {
            if (r.slide == slide and r.id == id) return true;
        }
        return false;
    }

    pub fn editable(self: *Exec, e: *const model.Element) Fail!void {
        if (e.locked) return self.fail("element {d} is locked; leave it as it is, or pass locked:false to update_element only if the user asked to unlock or change it", .{e.id});
    }
};

fn isPictureName(path: []const u8) bool {
    const ext = std.fs.path.extension(path);
    for ([_][]const u8{ ".png", ".jpg", ".jpeg" }) |want| {
        if (std.ascii.eqlIgnoreCase(ext, want)) return true;
    }
    return false;
}

fn samePath(a: []const u8, b: []const u8) bool {
    if (a.len != b.len or a.len == 0) return false;
    for (a, b) |x, y| {
        const xs: u8 = if (x == '/') '\\' else std.ascii.toLower(x);
        const ys: u8 = if (y == '/') '\\' else std.ascii.toLower(y);
        if (xs != ys) return false;
    }
    return true;
}

test "only a file the user attached counts, whatever its case or slashes" {
    const files = [_][]const u8{"C:\\Users\\x\\Logo.png"};
    var ex = Exec{ .a = std.testing.allocator, .deck = undefined, .current = undefined, .hooks = undefined, .attached = &files };
    try std.testing.expect(ex.isAttached("c:/users/x/logo.PNG"));
    try std.testing.expect(!ex.isAttached("C:\\Users\\x\\secret.png"));
    try std.testing.expect(!ex.isAttached(""));
    ex.attached = &.{};
    try std.testing.expect(!ex.isAttached("C:\\Users\\x\\Logo.png"));
}

test "a picture the agent generated counts only straight inside its folder" {
    const folders = [_][]const u8{"C:\\Users\\x\\.gemini\\antigravity-cli\\brain\\abc"};
    const ex = Exec{ .a = std.testing.allocator, .deck = undefined, .current = undefined, .hooks = undefined, .generated = &folders };
    try std.testing.expect(ex.isAttached("C:\\Users\\x\\.gemini\\antigravity-cli\\brain\\abc\\cover_team_1796.jpg"));
    try std.testing.expect(ex.isAttached("c:/users/x/.gemini/antigravity-cli/brain/abc/photo.PNG"));
    try std.testing.expect(!ex.isAttached("C:\\Users\\x\\.gemini\\antigravity-cli\\brain\\abc\\notes.md"));
    try std.testing.expect(!ex.isAttached("C:\\Users\\x\\.gemini\\antigravity-cli\\brain\\abc\\..\\other\\a.jpg"));
    try std.testing.expect(!ex.isAttached("C:\\Users\\x\\.gemini\\antigravity-cli\\brain\\other\\a.jpg"));
    try std.testing.expect(!ex.isUserAttached("C:\\Users\\x\\.gemini\\antigravity-cli\\brain\\abc\\cover_team_1796.jpg"));
}
