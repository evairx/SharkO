const std = @import("std");
const motor = @import("motor");
const state_mod = @import("state.zig");
const input = @import("input.zig");
const paint = @import("paint.zig");
const library = @import("library.zig");
const app_view = @import("../view.zig");
const topbar = @import("../topbar.zig");
const fx = @import("../fx.zig");
const motion = @import("../../motion.zig");
const ui = motor.ui;
const BoardState = state_mod.BoardState;

const bar_h: f32 = 44;
const button_h: f32 = 32;
const bar_text: u32 = 0xE8F4FA;
const active_bg: u32 = topbar.chat_on_bg;
const divider: u32 = 0xFF24496B;
/// The board's bars and panels share the window pill's navy, with a thin border.
const shell_bg: u32 = topbar.pill_bg;
const shell_border: u32 = 0xFF1B3E5C;
const field_bg: u32 = 0xFF0C2A44;
const field_border: u32 = 0xFF1E4565;
const panel_label: u32 = 0x9CC3DD;
const ring: u32 = 0xFF4FB3E8;

// ---- motion --------------------------------------------------------------
// Buttons lift a little under the pointer, sink when pressed and spring
// back with a small bounce; their tint and icon color follow on springs.
// "On" indicators pop in, panels and hints fade and grow from just under
// full size, and leave the layout only once they have faded out.

