const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const motor = @import("motor");
const app_state = @import("ui/app_state.zig");
const effects = @import("ui/effects.zig");
const dev_console_impl = @import("ui/dev_console.zig");
const attachments = @import("ui/attachments.zig");
const picker = @import("ui/picker.zig");
const chat = @import("ui/chat.zig");
const scene = @import("ui/scene.zig");
const slides_mod = @import("ui/slides.zig");
const view_impl = @import("ui/view.zig");
const agents = @import("ui/agents.zig");
const codex_chat = @import("ui/codex_chat.zig");
const cmdc_chat = @import("ui/cmdc_chat.zig");
const agy_chat = @import("ui/agy_chat.zig");
const agent_badge = @import("ui/agent_badge.zig");
const w = motor.win32;
const ui = motor.ui;

const models = @import("models");

pub const ppt_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M14 3v4a1 1 0 0 0 1 1h4"/><path d="M5 18h1.5a1.5 1.5 0 0 0 0 -3h-1.5v6"/><path d="M11 18h1.5a1.5 1.5 0 0 0 0 -3h-1.5v6"/><path d="M16.5 15h3"/><path d="M18 15v6"/><path d="M5 12v-7a2 2 0 0 1 2 -2h7l5 5v4"/></svg>
;

pub const docx_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M14 3v4a1 1 0 0 0 1 1h4"/><path d="M5 12v-7a2 2 0 0 1 2 -2h7l5 5v4"/><path d="M2 15v6h1a2 2 0 0 0 2 -2v-2a2 2 0 0 0 -2 -2h-1"/><path d="M17 16.5a1.5 1.5 0 0 0 -3 0v3a1.5 1.5 0 0 0 3 0"/><path d="M9.5 15a1.5 1.5 0 0 1 1.5 1.5v3a1.5 1.5 0 0 1 -3 0v-3a1.5 1.5 0 0 1 1.5 -1.5"/><path d="M19.5 15l3 6"/><path d="M19.5 21l3 -6"/></svg>
;

pub const board_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M3 7l6 -3l6 3l6 -3v13l-6 3l-6 -3l-6 3v-13"/><path d="M9 4v13"/><path d="M15 7v13"/></svg>
;

pub const attach_icon =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="m21.44 11.05-9.19 9.19a6 6 0 0 1-8.49-8.49l8.57-8.57A4 4 0 1 1 18 8.84l-8.59 8.57a2 2 0 0 1-2.83-2.83l8.49-8.48"/></svg>
;

pub const attachment_count = 4;

const dev_console = build_options.devtools;

pub const control_bg: u32 = 0xF2154670;
pub const control_border: u32 = 0xFF4683BA;
pub const control_hover_bg: u32 = 0xFF1D5A8C;
pub const control_hover_border: u32 = 0xFF6AA6DA;
pub const control_shadow: ui.Shadow = .{ .offset_x = 0, .offset_y = 2, .blur = 8, .spread = 0, .color = .{ .r = 0.004, .g = 0.02, .b = 0.05, .a = 0.45 } };

const AppState = app_state.AppState;

pub const panic = if (dev_console)
    std.debug.FullPanic(devPanic)
else if (builtin.mode == .ReleaseSmall)
    std.debug.no_panic
else
    std.debug.FullPanic(std.debug.defaultPanic);

const devPanic = dev_console_impl.devPanic;
pub const DevConsole = dev_console_impl.DevConsole;

pub fn main() void {
    runMain() catch |err| {
        if (build_options.gui) {
            _ = w.MessageBoxW(null, w.utf16z("Error fatal al iniciar la aplicacion."), w.utf16z("SharkO"), w.MB_OK | w.MB_ICONERROR);
            w.ExitProcess(1);
        } else {
            std.debug.panic("error: {s}", .{@errorName(err)});
        }
    };
}

pub const loader_hidden_pose = scene.loader_hidden_pose;
pub const loader_shown_pose = scene.loader_shown_pose;
const loaderStartPose = scene.loaderStartPose;

pub const buildUi = view_impl.buildUi;
pub const chat_box_bg = view_impl.chat_box_bg;
pub const chat_box_border = view_impl.chat_box_border;
pub const chat_attach_bg = view_impl.chat_attach_bg;
pub const chat_attach_border = view_impl.chat_attach_border;
pub const chat_attach_icon = view_impl.chat_attach_icon;
pub const chat_attach_hover_bg = view_impl.chat_attach_hover_bg;
pub const chat_list_pad_top = view_impl.chat_list_pad_top;
pub const chat_list_pad_bottom = view_impl.chat_list_pad_bottom;
pub const chat_footer_side = view_impl.chat_footer_side;
pub const chat_content_max = view_impl.chat_content_max;
pub const chat_list_mask_h = view_impl.chat_list_mask_h;
pub const chat_list_fade_top = view_impl.chat_list_fade_top;
pub const chat_list_fade_bottom = view_impl.chat_list_fade_bottom;
pub const chat_list_gap = view_impl.chat_list_gap;

