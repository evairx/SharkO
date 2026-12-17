const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const input = @import("input.zig");
const paint = @import("paint.zig");
const app_view = @import("../view.zig");
const fx = @import("../fx.zig");
const motion = @import("../../motion.zig");
const topbar = @import("../topbar.zig");
const ui = motor.ui;
const DocState = state_mod.DocState;

const bar_w: f32 = 156;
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
};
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
    _ = r.wFull().flex().itemsCenter().justifyCenter().gap(6).children(kids);
    return r;
}

fn sep(a: std.mem.Allocator) !*ui.Element {
    const line = try ui.div(a);
    _ = line.wFull().h(ui.px(1)).bgColor(ui.rgba(divider));
    const d = try ui.div(a);
    _ = d.wFull().h(ui.px(13)).flexShrink(0).flex().itemsCenter().px(4).children(&.{line});
    return d;
}

pub fn build(a: std.mem.Allocator, s: *DocState) !*ui.Element {
    var kinds: [4]*ui.Element = undefined;
    for (&kinds, 0..) |*k, i| {
        k.* = try textButton(a, kind_labels[i], &s.kind_on[i]);
        _ = k.*.on_click_fn(onKind, &s.kind_ctx[i]);
    }
    const bold = try iconButton(a, bold_svg, &s.bold_on);
    _ = bold.on_click_fn(onBold, s);
    const italic = try iconButton(a, italic_svg, &s.italic_on);
    _ = italic.on_click_fn(onItalic, s);
    const underline = try iconButton(a, underline_svg, &s.underline_on);
    _ = underline.on_click_fn(onUnderline, s);
    const smaller = try iconButton(a, minus_svg, null);
    _ = smaller.on_click_fn(onSmaller, s);
    const size_text = try ui.textStore([]const u8, a, &s.size_label, "", "");
    _ = size_text.fontSize(13).fontWeight(700).colorHex(bar_text);
    const size_box = try ui.div(a);
    _ = size_box.w(ui.px(34)).h(ui.px(button_h)).flex().itemsCenter().justifyCenter().rounded(6)
        .bgColor(ui.rgba(app_view.chat_box_bg)).children(&.{size_text});
    const bigger = try iconButton(a, plus_svg, null);
    _ = bigger.on_click_fn(onBigger, s);
    var aligns: [3]*ui.Element = undefined;
    for (&aligns, 0..) |*al, i| {
        al.* = try iconButton(a, align_svgs[i], &s.align_on[i]);
        _ = al.*.on_click_fn(onAlign, &s.align_ctx[i]);
    }
    const photo = try labelButton(a, photo_svg, "Imagen");
    _ = photo.on_click_fn(input.onPickImage, s);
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
        kinds[0],                                        kinds[1],    kinds[2],
        kinds[3],                                        try sep(a),  try iconRow(a, &.{ bold, italic, underline }),
        try iconRow(a, &.{ smaller, size_box, bigger }), try sep(a),  try iconRow(a, &.{ aligns[0], aligns[1], aligns[2] }),
        try sep(a),                                      photo,       try sep(a),
        add_page,                                        remove_slot,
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
    _ = root.flex1().hFull().minW(ui.px(0)).flex().children(&.{ side, canvas_box });
    return root;
}