/// Hover and press feel of every toolbar button.
fn buttonStyle(on: ?*ui.Store(bool)) fx.HoverStyle {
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

/// The tinted square behind a chosen tool: pops in with a bounce, slips out fast.
const indicator_pop: fx.PresenceOpts = .{
    .from_scale = 0.55,
    .enter = motion.springs.bouncy,
    .exit = motion.SpringConfig.of(0.16, 0),
};

/// The ring around a chosen colour: closes in on the chip from outside.
const ring_pop: fx.PresenceOpts = .{
    .from_scale = 1.35,
    .enter = motion.SpringConfig.of(0.34, 0.35),
    .exit = motion.SpringConfig.of(0.14, 0),
};

/// The style panel and the selection info box.
const panel_in: fx.PresenceOpts = .{
    .from_scale = 0.96,
    .enter = motion.SpringConfig.of(0.34, 0.12),
    .exit = motion.SpringConfig.of(0.2, 0),
    .instant_first = true,
};

/// Hover hints: smaller and quicker than panels.
const tip_in: fx.PresenceOpts = .{
    .from_scale = 0.9,
    .enter = motion.SpringConfig.of(0.22, 0.2),
    .exit = motion.SpringConfig.of(0.12, 0),
};

/// Shows the "on" layer `on` while `store` is true, with a pop.
fn indicator(a: std.mem.Allocator, on: *ui.Element, store: *ui.Store(bool), opts: fx.PresenceOpts) !void {
    _ = try fx.presence(a, on, store, .block, opts);
}

fn head(comptime width: []const u8) []const u8 {
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"" ++ width ++ "\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" />";
}

fn icon(comptime paths: []const u8) []const u8 {
    return head("2") ++ paths ++ "</svg>";
}

fn iconW(comptime width: []const u8, comptime paths: []const u8) []const u8 {
    return head(width) ++ paths ++ "</svg>";
}

const tool_svgs = [_][]const u8{
    icon("<path d=\"M7.904 17.563a1.2 1.2 0 0 0 2.228 .308l2.09 -3.093l4.907 4.907a1.067 1.067 0 0 0 1.509 0l1.047 -1.047a1.067 1.067 0 0 0 0 -1.509l-4.907 -4.907l3.113 -2.09a1.2 1.2 0 0 0 -.309 -2.228l-13.582 -3.904l3.904 13.563z\" />"),
    icon("<path d=\"M8 13v-7.5a1.5 1.5 0 0 1 3 0v6.5\" /><path d=\"M11 5.5v-2a1.5 1.5 0 1 1 3 0v8.5\" /><path d=\"M14 5.5a1.5 1.5 0 0 1 3 0v6.5\" /><path d=\"M17 7.5a1.5 1.5 0 0 1 3 0v8.5a6 6 0 0 1 -6 6h-2h.208a6 6 0 0 1 -5.012 -2.7l-.196 -.3c-.312 -.479 -1.407 -2.388 -3.286 -5.728a1.5 1.5 0 0 1 .536 -2.022a1.867 1.867 0 0 1 2.28 .28l1.47 1.47\" />"),
    icon("<path d=\"M6 4h12a2 2 0 0 1 2 2v12a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2v-12a2 2 0 0 1 2 -2z\" />"),
    icon("<path d=\"M12 3l9 9l-9 9l-9 -9z\" />"),
    icon("<path d=\"M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0\" />"),
    icon("<path d=\"M5 19l14 -14\" /><path d=\"M10 5h9v9\" />"),
    icon("<path d=\"M5 19l14 -14\" />"),
    icon("<path d=\"M4 20h4l10.5 -10.5a2.828 2.828 0 1 0 -4 -4l-10.5 10.5v4\" /><path d=\"M13.5 6.5l4 4\" />"),
    icon("<path d=\"M6 4l12 0\" /><path d=\"M12 4l0 16\" />"),
    icon("<path d=\"M15 8h.01\" /><path d=\"M3 6a3 3 0 0 1 3 -3h12a3 3 0 0 1 3 3v12a3 3 0 0 1 -3 3h-12a3 3 0 0 1 -3 -3v-12z\" /><path d=\"M3 16l5 -5c.928 -.893 2.072 -.893 3 0l5 5\" /><path d=\"M14 14l1 -1c.928 -.893 2.072 -.893 3 0l3 3\" />"),
    icon("<path d=\"M19 20h-10.5l-4.21 -4.3a1 1 0 0 1 0 -1.41l10 -10a1 1 0 0 1 1.41 0l5 5a1 1 0 0 1 0 1.41l-9.2 9.3\" /><path d=\"M18 13.3l-6.3 -6.3\" />"),
};
const tool_keys = [_][]const u8{ "1", "H", "2", "3", "4", "5", "6", "7", "8", "9", "0" };

const lock_svg = icon("<path d=\"M5 13a2 2 0 0 1 2 -2h10a2 2 0 0 1 2 2v6a2 2 0 0 1 -2 2h-10a2 2 0 0 1 -2 -2v-6z\" /><path d=\"M11 16a1 1 0 1 0 2 0a1 1 0 0 0 -2 0\" /><path d=\"M8 11v-4a4 4 0 1 1 8 0v4\" />");
const grid_svg = icon("<path d=\"M3 9h18\" /><path d=\"M3 15h18\" /><path d=\"M9 3v18\" /><path d=\"M15 3v18\" /><path d=\"M5 3h14a2 2 0 0 1 2 2v14a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-14a2 2 0 0 1 2 -2z\" />");
const minus_svg = icon("<path d=\"M5 12l14 0\" />");
const plus_svg = icon("<path d=\"M12 5l0 14\" /><path d=\"M5 12l14 0\" />");
const undo_svg = icon("<path d=\"M9 14l-4 -4l4 -4\" /><path d=\"M5 10h11a4 4 0 1 1 0 8h-1\" />");
const redo_svg = icon("<path d=\"M15 14l4 -4l-4 -4\" /><path d=\"M19 10h-11a4 4 0 1 0 0 8h1\" />");
const front_svg = icon("<path d=\"M12 10l0 10\" /><path d=\"M12 10l4 4\" /><path d=\"M12 10l-4 4\" /><path d=\"M4 4l16 0\" />");
const back_svg = icon("<path d=\"M4 20l16 0\" /><path d=\"M12 14l0 -10\" /><path d=\"M12 14l4 -4\" /><path d=\"M12 14l-4 -4\" />");
const copy_svg = icon("<path d=\"M9.667 7h8.666a2.667 2.667 0 0 1 2.667 2.667v8.666a2.667 2.667 0 0 1 -2.667 2.667h-8.666a2.667 2.667 0 0 1 -2.667 -2.667v-8.666a2.667 2.667 0 0 1 2.667 -2.667z\" /><path d=\"M4.012 16.737a2.005 2.005 0 0 1 -1.012 -1.737v-10c0 -1.1 .9 -2 2 -2h10c.75 0 1.158 .385 1.5 1\" />");
const trash_svg = icon("<path d=\"M4 7l16 0\" /><path d=\"M10 11l0 6\" /><path d=\"M14 11l0 6\" /><path d=\"M5 7l1 12a2 2 0 0 0 2 2h8a2 2 0 0 0 2 -2l1 -12\" /><path d=\"M9 7v-3a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v3\" />");
const download_svg = icon("<path d=\"M4 17v2a2 2 0 0 0 2 2h12a2 2 0 0 0 2 -2v-2\" /><path d=\"M7 11l5 5l5 -5\" /><path d=\"M12 4l0 12\" />");
const fit_svg = icon("<path d=\"M4 8v-2a2 2 0 0 1 2 -2h2\" /><path d=\"M4 16v2a2 2 0 0 0 2 2h2\" /><path d=\"M16 4h2a2 2 0 0 1 2 2v2\" /><path d=\"M16 20h2a2 2 0 0 0 2 -2v-2\" />");
const select_all_svg = icon("<path d=\"M8 8m0 1a1 1 0 0 1 1 -1h6a1 1 0 0 1 1 1v6a1 1 0 0 1 -1 1h-6a1 1 0 0 1 -1 -1z\" /><path d=\"M12 20v.01\" /><path d=\"M16 20v.01\" /><path d=\"M8 20v.01\" /><path d=\"M4 20v.01\" /><path d=\"M4 16v.01\" /><path d=\"M4 12v.01\" /><path d=\"M4 8v.01\" /><path d=\"M4 4v.01\" /><path d=\"M8 4v.01\" /><path d=\"M12 4v.01\" /><path d=\"M16 4v.01\" /><path d=\"M20 4v.01\" /><path d=\"M20 8v.01\" /><path d=\"M20 12v.01\" /><path d=\"M20 16v.01\" /><path d=\"M20 20v.01\" />");
const paste_svg = icon("<path d=\"M9 5h-2a2 2 0 0 0 -2 2v12a2 2 0 0 0 2 2h10a2 2 0 0 0 2 -2v-12a2 2 0 0 0 -2 -2h-2\" /><path d=\"M9 3m0 2a2 2 0 0 1 2 -2h2a2 2 0 0 1 2 2v0a2 2 0 0 1 -2 2h-2a2 2 0 0 1 -2 -2z\" />");
const clone_svg = icon("<path d=\"M7 7m0 2.667a2.667 2.667 0 0 1 2.667 -2.667h8.666a2.667 2.667 0 0 1 2.667 2.667v8.666a2.667 2.667 0 0 1 -2.667 2.667h-8.666a2.667 2.667 0 0 1 -2.667 -2.667z\" /><path d=\"M4.012 16.737a2.005 2.005 0 0 1 -1.012 -1.737v-10c0 -1.1 .9 -2 2 -2h10c.75 0 1.158 .385 1.5 1\" /><path d=\"M11 14h6\" /><path d=\"M14 11v6\" />");
const photo_svg = icon("<path d=\"M15 8h.01\" /><path d=\"M3 6a3 3 0 0 1 3 -3h12a3 3 0 0 1 3 3v12a3 3 0 0 1 -3 3h-12a3 3 0 0 1 -3 -3v-12z\" /><path d=\"M3 16l5 -5c.928 -.893 2.072 -.893 3 0l5 5\" /><path d=\"M14 14l1 -1c.928 -.893 2.072 -.893 3 0l3 3\" />");
const stack_svg = icon("<path d=\"M12 4l-8 4l8 4l8 -4l-8 -4\" /><path d=\"M4 12l8 4l8 -4\" /><path d=\"M4 16l8 4l8 -4\" />");
const group_svg = icon("<path d=\"M3 5a2 2 0 0 1 2 -2h4a2 2 0 0 1 2 2v4a2 2 0 0 1 -2 2h-4a2 2 0 0 1 -2 -2z\" /><path d=\"M13 15a2 2 0 0 1 2 -2h4a2 2 0 0 1 2 2v4a2 2 0 0 1 -2 2h-4a2 2 0 0 1 -2 -2z\" /><path d=\"M3 15v2a4 4 0 0 0 4 4h2\" /><path d=\"M21 9v-2a4 4 0 0 0 -4 -4h-2\" />");
const none_svg = icon("<path d=\"M5 19l14 -14\" />");
const width_svgs = [_][]const u8{
    iconW("1.25", "<path d=\"M4 12h16\" />"),
    iconW("2.5", "<path d=\"M4 12h16\" />"),
    iconW("4.5", "<path d=\"M4 12h16\" />"),
};
const style_svgs = [_][]const u8{
    icon("<path d=\"M4 12h16\" />"),
    icon("<path d=\"M4 12h3\" /><path d=\"M10.5 12h3\" /><path d=\"M17 12h3\" />"),
    iconW("2.6", "<path d=\"M4 12h.01\" /><path d=\"M8 12h.01\" /><path d=\"M12 12h.01\" /><path d=\"M16 12h.01\" /><path d=\"M20 12h.01\" />"),
};
const edge_svgs = [_][]const u8{
    icon("<path d=\"M5 19v-14h14\" />"),
    icon("<path d=\"M5 19v-8a6 6 0 0 1 6 -6h8\" />"),
};
const font_labels = [_][]const u8{ "S", "M", "L", "XL" };

fn barButton(a: std.mem.Allocator, content: *ui.Element, active: ?*ui.Store(bool), wide: bool) !*ui.Element {
    const button = try ui.button(a, "");
    _ = button.relative().h(ui.px(button_h)).rounded(8).colorHex(bar_text).keepFocus();
    _ = try fx.hover(a, button, buttonStyle(active));
    if (wide) {
        _ = button.px(10);
    } else {
        _ = button.w(ui.px(button_h));
    }
    if (active) |store| {
        const on = try ui.div(a);
        _ = on.absolute().inset(0).rounded(8).bgColor(ui.rgba(active_bg)).with(.{ .pointer = false });
        try indicator(a, on, store, indicator_pop);
        _ = button.children(&.{ on, content });
    } else {
        _ = button.children(&.{content});
    }
    return button;
}

const tool_tips = [_][]const u8{
    "Seleccionar  ·  V o 1",
    "Mano para mover la vista  ·  H, o mantén Espacio",
    "Rectángulo o zona: aparece al centro  ·  R o 2",
    "Rombo: aparece al centro  ·  D o 3",
    "Elipse: aparece al centro  ·  O o 4",
    "Flecha: aparece al centro  ·  A o 5",
    "Línea: aparece al centro  ·  L o 6",
    "Lápiz  ·  P o 7",
    "Texto: aparece al centro  ·  T o 8",
    "Agregar imagen  ·  9",
    "Borrador  ·  E o 0",
};

/// Shows `text` (the button's name and shortcut) while the pointer is over `el`.
fn tip(a: std.mem.Allocator, s: *BoardState, el: *ui.Element, text: []const u8) !*ui.Element {
    const t = try a.create(state_mod.Tip);
    t.* = .{ .s = s, .text = text };
    return el.on_hover_fn(input.onTipHover, t);
}

fn iconButton(a: std.mem.Allocator, svg: []const u8, active: ?*ui.Store(bool)) !*ui.Element {
    const ic = try ui.svg(a, svg);
    _ = ic.w(ui.px(18)).h(ui.px(18)).relative();
    return barButton(a, ic, active, false);
}

fn toolButton(a: std.mem.Allocator, s: *BoardState, i: usize) !*ui.Element {
    const ic = try ui.svg(a, tool_svgs[i]);
    _ = ic.w(ui.px(18)).h(ui.px(18)).relative();
    const key = try ui.textNode(a, tool_keys[i]);
    _ = key.fontSize(9).fontWeight(700).colorHex(panel_label).absolute().right(3).bottom(1);
    const button = try ui.button(a, "");
    _ = button.relative().w(ui.px(button_h + 2)).h(ui.px(button_h + 2)).rounded(8).colorHex(bar_text).keepFocus();
    _ = try fx.hover(a, button, buttonStyle(&s.tool_on[i]));
    const on = try ui.div(a);
    _ = on.absolute().inset(0).rounded(8).bgColor(ui.rgba(active_bg)).with(.{ .pointer = false });
    try indicator(a, on, &s.tool_on[i], indicator_pop);
    _ = button.children(&.{ on, ic, key });
    _ = button.on_click_fn(input.onPick, &s.tool_ctx[i]);
    return tip(a, s, button, tool_tips[i]);
}

fn textButton(a: std.mem.Allocator, label: []const u8, active: ?*ui.Store(bool)) !*ui.Element {
    const t = try ui.textNode(a, label);
    _ = t.fontSize(12).fontWeight(700).relative();
    return barButton(a, t, active, false);
}

/// A short line across the vertical tool bar, between groups of buttons.
fn hsep(a: std.mem.Allocator) !*ui.Element {
    const line = try ui.div(a);
    _ = line.h(ui.px(1)).w(ui.px(22)).bgColor(ui.rgba(divider));
    const d = try ui.div(a);
    _ = d.h(ui.px(9)).flexShrink(0).flex().itemsCenter().justifyCenter().children(&.{line});
    return d;
}

fn sep(a: std.mem.Allocator) !*ui.Element {
    const line = try ui.div(a);
    _ = line.w(ui.px(1)).h(ui.px(22)).bgColor(ui.rgba(divider));
    const d = try ui.div(a);
    _ = d.w(ui.px(9)).flexShrink(0).flex().justifyCenter().children(&.{line});
    return d;
}

/// A colour button: a small square of the colour with a ring when active.
fn swatch(a: std.mem.Allocator, argb: u32, active: *ui.Store(bool), ctx: *state_mod.PickCtx) !*ui.Element {
    const chip = try ui.div(a);
    _ = chip.relative().w(ui.px(18)).h(ui.px(18)).rounded(5);
    if (argb == 0) {
        const cross = try ui.svg(a, none_svg);
        _ = cross.w(ui.px(16)).h(ui.px(16)).colorHex(0xE03131);
        _ = chip.bgColor(ui.rgba(0xFFFFFFFF)).border(1, 0xFF9DB3C7).flex().itemsCenter().justifyCenter().children(&.{cross});
    } else {
        _ = chip.bgColor(ui.rgba(argb)).border(1, 0x33000000);
    }
    const on = try ui.div(a);
    _ = on.absolute().inset(0).rounded(7).border(2, ring).with(.{ .pointer = false });
    try indicator(a, on, active, ring_pop);
    const button = try ui.button(a, "");
    _ = button.relative().w(ui.px(26)).h(ui.px(26)).rounded(7).flex().itemsCenter().justifyCenter().keepFocus()
        .children(&.{ on, chip });
    var style = buttonStyle(null);
    style.hover_scale = 1.12;
    style.press_scale = 0.84;
    _ = try fx.hover(a, button, style);
    _ = button.on_click_fn(input.onPick, ctx);
    return button;
}

fn section(a: std.mem.Allocator, label: []const u8, content: *ui.Element) !*ui.Element {
    const t = try ui.textNode(a, label);
    _ = t.fontSize(11).fontWeight(700).colorHex(panel_label);
    const box = try ui.div(a);
    _ = box.flexCol().gap(5).children(&.{ t, content });
    return box;
}

fn row(a: std.mem.Allocator, kids: []const *ui.Element) !*ui.Element {
    const r = try ui.div(a);
    _ = r.flex().itemsCenter().gap(3).children(kids);
    return r;
}

const prop_labels = [_][]const u8{ "X", "Y", "An", "Al", "Giro", "Radio", "Opac." };
const prop_tips = [_][]const u8{
    "Posición horizontal. Escribe un número y pulsa Enter",
    "Posición vertical. Escribe un número y pulsa Enter",
    "Ancho",
    "Alto. Mantén Mayús al arrastrar una esquina para no deformar",
    "Giro en grados. Arrastra el punto de arriba para girar; Mayús va de 15 en 15",
    "Radio de las esquinas de un rectángulo",
    "Opacidad en porcentaje",
};

/// One number field of the properties section: a small name and a box to type in.
fn propField(a: std.mem.Allocator, s: *BoardState, prop: state_mod.Prop, width: f32) !*ui.Element {
    const i = @intFromEnum(prop);
    const name = try ui.textNode(a, prop_labels[i]);
    _ = name.fontSize(10).fontWeight(700).colorHex(panel_label).flexShrink(0);
    const field = try ui.inputText(a);
    _ = field.multiline(false).rows(1).flex1().minW(ui.px(0)).h(ui.px(24)).px(2).bg(field_bg & 0xFFFFFF).colorHex(bar_text).fontSize(12)
        .on_change_fn(input.onPropChange, &s.prop_ctx[i])
        .on_submit_fn(input.onPropSubmit, &s.prop_ctx[i]);
    try ui.inputValueStore(a, field, &s.prop_store[i]);
    const box = try ui.div(a);
    _ = box.w(ui.px(width)).h(ui.px(26)).flexShrink(0).flex().itemsCenter().gap(4).padding(.{ .top = 0, .right = 3, .bottom = 0, .left = 7 }).rounded(7).bgColor(ui.rgba(field_bg))
        .border(1, field_border).children(&.{ name, field });
    return tip(a, s, box, prop_tips[i]);
}

fn panelShell(a: std.mem.Allocator) !*ui.Element {
    const p = try ui.div(a);
    _ = p.rounded(14).bgColor(ui.rgba(shell_bg)).border(1, shell_border).keepFocus()
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 8, .blur = 22, .spread = -6, .color = ui.rgba(0x8C010810) } });
    return p;
}

