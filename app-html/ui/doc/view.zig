const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const input = @import("input.zig");
const tools = @import("tools.zig");
const fontpick = @import("fontpick.zig");
const findbar = @import("findbar.zig");
const paint = @import("paint.zig");
const app_view = @import("../view.zig");
const fx = @import("../fx.zig");
const motion = @import("../../motion.zig");
const topbar = @import("../topbar.zig");
const ui = motor.ui;
const DocState = state_mod.DocState;

const bar_w: f32 = 168;
const button_h: f32 = 32;
const bar_text: u32 = 0xE8F4FA;
const active_bg: u32 = 0xFF1F5C8E;
const divider: u32 = 0xFF2B5F88;

// ---- motion --------------------------------------------------------------
// Same feel as the board's toolbar: buttons lift on hover, sink on press and
// bounce back; "on" layers pop in; tints and icon colors move on springs.

fn buttonStyle(on: ?*ui.Store(bool)) fx.HoverStyle {
    return .{
        .hover_bg = 0xFF000000 | app_view.chat_attach_hover_bg,
        .press_bg = 0xFF163F62,
        .fg = 0xFF000000 | bar_text,
        .hover_fg = 0xFFFFFFFF,
        .on_fg = 0xFFFFFFFF,
        .hover_scale = 1.06,
        .press_scale = 0.9,
        .on = on,
    };
}

const indicator_pop: fx.PresenceOpts = .{
    .from_scale = 0.6,
    .enter = motion.springs.bouncy,
    .exit = motion.SpringConfig.of(0.16, 0),
};

/// The live and the dimmed "Quitar hoja" cross-fade in one slot.
const swap_in: fx.PresenceOpts = .{
    .from_scale = 0.94,
    .enter = motion.SpringConfig.of(0.3, 0.2),
    .exit = motion.SpringConfig.of(0.16, 0),
};

const svg_head = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" />";

fn icon(comptime paths: []const u8) []const u8 {
    return svg_head ++ paths ++ "</svg>";
}

