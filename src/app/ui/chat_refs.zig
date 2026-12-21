//! "Asistente" on a slide element's bar puts the element in the message box
//! as a chip, right where the caret is, among the words ("hazlo como [Título]
//! pero con la [Imagen 1]"). The chip is one character of the text (see
//! chat_chip.zig): arrows step over it, Backspace takes it out. On send, the
//! message carries every chipped element with all its properties and asks
//! the assistant to change only those; the words say which element is
//! which, as "[element N]" where the chip was.

const std = @import("std");
const build_options = @import("build_options");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const chat_log = @import("chat_log.zig");
const chat_chip = @import("chat_chip.zig");
const chat_icons = @import("chat_icons.zig");
const deck_read = @import("codex_deck_read.zig");
const ui_file = @import("../ui.zig");
const ui = motor.ui;
const gpu = motor.renderer;
const model = motor.deck.model;
const ask = @import("../ask.zig");
const deck_tools = @import("codex_deck_tools.zig");
const AppState = app_state.AppState;

pub const max_refs = chat_log.max_refs;
const label_max = 22;

/// Darker than the sea-blue message box, so the elements stand out in it
/// (developer, 2026-12-20).
const chip_colors: chat_chip.Colors = .{
    .fill = 0xFF072238,
    .border = 0xFF24598A,
    .text = 0xFF000000 | ui_file.chat_attach_icon,
};

pub const Slot = struct {
    active: bool = false,
    label: []u8 = &.{},
    svg: []u8 = &.{},
    kind: chat_log.RefKind = .text,
    slide: u32 = 0,
    id: u32 = 0,

    fn release(s: *Slot, a: std.mem.Allocator) void {
        a.free(s.label);
        a.free(s.svg);
        s.* = .{};
    }
};

pub const Refs = struct {
    a: std.mem.Allocator = undefined,
    slots: [max_refs]Slot = [_]Slot{.{}} ** max_refs,
    icons: chat_icons.Cache = .{},

    pub fn init(self: *Refs, a: std.mem.Allocator) void {
        self.a = a;
        self.icons = chat_icons.Cache.init(a);
    }

    pub fn deinit(self: *Refs) void {
        for (&self.slots) |*s| s.release(self.a);
        self.icons.deinit();
    }

    pub fn count(self: *Refs) usize {
        var n: usize = 0;
        for (&self.slots) |*s| {
            if (s.active) n += 1;
        }
        return n;
    }
};

/// Lets the message box draw the chips in its text.
pub fn attach(state: *AppState, input: *ui.Element) void {
    _ = input.atoms(.{ .ctx = &state.chat_refs, .width = atomWidth, .paint = atomPaint });
}

fn slotOf(ctx: ?*anyopaque, index: u8) ?*Slot {
    const refs: *Refs = @ptrCast(@alignCast(ctx.?));
    if (index >= max_refs) return null;
    const s = &refs.slots[index];
    return if (s.active) s else null;
}

fn atomWidth(ctx: ?*anyopaque, ts: *ui.Typesetter, index: u8, font_sz: f32) f32 {
    const s = slotOf(ctx, index) orelse return 0;
    return chat_chip.width(ts, s.label, font_sz) + 2;
}

fn atomPaint(ctx: ?*anyopaque, rr: *gpu.Renderer, ts: *ui.Typesetter, index: u8, x: f32, y: f32, w: f32, h: f32, font_sz: f32, k: f32, clip: [4]f32) void {
    const refs: *Refs = @ptrCast(@alignCast(ctx.?));
    const s = slotOf(ctx, index) orelse return;
    chat_chip.paint(rr, ts, &refs.icons, .{ .kind = s.kind, .label = s.label, .svg = s.svg }, x, y, w, h, font_sz, k, clip, chip_colors, 1);
}

pub fn remove(state: *AppState, index: usize) void {
    state.chat_refs.slots[index].release(state.a);
}

pub fn clear(state: *AppState) void {
    for (0..max_refs) |i| remove(state, i);
}

/// The message box changed: a chip whose character is gone (Backspace, a
/// cut) leaves the message.
pub fn onInputChange(state: *AppState, value: []const u8) void {
    var seen = [_]bool{false} ** max_refs;
    var it = Atoms.init(value);
    while (it.next()) |t| {
        if (t.atom) |i| {
            if (i < max_refs) seen[i] = true;
        }
    }
    for (&state.chat_refs.slots, 0..) |*s, i| {
        if (s.active and !seen[i]) s.release(state.a);
    }
}