fn buildPanel(a: std.mem.Allocator, s: *BoardState) !*ui.Element {
    var strokes: [state_mod.stroke_colors.len]*ui.Element = undefined;
    for (&strokes, 0..) |*e, i| e.* = try swatch(a, state_mod.stroke_colors[i], &s.stroke_on[i], &s.stroke_ctx[i]);
    var fills: [state_mod.fill_colors.len]*ui.Element = undefined;
    for (&fills, 0..) |*e, i| e.* = try swatch(a, state_mod.fill_colors[i], &s.fill_on[i], &s.fill_ctx[i]);
    var widths: [3]*ui.Element = undefined;
    for (&widths, 0..) |*e, i| {
        e.* = try iconButton(a, width_svgs[i], &s.width_on[i]);
        _ = e.*.on_click_fn(input.onPick, &s.width_ctx[i]);
    }
    var styles: [3]*ui.Element = undefined;
    for (&styles, 0..) |*e, i| {
        e.* = try iconButton(a, style_svgs[i], &s.style_on[i]);
        _ = e.*.on_click_fn(input.onPick, &s.style_ctx[i]);
    }
    var fonts: [state_mod.font_sizes.len]*ui.Element = undefined;
    for (&fonts, 0..) |*e, i| {
        e.* = try textButton(a, font_labels[i], &s.font_on[i]);
        _ = e.*.on_click_fn(input.onPick, &s.font_ctx[i]);
    }
    const back = try tip(a, s, try iconButton(a, back_svg, null), "Enviar atrás  ·  Ctrl+[");
    _ = back.on_click_fn(input.onBack, s);
    const front = try tip(a, s, try iconButton(a, front_svg, null), "Traer al frente  ·  Ctrl+]");
    _ = front.on_click_fn(input.onFront, s);
    const copy = try tip(a, s, try iconButton(a, copy_svg, null), "Copiar  ·  Ctrl+C");
    _ = copy.on_click_fn(input.onCopy, s);
    const dup = try tip(a, s, try iconButton(a, clone_svg, null), "Duplicar  ·  Ctrl+D");
    _ = dup.on_click_fn(input.onDuplicate, s);
    const del = try tip(a, s, try iconButton(a, trash_svg, null), "Eliminar  ·  Supr o Retroceso");
    _ = del.on_click_fn(input.onDelete, s);
    const group = try tip(a, s, try iconButton(a, group_svg, null), "Agrupar  ·  Ctrl+G   ·   Desagrupar  ·  Ctrl+Mayús+G");
    _ = group.on_click_fn(input.onGroup, s);

    const props = try ui.div(a);
    _ = props.flexCol().gap(5).children(&.{
        try row(a, &.{ try propField(a, s, .x, 89), try propField(a, s, .y, 89) }),
        try row(a, &.{ try propField(a, s, .w, 89), try propField(a, s, .h, 89) }),
        try row(a, &.{ try propField(a, s, .rot, 58), try propField(a, s, .radius, 61), try propField(a, s, .opacity, 57) }),
    });
    const props_box = try section(a, "Posición y tamaño", props);
    try ui.displayStore(a, props_box, &s.props_shown, .flex, .none);
    const font_box = try section(a, "Tamaño del texto", try row(a, &fonts));
    try ui.displayStore(a, font_box, &s.font_shown, .flex, .none);

    // The two sections that come and go with the selection sit in holders,
    // so their own show/hide stays apart from the panel's entrance.
    const props_hold = try ui.div(a);
    _ = props_hold.flexCol().children(&.{props_box});
    const font_hold = try ui.div(a);
    _ = font_hold.flexCol().children(&.{font_box});
    const sections = [_]*ui.Element{
        props_hold,
        try section(a, "Trazo", try row(a, &strokes)),
        try section(a, "Fondo", try row(a, &fills)),
        try section(a, "Grosor", try row(a, &widths)),
        try section(a, "Estilo del trazo", try row(a, &styles)),
        font_hold,
        try section(a, "Capas y acciones", try row(a, &.{ back, front, group, copy, dup, del })),
    };
    // The rows cascade in after the panel, top to bottom (a GSAP-style
    // stagger on an eased curve). They leave a little after the panel, so
    // it never shrinks while it is still on screen.
    for (sections, 0..) |sec, i| {
        _ = try fx.presence(a, sec, &s.panel_shown, .flex, .{
            .from_scale = 0.97,
            .enter = motion.SpringConfig.of(0.36, 0.1),
            .exit = motion.SpringConfig.of(0.3, 0),
            .delay_s = 0.04 + motion.stagger(i, sections.len, 26, .start, .power1_out) / 1000,
        });
    }
    const p = try panelShell(a);
    _ = p.absolute().top(12).right(12).w(ui.px(206)).p(12).flexCol().gap(10).z(5).children(&sections);
    _ = try fx.presence(a, p, &s.panel_shown, .flex, panel_in);
    return p;
}

