const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const topbar = @import("../topbar.zig");
const fx = @import("../fx.zig");
const motion = @import("../../motion.zig");
const state = @import("state.zig");
const SlidesState = state.SlidesState;

pub const button_h: f32 = 32;
pub const pill_h: f32 = button_h + 6;
pub const bar_text: u32 = 0xE8F4FA;
pub const active_bg: u32 = topbar.chat_on_bg;
pub const divider: u32 = 0xFF24496B;
pub const shell_bg: u32 = topbar.pill_bg;
pub const shell_border: u32 = 0xFF1B3E5C;
pub const dark_bg: u32 = 0xFF0B1220;
pub const dark_border: u32 = 0xFF26344A;
pub const label: u32 = 0x9CC3DD;
pub const ring: u32 = 0xFF4FB3E8;

pub fn buttonStyle(on: ?*ui.Store(bool)) fx.HoverStyle {
    return .{
        .hover_bg = topbar.button_hover_bg,
        .press_bg = 0xFF0E3554,
        .fg = 0xFF000000 | bar_text,
        .hover_fg = 0xFFFFFFFF,
        .on_fg = 0xFFFFFFFF,
        .hover_scale = 1.07,
        .press_scale = 0.88,
        .on = on,
    };
}

pub const indicator_pop: fx.PresenceOpts = .{
    .from_scale = 0.55,
    .enter = motion.springs.bouncy,
    .exit = motion.SpringConfig.of(0.16, 0),
};

pub const panel_in: fx.PresenceOpts = .{
    .from_scale = 0.94,
    .enter = motion.SpringConfig.of(0.34, 0.16),
    .exit = motion.SpringConfig.of(0.18, 0),
    .instant_first = true,
};

fn head(comptime width: []const u8) []const u8 {
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"" ++ width ++ "\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" />";
}

pub fn icon(comptime paths: []const u8) []const u8 {
    return head("2") ++ paths ++ "</svg>";
}

pub const Tip = struct {
    s: *SlidesState,
    text: []const u8,
    el: *ui.Element,
    open: ?*ui.Store(bool) = null,
    click: ?*const fn (?*anyopaque) void = null,
    click_ctx: ?*anyopaque = null,
    /// Shown under the button (top bar buttons), not above it.
    below: bool = false,
};

fn onTipHover(hovered: bool, ctx: ?*anyopaque) void {
    const t: *Tip = @ptrCast(@alignCast(ctx.?));
    if (hovered) t.s.frame.tips.enter(t) else t.s.frame.tips.leave(t);
}

fn onTipClick(ctx: ?*anyopaque) void {
    const t: *Tip = @ptrCast(@alignCast(ctx.?));
    t.s.frame.tips.press(t);
    if (t.click) |f| f(t.click_ctx);
}

pub fn tip(a: std.mem.Allocator, s: *SlidesState, el: *ui.Element, text: []const u8, open: ?*ui.Store(bool)) !*ui.Element {
    return tipAt(a, s, el, text, open, false);
}

/// A tip that shows under its button, for the buttons in the top bar.
pub fn tipBelow(a: std.mem.Allocator, s: *SlidesState, el: *ui.Element, text: []const u8, open: ?*ui.Store(bool)) !*ui.Element {
    return tipAt(a, s, el, text, open, true);
}

fn tipAt(a: std.mem.Allocator, s: *SlidesState, el: *ui.Element, text: []const u8, open: ?*ui.Store(bool), below: bool) !*ui.Element {
    const t = try a.create(Tip);
    t.* = .{ .s = s, .text = text, .el = el, .open = open, .click = el.on_click, .click_ctx = el.click_ctx, .below = below };
    if (el.on_click != null) _ = el.on_click_fn(onTipClick, t);
    return el.on_hover_fn(onTipHover, t);
}

pub fn barButton(a: std.mem.Allocator, content: *ui.Element, active: ?*ui.Store(bool), wide: bool) !*ui.Element {
    const b = try ui.button(a, "");
    _ = b.relative().h(ui.px(button_h)).flexShrink(0).rounded(8).colorHex(bar_text).keepFocus();
    _ = try fx.hover(a, b, buttonStyle(active));
    if (wide) {
        _ = b.px(10);
    } else {
        _ = b.w(ui.px(button_h));
    }
    if (active) |store| {
        const on = try ui.div(a);
        _ = on.absolute().inset(0).rounded(8).bgColor(ui.rgba(active_bg)).with(.{ .pointer = false });
        _ = try fx.presence(a, on, store, .block, indicator_pop);
        _ = b.children(&.{ on, content });
    } else {
        _ = b.children(&.{content});
    }
    return b;
}

