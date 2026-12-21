//! The chat's messages as plain data. The sidebar draws them on one canvas
//! (`chat_list.zig`), so a message costs its text, its layout lines and the
//! thumbnails it carries, and nothing is built for messages that never came.

const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const chat_chip = @import("chat_chip.zig");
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
    /// The element's own SVG markup, for an SVG element (its chip shows it).
    svg: []u8 = &.{},
    /// The chip sits among the words (else it shows above the bubble).
    in_text: bool = false,
};

const pop_cfg = motion.SpringConfig.of(0.42, 0.28);
const hover_cfg = motion.SpringConfig.of(0.2, 0);
pub const reveal_open_cfg = motion.SpringConfig.of(0.32, 0);
pub const reveal_close_cfg = motion.SpringConfig.of(0.26, 0);
const worked_in_cfg = motion.SpringConfig.of(0.38, 0);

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
    /// The message began a turn of its own. One sent while the agent was
    /// working joins that turn instead (false).
    starts_turn: bool = true,
    /// Sent while the agent was working and not yet handed to it.
    waiting: bool = false,
    /// Seconds the reply took, shown above it once it is done (-1: none).
    worked_s: i64 = -1,
    /// The reply is still being written.
    live: bool = false,
    /// The user stopped the reply with the stop button.
    stopped: bool = false,
    /// The older steps of a long turn fold into one "N pasos anteriores"
    /// row: whether the user opened it, and how far it is open (0..1).
    older_expanded: bool = false,
    older: motion.Spring = motion.Spring.init(0, fold_cfg),
    pop: motion.Spring = motion.Spring.init(0, pop_cfg),
    hover: motion.Spring = motion.Spring.init(0, hover_cfg),
    /// How far the row under a user's bubble (time, copy, undo) is open,
    /// 0..1: it takes room only while it shows, so the reply below glides
    /// up when it hides and down when it opens.
    reveal: motion.Spring = motion.Spring.init(0, reveal_open_cfg),
    /// How far the agent's "Trabajó durante" line has come in on top of its
    /// turn, 0..1 (it rises in when the turn ends).
    worked_in: motion.Spring = motion.Spring.init(0, worked_in_cfg),
    /// The agent's work before its answer (notes, actions, plan).
    steps: std.ArrayListUnmanaged(Step) = .{},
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
        for (self.refs[0..self.ref_count]) |*r| {
            a.free(r.label);
            a.free(r.svg);
        }
        if (self.payload) |p| a.free(p);
        self.deinitSteps(a);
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
        if (self.agent or self.ref_count == 0) {
            self.text_w = wrap(a, ts, self.text.items, &self.words, &self.lines, max_w, size);
            return;
        }
        // A chip is a word of its own, as wide as the chip.
        splitWords(a, ts, self.text.items, &self.words, size);
        for (self.words.items) |*wd| {
            const k = chat_chip.atomOf(wd.s) orelse continue;
            wd.w = if (k < self.ref_count) chat_chip.width(ts, self.refs[k].label, size) else 0;
        }
        self.text_w = breakWords(ts, &self.words, &self.lines, max_w, size);
    }

    pub fn deinitSteps(self: *Message, a: std.mem.Allocator) void {
        for (self.steps.items) |*st| st.deinit(a);
        self.steps.deinit(a);
        self.steps = .{};
    }

    /// Adds a step of the agent's work (a note, an action, a plan).
    pub fn addStep(self: *Message, a: std.mem.Allocator, kind: StepKind) ?*Step {
        if (self.steps.items.len >= max_steps) return null;
        var st = Step{ .kind = kind };
        st.pop.to(1);
        self.steps.append(a, st) catch return null;
        return &self.steps.items[self.steps.items.len - 1];
    }
};

/// Breaks `text` into `lines` `max_w` logical px wide and returns the width
/// of the widest line.
pub fn wrap(a: std.mem.Allocator, ts: *ui.Typesetter, text: []const u8, words: *std.ArrayListUnmanaged(ui.TextWord), lines: *std.ArrayListUnmanaged(ui.TextSpan), max_w: f32, size: f32) f32 {
    return wrapWeight(a, ts, text, words, lines, max_w, size, 400);
}

/// `wrap` measured in another weight of the font (700 for bold text).
pub fn wrapWeight(a: std.mem.Allocator, ts: *ui.Typesetter, text: []const u8, list: *std.ArrayListUnmanaged(ui.TextWord), lines: *std.ArrayListUnmanaged(ui.TextSpan), max_w: f32, size: f32, weight: u16) f32 {
    const prev = ts.useWeight(weight);
    defer ts.restoreFace(prev);
    splitWords(a, ts, text, list, size);
    return breakWords(ts, list, lines, max_w, size);
}