/// An element deleted from its slide leaves the message box too: its chip
/// goes (with the space after it) and the caret keeps its place. Cheap
/// enough to run every frame (a few lookups while chips wait).
pub fn prune(state: *AppState) void {
    const refs = &state.chat_refs;
    var gone = [_]bool{false} ** max_refs;
    var any = false;
    for (&refs.slots, 0..) |*s, i| {
        if (!s.active or exists(state, s)) continue;
        gone[i] = true;
        any = true;
    }
    if (!any) return;
    defer for (&refs.slots, 0..) |*s, i| {
        if (gone[i]) s.release(state.a);
    };
    const input = state.sidebar_input orelse return;
    const value = input.getValue();
    const caret = @min(input.caretOffset() orelse value.len, value.len);
    const kept = withoutChips(state.a, value, &gone, caret) orelse return;
    defer state.a.free(kept.text);
    _ = input.value(kept.text);
    if (input.input_state) |is| {
        is.caret = kept.caret;
        is.anchor = kept.caret;
    }
}

const Kept = struct { text: []u8, caret: usize };

/// `value` without the chips marked in `gone` (each with the space after
/// it), and where `caret` lands in it.
fn withoutChips(a: std.mem.Allocator, value: []const u8, gone: *const [max_refs]bool, caret: usize) ?Kept {
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    var removed: usize = 0;
    var it = Atoms.init(value);
    while (it.next()) |t| {
        const at = it.i - t.text.len;
        const slot = t.atom orelse {
            out.appendSlice(a, t.text) catch return null;
            continue;
        };
        if (slot >= max_refs or !gone[slot]) {
            out.appendSlice(a, t.text) catch return null;
            continue;
        }
        var span = t.text.len;
        if (it.i < value.len and value[it.i] == ' ') {
            it.i += 1;
            span += 1;
        }
        if (caret >= at + span) removed += span else if (caret > at) removed += caret - at;
    }
    const text = out.toOwnedSlice(a) catch return null;
    return .{ .text = text, .caret = @min(caret - removed, text.len) };
}

fn exists(state: *AppState, s: *const Slot) bool {
    const slides = state.slides.doc.slides.items;
    if (s.slide >= slides.len) return false;
    return slides[s.slide].find(s.id) != null;
}

/// Walks a text as runs of plain text and single chip characters.
const Atoms = struct {
    s: []const u8,
    i: usize = 0,

    const Tok = struct { text: []const u8, atom: ?u8 };

    fn init(s: []const u8) Atoms {
        return .{ .s = s };
    }

    fn next(self: *Atoms) ?Tok {
        if (self.i >= self.s.len) return null;
        const start = self.i;
        while (self.i < self.s.len) {
            const len = @min(std.unicode.utf8ByteSequenceLength(self.s[self.i]) catch 1, self.s.len - self.i);
            const piece = self.s[self.i .. self.i + len];
            if (chat_chip.atomOf(piece)) |a| {
                if (self.i > start) return .{ .text = self.s[start..self.i], .atom = null };
                self.i += len;
                return .{ .text = piece, .atom = a };
            }
            self.i += len;
        }
        return .{ .text = self.s[start..self.i], .atom = null };
    }
};

pub fn kindOf(e: *const model.Element) chat_log.RefKind {
    return switch (e.kind()) {
        .text => .text,
        .shape => .shape,
        .image => .image,
        .svg => .svg,
        .table => .table,
    };
}

fn kindName(kind: chat_log.RefKind) []const u8 {
    return switch (kind) {
        .text => "Texto",
        .image => "Imagen",
        .shape => "Forma",
        .svg => "Ícono",
        .table => "Tabla",
    };
}

