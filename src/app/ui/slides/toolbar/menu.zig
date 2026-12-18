const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const fx = @import("../../fx.zig");
const motion = @import("../../../motion.zig");
const kit = @import("../kit.zig");
const palette = @import("palette.zig");
const actions = @import("actions.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

const cross_svg = kit.icon("<path d=\"M5 19l14 -14\" />");

pub const width: f32 = 6 * 30 + 24;

fn onColor(ctx: ?*anyopaque) void {
    const p: *actions.Pick = @ptrCast(@alignCast(ctx.?));
    actions.applyColor(p.s, p.s.bar.menu, palette.colors[p.i]);
}

fn onGradient(ctx: ?*anyopaque) void {
    const p: *actions.Pick = @ptrCast(@alignCast(ctx.?));
    actions.applyGradient(p.s, p.i);
}

fn onWidth(ctx: ?*anyopaque) void {
    const p: *actions.Pick = @ptrCast(@alignCast(ctx.?));
    actions.applyWidth(p.s, p.i);
}

fn onTurn(ctx: ?*anyopaque) void {
    actions.turnGradient(actions.of(ctx));
}

fn chipButton(a: std.mem.Allocator, chip: *ui.Element) !*ui.Element {
    const b = try ui.button(a, "");
    _ = b.relative().w(ui.px(28)).h(ui.px(28)).flexShrink(0).rounded(7).flex().itemsCenter().justifyCenter().keepFocus().children(&.{chip});
    var st = kit.buttonStyle(null);
    st.hover_scale = 1.14;
    st.press_scale = 0.84;
    _ = try fx.hover(a, b, st);
    return b;
}

fn swatch(a: std.mem.Allocator, argb: u32) !*ui.Element {
    const chip = try ui.div(a);
    _ = chip.relative().w(ui.px(20)).h(ui.px(20)).rounded(6);
    if (argb == 0) {
        const cross = try ui.svg(a, cross_svg);
        _ = cross.w(ui.px(18)).h(ui.px(18)).colorHex(0xE03131);
        _ = chip.bgColor(ui.rgba(0xFFFFFFFF)).border(1, 0xFF9DB3C7).flex().itemsCenter().justifyCenter().children(&.{cross});
    } else {
        _ = chip.bgColor(ui.rgba(argb)).border(1, 0x40FFFFFF);
    }
    return chipButton(a, chip);
}

fn gradientChip(a: std.mem.Allocator, g: [2]u32) !*ui.Element {
    const mid = palette.mix(g[0], g[1]);
    const l = try ui.div(a);
    _ = l.w(ui.px(7)).hFull().bgColor(ui.rgba(g[0])).with(.{ .radius = .{ .tl = 6, .tr = 0, .br = 0, .bl = 6 } });
    const m = try ui.div(a);
    _ = m.w(ui.px(6)).hFull().bgColor(ui.rgba(mid));
    const r = try ui.div(a);
    _ = r.w(ui.px(7)).hFull().bgColor(ui.rgba(g[1])).with(.{ .radius = .{ .tl = 0, .tr = 6, .br = 6, .bl = 0 } });
    const chip = try ui.div(a);
    _ = chip.relative().w(ui.px(20)).h(ui.px(20)).flex().children(&.{ l, m, r });
    return chipButton(a, chip);
}

fn grid(a: std.mem.Allocator, kids: []const *ui.Element) !*ui.Element {
    const g = try ui.div(a);
    _ = g.flex().with(.{ .wrap = true }).gap(2).w(ui.px(6 * 30)).children(kids);
    return g;
}

pub fn build(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    var chips: [palette.colors.len]*ui.Element = undefined;
    for (&chips, 0..) |*c, i| {
        const p = try a.create(actions.Pick);
        p.* = .{ .s = s, .i = @intCast(i) };
        c.* = (try swatch(a, palette.colors[i])).on_click_fn(onColor, p);
    }
    var grads: [palette.gradients.len]*ui.Element = undefined;
    for (&grads, 0..) |*c, i| {
        const p = try a.create(actions.Pick);
        p.* = .{ .s = s, .i = @intCast(i) };
        c.* = try kit.tip(a, s, (try gradientChip(a, palette.gradients[i])).on_click_fn(onGradient, p), "Relleno con degradado");
    }
    var widths: [palette.widths.len]*ui.Element = undefined;
    for (&widths, 0..) |*c, i| {
        const p = try a.create(actions.Pick);
        p.* = .{ .s = s, .i = @intCast(i) };
        c.* = (try kit.textButton(a, palette.width_labels[i], null)).on_click_fn(onWidth, p);
    }
    const turn = try kit.tip(a, s, (try kit.wideButton(a, kit.svg_rotate, "Girar degradado")).on_click_fn(onTurn, s), "Gira el degradado 45°; después de una vuelta pasa a radial");

    const title = try ui.textStore([]const u8, a, &s.bar.menu_title, "", "");
    _ = title.fontSize(11).fontWeight(700).colorHex(kit.label);
    const grad_box = try ui.div(a);
    _ = grad_box.flexCol().gap(6).children(&.{ try kit.caption(a, "Degradado"), try grid(a, &grads), turn });
    try ui.displayStore(a, grad_box, &s.bar.grad_shown, .flex, .none);
    const width_row = try ui.div(a);
    _ = width_row.flex().gap(2).children(&widths);
    const width_box = try ui.div(a);
    _ = width_box.flexCol().gap(6).children(&.{ try kit.caption(a, "Grosor del borde"), width_row });
    try ui.displayStore(a, width_box, &s.bar.width_shown, .flex, .none);

    const p = try kit.darkShell(a);
    _ = p.absolute().left(0).top(0).w(ui.px(width)).p(12).flexCol().gap(10).z(9)
        .children(&.{ title, try grid(a, &chips), grad_box, width_box });
    try ui.positionStore(a, p, &s.bar.menu_pos);
    _ = try fx.presence(a, p, &s.bar.menu_shown, .flex, .{
        .from_scale = 0.92,
        .enter = motion.SpringConfig.of(0.3, 0.22),
        .exit = motion.SpringConfig.of(0.14, 0),
    });
    return p;
}
