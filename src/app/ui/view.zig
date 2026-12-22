const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const effects = @import("effects.zig");
const attachments = @import("attachments.zig");
const chat = @import("chat.zig");
const chat_list = @import("chat_list.zig");
const chat_refs = @import("chat_refs.zig");
const agent_questions = @import("agent_questions.zig");
const scene = @import("scene.zig");
const slides = @import("slides.zig");
const board = @import("board.zig");
const doc = @import("doc.zig");
const topbar = @import("topbar.zig");
const chat_fx = @import("chat_fx.zig");
const attachment_preview = @import("attachment_preview.zig");
const back_fade = @import("back_fade.zig");
const chat_resize = @import("chat_resize.zig");
const chat_composer = @import("chat_composer.zig");
const chat_paste = @import("chat_paste.zig");
const chat_scroll = @import("chat_scroll.zig");
const fx = @import("fx.zig");
const motion = @import("../motion.zig");
const panel_anim = @import("panel_anim.zig");
const agents = @import("agents.zig");
const agy_sign_in = @import("agy_sign_in.zig");
const agent_badge = @import("agent_badge.zig");
const ui_file = @import("../ui.zig");
const ui = motor.ui;
const AppState = app_state.AppState;
const paintOcean = scene.paintOcean;
const buildLoader = scene.buildLoader;
const buildVersion = scene.buildVersion;
const paintOceanFront = scene.paintOceanFront;
const paintTransition = scene.paintTransition;
const buildAttachmentPreview = attachments.buildAttachmentPreview;
const menu_open_y = effects.menu_open_y;
const menu_w = effects.menu_w;
const ppt_icon_svg = ui_file.ppt_icon_svg;
const docx_icon_svg = ui_file.docx_icon_svg;
const attach_icon = ui_file.attach_icon;
const attachment_count = ui_file.attachment_count;
const control_bg = ui_file.control_bg;
const control_border = ui_file.control_border;
const control_hover_bg = ui_file.control_hover_bg;
const control_hover_border = ui_file.control_hover_border;
const control_shadow = ui_file.control_shadow;

