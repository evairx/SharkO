const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const input = @import("input.zig");
const paint = @import("paint.zig");
const app_view = @import("../view.zig");
const ui = motor.ui;
const DocState = state_mod.DocState;

const bar_h: f32 = 40;
const button_h: f32 = 30;
const bar_text: u32 = 0xE8F4FA;
const active_bg: u32 = 0xFF1F5C8E;
const divider: u32 = 0xFF2B5F88;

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

fn barButton(a: std.mem.Allocator, content: *ui.Element, active: ?*ui.Store(bool), wide: bool) !*ui.Element {
    const button = try ui.button(a, "");
    _ = button.relative().h(ui.px(button_h)).rounded(8).colorHex(bar_text).keepFocus()
        .hover_of(&.{.{ .bg = ui.rgba(app_view.chat_attach_hover_bg) }});
    if (wide) {
        _ = button.px(10);
    } else {
        _ = button.w(ui.px(button_h));
    }
    if (active) |store| {
        const on = try ui.div(a);
        _ = on.absolute().inset(0).rounded(8).bgColor(ui.rgba(active_bg)).with(.{ .pointer = false });
        try ui.displayStore(a, on, store, .block, .none);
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
    return barButton(a, t, active, true);
}

fn sep(a: std.mem.Allocator) !*ui.Element {
    const line = try ui.div(a);
    _ = line.w(ui.px(1)).h(ui.px(22)).bgColor(ui.rgba(divider));
    const d = try ui.div(a);
    _ = d.w(ui.px(9)).flexShrink(0).flex().justifyCenter().children(&.{line});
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
    const photo_icon = try ui.svg(a, photo_svg);
    _ = photo_icon.w(ui.px(18)).h(ui.px(18));
    const photo_text = try ui.textNode(a, "Imagen");
    _ = photo_text.fontSize(13).fontWeight(700);
    const photo_row = try ui.div(a);
    _ = photo_row.flex().itemsCenter().gap(6).relative().children(&.{ photo_icon, photo_text });
    const photo = try barButton(a, photo_row, null, true);
    _ = photo.on_click_fn(input.onPickImage, s);

    const bar = try ui.div(a);
    _ = bar.flexShrink(0).h(ui.px(bar_h)).px(6).flex().itemsCenter().gap(2).rounded(12)
        .bgColor(ui.rgba(app_view.chat_attach_bg)).border(1, app_view.chat_attach_border).keepFocus()
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 8, .blur = 22, .spread = -6, .color = ui.rgba(0x8C010810) } })
        .children(&.{
        kinds[0],  kinds[1],   kinds[2],   kinds[3],   try sep(a),
        bold,      italic,     underline,  try sep(a), smaller,
        size_box,  bigger,     try sep(a), aligns[0],  aligns[1],
        aligns[2], try sep(a), photo,
    });

    const canvas = try ui.canvas(a);
    _ = canvas.wFull().flex1().minH(ui.px(0)).cursorIbeam()
        .paintCanvasText(paint.paint, s, true)
        .textSink(input.sink(s));

    const root = try ui.div(a);
    _ = root.flex1().hFull().minW(ui.px(0)).flexCol().itemsCenter().gap(10).p4(12, 0, 0, 0)
        .children(&.{ bar, canvas });
    return root;
}