fn labelBox(a: std.mem.Allocator, store: *ui.Store([]const u8), width: f32) !*ui.Element {
    const t = try ui.textStore([]const u8, a, store, "", "");
    _ = t.fontSize(12).fontWeight(700).colorHex(bar_text);
    const box = try ui.div(a);
    _ = box.w(ui.px(width)).h(ui.px(button_h)).flex().itemsCenter().justifyCenter().children(&.{t});
    return box;
}

/// The grid switch: an icon and the word, highlighted while the grid is on.
fn gridButton(a: std.mem.Allocator, s: *BoardState) !*ui.Element {
    const ic = try ui.svg(a, grid_svg);
    _ = ic.w(ui.px(16)).h(ui.px(16)).relative();
    return barButton(a, ic, &s.grid_store, false);
}

/// An icon and a word that opens one of the side drawers; lit while it is open.
fn drawerButton(a: std.mem.Allocator, svg: []const u8, text: ?*ui.Store([]const u8), label: []const u8, active: *ui.Store(bool)) !*ui.Element {
    const ic = try ui.svg(a, svg);
    _ = ic.w(ui.px(16)).h(ui.px(16)).relative();
    const t = if (text) |store| try ui.textStore([]const u8, a, store, "", "") else try ui.textNode(a, label);
    _ = t.fontSize(12).fontWeight(700).colorHex(bar_text).relative().maxW(ui.px(150));
    const inner = try ui.div(a);
    _ = inner.flex().itemsCenter().gap(6).relative().children(&.{ ic, t });
    return barButton(a, inner, active, true);
}

