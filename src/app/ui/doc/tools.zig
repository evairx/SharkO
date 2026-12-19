const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const toc = @import("toc.zig");
const findbar = @import("findbar.zig");
const fx = @import("../fx.zig");
const motion = @import("../../motion.zig");
const topbar = @import("../topbar.zig");
const ui = motor.ui;
const DocState = state_mod.DocState;

pub const popover_left: f32 = 192;
const tip_bg: u32 = 0xF0061B2E;

// ---- palette ---------------------------------------------------------------
// The left toolbar and the panels it opens share the window pill's dark
// navy with a thin border, the same as the board's and the slides' bars.
pub const shell_bg: u32 = topbar.pill_bg;
pub const shell_border: u32 = 0xFF1B3E5C;
pub const shell_shadow: ui.Shadow = .{ .offset_x = 0, .offset_y = 8, .blur = 22, .spread = -6, .color = ui.rgba(0x8C010810) };
pub const field_bg: u32 = 0xFF0C2A44;
pub const field_border: u32 = 0xFF1E4565;
pub const hover_bg: u32 = topbar.button_hover_bg;
pub const press_bg: u32 = 0xFF0E3554;
pub const active_bg: u32 = topbar.chat_on_bg;
pub const divider: u32 = 0xFF24496B;

const tip_in: fx.PresenceOpts = .{
    .from_scale = 0.92,
    .enter = motion.SpringConfig.of(0.22, 0.15),
    .exit = motion.SpringConfig.of(0.12, 0),
};

const panel_in: fx.PresenceOpts = .{
    .from_scale = 0.94,
    .enter = motion.springs.bouncy,
    .exit = motion.SpringConfig.of(0.16, 0),
};

const Tip = struct { shown: ui.Store(bool) };

fn onTipHover(hovered: bool, ctx: ?*anyopaque) void {
    const t: *Tip = @ptrCast(@alignCast(ctx.?));
    t.shown.set(hovered);
}

fn textWidth(text: []const u8) f32 {
    var n: f32 = 0;
    for (text) |c| {
        if (c & 0xC0 != 0x80) n += 1;
    }
    return n * 6.6;
}

pub fn withTip(a: std.mem.Allocator, button: *ui.Element, button_w: f32, label: []const u8, shortcut: []const u8) !*ui.Element {
    const t = try a.create(Tip);
    t.* = .{ .shown = ui.stores(bool, a, false) };
    _ = button.on_hover_fn(onTipHover, t);
    const name = try ui.textNode(a, label);
    _ = name.fontSize(12).fontWeight(700).colorHex(0xFFFFFF);
    const box = try ui.div(a);
    var w = textWidth(label) + 24;
    if (shortcut.len > 0) {
        const keys = try ui.textNode(a, shortcut);
        _ = keys.fontSize(12).fontWeight(400).colorHex(0x9CC3E0);
        w += textWidth(shortcut) + 10;
        _ = box.children(&.{ name, keys });
    } else {
        _ = box.children(&.{name});
    }
    _ = box.absolute().left(button_w + 8).top(2).w(ui.px(@round(w))).h(ui.px(28)).flex().itemsCenter().justifyCenter()
        .gap(10).rounded(9).z(30).bgColor(ui.rgba(tip_bg)).with(.{ .pointer = false });
    _ = try fx.presence(a, box, &t.shown, .flex, tip_in);
    const wrap = try ui.div(a);
    _ = wrap.relative().flexShrink(0).children(&.{ button, box });
    return wrap;
}

fn stateOf(ctx: ?*anyopaque) *DocState {
    return @ptrCast(@alignCast(ctx.?));
}

pub fn onUndo(ctx: ?*anyopaque) void {
    stateOf(ctx).undo(false);
}

pub fn onRedo(ctx: ?*anyopaque) void {
    stateOf(ctx).undo(true);
}

pub fn onFind(ctx: ?*anyopaque) void {
    findbar.openBar(stateOf(ctx), true);
}

pub fn onIndex(ctx: ?*anyopaque) void {
    toc.update(stateOf(ctx));
}

pub fn onStrike(ctx: ?*anyopaque) void {
    stateOf(ctx).toggle(.{ .strike = true });
}