pub fn buildUi(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const chat_input = try ui.inputText(a);
    _ = chat_input.rows(2).placeholder("").wFull().minH(ui.px(48)).maxH(ui.px(172))
        .bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 }).colorHex(0xF0F9FF)
        .placeholderColorHex(0x799BB8).fontSize(16.5).lineHeightMul(1.5)
        .scrollbarColorHex(0x1E5685)
        .on_change_fn(AppState.onInputChange, state)
        .on_submit_fn(AppState.onSubmit, state)
        .on_paste_fn(chat_paste.onHomePaste, state);
    if (chat_input.input_state) |is| is.underwater_effect = true;
    state.chat_input = chat_input;

    const ppt_placeholder = try ui.textStore([]const u8, a, &state.ppt_placeholder, "", "");
    _ = ppt_placeholder.fontSize(16.5).lineHeightMul(1.5).colorHex(0x799BB8);
    try ui.displayStore(a, ppt_placeholder, &state.is_ppt, .block, .none);

    const docx_placeholder = try ui.textStore([]const u8, a, &state.docx_placeholder, "", "");
    _ = docx_placeholder.fontSize(16.5).lineHeightMul(1.5).colorHex(0x799BB8);
    try ui.displayStore(a, docx_placeholder, &state.is_docx, .block, .none);

    const board_placeholder = try ui.textStore([]const u8, a, &state.board_placeholder, "", "");
    _ = board_placeholder.fontSize(16.5).lineHeightMul(1.5).colorHex(0x799BB8);
    try ui.displayStore(a, board_placeholder, &state.is_board, .block, .none);

    const placeholder_overlay = try ui.div(a);
    _ = placeholder_overlay.absolute().top(0).left(0).right(0).fontSize(16.5).lineHeightMul(1.5)
        .colorHex(0x799BB8)
        .children(&.{ ppt_placeholder, docx_placeholder, board_placeholder });
    try ui.displayStore(a, placeholder_overlay, &state.has_text, .none, .block);

    const input_area = try ui.div(a);
    _ = input_area.relative().wFull().minH(ui.px(48)).children(&.{ placeholder_overlay, chat_input });

    const ppt_icon = try ui.svg(a, ppt_icon_svg);
    _ = ppt_icon.w(ui.px(16)).h(ui.px(16)).colorHex(0xDDF0FF);
    const ppt_icon_holder = try ui.div(a);
    _ = ppt_icon_holder.flex().itemsCenter().children(&.{ppt_icon});
    try ui.displayStore(a, ppt_icon_holder, &state.is_ppt, .flex, .none);

    const docx_icon = try ui.svg(a, docx_icon_svg);
    _ = docx_icon.w(ui.px(16)).h(ui.px(16)).colorHex(0xDDF0FF);
    const docx_icon_holder = try ui.div(a);
    _ = docx_icon_holder.flex().itemsCenter().children(&.{docx_icon});
    try ui.displayStore(a, docx_icon_holder, &state.is_docx, .flex, .none);

    const board_icon = try ui.svg(a, ui_file.board_icon_svg);
    _ = board_icon.w(ui.px(16)).h(ui.px(16)).colorHex(0xDDF0FF);
    const board_icon_holder = try ui.div(a);
    _ = board_icon_holder.flex().itemsCenter().children(&.{board_icon});
    try ui.displayStore(a, board_icon_holder, &state.is_board, .flex, .none);

    const selected_label = try ui.textStore([]const u8, a, &state.type_label, "", "");
    _ = selected_label.colorHex(0xF4FAFF).fontSize(13);

    const dropdown_arrow = try ui.svg(a,
        \\<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="m6 9 6 6 6-6"/></svg>
    );
    _ = dropdown_arrow.w(ui.px(14)).h(ui.px(14)).colorHex(0xBFE2FA);

    const dropdown_trigger = try ui.button(a, "");
    _ = dropdown_trigger.h(ui.px(34)).px(13).rounded(999)
        .bgColor(ui.rgba(control_bg)).border(1, control_border)
        .with(.{ .shadow = control_shadow })
        .colorHex(0xF4FAFF).fontSize(13).gap(7)
        .hover_of(&.{ .{ .bg = ui.rgba(control_hover_bg) }, .{ .border = ui.border(1, control_hover_border) } })
        .children(&.{ ppt_icon_holder, docx_icon_holder, board_icon_holder, selected_label, dropdown_arrow })
        .on_hover_fn(AppState.onTriggerHover, state)
        .on_click_fn(AppState.onOpenMenu, state);
    try ui.motionStore(a, dropdown_trigger, &state.trigger_motion);

    const ppt_option_icon = try ui.svg(a, ppt_icon_svg);
    _ = ppt_option_icon.w(ui.px(16)).h(ui.px(16)).colorHex(0xDDF0FF);
    const ppt_option_label = try ui.textNode(a, "Presentación");
    _ = ppt_option_label.fontSize(13).colorHex(0xFFFFFF);
    const ppt_option = try ui.button(a, "");
    _ = ppt_option.wFull().h(ui.px(36)).px(10).rounded(8).gap(9).with(.{ .justify = .start }).hover_of(&.{.{ .bg = ui.rgb(0x1F5A8F) }})
        .children(&.{ ppt_option_icon, ppt_option_label })
        .on_click_fn(AppState.onSelectPpt, state);
    try ui.motionStore(a, ppt_option, &state.option_motion[0]);

    const docx_option_icon = try ui.svg(a, docx_icon_svg);
    _ = docx_option_icon.w(ui.px(16)).h(ui.px(16)).colorHex(0xDDF0FF);
    const docx_option_label = try ui.textNode(a, "Documento");
    _ = docx_option_label.fontSize(13).colorHex(0xFFFFFF);
    const docx_option = try ui.button(a, "");
    _ = docx_option.wFull().h(ui.px(36)).px(10).rounded(8).gap(9).with(.{ .justify = .start }).hover_of(&.{.{ .bg = ui.rgb(0x1F5A8F) }})
        .children(&.{ docx_option_icon, docx_option_label })
        .on_click_fn(AppState.onSelectDocx, state);
    try ui.motionStore(a, docx_option, &state.option_motion[1]);

    const board_option_icon = try ui.svg(a, ui_file.board_icon_svg);
    _ = board_option_icon.w(ui.px(16)).h(ui.px(16)).colorHex(0xDDF0FF);
    const board_option_label = try ui.textNode(a, "Planificación");
    _ = board_option_label.fontSize(13).colorHex(0xFFFFFF);
    const board_option = try ui.button(a, "");
    _ = board_option.wFull().h(ui.px(36)).px(10).rounded(8).gap(9).with(.{ .justify = .start }).hover_of(&.{.{ .bg = ui.rgb(0x1F5A8F) }})
        .children(&.{ board_option_icon, board_option_label })
        .on_click_fn(AppState.onSelectBoard, state);
    try ui.motionStore(a, board_option, &state.option_motion[2]);

    const dropdown_menu = try ui.div(a);
    _ = dropdown_menu.absolute().top(menu_open_y).left(0).z(20).w(ui.px(menu_w)).p(5).rounded(13)
        .bgColor(ui.rgba(0xFA0D2C4B)).border(1, 0xFF3C76AC)
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 12, .blur = 30, .spread = -2, .color = ui.rgba(0xA0010810) } })
        .flexCol().gap(2).children(&.{ ppt_option, docx_option, board_option });
    try ui.displayStore(a, dropdown_menu, &state.menu_visible, .flex, .none);
    try ui.motionStore(a, dropdown_menu, &state.menu_motion);

    const dropdown = try ui.div(a);
    _ = dropdown.relative().z(20).flex().itemsCenter().children(&.{ dropdown_trigger, dropdown_menu })
        .on_click_fn(AppState.onControlsClick, state).cursorArrow();

    const attach_icon_node = try ui.svg(a, attach_icon);
    _ = attach_icon_node.w(ui.px(16)).h(ui.px(16));
    const attach_button = try ui.button(a, "");
    _ = attach_button.w(ui.px(34)).h(ui.px(34)).rounded(999)
        .bgColor(ui.rgba(control_bg)).border(1, control_border)
        .with(.{ .shadow = control_shadow })
        .colorHex(0xEAF6FF)
        .hover_of(&.{ .{ .bg = ui.rgba(control_hover_bg) }, .{ .border = ui.border(1, control_hover_border) } })
        .children(&.{attach_icon_node})
        .on_hover_fn(AppState.onAttachHover, state)
        .on_click_fn(AppState.onAttachClick, state);
    try ui.motionStore(a, attach_button, &state.attach_motion);

    const controls_row = try ui.div(a);
    const controls_space = try ui.div(a);
    _ = controls_space.flex1().with(.{ .pointer = false });
    _ = controls_row.wFull().flex().itemsCenter().gap(9)
        .children(&.{ dropdown, attach_button, controls_space, try agent_badge.build(a, state, 0) });

    const composer = try ui.div(a);
    _ = composer.relative().minH(ui.px(126)).flexCol().with(.{ .justify = .space_between }).gap(14).px(20).py(15)
        .rounded(18).bgColor(ui.rgba(0x9E071E38)).border(1, 0x6E3B72A6)
        .with(.{ .glass = .{ .blur = 18, .specular = 0.42 } })
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 14, .blur = 64, .spread = -4, .color = ui.rgba(0x58010914) } })
        .focus_within_of(&.{.{ .border = ui.border(1.1, 0x9E5094CC) }})
        .on_hover_fn(AppState.onComposerHover, state)
        .on_click_fn(AppState.onComposerClick, state).cursorArrow()
        .on_pointer_move_fn(AppState.onComposerPointerMove, state)
        .children(&.{ input_area, controls_row });
    try ui.nativeGlowStore(a, composer, &state.composer_glow);
    state.composer_elem = composer;

    const file_preview = try buildAttachmentPreview(a, state);

    const shell = try ui.div(a);
    _ = shell.wFull().maxW(ui.px(630)).flexCol().gap(10)
        .children(&.{ file_preview, composer });
    try ui.scaleStore(a, shell, &state.composer_scale);
    try ui.displayStore(a, shell, &state.composer_visible, .flex, .none);
    state.shell_elem = shell;

    const ocean_canvas = try ui.canvas(a);
    _ = ocean_canvas.absolute().inset(0).wFull().hFull()
        .with(.{ .pointer = false })
        .paintCanvas(paintOcean, state, true);

    const ocean_front = try ui.canvas(a);
    _ = ocean_front.absolute().inset(0).wFull().hFull()
        .with(.{ .pointer = false })
        .paintCanvas(paintOceanFront, state, true);
    try ui.displayStore(a, ocean_front, &state.intro_active, .block, .none);

    const composer_layer = try ui.div(a);
    _ = composer_layer.absolute().left(0).top(0).wFull().hFull().flex().itemsCenter().justifyCenter()
        .children(&.{shell});
    try ui.positionStore(a, composer_layer, &state.composer_offset);
    try ui.displayStore(a, composer_layer, &state.composer_layer_shown, .flex, .none);

    const workspace_view = try buildWorkspaceView(a, state);
    try ui.positionStore(a, workspace_view, &state.workspace_offset);
    try ui.displayStore(a, workspace_view, &state.workspace_shown, .flex, .none);

    const agent_picker = try agents.buildAgentPicker(a, state);

    const stage = try ui.div(a);
    _ = stage.relative().wFull().hScreen().bg(0x031528)
        .children(&.{ ocean_canvas, composer_layer, workspace_view, ocean_front, agent_picker });

    const transition_canvas = try ui.canvas(a);
    _ = transition_canvas.absolute().inset(0).z(100).wFull().hFull()
        .with(.{ .pointer = false })
        .paintCanvas(paintTransition, state, true);
    try ui.displayStore(a, transition_canvas, &state.transition_active, .block, .none);

    // One bar, version and F1 HUD for the whole app, above every screen and
    // its transitions, so they never slide with a screen.
    const deck_pill = try slides.buildTopPill(a, &state.slides);
    const top_bar = try topbar.buildTopBar(a, &state.top_bar, .{
        .on = &state.board.side_on,
        .f = board.onSide,
        .ctx = &state.board,
    }, .{ .f = AppState.onBack, .ctx = state }, deck_pill);
    const top_menus = try slides.buildTopMenus(a, &state.slides);
    const version_row = try buildVersion(a, state);
    ui.hud.version_text = motor.window.app_version;
    ui.hud.anchor_fn = scene.hudAnchor;
    ui.hud.anchor_ctx = state;
    const chrome = try ui.div(a);
    _ = chrome.absolute().left(0).top(0).wFull().hFull().z(110).passThrough()
        .children(&.{ top_bar, top_menus, version_row });

    const loader = try buildLoader(a, state);
    const sign_in = try agy_sign_in.build(a, state);

    const back_cover = try back_fade.build(a, .{ .f = AppState.swapToFirstScreen, .ctx = state });
    const presenter = try slides.buildPresenter(a, &state.slides);

    const root = try ui.div(a);
    _ = root.relative().wFull().hScreen().bg(0x031528).colorHex(0xF0F9FF)
        .on_pointer_move_fn(AppState.onStagePointerMove, state)
        .on_hover_fn(AppState.onStageHover, state)
        .on_click_fn(AppState.onStagePress, state)
        .children(&.{ stage, back_cover, transition_canvas, sign_in, chrome, presenter, loader });
    return root;
}