fn exportButton(a: std.mem.Allocator, label: []const u8) !*ui.Element {
    const ic = try ui.svg(a, download_svg);
    _ = ic.w(ui.px(16)).h(ui.px(16)).relative();
    const t = try ui.textNode(a, label);
    _ = t.fontSize(12).fontWeight(700).colorHex(bar_text);
    const inner = try ui.div(a);
    _ = inner.flex().itemsCenter().gap(4).children(&.{ ic, t });
    return barButton(a, inner, null, true);
}

pub fn build(a: std.mem.Allocator, s: *BoardState) !*ui.Element {
    var tools: [state_mod.tool_count]*ui.Element = undefined;
    for (&tools, 0..) |*e, i| e.* = try toolButton(a, s, i);
    const lock = try tip(a, s, try iconButton(a, lock_svg, &s.lock_on), "Mantener la herramienta después de dibujar  ·  Q");
    _ = lock.on_click_fn(input.onLock, s);
    const grid = try tip(a, s, try gridButton(a, s), "Cuadrícula: prender o apagar  ·  Ctrl+'");
    _ = grid.on_click_fn(input.onGrid, s);
    const grid_less = try tip(a, s, try iconButton(a, minus_svg, null), "Celdas de la cuadrícula más chicas");
    _ = grid_less.on_click_fn(input.onGridSmaller, s);
    const grid_more = try tip(a, s, try iconButton(a, plus_svg, null), "Celdas de la cuadrícula más grandes");
    _ = grid_more.on_click_fn(input.onGridBigger, s);
    const grid_text = try ui.textStore([]const u8, a, &s.grid_label, "", "");
    _ = grid_text.fontSize(10).fontWeight(700).colorHex(panel_label);
    const grid_size = try ui.div(a);
    _ = grid_size.w(ui.px(button_h + 2)).h(ui.px(18)).flex().itemsCenter().justifyCenter().children(&.{grid_text});

    // The tools stand in one column on the left, like Figma's, in the
    // window pill's navy with a thin border and even margins all round.
    const bar = try ui.div(a);
    _ = bar.absolute().top(12).left(12).w(ui.px(button_h + 14)).p(6).flexCol().itemsCenter().gap(2).rounded(14)
        .bgColor(ui.rgba(shell_bg)).border(1, shell_border).keepFocus()
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 8, .blur = 22, .spread = -6, .color = ui.rgba(0x8C010810) } })
        .children(&.{
        lock,     try hsep(a), tools[0], tools[1],    tools[2],  tools[3],  tools[4],  tools[5],
        tools[6], tools[7],    tools[8], tools[9],    tools[10], try hsep(a), grid,    grid_more,
        grid_size, grid_less,
    });

    const export_png = try tip(a, s, try exportButton(a, "PNG"), "Exportar como imagen PNG  ·  Ctrl+Shift+E");
    _ = export_png.on_click_fn(input.onExportPng, s);
    const export_pdf = try tip(a, s, try exportButton(a, "PDF"), "Exportar como PDF  ·  Ctrl+Shift+P");
    _ = export_pdf.on_click_fn(input.onExportPdf, s);
    const zoom_out = try tip(a, s, try iconButton(a, minus_svg, null), "Alejar  ·  Ctrl+−  o  Ctrl+rueda");
    _ = zoom_out.on_click_fn(input.onZoomOut, s);
    const zoom_in = try tip(a, s, try iconButton(a, plus_svg, null), "Acercar  ·  Ctrl++  o  Ctrl+rueda");
    _ = zoom_in.on_click_fn(input.onZoomIn, s);
    const zoom_text = try ui.textStore([]const u8, a, &s.zoom_label, "", "");
    _ = zoom_text.fontSize(12).fontWeight(700).colorHex(bar_text);
    const zoom_reset = try tip(a, s, try barButton(a, zoom_text, null, false), "Volver al 100 %  ·  Ctrl+0");
    _ = zoom_reset.w(ui.px(52)).on_click_fn(input.onZoomReset, s);
    const fit = try tip(a, s, try iconButton(a, fit_svg, null), "Ver todo  ·  Shift+1");
    _ = fit.on_click_fn(input.onFit, s);
    const undo = try tip(a, s, try iconButton(a, undo_svg, null), "Deshacer  ·  Ctrl+Z");
    _ = undo.on_click_fn(input.onUndo, s);
    const redo = try tip(a, s, try iconButton(a, redo_svg, null), "Rehacer  ·  Ctrl+Y");
    _ = redo.on_click_fn(input.onRedo, s);
    const select_all = try tip(a, s, try iconButton(a, select_all_svg, null), "Seleccionar todo  ·  Ctrl+A");
    _ = select_all.on_click_fn(input.onSelectAll, s);
    const paste = try tip(a, s, try iconButton(a, paste_svg, null), "Pegar  ·  Ctrl+V");
    _ = paste.on_click_fn(input.onPaste, s);
    const corner = try panelShell(a);
    _ = corner.h(ui.px(bar_h)).px(6).flex().itemsCenter().gap(2)
        .children(&.{ zoom_out, zoom_reset, zoom_in, fit, try sep(a), undo, redo, try sep(a), select_all, paste, try sep(a), export_png, export_pdf });
    const bottom = try ui.div(a);
    _ = bottom.absolute().left(0).right(0).bottom(12).flex().justifyCenter().passThrough().children(&.{corner});

    const tip_text = try ui.textStore([]const u8, a, &s.tip_label, "", "");
    _ = tip_text.fontSize(12).fontWeight(700).colorHex(0xFFFFFF);
    const tip_box = try ui.div(a);
    _ = tip_box.absolute().left(button_h + 38).top(12).px(12).py(7).rounded(9).z(6).bgColor(ui.rgba(0xF0061B2E))
        .border(1, shell_border).with(.{ .pointer = false }).children(&.{tip_text});
    _ = try fx.presence(a, tip_box, &s.tip_shown, .flex, tip_in);

    const info_text = try ui.textStore([]const u8, a, &s.info_label, "", "");
    _ = info_text.fontSize(13).fontWeight(700).colorHex(bar_text);
    const info_hint = try ui.textNode(a, "Supr o Retroceso para quitar · Doble clic para editar la etiqueta");
    _ = info_hint.fontSize(11).colorHex(panel_label);
    const info = try panelShell(a);
    _ = info.absolute().right(12).bottom(64).px(14).py(9).flexCol().gap(3).children(&.{ info_text, info_hint });
    _ = try fx.presence(a, info, &s.info_shown, .flex, panel_in);

    const canvas = try ui.canvas(a);
    _ = canvas.absolute().inset(0)
        .paintCanvasText(paint.paint, s, true)
        .textSink(input.sink(s))
        .cursorAt(cursorAt, s);

    // The page and image panel is painted on the canvas, docked to the left
    // edge. This spacer takes its width, so the tools always sit beside it.
    const side_space = try ui.div(a);
    _ = side_space.flexShrink(0).hFull().passThrough();
    try ui.widthStore(a, side_space, &s.side_w);
    const area = try ui.div(a);
    _ = area.relative().flex1().hFull().minW(ui.px(0)).passThrough()
        .children(&.{ bar, try buildPanel(a, s), bottom, info, tip_box });
    const overlay = try ui.div(a);
    _ = overlay.absolute().inset(0).z(5).flex().passThrough().children(&.{ side_space, area });

    const stage = try ui.div(a);
    _ = stage.relative().wFull().flex1().minH(ui.px(0)).rounded(12).children(&.{ canvas, overlay });

    const root = try ui.div(a);
    _ = root.flex1().hFull().minW(ui.px(0)).flexCol().p4(topbar.height, 12, 12, 12)
        .focusTo(canvas).children(&.{stage});
    return root;
}

/// The hand over the tabs and entries painted in the side panel.
fn cursorAt(x: f32, y: f32, ctx: ?*anyopaque) motor.renderer.Cursor {
    const s: *BoardState = @ptrCast(@alignCast(ctx.?));
    return if (library.clickable(s, x, y)) .pointer else .default;
}
