//! The chat's messages as plain data. The sidebar draws them on one canvas
//! (`chat_list.zig`), so a message costs its text, its layout lines and the
//! thumbnails it carries, and nothing is built for messages that never came.

const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const ui = motor.ui;
const gpu = motor.renderer;
const svg = motor.svg;

/// The oldest message leaves once the chat holds this many.
pub const max_messages = 96;
pub const max_files = 4;
pub const max_refs = 6;
pub const thumb_decode_px: u32 = 128;

pub const RefKind = enum { text, image, shape, svg, table };

/// A picture of an attached image, decoded once at a small size.
pub const Thumb = struct {
    img: gpu.Image = .{},
    bgra: []u8 = &.{},
};

pub const File = struct {
    name: []u8 = &.{},
    path: []u8 = &.{},
    thumb: ?*Thumb = null,
};

/// A slide element the user handed to the assistant with the message.
pub const Ref = struct {
    kind: RefKind = .text,
    label: []u8 = &.{},
    slide: u32 = 0,
    id: u32 = 0,
};

const pop_cfg = motion.SpringConfig.of(0.42, 0.28);
const hover_cfg = motion.SpringConfig.of(0.2, 0);

pub const Message = struct {
    agent: bool,
    text: std.ArrayListUnmanaged(u8) = .{},
    sent_ns: i64 = 0,
    files: [max_files]File = [_]File{.{}} ** max_files,
    file_count: u8 = 0,
    refs: [max_refs]Ref = [_]Ref{.{}} ** max_refs,
    ref_count: u8 = 0,
    /// What went to the assistant besides the text (the selected elements).
    payload: ?[]u8 = null,
    /// The message is part of Codex's conversation (undo and regenerate
    /// count these to cut it at the same turn).
    in_history: bool = false,
    /// Seconds the reply took, shown above it once it is done (-1: none).
    worked_s: i64 = -1,
    /// The reply is still being written.
    live: bool = false,
    pop: motion.Spring = motion.Spring.init(0, pop_cfg),
    hover: motion.Spring = motion.Spring.init(0, hover_cfg),
    copied_ns: i64 = 0,

    words: std.ArrayListUnmanaged(ui.TextWord) = .{},
    lines: std.ArrayListUnmanaged(ui.TextSpan) = .{},
    rev: u32 = 1,
    laid_rev: u32 = 0,
    laid_w: f32 = -1,
    text_w: f32 = 0,
    /// Box of the whole message in list coordinates (logical px), from the
    /// last paint; hit testing reads it.
    top: f32 = 0,
    height: f32 = 0,

    pub fn deinit(self: *Message, a: std.mem.Allocator) void {
        self.text.deinit(a);
        self.words.deinit(a);
        self.lines.deinit(a);
        for (self.files[0..self.file_count]) |*f| freeFile(a, f);
        for (self.refs[0..self.ref_count]) |*r| a.free(r.label);
        if (self.payload) |p| a.free(p);
        self.* = undefined;
    }

    pub fn str(self: *const Message) []const u8 {
        return self.text.items;
    }

    pub fn setText(self: *Message, a: std.mem.Allocator, s: []const u8) void {
        if (std.mem.eql(u8, self.text.items, s)) return;
        self.text.clearRetainingCapacity();
        self.text.appendSlice(a, s) catch {};
        self.rev +%= 1;
    }

    pub fn addFile(self: *Message, a: std.mem.Allocator, path: []const u8, name: []const u8, is_image: bool) void {
        if (self.file_count >= max_files) return;
        const f = &self.files[self.file_count];
        f.* = .{};
        f.name = a.dupe(u8, name) catch return;
        f.path = a.dupe(u8, path) catch {
            a.free(f.name);
            f.* = .{};
            return;
        };
        if (is_image) f.thumb = decodeThumb(a, path);
        self.file_count += 1;
    }

    pub fn addRef(self: *Message, a: std.mem.Allocator, kind: RefKind, label: []const u8) void {
        if (self.ref_count >= max_refs) return;
        const owned = a.dupe(u8, label) catch return;
        self.refs[self.ref_count] = .{ .kind = kind, .label = owned };
        self.ref_count += 1;
    }

    /// Breaks the text into lines `max_w` logical px wide (cached until the
    /// text or the width changes).
    pub fn layout(self: *Message, a: std.mem.Allocator, ts: *ui.Typesetter, max_w: f32, size: f32) void {
        if (self.laid_rev == self.rev and self.laid_w == max_w) return;
        self.laid_rev = self.rev;
        self.laid_w = max_w;
        const prev = ts.useWeight(400);
        defer ts.restoreFace(prev);
        self.words.clearRetainingCapacity();
        const text = self.text.items;
        var para: usize = 0;
        var start: usize = 0;
        var i: usize = 0;
        while (i <= text.len) : (i += 1) {
            if (i < text.len and text[i] != '\n') continue;
            var fields = std.mem.tokenizeAny(u8, text[start..i], " \t\r");
            var first = true;
            while (fields.next()) |f| {
                self.words.append(a, .{ .s = f, .w = ts.width(f, size), .para = para > 0 and first }) catch {};
                first = false;
            }
            if (first and para > 0) self.words.append(a, .{ .s = "", .w = 0, .para = true }) catch {};
            para += 1;
            start = i + 1;
        }
        ts.wrapInto(&self.lines, self.words.items, ts.width(" ", size), max_w + 1, size);
        var widest: f32 = 0;
        for (self.lines.items) |l| widest = @max(widest, l.w);
        self.text_w = @min(widest, max_w);
    }
};