/// What the chip says: the element's own text (first line, cut), or its kind
/// and its number among the slide's elements of that kind ("Imagen 2").
pub fn labelFor(buf: []u8, slide: *const model.Slide, e: *const model.Element) []const u8 {
    if (e.body == .text) {
        const raw = e.body.text.str();
        const first = std.mem.trim(u8, raw[0 .. std.mem.indexOfScalar(u8, raw, '\n') orelse raw.len], " \t\r");
        if (first.len > 0) return cut(buf, first, label_max);
    }
    const kind = kindOf(e);
    var n: usize = 0;
    for (slide.elements.items) |*other| {
        if (kindOf(other) == kind) n += 1;
        if (other.id == e.id) break;
    }
    return std.fmt.bufPrint(buf, "{s} {d}", .{ kindName(kind), n }) catch kindName(kind);
}

fn cut(buf: []u8, s: []const u8, max_chars: usize) []const u8 {
    var chars: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        if (chars == max_chars) break;
        i += std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        chars += 1;
    }
    i = @min(i, s.len);
    if (i == s.len) return s;
    const ellipsis = "…";
    if (i + ellipsis.len > buf.len) return s[0..@min(i, buf.len)];
    @memcpy(buf[0..i], s[0..i]);
    @memcpy(buf[i .. i + ellipsis.len], ellipsis);
    return buf[0 .. i + ellipsis.len];
}

/// Takes a free slot for an element (null when it is already there or
/// every slot is taken).
fn take(state: *AppState, slide: u32, e: *const model.Element, label: []const u8) ?usize {
    const refs = &state.chat_refs;
    for (&refs.slots) |*s| {
        if (s.active and s.slide == slide and s.id == e.id) return null;
    }
    const i = for (&refs.slots, 0..) |*s, i| {
        if (!s.active) break i;
    } else return null;
    const s = &refs.slots[i];
    const owned = state.a.dupe(u8, label) catch return null;
    const markup: []const u8 = if (e.body == .svg) e.body.svg.source.items else "";
    const svg_copy = state.a.dupe(u8, markup) catch {
        state.a.free(owned);
        return null;
    };
    s.* = .{ .active = true, .label = owned, .svg = svg_copy, .kind = kindOf(e), .slide = slide, .id = e.id };
    return i;
}

/// Puts one element in the message box (once), at the caret, with a space
/// on each side so the words around it stay apart.
pub fn add(state: *AppState, slide: u32, e: *const model.Element, label: []const u8) void {
    const i = take(state, slide, e, label) orelse return;
    const input = state.sidebar_input orelse return;
    var buf: [16]u8 = undefined;
    var n: usize = 0;
    const value = input.getValue();
    const caret = @min(input.caretOffset() orelse value.len, value.len);
    if (caret > 0 and value[caret - 1] != ' ' and value[caret - 1] != '\n') {
        buf[n] = ' ';
        n += 1;
    }
    var ab: [4]u8 = undefined;
    const at = chat_chip.atom(&ab, i);
    @memcpy(buf[n .. n + at.len], at);
    n += at.len;
    if (caret >= value.len or value[caret] != ' ') {
        buf[n] = ' ';
        n += 1;
    }
    input.insertText(buf[0..n]);
}

/// The "Asistente" button on a selected element's bar: every selected
/// element goes to the message box and the chat opens on it.
pub fn onAssistant(ctx: ?*anyopaque) void {
    const state: *AppState = @ptrCast(@alignCast(ctx.?));
    const s = &state.slides;
    if (s.slide()) |sl| {
        for (s.selected()) |id| {
            const e = sl.find(id) orelse continue;
            var buf: [96]u8 = undefined;
            add(state, @intCast(s.current), e, labelFor(&buf, sl, e));
        }
    }
    state.top_bar.showChat(true);
    if (state.sidebar_input) |input| ui.requestFocus(input);
}

/// Everything the assistant reads besides the user's own words is English
/// and sits in its own tagged block, so it never mixes with what the user
/// wrote (in their language).
pub const open_tag = ask.selected_open_tag;
pub const close_tag = "</selected_elements>";
pub const instruction =
    \\The user selected these elements of the presentation for you to edit. Change only these elements (find each one by its "id" on the given slide) and leave the rest of the presentation as it is, unless the user asks for something else. Where the user's message says [element N], the user means the element with "ref": N below, at that place in their words.
;