pub fn iconButton(a: std.mem.Allocator, svg: []const u8, active: ?*ui.Store(bool)) !*ui.Element {
    const ic = try ui.svg(a, svg);
    _ = ic.w(ui.px(18)).h(ui.px(18)).relative();
    return barButton(a, ic, active, false);
}

pub fn textButton(a: std.mem.Allocator, text: []const u8, active: ?*ui.Store(bool)) !*ui.Element {
    const t = try ui.textNode(a, text);
    _ = t.fontSize(13).fontWeight(900).relative();
    return barButton(a, t, active, false);
}

pub fn wideButton(a: std.mem.Allocator, svg: []const u8, text: []const u8) !*ui.Element {
    const ic = try ui.svg(a, svg);
    _ = ic.w(ui.px(16)).h(ui.px(16)).relative();
    const t = try ui.textNode(a, text);
    _ = t.fontSize(12).fontWeight(700).colorHex(bar_text);
    const inner = try ui.div(a);
    _ = inner.flex().itemsCenter().gap(6).relative().children(&.{ ic, t });
    return barButton(a, inner, null, true);
}

pub fn pillStyle(on: ?*ui.Store(bool)) fx.HoverStyle {
    return .{
        .hover_bg = topbar.button_hover_bg,
        .fg = 0xFF000000 | topbar.icon_color,
        .hover_fg = 0xFF000000 | topbar.icon_hover_color,
        .on_fg = 0xFF000000 | topbar.icon_hover_color,
        .hover_scale = 1.08,
        .press_scale = 0.86,
        .on = on,
    };
}

pub fn pillButton(a: std.mem.Allocator, content: *ui.Element, active: ?*ui.Store(bool), wide: bool) !*ui.Element {
    const b = try ui.button(a, "");
    _ = b.relative().h(ui.px(button_h)).flexShrink(0).rounded(999).colorHex(topbar.icon_color).keepFocus();
    _ = try fx.hover(a, b, pillStyle(active));
    if (wide) {
        _ = b.px(12);
    } else {
        _ = b.w(ui.px(button_h));
    }
    if (active) |store| {
        const on = try ui.div(a);
        _ = on.absolute().inset(2).rounded(999).bgColor(ui.rgba(topbar.chat_on_bg)).with(.{ .pointer = false });
        _ = try fx.presence(a, on, store, .block, indicator_pop);
        _ = b.children(&.{ on, content });
    } else {
        _ = b.children(&.{content});
    }
    return b;
}

pub fn pillIcon(a: std.mem.Allocator, svg: []const u8, active: ?*ui.Store(bool)) !*ui.Element {
    const ic = try ui.svg(a, svg);
    _ = ic.w(ui.px(17)).h(ui.px(17)).relative();
    return pillButton(a, ic, active, false);
}

pub fn pillSep(a: std.mem.Allocator) !*ui.Element {
    const d = try ui.div(a);
    _ = d.w(ui.px(1)).h(ui.px(18)).flexShrink(0).margin(.{ .left = 4, .right = 4 }).bgColor(ui.rgba(topbar.divider_color));
    return d;
}

pub fn pill(a: std.mem.Allocator) !*ui.Element {
    const p = try ui.div(a);
    _ = p.flex().itemsCenter().p(3).gap(2).rounded(999).bgColor(ui.rgba(topbar.pill_bg)).with(.{ .shadow = topbar.pill_shadow }).keepFocus();
    return p;
}

pub fn act(b: *ui.Element, f: *const fn (?*anyopaque) void, ctx: ?*anyopaque) *ui.Element {
    return b.on_click_fn(f, ctx);
}

pub fn hsep(a: std.mem.Allocator) !*ui.Element {
    const line = try ui.div(a);
    _ = line.h(ui.px(1)).w(ui.px(22)).bgColor(ui.rgba(divider));
    const d = try ui.div(a);
    _ = d.h(ui.px(9)).flexShrink(0).flex().itemsCenter().justifyCenter().children(&.{line});
    return d;
}

pub const sep_w: f32 = 9;

pub fn sep(a: std.mem.Allocator) !*ui.Element {
    const line = try ui.div(a);
    _ = line.w(ui.px(1)).h(ui.px(22)).bgColor(ui.rgba(divider));
    const d = try ui.div(a);
    _ = d.w(ui.px(sep_w)).flexShrink(0).flex().justifyCenter().children(&.{line});
    return d;
}