pub const panel_bg: u32 = 0x9E071E38;

pub const panel_border: u32 = 0x6E3B72A6;

pub const panel_shadow: ui.Shadow = .{ .offset_x = 0, .offset_y = 14, .blur = 48, .spread = -6, .color = .{ .r = 0.004, .g = 0.035, .b = 0.08, .a = 0.35 } };

pub fn glassPanel(e: *ui.Element, radius: f32) *ui.Element {
    return e.rounded(radius).bgColor(ui.rgba(panel_bg)).border(1, panel_border)
        .with(.{ .glass = .{ .blur = 18, .specular = 0.42 } })
        .with(.{ .shadow = panel_shadow });
}

pub const chat_sidebar_bg: u32 = 0xFF041524;

pub const chat_bubble_bg: u32 = 0xFF0E4A6B;

pub const chat_bubble_text: u32 = 0xF2FAFD;

pub const chat_box_bg: u32 = 0xFF072138;

pub const chat_box_border: u32 = 0xFF1B4B72;

pub const chat_box_focus_border: u32 = 0xFF2C72A6;

pub const chat_input_text: u32 = 0xE8F4FA;

pub const chat_placeholder: u32 = 0x7FA6C2;

pub const chat_placeholder_text = "Escribe un mensaje...";

pub const chat_attach_bg: u32 = 0xFF123A5C;

