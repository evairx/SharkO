//! Builds the QR menu (see `qr.zig`): the field, the shape grids, the
//! colors, the toggles and the mirrored eyes.

const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const style = motor.qr.style;
const fx = @import("../../fx.zig");
const kit = @import("../kit.zig");
const qr = @import("qr.zig");
const tb_state = @import("../toolbar/state.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;
const Target = tb_state.Target;
const Group = qr.Group;
const bodies = qr.bodies;
const frames = qr.frames;
const balls = qr.balls;
const grid_w = qr.grid_w;
const side_w = qr.side_w;
const menu_w = qr.menu_w;
const onPick = qr.onPick;
const onLike = qr.onLike;
const onClear = qr.onClear;
const onSwatch = qr.onSwatch;
const onMenu = qr.onMenu;
const onText = qr.onText;

fn optionGrid(a: std.mem.Allocator, s: *SlidesState, g: Group, comptime n: usize, names: [n][]const u8, on: *[n]ui.Store(bool), base: usize) !*ui.Element {
    const q = &s.frame.qr;
    var cells: [n]*ui.Element = undefined;
    for (0..n) |i| {
        const svg = switch (g) {
            .body => try style.iconBody(a, @enumFromInt(i)),
            .frame => try style.iconFrame(a, @enumFromInt(i)),
            else => try style.iconBall(a, @enumFromInt(i)),
        };
        q.picks[base + i] = .{ .s = s, .g = g, .i = i };
        const b = try kit.iconButton(a, svg, &on[i]);
        _ = b.on_click_fn(onPick, &q.picks[base + i]);
        cells[i] = try kit.tip(a, s, b, names[i], null);
    }
    const grid = try ui.div(a);
    _ = grid.w(ui.px(grid_w)).flex().gap(4).with(.{ .wrap = true }).children(&cells);
    return grid;
}

fn swatchRow(a: std.mem.Allocator, s: *SlidesState, i: usize, t: Target, text: []const u8) !*ui.Element {
    const q = &s.frame.qr;
    const dot = try ui.div(a);
    _ = dot.relative().w(ui.px(16)).h(ui.px(16)).flexShrink(0).rounded(999).border(1.5, 0xCCE8F4FA).with(.{ .pointer = false });
    try ui.motionStore(a, dot, &q.swatch[i]);
    const t_el = try ui.textNode(a, text);
    _ = t_el.fontSize(12).fontWeight(700).colorHex(kit.bar_text);
    const inner = try ui.div(a);
    _ = inner.flex().itemsCenter().gap(8).relative().children(&.{ dot, t_el });
    const b = try kit.barButton(a, inner, null, true);
    _ = b.wFull();
    q.swatches[i] = .{ .s = s, .t = t };
    _ = b.on_click_fn(onSwatch, &q.swatches[i]);
    return b;
}

fn toggleRow(a: std.mem.Allocator, s: *SlidesState, text: []const u8, on: *ui.Store(bool), f: *const fn (?*anyopaque) void) !*ui.Element {
    const t_el = try ui.textNode(a, text);
    _ = t_el.fontSize(12).fontWeight(700).relative();
    const b = try kit.barButton(a, t_el, on, true);
    _ = b.wFull();
    _ = kit.act(b, f, s);
    return b;
}

fn flipRow(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const q = &s.frame.qr;
    const base = bodies + frames + balls;
    var kids: [8]*ui.Element = undefined;
    var n: usize = 0;
    for (0..3) |e| {
        if (e > 0) {
            kids[n] = try kit.sep(a);
            n += 1;
        }
        for (0..2) |k| {
            const idx = base + e * 2 + k;
            q.picks[idx] = .{ .s = s, .g = if (k == 0) .flip_h else .flip_v, .i = e };
            const b = try kit.iconButton(a, if (k == 0) qr.svg_flip_h else qr.svg_flip_v, &q.flip_on[e][k]);
            _ = b.w(ui.px(30));
            _ = b.on_click_fn(onPick, &q.picks[idx]);
            const tip_text = try std.fmt.allocPrint(a, "Girar el ojo {s} en {s}", .{ qr.eye_names[e], if (k == 0) "horizontal" else "vertical" });
            kids[n] = try kit.tip(a, s, b, tip_text, null);
            n += 1;
        }
    }
    const row = try ui.div(a);
    _ = row.flex().itemsCenter().children(kids[0..n]);
    return row;
}

fn field(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const q = &s.frame.qr;
    const input = try ui.inputText(a);
    _ = input.placeholder("https://ejemplo.com, correo@ejemplo.com o +56 9...").on_change_fn(onText, s)
        .multiline(false).rows(1).flex1().minW(ui.px(0))
        .bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 }).colorHex(0xF0F9FF)
        .placeholderColorHex(0x7FA3BE).fontSize(13).lineHeightMul(1.35);
    q.input = input;
    const ic = try ui.svg(a, qr.svg_link);
    _ = ic.w(ui.px(15)).h(ui.px(15)).flexShrink(0).colorHex(kit.label);
    const chip_t = try ui.textStore([]const u8, a, &q.kind, "", "");
    _ = chip_t.fontSize(11).fontWeight(700).colorHex(0xFFFFFF);
    const chip = try ui.div(a);
    _ = chip.flexShrink(0).px(8).py(3).rounded(999).bgColor(ui.rgba(kit.active_bg)).with(.{ .pointer = false }).children(&.{chip_t});
    _ = try fx.presence(a, chip, &q.kind_shown, .flex, kit.indicator_pop);
    const box = try ui.div(a);
    _ = box.wFull().h(ui.px(kit.button_h + 4)).px(10).flex().itemsCenter().gap(8).rounded(9)
        .bgColor(ui.rgba(0xFF111B2C)).border(1, kit.dark_border).children(&.{ ic, input, chip });
    return box;
}

