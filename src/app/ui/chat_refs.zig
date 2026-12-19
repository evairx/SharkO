//! "Asistente" on a slide element's bar puts the element in the message box
//! as a chip (its icon and its text or kind). On send, the message carries
//! every chipped element with all its properties and asks the assistant to
//! change only those, so it never has to guess which element was meant.

const std = @import("std");
const build_options = @import("build_options");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const chat_log = @import("chat_log.zig");
const chat_icons = @import("chat_icons.zig");
const deck_read = @import("codex_deck_read.zig");
const fx = @import("fx.zig");
const motion = @import("../motion.zig");
const ui_file = @import("../ui.zig");
const ui = motor.ui;
const model = motor.deck.model;
const ask = @import("../ask.zig");
const deck_tools = @import("codex_deck_tools.zig");
const AppState = app_state.AppState;

pub const max_refs = chat_log.max_refs;
const label_max = 22;

pub const Slot = struct {
    visible: ui.Store(bool),
    label: ui.Store([]const u8),
    owned: ?[]u8 = null,
    icon: *ui.Element = undefined,
    kind: chat_log.RefKind = .text,
    slide: u32 = 0,
    id: u32 = 0,
    ctx: Ctx = undefined,
};

const Ctx = struct { state: *AppState, index: usize };

pub const Refs = struct {
    a: std.mem.Allocator = undefined,
    slots: [max_refs]Slot = undefined,
    any: ui.Store(bool) = undefined,

    pub fn init(self: *Refs, a: std.mem.Allocator) void {
        self.a = a;
        self.any = ui.stores(bool, a, false);
        for (&self.slots) |*s| s.* = .{ .visible = ui.stores(bool, a, false), .label = ui.stores([]const u8, a, "") };
    }

    pub fn deinit(self: *Refs) void {
        for (&self.slots) |*s| {
            s.visible.deinit();
            s.label.deinit();
            if (s.owned) |o| self.a.free(o);
        }
        self.any.deinit();
    }

    pub fn count(self: *Refs) usize {
        var n: usize = 0;
        for (&self.slots) |*s| {
            if (s.visible.get()) n += 1;
        }
        return n;
    }
};

/// The chips inside the message box (one per slot).
pub fn buildChips(a: std.mem.Allocator, state: *AppState) ![max_refs]*ui.Element {
    var out: [max_refs]*ui.Element = undefined;
    for (&state.chat_refs.slots, 0..) |*s, i| {
        s.ctx = .{ .state = state, .index = i };
        const icon = try ui.svg(a, chat_icons.text_size_svg);
        _ = icon.w(ui.px(16)).h(ui.px(16)).flexShrink(0);
        s.icon = icon;
        const holder = try ui.div(a);
        _ = holder.w(ui.px(24)).h(ui.px(24)).flexShrink(0).flex().itemsCenter().justifyCenter().rounded(7)
            .bgColor(ui.rgba(0xFF1B5684)).children(&.{icon});
        const label = try ui.textStore([]const u8, a, &s.label, "", "");
        _ = label.fontSize(12.5).colorHex(ui_file.chat_attach_icon);
        const x_label = try ui.textNode(a, "×");
        _ = x_label.fontSize(13).colorHex(0xFFFFFF);
        const remove_btn = try ui.button(a, "");
        _ = remove_btn.w(ui.px(18)).h(ui.px(18)).flexShrink(0).rounded(999).bgColor(ui.rgba(0x00000000))
            .children(&.{x_label})
            .on_click_fn(onRemove, &s.ctx);
        _ = try fx.hover(a, remove_btn, .{ .bg = 0x00000000, .hover_bg = ui_file.chat_attach_hover_bg, .hover_scale = 1.12, .press_scale = 0.82 });
        const chip = try ui.div(a);
        _ = chip.h(ui.px(32)).p4(0, 6, 0, 4).gap(7).flex().itemsCenter().rounded(10).maxW(ui.px(220))
            .bgColor(ui.rgba(ui_file.chat_attach_bg)).border(1, ui_file.chat_attach_border).colorHex(ui_file.chat_attach_icon)
            .children(&.{ holder, label, remove_btn });
        _ = try fx.presence(a, chip, &s.visible, .flex, .{ .from_scale = 0.8, .enter = motion.springs.bouncy, .exit = motion.SpringConfig.of(0.18, 0) });
        out[i] = chip;
    }
    return out;
}

