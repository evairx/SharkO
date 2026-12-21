//! The window that says how to sign in to Antigravity (developer,
//! 2026-12-21): the user does it with `agy` in the terminal and opens SharkO
//! again. It shows when the card is pressed, or a message is sent, and the
//! CLI has no sign-in.

const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const fx = @import("fx.zig");
const view = @import("view.zig");
const ui_file = @import("../ui.zig");
const ui = motor.ui;
const AppState = app_state.AppState;

const card_w: f32 = 440;
const pad: f32 = 26;
const button_h: f32 = 38;
const step_px: f32 = 26;

const title = "Inicia sesión en Antigravity";
const about = "Para usar Antigravity en SharkO, primero inicia sesión con tu cuenta desde la terminal.";
const steps = [_][]const u8{
    "Cierra SharkO.",
    "Abre la terminal, escribe agy y presiona Enter.",
    "Sigue los pasos que aparecen hasta iniciar sesión.",
    "Vuelve a abrir SharkO y elige Antigravity.",
};
const label_close = "Cerrar SharkO";
const label_back = "Volver";

fn onClose(_: ?*anyopaque) void {
    motor.window.frame.request(.close);
}

fn onBack(ctx: ?*anyopaque) void {
    const state: *AppState = @ptrCast(@alignCast(ctx.?));
    state.agy_ui.sign_in_shown.set(false);
}

/// Keeps a click on the window or its dim from reaching what is behind.
fn onNothing(_: ?*anyopaque) void {}

fn step(a: std.mem.Allocator, index: usize) !*ui.Element {
    var buf: [4]u8 = undefined;
    const number = try ui.textNode(a, std.fmt.bufPrint(&buf, "{d}", .{index + 1}) catch "");
    _ = number.fontSize(13).fontWeight(900).colorHex(0xF4FAFF);
    const badge = try ui.div(a);
    _ = badge.w(ui.px(step_px)).h(ui.px(step_px)).flexShrink(0).rounded(999).flex().itemsCenter().justifyCenter()
        .bgColor(ui.rgba(ui_file.control_bg)).border(1, ui_file.control_border)
        .children(&.{number});
    const text = try ui.textNode(a, steps[index]);
    _ = text.fontSize(15).lineHeightMul(1.4).colorHex(0xE8F4FA);
    const text_box = try ui.div(a);
    _ = text_box.flex1().minW(ui.px(0)).children(&.{text});
    const row = try ui.div(a);
    _ = row.wFull().flex().itemsCenter().gap(12).children(&.{ badge, text_box });
    return row;
}

fn button(a: std.mem.Allocator, label: []const u8, main: bool, f: *const fn (?*anyopaque) void, ctx: ?*anyopaque) !*ui.Element {
    const text = try ui.textNode(a, label);
    _ = text.fontSize(14.5).fontWeight(700).colorHex(0xF4FAFF).with(.{ .pointer = false });
    const el = try ui.button(a, "");
    _ = el.h(ui.px(button_h)).flex1().rounded(999).flex().itemsCenter().justifyCenter()
        .bgColor(ui.rgba(if (main) view.chat_send_bg else ui_file.control_bg))
        .border(1, ui_file.control_border)
        .hover_of(&.{ .{ .bg = ui.rgba(if (main) 0xFF1C9BCF else ui_file.control_hover_bg) }, .{ .border = ui.border(1, ui_file.control_hover_border) } })
        .on_click_fn(f, ctx)
        .children(&.{text});
    return el;
}

pub fn build(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const heading = try ui.textNode(a, title);
    _ = heading.fontSize(21).fontWeight(900).colorHex(0xF4FAFF);
    const lead = try ui.textNode(a, about);
    _ = lead.fontSize(15).lineHeightMul(1.45).colorHex(0xB9D6EA);

    var rows: [steps.len]*ui.Element = undefined;
    for (&rows, 0..) |*row, i| row.* = try step(a, i);
    const list = try ui.div(a);
    _ = list.wFull().flexCol().gap(12).children(&rows);

    const back = try button(a, label_back, false, onBack, state);
    const close = try button(a, label_close, true, onClose, null);
    const actions = try ui.div(a);
    _ = actions.wFull().flex().gap(12).children(&.{ back, close });

    const card = try ui.div(a);
    _ = card.w(ui.px(card_w)).flexShrink(0).flexCol().gap(18)
        .padding(.{ .top = pad, .right = pad, .bottom = pad, .left = pad })
        .rounded(22).bgColor(ui.rgba(0xFF072138)).border(1, 0xFF1B4B72)
        .with(.{ .shadow = view.panel_shadow })
        .on_click_fn(onNothing, null).cursorArrow()
        .children(&.{ heading, lead, list, actions });
    _ = try fx.presence(a, card, &state.agy_ui.sign_in_shown, .flex, .{ .from_scale = 0.94 });

    const layer = try ui.div(a);
    _ = layer.absolute().inset(0).z(105).wFull().hFull().flex().itemsCenter().justifyCenter()
        .bgColor(ui.rgba(0x99020C18))
        .on_click_fn(onNothing, null).cursorArrow()
        .children(&.{card});
    _ = try fx.presence(a, layer, &state.agy_ui.sign_in_shown, .flex, .{ .from_scale = 1 });
    return layer;
}