pub fn onBullets(ctx: ?*anyopaque) void {
    stateOf(ctx).setList(.bullet);
}

pub fn onNumbers(ctx: ?*anyopaque) void {
    stateOf(ctx).setList(.number);
}

pub fn onOutdent(ctx: ?*anyopaque) void {
    stateOf(ctx).changeIndent(false);
}

pub fn onIndent(ctx: ?*anyopaque) void {
    stateOf(ctx).changeIndent(true);
}

pub fn onSpacing(ctx: ?*anyopaque) void {
    stateOf(ctx).cycleSpacing();
}

pub fn onPageBreak(ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    s.record(.other);
    s.pageBreak();
}

pub fn onColorToggle(ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    const open = !s.color_open.get();
    if (open) s.fonts.close();
    s.color_open.set(open);
}

const Swatch = struct { state: *DocState, color: u24 };

fn onSwatch(ctx: ?*anyopaque) void {
    const sw: *Swatch = @ptrCast(@alignCast(ctx.?));
    sw.state.setInline(.{ .color = sw.color });
    sw.state.color_open.set(false);
}

pub const palette = [_]u24{
    0x1F1F1F, 0x5F6368, 0xC0392B, 0xE67E22, 0xF1C40F,
    0x27AE60, 0x16A085, 0x2E86DE, 0x1B4F9C, 0x8E44AD,
};

fn swatchButton(a: std.mem.Allocator, s: *DocState, color: u24) !*ui.Element {
    const sw = try a.create(Swatch);
    sw.* = .{ .state = s, .color = color };
    const b = try ui.button(a, "");
    _ = b.w(ui.px(30)).h(ui.px(30)).rounded(8).border(2, field_border).keepFocus()
        .bgColor(ui.rgba(0xFF000000 | @as(u32, color))).on_click_fn(onSwatch, sw);
    _ = try fx.hover(a, b, .{ .hover_scale = 1.12, .press_scale = 0.88 });
    return b;
}

pub fn buildColorPopover(a: std.mem.Allocator, s: *DocState, top: f32) !*ui.Element {
    var rows: [2]*ui.Element = undefined;
    for (&rows, 0..) |*r, ri| {
        var kids: [5]*ui.Element = undefined;
        for (&kids, 0..) |*k, ci| {
            const i = ri * 5 + ci;
            k.* = try swatchButton(a, s, palette[i]);
        }
        r.* = try ui.div(a);
        _ = r.*.flex().gap(6).children(&kids);
    }
    const auto_sw = try a.create(Swatch);
    auto_sw.* = .{ .state = s, .color = 0 };
    const auto_text = try ui.textNode(a, "Automático");
    _ = auto_text.fontSize(13).fontWeight(700).relative();
    const auto_b = try ui.button(a, "");
    _ = auto_b.wFull().h(ui.px(30)).rounded(8).colorHex(0xE8F4FA).keepFocus()
        .bgColor(ui.rgba(field_bg)).border(1, field_border).children(&.{auto_text}).on_click_fn(onSwatch, auto_sw);
    _ = try fx.hover(a, auto_b, .{ .hover_scale = 1.03, .press_scale = 0.95 });
    const title = try ui.textNode(a, "Color del texto");
    _ = title.fontSize(12).fontWeight(700).colorHex(0x9CC3E0);
    const panel = try ui.div(a);
    _ = panel.absolute().left(popover_left).top(top).w(ui.px(198)).p(10).flex().flexCol().gap(8).rounded(12).z(25)
        .bgColor(ui.rgba(shell_bg)).border(1, shell_border).keepFocus()
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 10, .blur = 26, .spread = -6, .color = ui.rgba(0x8C010810) } })
        .children(&.{ title, rows[0], rows[1], auto_b });
    _ = try fx.presence(a, panel, &s.color_open, .flex, panel_in);
    return panel;
}

test "tip width counts letters, not bytes" {
    try std.testing.expectEqual(textWidth("Índice"), textWidth("Indice"));
}

test "palette fills two rows of five" {
    try std.testing.expectEqual(@as(usize, 10), palette.len);
    _ = model.Change{ .color = palette[0] };
}