pub const chat_attach_hover_bg: u32 = 0xFF194D78;

pub const chat_attach_border: u32 = 0xFF265E8A;

pub const chat_attach_icon: u32 = 0xD4EBF9;

pub const chat_send_bg: u32 = 0xFF1583B0;

pub const chat_send_hover_bg: u32 = 0xFF1B9BD0;

pub const chat_list_pad_top: f32 = 24 + topbar.height;
pub const chat_list_pad_bottom: f32 = 14;
/// The message box's side padding in the sidebar.
pub const chat_footer_side: f32 = 16;
/// The widest the chat's column gets (messages and message box): a wider
/// chat (pulled to the whole window) centers it, like the Codex app. The
/// developer marked this width on the screen (2026-12-20): about 640.
pub const chat_content_max: f32 = 640;
/// The list draws nothing above this line (under the top bar's pill): the
/// canvas clips there itself, so no band of its own covers the sidebar.
pub const chat_list_mask_h: f32 = topbar.height;
/// Once the list is scrolled, the messages fade out under the top bar over
/// this height (sidebar color at the clip line, clear at the bottom), and
/// fade into the message box over `chat_list_fade_bottom` while more of the
/// chat waits below: tall enough to cover the "back to the newest" chevron
/// and some room above it, so the chevron sits on the sidebar color.
pub const chat_list_fade_top: f32 = 44;
pub const chat_list_fade_bottom: f32 = 84;
pub const chat_list_gap: f32 = 8;