/// The message box's text made ready to send: the chips in the order the
/// text names them.
pub const Composed = struct {
    /// For the bubble: chip k of the message is atom k.
    bubble: []u8 = &.{},
    /// For the assistant: chip k is "[element k+1]".
    ai: []u8 = &.{},
    /// For people (the console, an answer to a question): "[label]".
    readable: []u8 = &.{},
    /// Slot of the message's chip k.
    order: [max_refs]u8 = undefined,
    /// The chip appears in the text (else it only went with the message).
    in_text: [max_refs]bool = [_]bool{false} ** max_refs,
    n: usize = 0,

    pub fn deinit(self: *Composed, a: std.mem.Allocator) void {
        a.free(self.bubble);
        a.free(self.ai);
        a.free(self.readable);
        self.* = .{};
    }
};

const Out = struct {
    list: std.ArrayListUnmanaged(u8) = .{},
    space_after: bool = false,

    fn plain(o: *Out, a: std.mem.Allocator, t: []const u8) !void {
        if (t.len == 0) return;
        if (o.space_after and t[0] != ' ' and t[0] != '\n') try o.list.append(a, ' ');
        o.space_after = false;
        try o.list.appendSlice(a, t);
    }

    fn chip(o: *Out, a: std.mem.Allocator, t: []const u8) !void {
        const items = o.list.items;
        if (items.len > 0 and items[items.len - 1] != ' ' and items[items.len - 1] != '\n') try o.list.append(a, ' ');
        try o.list.appendSlice(a, t);
        o.space_after = true;
    }

    fn done(o: *Out, a: std.mem.Allocator) ![]u8 {
        const trimmed = std.mem.trim(u8, o.list.items, " \t\r\n");
        const out = try a.dupe(u8, trimmed);
        o.list.deinit(a);
        return out;
    }
};

/// Splits what the user wrote into the three texts and the chips' order.
/// Chips of slots no longer there are dropped; chipped elements whose
/// character the text lost still go with the message, after the others.
pub fn compose(state: *AppState, text: []const u8) !Composed {
    const a = state.a;
    var c = Composed{};
    errdefer c.deinit(a);
    var bubble = Out{};
    var ai = Out{};
    var readable = Out{};
    errdefer {
        bubble.list.deinit(a);
        ai.list.deinit(a);
        readable.list.deinit(a);
    }
    var it = Atoms.init(text);
    while (it.next()) |t| {
        const slot = t.atom orelse {
            try bubble.plain(a, t.text);
            try ai.plain(a, t.text);
            try readable.plain(a, t.text);
            continue;
        };
        if (slot >= max_refs or !state.chat_refs.slots[slot].active) continue;
        const k = for (c.order[0..c.n], 0..) |o, k| {
            if (o == slot) break k;
        } else blk: {
            c.order[c.n] = slot;
            c.in_text[c.n] = true;
            c.n += 1;
            break :blk c.n - 1;
        };
        var ab: [4]u8 = undefined;
        try bubble.chip(a, chat_chip.atom(&ab, k));
        var nb: [32]u8 = undefined;
        try ai.chip(a, std.fmt.bufPrint(&nb, "[element {d}]", .{k + 1}) catch "[element]");
        const label = state.chat_refs.slots[slot].label;
        try readable.chip(a, "[");
        readable.space_after = false;
        try readable.list.appendSlice(a, label);
        try readable.list.append(a, ']');
        readable.space_after = true;
    }
    for (&state.chat_refs.slots, 0..) |*sl, i| {
        if (!sl.active) continue;
        if (std.mem.indexOfScalar(u8, c.order[0..c.n], @intCast(i)) != null) continue;
        c.order[c.n] = @intCast(i);
        c.n += 1;
    }
    c.bubble = try bubble.done(a);
    c.ai = try ai.done(a);
    c.readable = try readable.done(a);
    return c;
}

/// The text with no chips at all (the first screen, where none can be).
pub fn plain(state: *AppState, text: []const u8) !Composed {
    var c = Composed{};
    c.bubble = try state.a.dupe(u8, text);
    errdefer state.a.free(c.bubble);
    c.ai = try state.a.dupe(u8, text);
    errdefer state.a.free(c.ai);
    c.readable = try state.a.dupe(u8, text);
    return c;
}