const bold_svg = icon("<path d=\"M7 5h6a3.5 3.5 0 0 1 0 7h-6z\" /><path d=\"M13 12h1a3.5 3.5 0 0 1 0 7h-7v-7\" />");
const italic_svg = icon("<path d=\"M11 5l6 0\" /><path d=\"M7 19l6 0\" /><path d=\"M14 5l-4 14\" />");
const underline_svg = icon("<path d=\"M7 5v5a5 5 0 0 0 10 0v-5\" /><path d=\"M5 19h14\" />");
const align_svgs = [_][]const u8{
    icon("<path d=\"M4 6l16 0\" /><path d=\"M4 12l10 0\" /><path d=\"M4 18l14 0\" />"),
    icon("<path d=\"M4 6l16 0\" /><path d=\"M8 12l8 0\" /><path d=\"M6 18l12 0\" />"),
    icon("<path d=\"M4 6l16 0\" /><path d=\"M10 12l10 0\" /><path d=\"M6 18l14 0\" />"),
    icon("<path d=\"M4 6l16 0\" /><path d=\"M4 12l16 0\" /><path d=\"M4 18l16 0\" />"),
};
const align_tips = [_][2][]const u8{
    .{ "Alinear a la izquierda", "Ctrl+L" },
    .{ "Centrar", "Ctrl+E" },
    .{ "Alinear a la derecha", "Ctrl+R" },
    .{ "Justificar", "Ctrl+J" },
};
const strike_svg = icon("<path d=\"M5 12l14 0\" /><path d=\"M16 6.5a4 2 0 0 0 -4 -1.5h-1a3.5 3.5 0 0 0 0 7h2a3.5 3.5 0 0 1 0 7h-1.5a4 2 0 0 1 -4 -1.5\" />");
const undo_svg = icon("<path d=\"M9 14l-4 -4l4 -4\" /><path d=\"M5 10h11a4 4 0 1 1 0 8h-1\" />");
const redo_svg = icon("<path d=\"M15 14l4 -4l-4 -4\" /><path d=\"M19 10h-11a4 4 0 1 0 0 8h1\" />");
const search_svg = icon("<path d=\"M10 10m-7 0a7 7 0 1 0 14 0a7 7 0 1 0 -14 0\" /><path d=\"M21 21l-6 -6\" />");
const index_svg = icon("<path d=\"M13 5h8\" /><path d=\"M13 9h5\" /><path d=\"M13 15h8\" /><path d=\"M13 19h5\" /><path d=\"M3 4m0 1a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v4a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1z\" /><path d=\"M3 14m0 1a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v4a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1z\" />");
const color_svg = icon("<path d=\"M9 15v-7a3 3 0 0 1 6 0v7\" /><path d=\"M9 11h6\" /><path d=\"M5 19h14\" stroke-width=\"3\" />");
const bullets_svg = icon("<path d=\"M9 6l11 0\" /><path d=\"M9 12l11 0\" /><path d=\"M9 18l11 0\" /><path d=\"M5 6l0 .01\" /><path d=\"M5 12l0 .01\" /><path d=\"M5 18l0 .01\" />");
const numbers_svg = icon("<path d=\"M11 6h9\" /><path d=\"M11 12h9\" /><path d=\"M12 18h8\" /><path d=\"M4 16a2 2 0 1 1 4 0c0 .591 -.5 1 -1 1.5l-3 2.5h4\" /><path d=\"M6 10v-6l-2 2\" />");
const outdent_svg = icon("<path d=\"M20 6l-7 0\" /><path d=\"M20 12l-9 0\" /><path d=\"M20 18l-7 0\" /><path d=\"M8 8l-4 4l4 4\" />");
const indent_svg = icon("<path d=\"M20 6l-11 0\" /><path d=\"M20 12l-7 0\" /><path d=\"M20 18l-11 0\" /><path d=\"M4 8l4 4l-4 4\" />");
const spacing_svg = icon("<path d=\"M3 8l3 -3l3 3\" /><path d=\"M3 16l3 3l3 -3\" /><path d=\"M6 5l0 14\" /><path d=\"M13 6l7 0\" /><path d=\"M13 12l7 0\" /><path d=\"M13 18l7 0\" />");
const break_svg = icon("<path d=\"M14 3v4a1 1 0 0 0 1 1h4\" /><path d=\"M19 18v1a2 2 0 0 1 -2 2h-10a2 2 0 0 1 -2 -2v-1\" /><path d=\"M3 14h3m4.5 0h3m4.5 0h3\" /><path d=\"M5 10v-5a2 2 0 0 1 2 -2h7l5 5v2\" />");
const minus_svg = icon("<path d=\"M5 12l14 0\" />");
const plus_svg = icon("<path d=\"M12 5l0 14\" /><path d=\"M5 12l14 0\" />");
const photo_svg = icon("<path d=\"M15 8h.01\" /><path d=\"M3 6a3 3 0 0 1 3 -3h12a3 3 0 0 1 3 3v12a3 3 0 0 1 -3 3h-12a3 3 0 0 1 -3 -3v-12z\" /><path d=\"M3 16l5 -5c.928 -.893 2.072 -.893 3 0l5 5\" /><path d=\"M14 14l1 -1c.928 -.893 2.072 -.893 3 0l3 3\" />");
const page_plus_svg = icon("<path d=\"M14 3v4a1 1 0 0 0 1 1h4\" /><path d=\"M17 21h-10a2 2 0 0 1 -2 -2v-14a2 2 0 0 1 2 -2h7l5 5v11a2 2 0 0 1 -2 2z\" /><path d=\"M12 11l0 6\" /><path d=\"M9 14l6 0\" />");
const page_minus_svg = icon("<path d=\"M14 3v4a1 1 0 0 0 1 1h4\" /><path d=\"M17 21h-10a2 2 0 0 1 -2 -2v-14a2 2 0 0 1 2 -2h7l5 5v11a2 2 0 0 1 -2 2z\" /><path d=\"M9 14l6 0\" />");
const kind_labels = [_][]const u8{ "Normal", "Título 1", "Título 2", "Título 3" };