fn onRemove(ctx: ?*anyopaque) void {
    const c: *Ctx = @ptrCast(@alignCast(ctx.?));
    remove(c.state, c.index);
}

pub fn remove(state: *AppState, index: usize) void {
    const s = &state.chat_refs.slots[index];
    s.visible.set(false);
    s.label.set("");
    if (s.owned) |o| state.a.free(o);
    s.owned = null;
    syncAny(state);
}

pub fn clear(state: *AppState) void {
    for (0..max_refs) |i| remove(state, i);
}

fn syncAny(state: *AppState) void {
    var any = false;
    for (&state.chat_refs.slots) |*s| any = any or s.visible.get();
    state.chat_refs.any.set(any);
    state.syncComposerChips();
}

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

/// Puts one element in the message box (once).
pub fn add(state: *AppState, slide: u32, e: *const model.Element, label: []const u8) void {
    const refs = &state.chat_refs;
    for (&refs.slots) |*s| {
        if (s.visible.get() and s.slide == slide and s.id == e.id) return;
    }
    const s = for (&refs.slots) |*s| {
        if (!s.visible.get()) break s;
    } else return;
    const owned = state.a.dupe(u8, label) catch return;
    s.label.set("");
    if (s.owned) |o| state.a.free(o);
    s.owned = owned;
    s.label.set(owned);
    s.kind = kindOf(e);
    s.slide = slide;
    s.id = e.id;
    s.icon.setImageSource(chat_icons.refSource(s.kind)) catch {};
    s.visible.set(true);
    syncAny(state);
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
}

/// Everything the assistant reads besides the user's own words is English
/// and sits in its own tagged block, so it never mixes with what the user
/// wrote (in their language).
pub const open_tag = ask.selected_open_tag;
pub const close_tag = "</selected_elements>";
pub const instruction =
    \\The user selected these elements of the presentation for you to edit. Change only these elements (find each one by its "id" on the given slide) and leave the rest of the presentation as it is, unless the user asks for something else.
;

/// The block that goes after the user's text: the instruction and every
/// chipped element as JSON with all its properties, inside its own tags.
/// Null when no chip.
pub fn payloadAlloc(state: *AppState) ?[]u8 {
    const a = state.a;
    var out = std.ArrayListUnmanaged(u8){};
    var n: usize = 0;
    for (&state.chat_refs.slots) |*s| {
        if (!s.visible.get()) continue;
        if (s.slide >= state.slides.doc.slides.items.len) continue;
        const sl = &state.slides.doc.slides.items[s.slide];
        const e = sl.find(s.id) orelse continue;
        if (n == 0) {
            out.appendSlice(a, open_tag ++ "\n" ++ instruction ++ "\n{\"selected_elements\":[") catch return null;
        } else out.append(a, ',') catch return null;
        out.writer(a).print("{{\"slide\":{d},\"element\":", .{s.slide + 1}) catch return null;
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

/// Copies the chips into the message that was just sent.
pub fn moveToMessage(state: *AppState, m: *chat_log.Message) void {
    for (&state.chat_refs.slots) |*s| {
        if (!s.visible.get()) continue;
        m.addRef(state.a, s.kind, s.owned orelse "");
        if (m.ref_count > 0) {
            m.refs[m.ref_count - 1].slide = s.slide;
            m.refs[m.ref_count - 1].id = s.id;
        }
    }
}

/// Undo puts a message's chips back in the message box.
pub fn restore(state: *AppState, m: *const chat_log.Message) void {
    for (m.refs[0..m.ref_count]) |r| {
        if (r.slide >= state.slides.doc.slides.items.len) continue;
        const sl = &state.slides.doc.slides.items[r.slide];
        const e = sl.find(r.id) orelse continue;
        add(state, r.slide, e, r.label);
    }
}

/// The elements handed over with the message that started the turn now
/// running (the last message the user sent): the turn may change only
/// these existing elements. Empty when that message had none.
pub fn turnScope(state: *AppState, out: *[max_refs]deck_tools.Scoped) []const deck_tools.Scoped {
    var i = state.chat_log.len();
    while (i > 0) {
        i -= 1;
        const m = state.chat_log.at(i);
        if (m.agent) continue;
        for (m.refs[0..m.ref_count], 0..) |r, k| out[k] = .{ .slide = r.slide, .id = r.id };
        return out[0..m.ref_count];
    }
    return out[0..0];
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