/// The block that goes after the user's text: the instruction and every
/// chipped element as JSON with all its properties, in the message's order,
/// inside its own tags. Null when no chip.
pub fn payloadAlloc(state: *AppState, c: *const Composed) ?[]u8 {
    const a = state.a;
    var out = std.ArrayListUnmanaged(u8){};
    var n: usize = 0;
    for (c.order[0..c.n], 0..) |slot, k| {
        const s = &state.chat_refs.slots[slot];
        if (!s.active) continue;
        if (s.slide >= state.slides.doc.slides.items.len) continue;
        const sl = &state.slides.doc.slides.items[s.slide];
        const e = sl.find(s.id) orelse continue;
        if (n == 0) {
            out.appendSlice(a, open_tag ++ "\n" ++ instruction ++ "\n{\"selected_elements\":[") catch return null;
        } else out.append(a, ',') catch return null;
        out.writer(a).print("{{\"ref\":{d},\"slide\":{d},\"element\":", .{ k + 1, s.slide + 1 }) catch return null;
        deck_read.writeElement(&out, a, e) catch return null;
        out.append(a, '}') catch return null;
        n += 1;
    }
    if (n == 0) {
        out.deinit(a);
        return null;
    }
    out.appendSlice(a, "]}\n" ++ close_tag) catch {
        out.deinit(a);
        return null;
    };
    return out.toOwnedSlice(a) catch null;
}

/// Copies the chips into the message that was just sent, in its order.
pub fn moveToMessage(state: *AppState, m: *chat_log.Message, c: *const Composed) void {
    for (c.order[0..c.n], 0..) |slot, k| {
        const s = &state.chat_refs.slots[slot];
        m.addRef(state.a, s.kind, s.label);
        if (m.ref_count == 0) continue;
        const r = &m.refs[m.ref_count - 1];
        r.slide = s.slide;
        r.id = s.id;
        r.in_text = c.in_text[k];
        r.svg = state.a.dupe(u8, s.svg) catch &.{};
    }
}

/// Undo puts a message's chips back in the message box: returns the text
/// for the box, with each chip on a slot of its own (owned).
pub fn restore(state: *AppState, m: *const chat_log.Message) ?[]u8 {
    var map = [_]?usize{null} ** max_refs;
    for (m.refs[0..m.ref_count], 0..) |r, k| {
        if (r.slide >= state.slides.doc.slides.items.len) continue;
        const sl = &state.slides.doc.slides.items[r.slide];
        const e = sl.find(r.id) orelse continue;
        map[k] = take(state, r.slide, e, r.label);
    }
    const a = state.a;
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    var it = Atoms.init(m.str());
    while (it.next()) |t| {
        const k = t.atom orelse {
            out.appendSlice(a, t.text) catch return null;
            continue;
        };
        const slot = if (k < max_refs) map[k] else null;
        if (slot) |si| {
            var ab: [4]u8 = undefined;
            out.appendSlice(a, chat_chip.atom(&ab, si)) catch return null;
        }
    }
    for (m.refs[0..m.ref_count], 0..) |r, k| {
        if (r.in_text) continue;
        const si = map[k] orelse continue;
        var ab: [4]u8 = undefined;
        if (out.items.len > 0) out.append(a, ' ') catch return null;
        out.appendSlice(a, chat_chip.atom(&ab, si)) catch return null;
    }
    return out.toOwnedSlice(a) catch null;
}

/// A sent message's text with each chip as "[label]" (for the clipboard).
pub fn readableAlloc(a: std.mem.Allocator, m: *const chat_log.Message) ?[]u8 {
    return rewrite(a, m, .label);
}

/// A sent message's text as the assistant got it, each chip as
/// "[element N]" (to send it again).
pub fn aiTextAlloc(a: std.mem.Allocator, m: *const chat_log.Message) ?[]u8 {
    return rewrite(a, m, .ref);
}

fn rewrite(a: std.mem.Allocator, m: *const chat_log.Message, how: enum { label, ref }) ?[]u8 {
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    var it = Atoms.init(m.str());
    while (it.next()) |t| {
        const k = t.atom orelse {
            out.appendSlice(a, t.text) catch return null;
            continue;
        };
        if (k >= m.ref_count) continue;
        switch (how) {
            .label => out.writer(a).print("[{s}]", .{m.refs[k].label}) catch return null,
            .ref => out.writer(a).print("[element {d}]", .{@as(usize, k) + 1}) catch return null,
        }
    }
    return out.toOwnedSlice(a) catch null;
}