/// Splits `text` into words measured at `size` (a paragraph's first word
/// marks the break).
fn splitWords(a: std.mem.Allocator, ts: *ui.Typesetter, text: []const u8, list: *std.ArrayListUnmanaged(ui.TextWord), size: f32) void {
    list.clearRetainingCapacity();
    var para: usize = 0;
    var start: usize = 0;
    var i: usize = 0;
    while (i <= text.len) : (i += 1) {
        if (i < text.len and text[i] != '\n') continue;
        var fields = std.mem.tokenizeAny(u8, text[start..i], " \t\r");
        var first = true;
        while (fields.next()) |f| {
            list.append(a, .{ .s = f, .w = ts.width(f, size), .para = para > 0 and first }) catch {};
            first = false;
        }
        if (first and para > 0) list.append(a, .{ .s = "", .w = 0, .para = true }) catch {};
        para += 1;
        start = i + 1;
    }
}

fn breakWords(ts: *ui.Typesetter, list: *std.ArrayListUnmanaged(ui.TextWord), lines: *std.ArrayListUnmanaged(ui.TextSpan), max_w: f32, size: f32) f32 {
    ts.wrapInto(lines, list.items, ts.width(" ", size), max_w + 1, size);
    var widest: f32 = 0;
    for (lines.items) |l| widest = @max(widest, l.w);
    return @min(widest, max_w);
}

/// A piece of text with its own line layout (a note, an action's label, a
/// plan item).
pub const Para = struct {
    text: std.ArrayListUnmanaged(u8) = .{},
    words: std.ArrayListUnmanaged(ui.TextWord) = .{},
    lines: std.ArrayListUnmanaged(ui.TextSpan) = .{},
    rev: u32 = 1,
    laid_rev: u32 = 0,
    laid_w: f32 = -1,
    laid_size: f32 = 0,
    text_w: f32 = 0,

    pub fn deinit(self: *Para, a: std.mem.Allocator) void {
        self.text.deinit(a);
        self.words.deinit(a);
        self.lines.deinit(a);
    }

    pub fn str(self: *const Para) []const u8 {
        return self.text.items;
    }

    pub fn set(self: *Para, a: std.mem.Allocator, s: []const u8) void {
        if (std.mem.eql(u8, self.text.items, s)) return;
        self.text.clearRetainingCapacity();
        self.text.appendSlice(a, s) catch {};
        self.rev +%= 1;
    }

    pub fn layout(self: *Para, a: std.mem.Allocator, ts: *ui.Typesetter, max_w: f32, size: f32) void {
        self.layoutWeight(a, ts, max_w, size, 400);
    }

    /// Lines measured in `weight` (always the same weight for one Para).
    pub fn layoutWeight(self: *Para, a: std.mem.Allocator, ts: *ui.Typesetter, max_w: f32, size: f32, weight: u16) void {
        if (self.laid_rev == self.rev and self.laid_w == max_w and self.laid_size == size) return;
        self.laid_rev = self.rev;
        self.laid_w = max_w;
        self.laid_size = size;
        self.text_w = wrapWeight(a, ts, self.text.items, &self.words, &self.lines, max_w, size, weight);
    }

    pub fn lineCount(self: *const Para) usize {
        return @max(self.lines.items.len, 1);
    }
};

/// What an agent did while it worked, shown in order above its answer. Any
/// agent fills these the same way (Codex today).
pub const StepKind = enum(u8) {
    /// A message it wrote before or between its actions ("Voy a...").
    note,
    /// Something it did in the app (added a text, read the deck...).
    action,
    /// Its plan: a list of items with their progress.
    plan,
};

pub const StepState = enum(u8) { running, ok, failed };

pub const ActionIcon = enum(u8) { read, slide, text, shape, vector, photo, edit, delete, background, order, move, duplicate, ask, other };

pub const PlanStatus = enum(u8) { pending, in_progress, completed };

pub const PlanItem = struct {
    status: PlanStatus = .pending,
    para: Para = .{},
};

pub const max_steps = 160;
pub const max_plan_items = 12;

const step_pop_cfg = motion.SpringConfig.of(0.36, 0.1);
/// A folded group of actions opens and closes on this spring.
pub const fold_cfg = motion.SpringConfig.of(0.34, 0);

pub const Step = struct {
    kind: StepKind,
    state: StepState = .ok,
    icon: ActionIcon = .other,
    para: Para = .{},
    items: std.ArrayListUnmanaged(PlanItem) = .{},
    pop: motion.Spring = motion.Spring.init(0, step_pop_cfg),
    /// On the step that heads a group of actions (its note, or its first
    /// action): whether the user opened the group, and how far it is open.
    expanded: bool = false,
    open: motion.Spring = motion.Spring.init(0, fold_cfg),
    /// On a note written once the turn had its plan: the plan item it was
    /// written under (the one at work then), where the chat shows it.
    plan_at: ?u8 = null,

    pub fn deinit(self: *Step, a: std.mem.Allocator) void {
        self.para.deinit(a);
        for (self.items.items) |*it| it.para.deinit(a);
        self.items.deinit(a);
    }

    /// Replaces the plan's items (texts are copied).
    pub fn setPlan(self: *Step, a: std.mem.Allocator, entries: []const PlanEntry) void {
        const n = @min(entries.len, max_plan_items);
        while (self.items.items.len > n) {
            var it = self.items.pop().?;
            it.para.deinit(a);
        }
        while (self.items.items.len < n) self.items.append(a, .{}) catch return;
        for (entries[0..n], self.items.items) |e, *it| {
            it.status = e.status;
            it.para.set(a, e.text);
        }
    }
};