fn stateOf(ctx: ?*anyopaque) *DocState {
    return @ptrCast(@alignCast(ctx.?));
}

fn onKind(ctx: ?*anyopaque) void {
    const c: *state_mod.KindCtx = @ptrCast(@alignCast(ctx.?));
    c.state.setKind(c.kind);
}

fn onAlign(ctx: ?*anyopaque) void {
    const c: *state_mod.AlignCtx = @ptrCast(@alignCast(ctx.?));
    c.state.setAlign(c.alignment);
}

fn onBold(ctx: ?*anyopaque) void {
    stateOf(ctx).toggle(.{ .bold = true });
}

fn onItalic(ctx: ?*anyopaque) void {
    stateOf(ctx).toggle(.{ .italic = true });
}

fn onUnderline(ctx: ?*anyopaque) void {
    stateOf(ctx).toggle(.{ .underline = true });
}

fn onSmaller(ctx: ?*anyopaque) void {
    stateOf(ctx).stepSize(false);
}

fn onBigger(ctx: ?*anyopaque) void {
    stateOf(ctx).stepSize(true);
}

fn onAddPage(ctx: ?*anyopaque) void {
    stateOf(ctx).addPage();
}

fn onRemovePage(ctx: ?*anyopaque) void {
    stateOf(ctx).removePage();
}

fn barButton(a: std.mem.Allocator, content: *ui.Element, active: ?*ui.Store(bool), wide: bool) !*ui.Element {
    const button = try ui.button(a, "");
    _ = button.relative().h(ui.px(button_h)).rounded(8).colorHex(bar_text).keepFocus();
    // Wide buttons fill the bar's width: a smaller lift keeps them inside it.
    var style = buttonStyle(active);
    if (wide) {
        style.hover_scale = 1.025;
        style.press_scale = 0.96;
    }
    _ = try fx.hover(a, button, style);
    if (wide) {
        _ = button.px(10);
    } else {
        _ = button.w(ui.px(button_h));
    }
    if (active) |store| {
        const on = try ui.div(a);
        _ = on.absolute().inset(0).rounded(8).bgColor(ui.rgba(active_bg)).with(.{ .pointer = false });
        _ = try fx.presence(a, on, store, .block, indicator_pop);
        _ = button.children(&.{ on, content });
    } else {
        _ = button.children(&.{content});
    }
    return button;
}

fn iconButton(a: std.mem.Allocator, svg: []const u8, active: ?*ui.Store(bool)) !*ui.Element {
    const ic = try ui.svg(a, svg);
    _ = ic.w(ui.px(18)).h(ui.px(18)).relative();
    return barButton(a, ic, active, false);
}

fn textButton(a: std.mem.Allocator, label: []const u8, active: ?*ui.Store(bool)) !*ui.Element {
    const t = try ui.textNode(a, label);
    _ = t.fontSize(13).fontWeight(700).relative();
    const b = try barButton(a, t, active, true);
    _ = b.wFull().with(.{ .justify = .start });
    return b;
}

fn labelButton(a: std.mem.Allocator, svg: []const u8, label: []const u8) !*ui.Element {
    const ic = try ui.svg(a, svg);
    _ = ic.w(ui.px(18)).h(ui.px(18)).flexShrink(0);
    const t = try ui.textNode(a, label);
    _ = t.fontSize(13).fontWeight(700);
    const row = try ui.div(a);
    _ = row.flex().itemsCenter().gap(7).relative().children(&.{ ic, t });
    const b = try barButton(a, row, null, true);
    _ = b.wFull().with(.{ .justify = .start });
    return b;
}