/// The elements handed over with the turn now running: the message that
/// started it and those the user sent while it ran. The turn may change only
/// these existing elements. Empty (no limit) when one of those messages
/// handed none, or when they hand over more than fit.
pub fn turnScope(state: *AppState, out: *[max_refs]deck_tools.Scoped) []const deck_tools.Scoped {
    var n: usize = 0;
    var i = state.chat_log.len();
    while (i > 0) {
        i -= 1;
        const m = state.chat_log.at(i);
        if (m.agent) continue;
        if (m.ref_count == 0 or n + m.ref_count > out.len) return out[0..0];
        for (m.refs[0..m.ref_count]) |r| {
            out[n] = .{ .slide = r.slide, .id = r.id };
            n += 1;
        }
        if (m.starts_turn) break;
    }
    return out[0..n];
}

/// Every file the user attached in this chat, newest first: the only files
/// the slide tools may read by path. The paths are borrowed from the log;
/// free only the returned slice.
pub fn attachedPaths(state: *AppState, a: std.mem.Allocator) ![]const []const u8 {
    var out: std.ArrayListUnmanaged([]const u8) = .{};
    errdefer out.deinit(a);
    var i = state.chat_log.len();
    while (i > 0) {
        i -= 1;
        const m = state.chat_log.at(i);
        if (m.agent) continue;
        for (m.files[0..m.file_count]) |f| {
            if (f.path.len > 0) try out.append(a, f.path);
        }
    }
    return out.toOwnedSlice(a);
}

pub fn logPayload(state: *AppState, prompt: []const u8) void {
    if (!build_options.devtools) return;
    state.console.write("[chat] prompt sent to the agent (user message + selected elements):\n");
    state.console.write(prompt);
    state.console.write("\n\n");
}

test "labels cut long text and count kinds" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Escribe aquí", cut(&buf, "Escribe aquí", 22));
    try std.testing.expectEqualStrings("abcdef…", cut(&buf, "abcdefghij", 6));
    try std.testing.expectEqualStrings("ñañañ…", cut(&buf, "ñañañañaña", 5));
}

test "chip characters split a text into runs" {
    var b0: [4]u8 = undefined;
    var b1: [4]u8 = undefined;
    const text = try std.mem.concat(std.testing.allocator, u8, &.{ "hola ", chat_chip.atom(&b0, 0), " y ", chat_chip.atom(&b1, 2) });
    defer std.testing.allocator.free(text);
    var it = Atoms.init(text);
    const t0 = it.next().?;
    try std.testing.expectEqualStrings("hola ", t0.text);
    try std.testing.expectEqual(@as(?u8, null), t0.atom);
    try std.testing.expectEqual(@as(?u8, 0), it.next().?.atom);
    try std.testing.expectEqualStrings(" y ", it.next().?.text);
    try std.testing.expectEqual(@as(?u8, 2), it.next().?.atom);
    try std.testing.expect(it.next() == null);
}

test "chips keep a space from the words around them" {
    const a = std.testing.allocator;
    var o = Out{};
    try o.plain(a, "Hola,");
    try o.chip(a, "[A]");
    try o.plain(a, "lo edites");
    const s = try o.done(a);
    defer a.free(s);
    try std.testing.expectEqualStrings("Hola, [A] lo edites", s);
}

test "a deleted element's chip leaves the text and the caret keeps its place" {
    const a = std.testing.allocator;
    var b0: [4]u8 = undefined;
    var b1: [4]u8 = undefined;
    const c0 = chat_chip.atom(&b0, 0);
    const c1 = chat_chip.atom(&b1, 1);
    const value = try std.mem.concat(a, u8, &.{ "hola ", c0, " y ", c1, " fin" });
    defer a.free(value);
    var gone = [_]bool{false} ** max_refs;
    gone[0] = true;
    const kept = withoutChips(a, value, &gone, value.len).?;
    defer a.free(kept.text);
    const want = try std.mem.concat(a, u8, &.{ "hola y ", c1, " fin" });
    defer a.free(want);
    try std.testing.expectEqualStrings(want, kept.text);
    try std.testing.expectEqual(want.len, kept.caret);
    const mid = withoutChips(a, value, &gone, 2).?;
    defer a.free(mid.text);
    try std.testing.expectEqual(@as(usize, 2), mid.caret);
}