pub fn shell(a: std.mem.Allocator) !*ui.Element {
    const p = try ui.div(a);
    _ = p.rounded(14).bgColor(ui.rgba(shell_bg)).border(1, shell_border).keepFocus()
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 8, .blur = 22, .spread = -6, .color = ui.rgba(0x8C010810) } });
    return p;
}

pub fn darkShell(a: std.mem.Allocator) !*ui.Element {
    const p = try ui.div(a);
    _ = p.rounded(12).bgColor(ui.rgba(dark_bg)).border(1, dark_border).keepFocus()
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 10, .blur = 26, .spread = -6, .color = ui.rgba(0xA0000308) } });
    return p;
}

pub fn caption(a: std.mem.Allocator, text: []const u8) !*ui.Element {
    const t = try ui.textNode(a, text);
    _ = t.fontSize(11).fontWeight(700).colorHex(label);
    return t;
}

/// Text for a `Store([]const u8)` without allocating. The store keeps the slice, and
/// `Store.set` compares contents, so the new text never goes into the buffer the store
/// still points at: writing there would change the old value in place, `set` would see
/// equal text and the label would never repaint (the slide counter stuck on "2 / 2").
pub const Label = struct {
    bufs: [2][48]u8 = undefined,

    pub fn print(self: *Label, store: *ui.Store([]const u8), comptime fmt: []const u8, args: anytype) void {
        var tmp: [48]u8 = undefined;
        const out = std.fmt.bufPrint(&tmp, fmt, args) catch return;
        self.copy(store, out);
    }

    pub fn copy(self: *Label, store: *ui.Store([]const u8), text: []const u8) void {
        const now = store.get();
        const n = @min(text.len, self.bufs[0].len);
        if (std.mem.eql(u8, now, text[0..n])) return;
        const which: usize = if (now.ptr == @as([*]const u8, &self.bufs[0])) 1 else 0;
        @memcpy(self.bufs[which][0..n], text[0..n]);
        store.set(self.bufs[which][0..n]);
    }
};

test "label always repaints a changed value" {
    var store = ui.Store([]const u8).init(std.testing.allocator, "");
    defer store.deinit();
    var l: Label = .{};
    for ([_][]const u8{ "2 / 2", "1 / 2", "1 / 2", "2 / 2", "2 / 2", "1 / 3", "3 / 3" }) |want| {
        var buf: [8]u8 = undefined;
        @memcpy(buf[0..want.len], want);
        l.copy(&store, buf[0..want.len]);
        try std.testing.expectEqualStrings(want, store.get());
    }
    l.print(&store, "{d} / {d}", .{ 2, 3 });
    try std.testing.expectEqualStrings("2 / 3", store.get());
    l.print(&store, "{d} / {d}", .{ 2, 3 });
    l.print(&store, "{d} / {d}", .{ 3, 3 });
    try std.testing.expectEqualStrings("3 / 3", store.get());
}