pub const sendChatMessage = chat.sendChatMessage;
pub const showChatFile = chat.showChatFile;
pub const removeChatFile = chat.removeChatFile;
pub const appendChat = chat.appendChat;
pub const clearChat = chat.clearChat;

pub const card_light_strength = attachments.card_light_strength;
pub const card_light_lap_seconds = attachments.card_light_lap_seconds;
pub const removeAttachment = attachments.removeAttachment;
pub const baseName = attachments.baseName;
pub const PickedAttachment = attachments.PickedAttachment;

pub const startPicker = picker.startPicker;
const stopPicker = picker.stopPicker;

fn runMain() !void {
    var console = DevConsole{};
    console.open();
    defer console.close();
    console.watchCrashes();
    runApp(console) catch |err| {
        if (motor.window.exit.closing()) motor.window.exit.now(0, "la app terminó con un error al cerrarse");
        if (dev_console) {
            console.write("\nLa app no pudo iniciar: ");
            console.write(@errorName(err));
            console.write("\n");
            console.waitForEnter();
        }
        return err;
    };
}

fn runApp(console: DevConsole) !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer if (builtin.mode == .Debug) {
        if (gpa.deinit() == .leak) @panic("memory leak detected");
    };
    const a = if (builtin.mode == .Debug) gpa.allocator() else w.heap_allocator;

    var state = AppState{
        .a = a,
        .is_docx = ui.stores(bool, a, false),
        .is_ppt = ui.stores(bool, a, true),
        .is_board = ui.stores(bool, a, false),
        .menu_open = ui.stores(bool, a, false),
        .menu_visible = ui.stores(bool, a, false),
        .menu_motion = ui.stores(ui.Motion, a, menu_closed_pose),
        .trigger_motion = ui.stores(ui.Motion, a, .{}),
        .attach_motion = ui.stores(ui.Motion, a, .{}),
        .has_text = ui.stores(bool, a, false),
        .type_label = ui.stores([]const u8, a, "Presentación"),
        .composer_glow = ui.stores(ui.NativeGlow, a, .{}),
        .composer_scale = ui.stores(f32, a, 1.0),
        .composer_visible = ui.stores(bool, a, false),
        .intro_active = ui.stores(bool, a, true),
        .loader_visible = ui.stores(bool, a, true),
        .loader_motion = ui.stores(ui.Motion, a, loaderStartPose()),
        .version_motion = ui.stores(ui.Motion, a, .{ .opacity = 0 }),
        .ppt_placeholder = ui.stores([]const u8, a, ""),
        .docx_placeholder = ui.stores([]const u8, a, ""),
        .board_placeholder = ui.stores([]const u8, a, ""),
        .view_workspace = ui.stores(bool, a, false),
        .transition_active = ui.stores(bool, a, false),
        .composer_offset = ui.stores([2]f32, a, .{ 0, 0 }),
        .workspace_offset = ui.stores([2]f32, a, .{ 0, 0 }),
        .composer_layer_shown = ui.stores(bool, a, true),
        .workspace_shown = ui.stores(bool, a, false),
        .chat_files_any = ui.stores(bool, a, false),
        .composer_chips_any = ui.stores(bool, a, false),
        .chat_log = @import("ui/chat_log.zig").Log.init(a),
        .agents_visible = ui.stores(bool, a, false),
        .agents_motion = ui.stores(ui.Motion, a, agents.hidden_pose),
        .agent_card_motion = .{
            ui.stores(ui.Motion, a, agents.cardPose(0, 0)), ui.stores(ui.Motion, a, agents.cardPose(1, 0)),
            ui.stores(ui.Motion, a, agents.cardPose(2, 0)), ui.stores(ui.Motion, a, agents.cardPose(3, 0)),
        },
        .agent_card_visible = .{
            ui.stores(bool, a, agents.cardVisible(0, 0)), ui.stores(bool, a, agents.cardVisible(1, 0)),
            ui.stores(bool, a, agents.cardVisible(2, 0)), ui.stores(bool, a, agents.cardVisible(3, 0)),
        },
        .agent_arrow_motion = .{ ui.stores(ui.Motion, a, agents.arrowPose(false, 0)), ui.stores(ui.Motion, a, agents.arrowPose(true, 0)) },
        .agent_arrow_visible = .{ ui.stores(bool, a, agents.arrowVisible(false, 0)), ui.stores(bool, a, agents.arrowVisible(true, 0)) },
        .agent_dot_motion = .{ ui.stores(ui.Motion, a, agents.dotPose(0, 0)), ui.stores(ui.Motion, a, agents.dotPose(1, 0)) },
        .codex_ui = codex_chat.CodexUi.init(a),
        .cmdc_ui = cmdc_chat.CmdcUi.init(a),
        .agy_ui = agy_chat.AgyUi.init(a),
        .agent_badge = agent_badge.Badge.init(a),
    };
    for (&state.attachment_names) |*name| name.* = ui.stores([]const u8, a, "");
    for (&state.attachment_visible) |*visible| visible.* = ui.stores(bool, a, false);
    for (&state.card_motion) |*m| m.* = ui.stores(ui.Motion, a, .{});
    for (&state.option_motion) |*m| m.* = ui.stores(ui.Motion, a, .{ .opacity = 0 });
    for (&state.attachment_is_image) |*is_image| is_image.* = ui.stores(bool, a, false);
    for (&state.attachment_letters) |*letter| letter.* = ui.stores([]const u8, a, "");
    for (&state.attachment_glows) |*glow| glow.* = ui.stores(ui.NativeGlow, a, .{});
    for (&state.chat_file_names) |*name| name.* = ui.stores([]const u8, a, "");
    for (&state.chat_file_visible) |*visible| visible.* = ui.stores(bool, a, false);
    for (&state.chat_file_is_image) |*is_image| is_image.* = ui.stores(bool, a, false);
    state.chat_view.init(a);
    state.chat_refs.init(a);
    state.questions.init(a);
    try state.slides.init(a);
    try state.doc.init(a);
    try state.board.init(a);
    state.effects_wake = w.CreateEventW(null, 0, 0, null);
    defer if (state.effects_wake) |event| {
        _ = w.CloseHandle(event);
    };
    state.console = console;
    motor.devtrace.ram("al empezar la app");
    motor.devtrace.mark("la app carga el océano y sus modelos...", .{});
    try state.ocean.init(a, 1000, 640);
    defer state.deinit();
    state.ocean.hold_intro = true;
    motor.devtrace.mark("océano listo.", .{});
    motor.devtrace.ram("con el océano cargado");

    const root = try buildUi(a, &state);
    motor.devtrace.mark("interfaz armada; abro la ventana.", .{});
    motor.devtrace.ram("con la interfaz armada");
    defer {
        root.deinit();
        a.destroy(root);
    }
    defer stopPicker(&state);

    const animation_thread = try std.Thread.spawn(.{}, placeholderAnimation, .{&state});
    defer {
        state.animation_stopped.store(true, .release);
        animation_thread.join();
    }
    const effects_thread = try std.Thread.spawn(.{}, nativeEffectsAnimation, .{&state});
    defer {
        state.animation_stopped.store(true, .release);
        effects_thread.join();
    }

    const lato_regular = latoFace(a, "Lato-Regular");
    defer if (lato_regular) |f| a.free(f);
    const lato_bold = latoFace(a, "Lato-Bold");
    defer if (lato_bold) |f| a.free(f);
    const lato_black = latoFace(a, "Lato-Black");
    defer if (lato_black) |f| a.free(f);
    slides_mod.setFonts(&state.slides, lato_regular, lato_bold, lato_black);
    if (@hasDecl(models, "release")) {
        const freed = models.release();
        if (freed > 0) motor.devtrace.mark("assets.pak ya no hace falta: libero {d} KB de RAM.", .{freed / 1024});
    }

    var win = ui.window("Crear un documento");
    _ = win.size(1240, 680).maximize().fontWeightBytes(lato_bold, lato_black);
    if (lato_regular) |f| _ = win.fontBytes(f);
    try win.run(a, root);
}

fn latoFace(a: std.mem.Allocator, name: []const u8) ?[]u8 {
    const p = models.find(name) orelse {
        motor.devtrace.mark("ERROR: {s} no viene en assets.pak.", .{name});
        return null;
    };
    return motor.packed_asset.inflate(a, p.data, p.size) catch |err| {
        motor.devtrace.mark("ERROR: no pude desempacar {s} ({s}).", .{ name, @errorName(err) });
        return null;
    };
}

const menu_closed_pose = effects.menu_closed_pose;
const nativeEffectsAnimation = effects.nativeEffectsAnimation;
const placeholderAnimation = effects.placeholderAnimation;