pub const chat_attach_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M18.375 12.739l-7.693 7.693a4.5 4.5 0 01-6.364-6.364l10.94-10.94A3 3 0 1119.5 7.372L8.552 18.32m.009-.01l-.01.01m5.699-9.941l-7.81 7.81a1.5 1.5 0 002.112 2.13"/></svg>
;

pub const chat_send_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M4.5 10.5L12 3m0 0l7.5 7.5M12 3v18"/></svg>
;

/// A mode (PPT, Documento, Planificación) settles in from a hair smaller
/// while it fades up; the one it replaces leaves at once (they share a slot).
const mode_enter: fx.PresenceOpts = .{
    .from_scale = 0.985,
    .enter = motion.SpringConfig.of(0.42, 0),
    .exit_instant = true,
};

pub fn buildWorkspaceView(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const chat_list_el = try chat_list.build(a, state);
    try chat_scroll.init(a, state);

    // One background for the whole sidebar: the list clips itself under the
    // top bar and above the message box, so nothing else paints the same
    // color over it (two layers would fade in darker than the rest).
    const chat_area = try ui.div(a);
    _ = chat_area.relative().wFull().flex1().on_wheel_fn(chat_scroll.onWheel, null).children(&.{chat_list_el});
    state.chat_area = chat_area;

    var chips: [attachment_count]*ui.Element = undefined;
    for (0..attachment_count) |i| {
        state.chat_file_context[i] = .{ .state = state, .index = i };
        const tile = try attachment_preview.build(a, &state.chat_file_names[i], &state.chat_file_is_image[i], &state.chat_file_context[i], AppState.onRemoveChatFile);
        state.chat_file_images[i] = tile.picture;
        state.chat_file_icons[i] = tile.doc_icon;
        _ = try fx.presence(a, tile.item, &state.chat_file_visible[i], .flex, .{ .from_scale = 0.8, .enter = motion.springs.bouncy, .exit = motion.SpringConfig.of(0.18, 0) });
        chips[i] = tile.item;
    }
    const chips_row = try ui.div(a);
    _ = chips_row.wFull().flex().with(.{ .wrap = true }).with(.{ .justify = .end }).gap(8).children(&chips);
    try ui.displayStore(a, chips_row, &state.composer_chips_any, .flex, .none);

    const sidebar_input = try ui.inputText(a);
    _ = sidebar_input.rows(1).placeholder(chat_placeholder_text).wFull().minH(ui.px(40)).maxH(ui.px(168))
        .bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 }).colorHex(chat_input_text)
        .placeholderColorHex(chat_placeholder).fontSize(15).lineHeightMul(1.4)
        .scrollbarColorHex(0x143A57)
        .on_change_fn(AppState.onChatInputChange, state)
        .on_submit_fn(AppState.onChatSubmit, state)
        .on_paste_fn(chat_paste.onChatPaste, state);
    state.sidebar_input = sidebar_input;
    // Slide elements handed over with "Asistente" show as chips among the
    // words, where the caret was.
    chat_refs.attach(state, sidebar_input);

    // The message box in the Codex app's style: text on top, then "+",
    // the agent at work and the send / stop button.
    const chat_box = try chat_composer.build(a, state, chips_row, sidebar_input, chat_content_max);

    // The agent's question rises above the message box (its own canvas,
    // zero tall while there is none).
    state.questions.input = sidebar_input;
    state.questions.placeholder = chat_placeholder_text;
    const question_card = try agent_questions.build(a, &state.questions);
    _ = question_card.maxW(ui.px(chat_content_max));

    const chat_footer = try ui.div(a);
    _ = chat_footer.wFull().flexShrink(0).p4(8, chat_footer_side, 16, chat_footer_side).flexCol().itemsCenter().children(&.{ question_card, chat_box });

    const body = try ui.div(a);
    const chat_handle = try chat_resize.build(a, &state.top_bar, body);

    // Two backings under the chat: its solid color, and the frosted glass it
    // turns into when pulled to the whole window (the slide shows through,
    // blurred, under the darker color).
    // The glass covers the chat's column only (its message box's width), so
    // the ocean and its sharks show clear on each side (developer,
    // 2026-12-20).
    const glass_pane = try ui.div(a);
    _ = glass_pane.wFull().maxW(ui.px(chat_content_max + 2 * chat_footer_side + 2 * chat_resize.glass_feather)).hFull()
        .bgColor(ui.rgba(chat_resize.glass_tint))
        // Its sides fade, tint and blur together, to the clear ocean
        // (developer, 2026-12-20: cut straight it looked square).
        .with(.{ .glass = .{ .blur = chat_resize.glass_blur, .specular = chat_resize.glass_specular, .frost = chat_resize.glass_frost, .feather_x = chat_resize.glass_feather } })
        .with(.{ .pointer = false });
    const backing_glass = try ui.div(a);
    _ = backing_glass.absolute().inset(0).flex().justifyCenter().passThrough()
        .with(.{ .pointer = false })
        .children(&.{glass_pane});
    const backing_solid = try ui.div(a);
    _ = backing_solid.absolute().inset(0).bgColor(ui.rgba(chat_sidebar_bg)).with(.{ .pointer = false })
        .with(.{ .shadow = .{ .offset_x = -6, .offset_y = 0, .blur = 24, .spread = -4, .color = .{ .r = 0, .g = 0.02, .b = 0.05, .a = 0.3 } } });
    try chat_resize.attachBackings(a, backing_solid, backing_glass);

    const sidebar = try ui.div(a);
    _ = sidebar.w(ui.px(chat_resize.default_w)).hFull().flexShrink(0)
        .flexCol().children(&.{ backing_glass, backing_solid, chat_area, chat_footer, chat_handle });

    state.top_bar.init(a);
    state.top_bar.chat_input = sidebar_input;
    const editor = try slides.buildEditor(a, state);
    _ = try fx.presence(a, editor, &state.is_ppt, .flex, mode_enter);
    const doc_view = try doc.buildDocView(a, &state.doc);
    _ = try fx.presence(a, doc_view, &state.is_docx, .flex, mode_enter);
    const board_view = try board.buildBoardView(a, &state.board);
    _ = try fx.presence(a, board_view, &state.is_board, .flex, mode_enter);
    const sidebar_slot = try panel_anim.slot(a, &state.top_bar.chat_panel, sidebar, chat_resize.default_w, false, state.top_bar.chat_shown.get(), .{ .f = topbar.TopBar.closeChat, .ctx = &state.top_bar });
    try chat_fx.attachPanel(a, &state.top_bar.chat_panel, chat_footer);

    // The modes share one layer that fades out under the glass chat, so only
    // the ocean is behind it at the whole window.
    const modes = try ui.div(a);
    _ = modes.relative().flex1().hFull().minW(ui.px(0)).flex()
        .children(&.{ editor, doc_view, board_view });
    try chat_resize.attachModes(a, modes);

    _ = body.relative().wFull().flex1().minH(ui.px(0)).flex()
        .children(&.{ modes, sidebar_slot });

    const view = try ui.div(a);
    _ = view.absolute().left(0).top(0).wFull().hFull().flexCol()
        .children(&.{body});
    return view;
}