fn freeFile(a: std.mem.Allocator, f: *File) void {
    a.free(f.name);
    a.free(f.path);
    if (f.thumb) |t| {
        a.free(t.bgra);
        a.destroy(t);
    }
    f.* = .{};
}

fn decodeThumb(a: std.mem.Allocator, path: []const u8) ?*Thumb {
    var prepared = ui.prepareImageThumbnail(a, path, thumb_decode_px) catch return null;
    defer prepared.deinit();
    const t = a.create(Thumb) catch return null;
    if (prepared.content.bitmap) |bmp| {
        const bytes = a.dupe(u8, bmp.bgra) catch {
            a.destroy(t);
            return null;
        };
        t.* = .{ .bgra = bytes, .img = .{ .id = ui.newImageId(), .w = bmp.w, .h = bmp.h, .bgra = bytes } };
        return t;
    }
    if (prepared.content.svg_doc) |*doc| {
        const side: i32 = @intCast(thumb_decode_px);
        const bytes = a.alloc(u8, thumb_decode_px * thumb_decode_px * 4) catch {
            a.destroy(t);
            return null;
        };
        svg.rasterizeInto(doc, bytes, side, side, .{ .r = 1, .g = 1, .b = 1, .a = 1 }, 1);
        t.* = .{ .bgra = bytes, .img = .{ .id = ui.newImageId(), .w = side, .h = side, .bgra = bytes } };
        return t;
    }
    a.destroy(t);
    return null;
}

pub const Log = struct {
    a: std.mem.Allocator,
    items: std.ArrayListUnmanaged(Message) = .{},
    /// Raised on every change, so the canvas knows it must lay out again.
    seq: u32 = 0,

    pub fn init(a: std.mem.Allocator) Log {
        return .{ .a = a };
    }

    pub fn deinit(self: *Log) void {
        self.clear();
        self.items.deinit(self.a);
    }

    pub fn len(self: *const Log) usize {
        return self.items.items.len;
    }

    pub fn at(self: *Log, i: usize) *Message {
        return &self.items.items[i];
    }

    pub fn last(self: *Log) ?*Message {
        if (self.items.items.len == 0) return null;
        return &self.items.items[self.items.items.len - 1];
    }

    pub fn clear(self: *Log) void {
        for (self.items.items) |*m| m.deinit(self.a);
        self.items.clearRetainingCapacity();
        self.seq +%= 1;
    }

    /// Adds a message at the end (the oldest leaves when the log is full).
    /// Returns its index, or null when memory ran out.
    pub fn push(self: *Log, agent: bool, text: []const u8, now_ns: i64) ?usize {
        if (self.items.items.len >= max_messages) self.dropFirst();
        var m = Message{ .agent = agent, .sent_ns = now_ns };
        m.text.appendSlice(self.a, text) catch {
            m.deinit(self.a);
            return null;
        };
        m.pop.to(1);
        self.items.append(self.a, m) catch {
            m.deinit(self.a);
            return null;
        };
        self.seq +%= 1;
        return self.items.items.len - 1;
    }

    /// Removes the message at `from` and every one after it.
    pub fn truncate(self: *Log, from: usize) void {
        if (from >= self.items.items.len) return;
        for (self.items.items[from..]) |*m| m.deinit(self.a);
        self.items.shrinkRetainingCapacity(from);
        self.seq +%= 1;
    }

    fn dropFirst(self: *Log) void {
        if (self.items.items.len == 0) return;
        self.items.items[0].deinit(self.a);
        _ = self.items.orderedRemove(0);
        self.seq +%= 1;
    }

    /// How many messages from `from` to the end are in Codex's history.
    pub fn historyTurnsFrom(self: *Log, from: usize) usize {
        var n: usize = 0;
        for (self.items.items[@min(from, self.items.items.len)..]) |*m| {
            if (!m.agent and m.in_history) n += 1;
        }
        return n;
    }
};

