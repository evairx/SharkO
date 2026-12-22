//! The first screen's message box: the chat's own box (chat_composer.zig,
//! developer, 2026-12-22: the same shape and border) in glass, with the mode
//! menu (Presentación, Documento, Planificación) as plain text and a chevron
//! next to the "+".

const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const attachments = @import("attachments.zig");
const chat_composer = @import("chat_composer.zig");
const chat_paste = @import("chat_paste.zig");
const drop_menu = @import("drop_menu.zig");
const fx = @import("fx.zig");
const view = @import("view.zig");
const ui_file = @import("../ui.zig");
const ui = motor.ui;
const AppState = app_state.AppState;

const font_size: f32 = 15;
const line_height: f32 = 1.4;
const mode_color: u32 = 0xF4FAFF;
const glass_bg: u32 = 0x9E071E38;
const glass_blur: f32 = 9;

const menu_pad: f32 = 6;
const row_px: f32 = 13;
const row_h: f32 = 42;
/// The menu hangs 10 px under the message box (whose bottom padding and
/// border end 11 px under the button row), its icons right under the first
/// letter of the mode.
const menu_top: f32 = chat_composer.button_size + 11 + 10;

const check_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12.5l4.5 4.5l9.5 -10" /></svg>
;

const chevron_down_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M6 9l6 6l6 -6" /></svg>
;

fn buildPlaceholder(a: std.mem.Allocator, text: *ui.Store([]const u8), shown: *ui.Store(bool)) !*ui.Element {
    const el = try ui.textStore([]const u8, a, text, "", "");
    _ = el.fontSize(font_size).lineHeightMul(line_height).colorHex(view.chat_placeholder);
    try ui.displayStore(a, el, shown, .block, .none);
    return el;
}

/// The text input and, over it while it is empty, the hint that types
/// itself.
fn buildText(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const input = try ui.inputText(a);
    _ = input.rows(1).placeholder("").wFull().minH(ui.px(40)).maxH(ui.px(168)).px(chat_composer.text_pad)
        .bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 }).colorHex(view.chat_input_text)
        .placeholderColorHex(view.chat_placeholder).fontSize(font_size).lineHeightMul(line_height)
        .scrollbarColorHex(0x143A57)
        .on_change_fn(AppState.onInputChange, state)
        .on_submit_fn(AppState.onSubmit, state)
        .on_paste_fn(chat_paste.onHomePaste, state);
    if (input.input_state) |is| is.underwater_effect = true;
    state.chat_input = input;

    const hint = try ui.div(a);
    _ = hint.absolute().top(0).left(chat_composer.text_pad).right(chat_composer.text_pad)
        .children(&.{
        try buildPlaceholder(a, &state.ppt_placeholder, &state.is_ppt),
        try buildPlaceholder(a, &state.docx_placeholder, &state.is_docx),
        try buildPlaceholder(a, &state.board_placeholder, &state.is_board),
    });
    try ui.displayStore(a, hint, &state.has_text, .none, .block);

    const area = try ui.div(a);
    _ = area.relative().wFull().minH(ui.px(40)).children(&.{ hint, input });
    return area;
}

const Option = struct {
    icon: []const u8,
    label: []const u8,
    pick: *const fn (?*anyopaque) void,
};

const options = [_]Option{
    .{ .icon = ui_file.ppt_icon_svg, .label = "Presentación", .pick = AppState.onSelectPpt },
    .{ .icon = ui_file.docx_icon_svg, .label = "Documento", .pick = AppState.onSelectDocx },
    .{ .icon = ui_file.board_icon_svg, .label = "Planificación", .pick = AppState.onSelectBoard },
};