pub const PlanEntry = struct { status: PlanStatus, text: []const u8 };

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

    /// Adds a message just before the last one (the agent's turn being
    /// written stays last). Returns its index, or null when memory ran out.
    pub fn insertBeforeLast(self: *Log, agent: bool, text: []const u8, now_ns: i64) ?usize {
        const end = self.push(agent, text, now_ns) orelse return null;
        if (end == 0) return end;
        std.mem.swap(Message, &self.items.items[end - 1], &self.items.items[end]);
        return end - 1;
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

/// "hace 5 s", "hace 14 m", "hace 2 h", "hace 3 d" for `elapsed_s`.
pub fn ago(buf: []u8, elapsed_s: i64) []const u8 {
    const s = @max(elapsed_s, 1);
    const n, const unit = if (s < 60)
        .{ s, "s" }
    else if (s < 3600)
        .{ @divFloor(s, 60), "m" }
    else if (s < 86400)
        .{ @divFloor(s, 3600), "h" }
    else
        .{ @divFloor(s, 86400), "d" };
    return std.fmt.bufPrint(buf, "hace {d} {s}", .{ n, unit }) catch "hace un rato";
}

/// "Trabajó durante 12 s" / "Trabajó durante 2 m 5 s" / "Trabajó durante 1 h 3 m".
pub fn worked(buf: []u8, seconds: i64) []const u8 {
    const s = @max(seconds, 0);
    if (s < 60) return std.fmt.bufPrint(buf, "Trabajó durante {d} s", .{s}) catch "";
    if (s < 3600) {
        const rest = @mod(s, 60);
        if (rest == 0) return std.fmt.bufPrint(buf, "Trabajó durante {d} m", .{@divFloor(s, 60)}) catch "";
        return std.fmt.bufPrint(buf, "Trabajó durante {d} m {d} s", .{ @divFloor(s, 60), rest }) catch "";
    }
    const min = @mod(@divFloor(s, 60), 60);
    if (min == 0) return std.fmt.bufPrint(buf, "Trabajó durante {d} h", .{@divFloor(s, 3600)}) catch "";
    return std.fmt.bufPrint(buf, "Trabajó durante {d} h {d} m", .{ @divFloor(s, 3600), min }) catch "";
}

const testing = std.testing;

test "relative times are short: s, m, h and d" {
    var buf: [48]u8 = undefined;
    try testing.expectEqualStrings("hace 1 s", ago(&buf, 0));
    try testing.expectEqualStrings("hace 5 s", ago(&buf, 5));
    try testing.expectEqualStrings("hace 1 m", ago(&buf, 61));
    try testing.expectEqualStrings("hace 14 m", ago(&buf, 14 * 60 + 30));
    try testing.expectEqualStrings("hace 1 h", ago(&buf, 3600));
    try testing.expectEqualStrings("hace 3 h", ago(&buf, 3 * 3600 + 10));
    try testing.expectEqualStrings("hace 2 d", ago(&buf, 2 * 86400));
}

test "the work time keeps the two biggest units" {
    var buf: [48]u8 = undefined;
    try testing.expectEqualStrings("Trabajó durante 12 s", worked(&buf, 12));
    try testing.expectEqualStrings("Trabajó durante 2 m", worked(&buf, 120));
    try testing.expectEqualStrings("Trabajó durante 2 m 5 s", worked(&buf, 125));
    try testing.expectEqualStrings("Trabajó durante 1 h", worked(&buf, 3600));
    try testing.expectEqualStrings("Trabajó durante 1 h 3 m", worked(&buf, 3600 + 190));
}

test "a plan step keeps its items in order and shrinks when the plan does" {
    const a = testing.allocator;
    var m = Message{ .agent = true };
    defer m.deinit(a);
    const st = m.addStep(a, .plan).?;
    st.setPlan(a, &.{ .{ .status = .completed, .text = "Leer" }, .{ .status = .in_progress, .text = "Editar" }, .{ .status = .pending, .text = "Revisar" } });
    try testing.expectEqual(@as(usize, 3), st.items.items.len);
    try testing.expectEqualStrings("Editar", st.items.items[1].para.str());
    st.setPlan(a, &.{.{ .status = .completed, .text = "Todo" }});
    try testing.expectEqual(@as(usize, 1), st.items.items.len);
    try testing.expectEqual(PlanStatus.completed, st.items.items[0].status);
    const note = m.addStep(a, .note).?;
    note.para.set(a, "Voy a cambiar el título.");
    try testing.expectEqual(@as(usize, 2), m.steps.items.len);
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

test "a message sent while the agent works goes above its turn" {
    var log = Log.init(testing.allocator);
    defer log.deinit();
    _ = log.push(false, "haz 5 diapositivas", 0);
    _ = log.push(true, "", 0);
    const i = log.insertBeforeLast(false, "cambia esta imagen", 0).?;
    try testing.expectEqual(@as(usize, 1), i);
    try testing.expectEqualStrings("cambia esta imagen", log.at(1).str());
    try testing.expect(log.last().?.agent);
}