pub fn buildMenu(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const q = &s.frame.qr;
    const note = try ui.textStore([]const u8, a, &q.note, "", "");
    _ = note.fontSize(11).colorHex(kit.label);

    const left = try ui.div(a);
    _ = left.w(ui.px(grid_w)).flexShrink(0).flex().flexCol().gap(7).children(&.{
        try kit.caption(a, "Cuerpo"),
        try optionGrid(a, s, .body, bodies, qr.body_names, &q.body_on, 0),
        try kit.caption(a, "Marco de los ojos"),
        try optionGrid(a, s, .frame, frames, qr.frame_names, &q.frame_on, bodies),
        try kit.caption(a, "Centro de los ojos"),
        try optionGrid(a, s, .ball, balls, qr.ball_names, &q.ball_on, bodies + frames),
    });

    const eye_colors = try ui.div(a);
    _ = eye_colors.wFull().flex().flexCol().gap(4).children(&.{
        try swatchRow(a, s, 2, .qr_frame, "Marco de los ojos"),
        try swatchRow(a, s, 3, .qr_ball, "Centro de los ojos"),
    });
    try ui.displayStore(a, eye_colors, &q.eyes_own, .flex, .none);

    const right = try ui.div(a);
    _ = right.w(ui.px(side_w)).flexShrink(0).flex().flexCol().gap(4).children(&.{
        try kit.caption(a, "Colores"),
        try swatchRow(a, s, 0, .qr_body, "Cuerpo (color o degradado)"),
        try swatchRow(a, s, 1, .qr_bg, "Fondo"),
        try toggleRow(a, s, "Sin fondo", &q.clear_on, onClear),
        try toggleRow(a, s, "Ojos del color del cuerpo", &q.like_on, onLike),
        eye_colors,
        try kit.caption(a, "Girar los ojos"),
        try flipRow(a, s),
    });

    const cols = try ui.div(a);
    _ = cols.flex().gap(14).children(&.{ left, right });

    const head = try ui.div(a);
    _ = head.wFull().flex().itemsCenter().with(.{ .justify = .space_between }).children(&.{ try kit.caption(a, "Código QR"), note });

    const pop = try kit.darkShell(a);
    _ = pop.w(ui.px(menu_w)).p(12).flex().flexCol().gap(10).cursorArrow().children(&.{ head, try field(a, s), cols });
    _ = pop.on_click_fn(onMenu, s);
    _ = try fx.presence(a, pop, &q.open, .flex, kit.panel_in);
    const wrap = try ui.div(a);
    _ = wrap.absolute().left(0).bottom(8).z(30).flex().passThrough().children(&.{pop});
    try q.anchor.bindMenu(a, wrap);
    return wrap;
}
