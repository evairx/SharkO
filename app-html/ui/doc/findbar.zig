const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const find = @import("find.zig");
const app_view = @import("../view.zig");
const fx = @import("../fx.zig");
const motion = @import("../../motion.zig");
const ui = motor.ui;
const w = motor.win32;
const DocState = state_mod.DocState;

const bar_w: f32 = 400;
const button_h: f32 = 30;
const bar_text: u32 = 0xE8F4FA;
const label_text: u32 = 0x9CC3DD;
const max_prefill: usize = 120;

const bar_in: fx.PresenceOpts = .{
    .from_scale = 0.96,
    .enter = motion.SpringConfig.of(0.32, 0.14),
    .exit = motion.SpringConfig.of(0.18, 0),
};

const tip_in: fx.PresenceOpts = .{
    .from_scale = 0.9,
    .enter = motion.SpringConfig.of(0.22, 0.2),
    .exit = motion.SpringConfig.of(0.12, 0),
};

const svg_head = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" />";

fn icon(comptime paths: []const u8) []const u8 {
    return svg_head ++ paths ++ "</svg>";
}

const up_svg = icon("<path d=\"M6 15l6 -6l6 6\" />");
const down_svg = icon("<path d=\"M6 9l6 6l6 -6\" />");
const close_svg = icon("<path d=\"M18 6l-12 12\" /><path d=\"M6 6l12 12\" />");
const search_svg = icon("<path d=\"M3 10a7 7 0 1 0 14 0a7 7 0 1 0 -14 0\" /><path d=\"M21 21l-6 -6\" />");
const replace_svg = icon("<path d=\"M3 4a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v4a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1z\" /><path d=\"M15 16a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v4a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1z\" /><path d=\"M21 11v-3a2 2 0 0 0 -2 -2h-6l3 3m0 -6l-3 3\" /><path d=\"M3 13v3a2 2 0 0 0 2 2h6l-3 -3m0 6l3 -3\" />");

const Tip = struct { s: *DocState, text: []const u8 };

fn stateOf(ctx: ?*anyopaque) *DocState {
    return @ptrCast(@alignCast(ctx.?));
}

fn shiftDown() bool {
    return (@as(u16, @bitCast(w.GetKeyState(w.VK_SHIFT))) & 0x8000) != 0;
}

fn onQuery(text: []const u8, ctx: ?*anyopaque) void {
    find.setQuery(stateOf(ctx), text);
}

fn onQuerySubmit(_: []const u8, ctx: ?*anyopaque) void {
    find.next(stateOf(ctx), !shiftDown());
}

fn onReplacement(text: []const u8, ctx: ?*anyopaque) void {
    stateOf(ctx).find.setReplacement(text);
}

fn onReplaceSubmit(_: []const u8, ctx: ?*anyopaque) void {
    find.replaceOne(stateOf(ctx));
}

fn onPrev(ctx: ?*anyopaque) void {
    find.next(stateOf(ctx), false);
}

fn onNext(ctx: ?*anyopaque) void {
    find.next(stateOf(ctx), true);
}

fn onClose(ctx: ?*anyopaque) void {
    closeBar(stateOf(ctx));
}

fn onReplaceOne(ctx: ?*anyopaque) void {
    find.replaceOne(stateOf(ctx));
}

fn onReplaceAll(ctx: ?*anyopaque) void {
    _ = find.replaceAll(stateOf(ctx));
}

fn onTipHover(hovered: bool, ctx: ?*anyopaque) void {
    const t: *Tip = @ptrCast(@alignCast(ctx.?));
    if (hovered) t.s.find.tip_label.set(t.text);
    t.s.find.tip_shown.set(hovered);
}

fn prefill(s: *DocState) ?[]const u8 {
    if (!s.hasSel()) return null;
    const r = s.sel();
    if (r[0].block != r[1].block) return null;
    const t = s.doc.block(r[0].block).text.items[r[0].off..r[1].off];
    if (t.len == 0 or t.len > max_prefill) return null;
    for (t) |c| {
        if (c < 0x20 or c == model.image_char) return null;
    }
    return t;
}

pub fn openBar(s: *DocState, with_replace: bool) void {
    _ = with_replace;
    const f = &s.find;
    if (!f.inited) return;
    if (prefill(s)) |text| {
        f.setQuery(text);
        if (f.query_input) |el| _ = el.value(f.query.items);
    }
    f.open.set(true);
    find.search(s);
}

pub fn closeBar(s: *DocState) void {
    const f = &s.find;
    if (!f.inited) return;
    f.open.set(false);
    f.tip_shown.set(false);
    find.clear(s);
}

fn tip(a: std.mem.Allocator, s: *DocState, el: *ui.Element, text: []const u8) !*ui.Element {
    const t = try a.create(Tip);
    t.* = .{ .s = s, .text = text };
    return el.on_hover_fn(onTipHover, t);
}

fn buttonStyle(wide: bool) fx.HoverStyle {
    return .{
        .hover_bg = 0xFF000000 | app_view.chat_attach_hover_bg,
        .press_bg = 0xFF163F62,
        .fg = 0xFF000000 | bar_text,
        .hover_fg = 0xFFFFFFFF,
        .hover_scale = if (wide) 1.03 else 1.08,
        .press_scale = if (wide) 0.95 else 0.88,
    };
}