fn iconRow(a: std.mem.Allocator, kids: []const *ui.Element) !*ui.Element {
    const r = try ui.div(a);
    _ = r.wFull().flex().itemsCenter().justifyCenter().gap(4).children(kids);
    return r;
}

fn sep(a: std.mem.Allocator) !*ui.Element {
    const line = try ui.div(a);
    _ = line.wFull().h(ui.px(1)).bgColor(ui.rgba(divider));
    const d = try ui.div(a);
    _ = d.wFull().h(ui.px(13)).flexShrink(0).flex().itemsCenter().px(4).children(&.{line});
    return d;
}

fn tipIcon(a: std.mem.Allocator, svg: []const u8, active: ?*ui.Store(bool), f: *const fn (?*anyopaque) void, ctx: ?*anyopaque, label: []const u8, keys: []const u8) !*ui.Element {
    const b = try iconButton(a, svg, active);
    _ = b.on_click_fn(f, ctx);
    return tools.withTip(a, b, button_h, label, keys);
}

fn valueBox(a: std.mem.Allocator, store: *ui.Store([]const u8), w: f32) !*ui.Element {
    const t = try ui.textStore([]const u8, a, store, "", "");
    _ = t.fontSize(13).fontWeight(700).colorHex(bar_text);
    const box = try ui.div(a);
    _ = box.w(ui.px(w)).h(ui.px(button_h)).flexShrink(0).flex().itemsCenter().justifyCenter().rounded(6)
        .bgColor(ui.rgba(app_view.chat_box_bg)).children(&.{t});
    return box;
}

const color_top: f32 = topbar.height + 6 + 10 + 3 * (button_h + 5);

