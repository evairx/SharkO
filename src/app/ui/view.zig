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
const home_composer = @import("home_composer.zig");
const chat_paste = @import("chat_paste.zig");
const chat_scroll = @import("chat_scroll.zig");
const fx = @import("fx.zig");
const motion = @import("../motion.zig");
const panel_anim = @import("panel_anim.zig");
const agents = @import("agents.zig");
const agy_sign_in = @import("agy_sign_in.zig");
const ui_file = @import("../ui.zig");
const ui = motor.ui;
const AppState = app_state.AppState;
const paintOcean = scene.paintOcean;
const buildLoader = scene.buildLoader;
const buildVersion = scene.buildVersion;
const paintOceanFront = scene.paintOceanFront;
const paintTransition = scene.paintTransition;
const attachment_count = ui_file.attachment_count;

pub fn buildUi(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const shell = try home_composer.build(a, state);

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