fn iconButton(a: std.mem.Allocator, svg: []const u8) !*ui.Element {
    const ic = try ui.svg(a, svg);
    _ = ic.w(ui.px(17)).h(ui.px(17)).relative();
    const b = try ui.button(a, "");
    _ = b.relative().w(ui.px(button_h)).h(ui.px(button_h)).flexShrink(0).rounded(8).colorHex(bar_text).keepFocus();
    _ = try fx.hover(a, b, buttonStyle(false));
    _ = b.children(&.{ic});
    return b;
}

fn textButton(a: std.mem.Allocator, label: []const u8) !*ui.Element {
    const t = try ui.textNode(a, label);
    _ = t.fontSize(12).fontWeight(700).relative();
    const b = try ui.button(a, "");
    _ = b.relative().h(ui.px(button_h)).px(9).flexShrink(0).rounded(8).colorHex(bar_text).keepFocus()
        .bgColor(ui.rgba(app_view.chat_box_bg)).border(1, app_view.chat_box_border);
    _ = try fx.hover(a, b, buttonStyle(true));
    _ = b.children(&.{t});
    return b;
}

fn field(a: std.mem.Allocator, svg: []const u8, input: *ui.Element) !*ui.Element {
    const ic = try ui.svg(a, svg);
    _ = ic.w(ui.px(15)).h(ui.px(15)).flexShrink(0).colorHex(app_view.chat_placeholder);
    _ = input.multiline(false).rows(1).flex1().minW(ui.px(0))
        .bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 }).colorHex(app_view.chat_input_text)
        .placeholderColorHex(app_view.chat_placeholder).fontSize(14).lineHeightMul(1.35);
    const box = try ui.div(a);
    _ = box.flex1().minW(ui.px(0)).h(ui.px(button_h + 2)).px(9).flex().itemsCenter().gap(7).rounded(8)
        .bgColor(ui.rgba(app_view.chat_box_bg)).border(1, app_view.chat_box_border).children(&.{ ic, input });
    return box;
}

fn row(a: std.mem.Allocator, kids: []const *ui.Element) !*ui.Element {
    const r = try ui.div(a);
    _ = r.wFull().flex().itemsCenter().gap(6).children(kids);
    return r;
}

pub fn build(a: std.mem.Allocator, s: *DocState) !*ui.Element {
    const f = &s.find;

    const query = try ui.inputText(a);
    _ = query.placeholder("Buscar en el documento").on_change_fn(onQuery, s).on_submit_fn(onQuerySubmit, s);
    if (f.query.items.len > 0) _ = query.value(f.query.items);
    f.query_input = query;

    const count = try ui.textStore([]const u8, a, &f.count_label, "", "");
    _ = count.fontSize(12).fontWeight(700).colorHex(label_text);
    const count_box = try ui.div(a);
    _ = count_box.w(ui.px(86)).flexShrink(0).flex().itemsCenter().justifyCenter().children(&.{count});

    const prev = try tip(a, s, try iconButton(a, up_svg), "Anterior  ·  Shift+Enter");
    _ = prev.on_click_fn(onPrev, s);
    const next = try tip(a, s, try iconButton(a, down_svg), "Siguiente  ·  Enter");
    _ = next.on_click_fn(onNext, s);
    const close = try tip(a, s, try iconButton(a, close_svg), "Cerrar  ·  Esc");
    _ = close.on_click_fn(onClose, s);

    const replacement = try ui.inputText(a);
    _ = replacement.placeholder("Reemplazar con").on_change_fn(onReplacement, s).on_submit_fn(onReplaceSubmit, s);
    if (f.replacement.items.len > 0) _ = replacement.value(f.replacement.items);
    f.replace_input = replacement;

    const one = try tip(a, s, try textButton(a, "Reemplazar"), "Reemplazar el resultado marcado y pasar al siguiente");
    _ = one.on_click_fn(onReplaceOne, s);
    const all = try tip(a, s, try textButton(a, "Reemplazar todo"), "Reemplazar todos los resultados de una vez");
    _ = all.on_click_fn(onReplaceAll, s);

    const bar = try ui.div(a);
    _ = bar.wFull().p(10).flex().flexCol().gap(8).rounded(14)
        .bgColor(ui.rgba(app_view.chat_attach_bg)).border(1, app_view.chat_attach_border)
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 8, .blur = 22, .spread = -6, .color = ui.rgba(0x8C010810) } })
        .children(&.{
        try row(a, &.{ try field(a, search_svg, query), count_box, prev, next, close }),
        try row(a, &.{ try field(a, replace_svg, replacement), one, all }),
    });

    const tip_text = try ui.textStore([]const u8, a, &f.tip_label, "", "");
    _ = tip_text.fontSize(12).fontWeight(700).colorHex(0xFFFFFF);
    const tip_box = try ui.div(a);
    _ = tip_box.px(12).py(7).rounded(9).bgColor(ui.rgba(0xF0061B2E)).with(.{ .pointer = false }).children(&.{tip_text});
    _ = try fx.presence(a, tip_box, &f.tip_shown, .flex, tip_in);
    const tip_row = try ui.div(a);
    _ = tip_row.wFull().flex().with(.{ .justify = .end }).with(.{ .pointer = false }).children(&.{tip_box});

    const root = try ui.div(a);
    _ = root.absolute().top(64).right(24).w(ui.px(bar_w)).flex().flexCol().gap(8).z(20).children(&.{ bar, tip_row });
    _ = try fx.presence(a, root, &f.open, .flex, bar_in);
    return root;
}