/// "hace unos segundos", "hace 14 minutos", "hace 1 hora"... for `elapsed_s`.
pub fn ago(buf: []u8, elapsed_s: i64) []const u8 {
    const s = @max(elapsed_s, 0);
    if (s < 60) return "hace unos segundos";
    const min = @divFloor(s, 60);
    if (min < 60) return plural(buf, min, "minuto", "minutos");
    const hours = @divFloor(min, 60);
    if (hours < 24) return plural(buf, hours, "hora", "horas");
    return plural(buf, @divFloor(hours, 24), "día", "días");
}

fn plural(buf: []u8, n: i64, one: []const u8, many: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "hace {d} {s}", .{ n, if (n == 1) one else many }) catch "hace un rato";
}

/// "Trabajó durante 12 s" / "Trabajó durante 2 min 5 s".
pub fn worked(buf: []u8, seconds: i64) []const u8 {
    const s = @max(seconds, 0);
    if (s < 60) return std.fmt.bufPrint(buf, "Trabajó durante {d} s", .{s}) catch "";
    const min = @divFloor(s, 60);
    const rest = @mod(s, 60);
    if (rest == 0) return std.fmt.bufPrint(buf, "Trabajó durante {d} min", .{min}) catch "";
    return std.fmt.bufPrint(buf, "Trabajó durante {d} min {d} s", .{ min, rest }) catch "";
}

const testing = std.testing;

test "relative times read like a person says them" {
    var buf: [48]u8 = undefined;
    try testing.expectEqualStrings("hace unos segundos", ago(&buf, 5));
    try testing.expectEqualStrings("hace 1 minuto", ago(&buf, 61));
    try testing.expectEqualStrings("hace 14 minutos", ago(&buf, 14 * 60 + 30));
    try testing.expectEqualStrings("hace 1 hora", ago(&buf, 3600));
    try testing.expectEqualStrings("hace 3 horas", ago(&buf, 3 * 3600 + 10));
    try testing.expectEqualStrings("hace 2 días", ago(&buf, 2 * 86400));
}

test "the work time keeps minutes and seconds" {
    var buf: [48]u8 = undefined;
    try testing.expectEqualStrings("Trabajó durante 12 s", worked(&buf, 12));
    try testing.expectEqualStrings("Trabajó durante 2 min", worked(&buf, 120));
    try testing.expectEqualStrings("Trabajó durante 2 min 5 s", worked(&buf, 125));
}

test "the log keeps the newest messages and counts history turns" {
    var log = Log.init(testing.allocator);
    defer log.deinit();
    for (0..max_messages + 3) |i| {
        var buf: [16]u8 = undefined;
        _ = log.push(i % 2 == 1, std.fmt.bufPrint(&buf, "m{d}", .{i}) catch unreachable, 0);
    }
    try testing.expectEqual(@as(usize, max_messages), log.len());
    try testing.expectEqualStrings("m3", log.at(0).str());
    log.at(log.len() - 1).in_history = true;
    log.at(log.len() - 3).in_history = true;
    try testing.expect(!log.at(log.len() - 1).agent);
    try testing.expectEqual(@as(usize, 2), log.historyTurnsFrom(log.len() - 3));
    log.truncate(log.len() - 3);
    try testing.expectEqual(@as(usize, max_messages - 3), log.len());
}