pub fn build(a: std.mem.Allocator, s: *DocState) !*ui.Element {
    var kinds: [4]*ui.Element = undefined;
    for (&kinds, 0..) |*k, i| {
        k.* = try textButton(a, kind_labels[i], &s.kind_on[i]);
        _ = k.*.on_click_fn(onKind, &s.kind_ctx[i]);
    }
    const top_row = try iconRow(a, &.{
        try tipIcon(a, undo_svg, null, tools.onUndo, s, "Deshacer", "Ctrl+Z"),
        try tipIcon(a, redo_svg, null, tools.onRedo, s, "Rehacer", "Ctrl+Y"),
        try tipIcon(a, search_svg, null, tools.onFind, s, "Buscar y reemplazar", "Ctrl+F"),
        try tipIcon(a, index_svg, null, tools.onIndex, s, "Insertar o actualizar índice", ""),
    });
    const size_row = try iconRow(a, &.{
        try tipIcon(a, minus_svg, null, onSmaller, s, "Achicar letra", "Ctrl+["),
        try valueBox(a, &s.size_label, 34),
        try tipIcon(a, plus_svg, null, onBigger, s, "Agrandar letra", "Ctrl+]"),
        try tipIcon(a, color_svg, &s.color_open, tools.onColorToggle, s, "Color del texto", ""),
    });
    const style_row = try iconRow(a, &.{
        try tipIcon(a, bold_svg, &s.bold_on, onBold, s, "Negrita", "Ctrl+B"),
        try tipIcon(a, italic_svg, &s.italic_on, onItalic, s, "Cursiva", "Ctrl+I"),
        try tipIcon(a, underline_svg, &s.underline_on, onUnderline, s, "Subrayado", "Ctrl+U"),
        try tipIcon(a, strike_svg, &s.strike_on, tools.onStrike, s, "Tachado", "Ctrl+Shift+X"),
    });
    var aligns: [4]*ui.Element = undefined;
    for (&aligns, 0..) |*al, i| {
        al.* = try tipIcon(a, align_svgs[i], &s.align_on[i], onAlign, &s.align_ctx[i], align_tips[i][0], align_tips[i][1]);
    }
    const list_row = try iconRow(a, &.{
        try tipIcon(a, bullets_svg, &s.list_on[0], tools.onBullets, s, "Viñetas", "Ctrl+Shift+L"),
        try tipIcon(a, numbers_svg, &s.list_on[1], tools.onNumbers, s, "Numeración", "Ctrl+Shift+D"),
        try tipIcon(a, outdent_svg, null, tools.onOutdent, s, "Reducir sangría", "Ctrl+Shift+M"),
        try tipIcon(a, indent_svg, null, tools.onIndent, s, "Aumentar sangría", "Ctrl+M"),
    });
    const extra_row = try iconRow(a, &.{
        try tipIcon(a, spacing_svg, null, tools.onSpacing, s, "Interlineado", ""),
        try valueBox(a, &s.spacing_label, 40),
        try tipIcon(a, break_svg, null, tools.onPageBreak, s, "Salto de página", "Ctrl+Enter"),
        try tipIcon(a, photo_svg, null, input.onPickImage, s, "Insertar imagen", ""),
    });
    const add_page = try labelButton(a, page_plus_svg, "Agregar hoja");
    _ = add_page.on_click_fn(onAddPage, s);
    const remove_page = try labelButton(a, page_minus_svg, "Quitar hoja");
    _ = remove_page.on_click_fn(onRemovePage, s);
    const remove_off = try ui.div(a);
    _ = remove_off.wFull().h(ui.px(button_h)).px(10).flex().itemsCenter().gap(7).opacityBy(0.4).colorHex(bar_text);
    {
        const ic = try ui.svg(a, page_minus_svg);
        _ = ic.w(ui.px(18)).h(ui.px(18)).flexShrink(0);
        const t = try ui.textNode(a, "Quitar hoja");
        _ = t.fontSize(13).fontWeight(700);
        _ = remove_off.children(&.{ ic, t });
    }
    // The button already carries its hover motion, so its presence goes on
    // a wrapper (one motion per element).
    const remove_live = try ui.div(a);
    _ = remove_live.absolute().inset(0).flex().children(&.{remove_page});
    _ = remove_off.absolute().inset(0);
    _ = try fx.presence(a, remove_live, &s.remove_ok, .flex, swap_in);
    _ = try fx.presence(a, remove_off, &s.remove_off, .flex, swap_in);
    // Both live in one fixed slot, so the bar never changes height.
    const remove_slot = try ui.div(a);
    _ = remove_slot.relative().wFull().h(ui.px(button_h)).flexShrink(0).children(&.{ remove_off, remove_live });

    const bar = try ui.div(a);
    _ = bar.flexShrink(0).w(ui.px(bar_w)).p(10).flex().flexCol().gap(5).rounded(14)
        .bgColor(ui.rgba(app_view.chat_attach_bg)).border(1, app_view.chat_attach_border).keepFocus()
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 8, .blur = 22, .spread = -6, .color = ui.rgba(0x8C010810) } })
        .children(&.{
        top_row,    try fontpick.buildButton(a, s), size_row,                style_row,
        try sep(a), kinds[0],                       kinds[1],                kinds[2],
        kinds[3],   try sep(a),                     try iconRow(a, &aligns), list_row,
        extra_row,  try sep(a),                     add_page,                remove_slot,
    });

    const canvas = try ui.canvas(a);
    _ = canvas.hFull().flex1().minW(ui.px(0)).cursorIbeam()
        .paintCanvasText(paint.paint, s, true)
        .textSink(input.sink(s));

    const side = try ui.div(a);
    _ = side.flexShrink(0).hFull().p4(topbar.height + 6, 0, 12, 12).children(&.{bar});

    const canvas_box = try ui.div(a);
    _ = canvas_box.flex1().hFull().minW(ui.px(0)).flex().p4(topbar.height, 0, 0, 0).children(&.{canvas});

    const root = try ui.div(a);
    _ = root.relative().flex1().hFull().minW(ui.px(0)).flex().children(&.{
        side,
        canvas_box,
        try fontpick.buildPopover(a, s),
        try tools.buildColorPopover(a, s, color_top),
        try findbar.build(a, s),
    });
    return root;
}