pub const svg_text = icon("<path d=\"M6 4l12 0\" /><path d=\"M12 4l0 16\" />");
pub const svg_shapes = icon("<path d=\"M3 3h8v8h-8z\" /><path d=\"M17 7m-4 0a4 4 0 1 0 8 0a4 4 0 1 0 -8 0\" /><path d=\"M7 14l4 7h-8z\" /><path d=\"M14 14h7v7h-7z\" />");
pub const svg_image = icon("<path d=\"M15 8h.01\" /><path d=\"M3 6a3 3 0 0 1 3 -3h12a3 3 0 0 1 3 3v12a3 3 0 0 1 -3 3h-12a3 3 0 0 1 -3 -3v-12z\" /><path d=\"M3 16l5 -5c.928 -.893 2.072 -.893 3 0l5 5\" /><path d=\"M14 14l1 -1c.928 -.893 2.072 -.893 3 0l3 3\" />");
pub const svg_background = icon("<path d=\"M4 8l4 -4\" /><path d=\"M14 4l-10 10\" /><path d=\"M4 20l16 -16\" /><path d=\"M20 10l-10 10\" /><path d=\"M20 16l-4 4\" />");
pub const svg_table = icon("<path d=\"M3 5a2 2 0 0 1 2 -2h14a2 2 0 0 1 2 2v14a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-14z\" /><path d=\"M3 10h18\" /><path d=\"M10 3v18\" />");
pub const svg_undo = icon("<path d=\"M9 14l-4 -4l4 -4\" /><path d=\"M5 10h11a4 4 0 1 1 0 8h-1\" />");
pub const svg_redo = icon("<path d=\"M15 14l4 -4l-4 -4\" /><path d=\"M19 10h-11a4 4 0 1 0 0 8h1\" />");
pub const svg_front = icon("<path d=\"M12 10l0 10\" /><path d=\"M12 10l4 4\" /><path d=\"M12 10l-4 4\" /><path d=\"M4 4l16 0\" />");
pub const svg_back = icon("<path d=\"M4 20l16 0\" /><path d=\"M12 14l0 -10\" /><path d=\"M12 14l4 -4\" /><path d=\"M12 14l-4 -4\" />");
pub const svg_clone = icon("<path d=\"M7 7m0 2.667a2.667 2.667 0 0 1 2.667 -2.667h8.666a2.667 2.667 0 0 1 2.667 2.667v8.666a2.667 2.667 0 0 1 -2.667 2.667h-8.666a2.667 2.667 0 0 1 -2.667 -2.667z\" /><path d=\"M4.012 16.737a2.005 2.005 0 0 1 -1.012 -1.737v-10c0 -1.1 .9 -2 2 -2h10c.75 0 1.158 .385 1.5 1\" /><path d=\"M11 14h6\" /><path d=\"M14 11v6\" />");
pub const svg_trash = icon("<path d=\"M4 7l16 0\" /><path d=\"M10 11l0 6\" /><path d=\"M14 11l0 6\" /><path d=\"M5 7l1 12a2 2 0 0 0 2 2h8a2 2 0 0 0 2 -2l1 -12\" /><path d=\"M9 7v-3a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v3\" />");
pub const svg_download = icon("<path d=\"M4 17v2a2 2 0 0 0 2 2h12a2 2 0 0 0 2 -2v-2\" /><path d=\"M7 11l5 5l5 -5\" /><path d=\"M12 4l0 12\" />");
pub const svg_left = icon("<path d=\"M4 6l16 0\" /><path d=\"M4 12l10 0\" /><path d=\"M4 18l14 0\" />");
pub const svg_center = icon("<path d=\"M4 6l16 0\" /><path d=\"M8 12l8 0\" /><path d=\"M6 18l12 0\" />");
pub const svg_right = icon("<path d=\"M4 6l16 0\" /><path d=\"M10 12l10 0\" /><path d=\"M6 18l14 0\" />");
pub const svg_bullets = icon("<path d=\"M9 6l11 0\" /><path d=\"M9 12l11 0\" /><path d=\"M9 18l11 0\" /><path d=\"M5 6l0 .01\" /><path d=\"M5 12l0 .01\" /><path d=\"M5 18l0 .01\" />");
pub const svg_numbers = icon("<path d=\"M11 6h9\" /><path d=\"M11 12h9\" /><path d=\"M12 18h8\" /><path d=\"M4 16a2 2 0 1 1 4 0c0 .591 -.5 1 -1 1.5l-3 2.5h4\" /><path d=\"M6 10v-6l-2 2\" />");
pub const svg_minus = icon("<path d=\"M5 12l14 0\" />");
pub const svg_plus = icon("<path d=\"M12 5l0 14\" /><path d=\"M5 12l14 0\" />");
pub const svg_border = icon("<path d=\"M4 4h16v16h-16z\" stroke-dasharray=\"3 3\" />");
pub const svg_rotate = icon("<path d=\"M19.95 11a8 8 0 1 0 -.5 4m.5 5v-5h-5\" />");
pub const svg_decks = icon("<path d=\"M12 4l-8 4l8 4l8 -4l-8 -4\" /><path d=\"M4 12l8 4l8 -4\" /><path d=\"M4 16l8 4l8 -4\" />");
pub const svg_prev = icon("<path d=\"M15 6l-6 6l6 6\" />");
pub const svg_next = icon("<path d=\"M9 6l6 6l-6 6\" />");
pub const svg_new = icon("<path d=\"M14 3v4a1 1 0 0 0 1 1h4\" /><path d=\"M17 21h-10a2 2 0 0 1 -2 -2v-14a2 2 0 0 1 2 -2h7l5 5v11a2 2 0 0 1 -2 2z\" /><path d=\"M12 11l0 6\" /><path d=\"M9 14l6 0\" />");
pub const svg_folder = icon("<path d=\"M5 4h4l3 3h7a2 2 0 0 1 2 2v8a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-11a2 2 0 0 1 2 -2\" />");