fn buildOption(a: std.mem.Allocator, state: *AppState, index: usize) !drop_menu.Row {
    const option = options[index];
    const chosen = [options.len]*ui.Store(bool){ &state.is_ppt, &state.is_docx, &state.is_board };
    const icon = try ui.svg(a, option.icon);
    _ = icon.w(ui.px(19)).h(ui.px(19)).flexShrink(0).colorHex(0xFFFFFF).with(.{ .pointer = false });
    const label = try ui.textNode(a, option.label);
    _ = label.flexGrow(1).fontSize(14.5).colorHex(0xFFFFFF).with(.{ .pointer = false });
    const check = try ui.svg(a, check_svg);
    _ = check.w(ui.px(17)).h(ui.px(17)).flexShrink(0).colorHex(0xFFFFFF).with(.{ .pointer = false });
    try ui.displayStore(a, check, chosen[index], .block, .none);
    const button = try ui.button(a, "");
    _ = button.wFull().h(ui.px(row_h)).px(row_px).flex().itemsCenter().gap(11).with(.{ .justify = .start })
        .children(&.{ icon, label, check })
        .on_click_fn(option.pick, state);
    _ = try fx.hover(a, button, .{ .hover_scale = 1, .press_scale = 0.96 });
    return .{ .el = button, .chosen = chosen[index] };
}

fn buildModes(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const label = try ui.textStore([]const u8, a, &state.type_label, "", "");
    _ = label.fontSize(14.5).colorHex(mode_color).with(.{ .pointer = false });
    const chevron = try ui.svg(a, chevron_down_svg);
    _ = chevron.w(ui.px(18)).h(ui.px(18)).colorHex(mode_color).with(.{ .pointer = false });
    const trigger = try ui.button(a, "");
    _ = trigger.h(ui.px(chat_composer.button_size)).flex().itemsCenter().gap(4)
        .children(&.{ label, chevron })
        .on_hover_fn(AppState.onTriggerHover, state)
        .on_click_fn(AppState.onOpenMenu, state);
    try ui.motionStore(a, trigger, &state.trigger_motion);

    var rows: [options.len]drop_menu.Row = undefined;
    for (&rows, 0..) |*row, i| row.* = try buildOption(a, state, i);
    const menu = try drop_menu.build(a, &rows, &state.menu_open, .{
        .left = -(menu_pad + row_px),
        .top = menu_top,
        .w = 218,
        .h = 2 * menu_pad + row_h * options.len,
        .radius = 22,
        .pad = menu_pad,
        .row_h = row_h,
        .from_x = 78,
        .from_y = chat_composer.button_size + 2,
    });

    const dropdown = try ui.div(a);
    _ = dropdown.relative().z(20).flex().itemsCenter().children(&.{ trigger, menu })
        .on_click_fn(AppState.onControlsClick, state).cursorArrow();
    return dropdown;
}

pub fn build(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const left = try ui.div(a);
    _ = left.relative().z(20).flex().itemsCenter().gap(8)
        .children(&.{ try chat_composer.buildPlus(a, state, .home), try buildModes(a, state) });
    const box = try chat_composer.buildBox(a, try buildText(a, state), left, try chat_composer.buildRight(a, state, .home));
    // The chat box's shape and border, but see-through: a plain, soft glass
    // over the ocean and a light that runs along the border. Kept minimal: a
    // stronger glass looked like Windows Vista (developer, 2026-12-22).
    _ = box.relative()
        .bgColor(ui.rgba(glass_bg))
        .with(.{ .glass = .{ .blur = glass_blur, .specular = 0.42 } })
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 14, .blur = 64, .spread = -4, .color = ui.rgba(0x58010914) } })
        .on_hover_fn(AppState.onComposerHover, state)
        .on_click_fn(AppState.onComposerClick, state).cursorArrow()
        .on_pointer_move_fn(AppState.onComposerPointerMove, state);
    try ui.nativeGlowStore(a, box, &state.composer_glow);
    state.composer_elem = box;

    const files = try attachments.buildAttachmentPreview(a, state);
    const shell = try ui.div(a);
    _ = shell.wFull().maxW(ui.px(view.chat_content_max)).flexCol().gap(10).children(&.{ files, box });
    try ui.scaleStore(a, shell, &state.composer_scale);
    try ui.displayStore(a, shell, &state.composer_visible, .flex, .none);
    state.shell_elem = shell;
    return shell;
}
