const std = @import("std");
const build_options = @import("build_options");
const motor = @import("motor");
const ocean_mod = @import("../ocean.zig");
const slides = @import("slides.zig");
const agents = @import("agents.zig");
const doc = @import("doc.zig");
const board = @import("board.zig");
const ui_file = @import("../ui.zig");
const topbar = @import("topbar.zig");
const back_fade = @import("back_fade.zig");
const codex_chat = @import("codex_chat.zig");
const chat_media_mod = @import("chat_media.zig");
const codex = @import("../codex.zig");
const w = motor.win32;
const ui = motor.ui;
const dev_console = build_options.devtools;
const attachment_count = ui_file.attachment_count;
const chat_slots = ui_file.chat_slots;
const moveAttachmentsToChat = ui_file.moveAttachmentsToChat;
const sendChatMessage = ui_file.sendChatMessage;
const removeChatFile = ui_file.removeChatFile;
const appendChat = ui_file.appendChat;
const clearChat = ui_file.clearChat;
const DevConsole = ui_file.DevConsole;
const removeAttachment = ui_file.removeAttachment;
const baseName = ui_file.baseName;
const PickedAttachment = ui_file.PickedAttachment;
const startPicker = ui_file.startPicker;

pub const AppState = struct {
    a: std.mem.Allocator,
    is_docx: ui.Store(bool),
    is_ppt: ui.Store(bool),
    is_board: ui.Store(bool),
    menu_open: ui.Store(bool),
    menu_visible: ui.Store(bool),
    menu_motion: ui.Store(ui.Motion),
    option_motion: [3]ui.Store(ui.Motion) = undefined,
    trigger_motion: ui.Store(ui.Motion),
    attach_motion: ui.Store(ui.Motion),
    trigger_hovered: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    attach_hovered: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    trigger_presses: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    attach_presses: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    composer_clicked: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    controls_clicked: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    has_text: ui.Store(bool),
    type_label: ui.Store([]const u8),
    composer_glow: ui.Store(ui.NativeGlow),
    composer_scale: ui.Store(f32),
    expand_scale_bits: std.atomic.Value(u32) = std.atomic.Value(u32).init(@bitCast(@as(f32, 1.0))),
    composer_visible: ui.Store(bool),
    intro_active: ui.Store(bool),
    loader_visible: ui.Store(bool),
    loader_motion: ui.Store(ui.Motion),
    version_motion: ui.Store(ui.Motion),
    first_frame_painted: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    backend_ready: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    shell_elem: ?*ui.Element = null,
    composer_elem: ?*ui.Element = null,
    hud_slot_intro: ?*ui.Element = null,
    composer_hovered: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    composer_expanded: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    pointer_mutex: std.Thread.Mutex = .{},
    pointer_x: f32 = 0,
    pointer_y: f32 = 0,
    attachment_names: [attachment_count]ui.Store([]const u8) = undefined,
    attachment_visible: [attachment_count]ui.Store(bool) = undefined,
    card_motion: [attachment_count]ui.Store(ui.Motion) = undefined,
    attachment_is_image: [attachment_count]ui.Store(bool) = undefined,
    attachment_letters: [attachment_count]ui.Store([]const u8) = undefined,
    attachment_images: [attachment_count]*ui.Element = undefined,
    attachment_glows: [attachment_count]ui.Store(ui.NativeGlow) = undefined,
    attachment_doc_icons: [attachment_count]*ui.Element = undefined,
    attachment_owned_names: [attachment_count]?[]u8 = .{null} ** attachment_count,
    attachment_paths: [attachment_count]?[]u8 = .{null} ** attachment_count,
    remove_context: [attachment_count]AttachmentContext = undefined,
    chat_input: ?*ui.Element = null,
    last_typing_ns: std.atomic.Value(i64) = std.atomic.Value(i64).init(0),
    ppt_placeholder: ui.Store([]const u8),
    docx_placeholder: ui.Store([]const u8),
    board_placeholder: ui.Store([]const u8),
    view_workspace: ui.Store(bool),
    transition_active: ui.Store(bool),
    composer_offset: ui.Store([2]f32),
    workspace_offset: ui.Store([2]f32),
    composer_layer_shown: ui.Store(bool),
    workspace_shown: ui.Store(bool),
    chat_texts: [chat_slots]ui.Store([]const u8) = undefined,
    chat_visible: [chat_slots]ui.Store(bool) = undefined,
    chat_owned: [chat_slots]?[]u8 = .{null} ** chat_slots,
    chat_agent: [chat_slots]ui.Store(bool) = undefined,
    chat_roles: [chat_slots]bool = .{false} ** chat_slots,
    chat_count: usize = 0,
    chat_media: [chat_slots]chat_media_mod.Slot = undefined,
    chat_rows: [chat_slots]*ui.Element = undefined,
    chat_file_names: [attachment_count]ui.Store([]const u8) = undefined,
    chat_file_visible: [attachment_count]ui.Store(bool) = undefined,
    chat_file_is_image: [attachment_count]ui.Store(bool) = undefined,
    chat_file_images: [attachment_count]*ui.Element = undefined,
    chat_file_icons: [attachment_count]*ui.Element = undefined,
    chat_file_owned_names: [attachment_count]?[]u8 = .{null} ** attachment_count,
    chat_file_paths: [attachment_count]?[]u8 = .{null} ** attachment_count,
    chat_files_any: ui.Store(bool),
    chat_file_context: [attachment_count]AttachmentContext = undefined,
    first_media_visible: [attachment_count]ui.Store(bool) = undefined,
    first_media_is_image: [attachment_count]ui.Store(bool) = undefined,
    first_media_names: [attachment_count]ui.Store([]const u8) = undefined,
    first_media_owned_names: [attachment_count]?[]u8 = .{null} ** attachment_count,
    first_media_images: [attachment_count]*ui.Element = undefined,
    first_media_any: ui.Store(bool),
    first_text_shown: ui.Store(bool),
    effects_wake: ?w.HANDLE = null,
    chat_area: ?*ui.Element = null,
    sidebar_input: ?*ui.Element = null,
    console: DevConsole = .{},
    pending_transition_end: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    animation_stopped: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    picker_thread: ?std.Thread = null,
    picker_busy: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    picker_thread_id: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    picked_mutex: std.Thread.Mutex = .{},
    picked: [attachment_count]PickedAttachment = undefined,
    picked_count: usize = 0,
    slides: slides.SlidesState = .{},
    doc: doc.DocState = .{},
    board: board.BoardState = .{},
    ocean: ocean_mod.Ocean = .{},
    ocean_mutex: std.Thread.Mutex = .{},
    pointer_down_valid: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    pointer_down_x: f32 = 0,
    pointer_down_y: f32 = 0,
    top_bar: topbar.TopBar = .{},
    agents_visible: ui.Store(bool),
    agents_motion: ui.Store(ui.Motion),
    agents_phase: std.atomic.Value(u8) = std.atomic.Value(u8).init(0),
    chosen_agent: std.atomic.Value(u8) = std.atomic.Value(u8).init(0),
    agent_contexts: [agents.agent_count]agents.AgentContext = undefined,
    agents_page: std.atomic.Value(u8) = std.atomic.Value(u8).init(0),
    agent_nav: [agents.nav_count]agents.NavContext = undefined,
    agent_card_motion: [agents.agent_count]ui.Store(ui.Motion),
    agent_card_visible: [agents.agent_count]ui.Store(bool),
    agent_arrow_motion: [2]ui.Store(ui.Motion),
    agent_arrow_visible: [2]ui.Store(bool),
    agent_dot_motion: [agents.page_count]ui.Store(ui.Motion),
    codex_ui: codex_chat.CodexUi,

    pub fn deinit(self: *AppState) void {
        self.codex_ui.deinit();
        self.top_bar.deinit();
        for (&self.attachment_names) |*name| name.deinit();
        for (&self.attachment_visible) |*visible| visible.deinit();
        for (&self.card_motion) |*m| m.deinit();
        for (&self.option_motion) |*m| m.deinit();
        self.trigger_motion.deinit();
        self.attach_motion.deinit();
        for (&self.attachment_is_image) |*is_image| is_image.deinit();
        for (&self.attachment_letters) |*letter| letter.deinit();
        for (&self.attachment_glows) |*glow| glow.deinit();
        for (&self.attachment_owned_names) |*name| {
            if (name.*) |owned| self.a.free(owned);
        }
        for (&self.attachment_paths) |*path| {
            if (path.*) |owned| self.a.free(owned);
        }
        for (&self.chat_texts) |*chat_text| chat_text.deinit();
        for (&self.chat_visible) |*visible| visible.deinit();
        for (&self.chat_agent) |*agent| agent.deinit();
        for (&self.chat_owned) |*message| {
            if (message.*) |owned| self.a.free(owned);
        }
        for (&self.chat_file_names) |*name| name.deinit();
        for (&self.chat_file_visible) |*visible| visible.deinit();
        for (&self.chat_file_is_image) |*is_image| is_image.deinit();
        for (&self.chat_file_owned_names) |*name| {
            if (name.*) |owned| self.a.free(owned);
        }
        for (&self.chat_file_paths) |*path| {
            if (path.*) |owned| self.a.free(owned);
        }
        for (&self.chat_media) |*slot| slot.deinit(self.a);
        self.chat_files_any.deinit();
        for (&self.first_media_visible) |*visible| visible.deinit();
        for (&self.first_media_is_image) |*is_image| is_image.deinit();
        for (&self.first_media_names) |*name| name.deinit();
        for (&self.first_media_owned_names) |*name| {
            if (name.*) |owned| self.a.free(owned);
        }
        self.first_media_any.deinit();
        self.first_text_shown.deinit();
        self.workspace_shown.deinit();
        self.composer_layer_shown.deinit();
        self.workspace_offset.deinit();
        self.composer_offset.deinit();
        self.transition_active.deinit();
        self.view_workspace.deinit();
        self.type_label.deinit();
        self.ppt_placeholder.deinit();
        self.docx_placeholder.deinit();
        self.board_placeholder.deinit();
        self.intro_active.deinit();
        self.loader_visible.deinit();
        self.loader_motion.deinit();
        self.version_motion.deinit();
        self.composer_visible.deinit();
        self.composer_scale.deinit();
        self.composer_glow.deinit();
        self.menu_motion.deinit();
        self.menu_visible.deinit();
        self.has_text.deinit();
        self.menu_open.deinit();
        self.is_docx.deinit();
        self.is_ppt.deinit();
        self.is_board.deinit();
        self.agents_visible.deinit();
        self.agents_motion.deinit();
        for (&self.agent_card_motion) |*m| m.deinit();
        for (&self.agent_card_visible) |*v| v.deinit();
        for (&self.agent_arrow_motion) |*m| m.deinit();
        for (&self.agent_arrow_visible) |*v| v.deinit();
        for (&self.agent_dot_motion) |*m| m.deinit();
        self.slides.deinit();
        self.doc.deinit();
        self.board.deinit();
        self.ocean_mutex.lock();
        defer self.ocean_mutex.unlock();
        self.ocean.deinit();
    }

    pub fn onOpenMenu(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        _ = self.trigger_presses.fetchAdd(1, .acq_rel);
        self.menu_open.set(!self.menu_open.get());
        wakeEffects(self);
    }

    pub fn onControlsClick(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.controls_clicked.store(true, .release);
    }

    pub fn onTriggerHover(hovered: bool, ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.trigger_hovered.store(hovered, .release);
        wakeEffects(self);
    }

    pub fn onAttachHover(hovered: bool, ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.attach_hovered.store(hovered, .release);
        wakeEffects(self);
    }

    pub fn onSelectPpt(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.is_docx.set(false);
        self.is_board.set(false);
        self.is_ppt.set(true);
        self.type_label.set("Presentación");
        self.menu_open.set(false);
        wakeEffects(self);
    }

    pub fn onSelectDocx(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.is_docx.set(true);
        self.is_board.set(false);
        self.is_ppt.set(false);
        self.type_label.set("Documento");
        self.menu_open.set(false);
        self.top_bar.showStrip(false);
        wakeEffects(self);
    }

    pub fn onSelectBoard(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.is_docx.set(false);
        self.is_ppt.set(false);
        self.is_board.set(true);
        self.type_label.set("Planificación");
        self.menu_open.set(false);
        self.top_bar.showStrip(false);
        wakeEffects(self);
    }

    pub fn onInputChange(value: []const u8, ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.composer_expanded.store(true, .release);
        self.has_text.set(value.len > 0);
        if (value.len > 0) self.last_typing_ns.store(w.clockNow(), .release);
        if (dev_console) self.console.typing(value);
    }

    pub fn onChatInputChange(value: []const u8, ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        if (dev_console) self.console.typing(value);
    }

    pub fn onSubmit(value: []const u8, ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        if (self.transition_active.get() or self.view_workspace.get()) return;

        const trimmed = std.mem.trim(u8, value, " \t\r\n");
        if (dev_console) {
            for (self.attachment_paths, 0..) |path, index| {
                if (!self.attachment_visible[index].get()) continue;
                if (path) |full| self.console.attachment(baseName(full), full);
            }
            self.console.message(trimmed);
        }
        codex_chat.restart(self);
        clearChat(self);
        const has_media = moveAttachmentsToChat(self);
        if (trimmed.len > 0 or has_media) appendChat(self, trimmed);
        self.first_text_shown.set(trimmed.len > 0);
        var files: [attachment_count]codex.wire.FileRef = undefined;
        codex_chat.afterUserMessage(self, trimmed, chat_media_mod.homeFiles(self, &files));

        self.menu_open.set(false);
        self.menu_visible.set(false);
        self.composer_expanded.store(false, .release);
        if (self.chat_input) |input| _ = input.value("");
        self.has_text.set(false);
        self.last_typing_ns.store(0, .release);
        for (0..attachment_count) |index| removeAttachment(self, index);

        self.pending_transition_end.store(false, .release);
        self.ocean_mutex.lock();
        self.ocean.startTransition(w.clockNow());
        self.ocean.panTo(1, ocean_mod.pan_after_whale_seconds);
        self.ocean.pointerLeft();
        self.ocean_mutex.unlock();
        self.top_bar.enterWorkspace();
        // The chat starts closed in every mode; the chat button opens it.
        self.top_bar.showChat(false);
        self.top_bar.chat_panel.jump(self.top_bar.chat_shown.get());
        self.top_bar.strip_panel.jump(self.top_bar.strip_shown.get());
        self.view_workspace.set(true);
        self.transition_active.set(true);
    }

    pub fn onBack(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        if (!self.view_workspace.get() or self.transition_active.get()) return;
        _ = back_fade.start();
    }

    pub fn swapToFirstScreen(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.ocean_mutex.lock();
        self.ocean.jumpPan(0);
        self.ocean.pointerLeft();
        self.ocean_mutex.unlock();
        self.view_workspace.set(false);
        self.composer_visible.set(true);
        wakeEffects(self);
    }

    pub fn onChatSubmit(value: []const u8, ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        sendChatMessage(self, value);
    }

    pub fn onChatSend(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        const input = self.sidebar_input orelse return;
        sendChatMessage(self, input.getValue());
    }

    pub fn onAttachClick(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.controls_clicked.store(true, .release);
        self.menu_open.set(false);
        _ = self.attach_presses.fetchAdd(1, .acq_rel);
        wakeEffects(self);
        startPicker(self, false);
    }

    pub fn onChatAttachClick(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        startPicker(self, true);
    }

    pub fn onRemoveChatFile(ctx: ?*anyopaque) void {
        const attachment: *AttachmentContext = @ptrCast(@alignCast(ctx.?));
        removeChatFile(attachment.state, attachment.index);
    }

    pub fn onRemoveAttachment(ctx: ?*anyopaque) void {
        const attachment: *AttachmentContext = @ptrCast(@alignCast(ctx.?));
        const self = attachment.state;
        removeAttachment(self, attachment.index);
    }

    pub fn onComposerHover(hovered: bool, ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.composer_hovered.store(hovered, .release);
    }

    pub fn onComposerClick(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.composer_clicked.store(true, .release);
    }

    pub fn onComposerPointerMove(x: f32, y: f32, ctx: ?*anyopaque) bool {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.pointer_mutex.lock();
        self.pointer_x = x;
        self.pointer_y = y;
        self.pointer_mutex.unlock();
        return true;
    }

    pub fn onStagePointerMove(x: f32, y: f32, ctx: ?*anyopaque) bool {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        if (self.view_workspace.get()) return true;
        self.ocean_mutex.lock();
        self.ocean.pointerMoved(x, y, w.clockNow());
        self.ocean_mutex.unlock();
        return true;
    }

    pub fn onStageHover(hovered: bool, ctx: ?*anyopaque) void {
        if (hovered) return;
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.ocean_mutex.lock();
        self.ocean.pointerLeft();
        self.ocean_mutex.unlock();
    }

    pub fn onStagePress(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        slides.closeMenus(&self.slides);
        const in_controls = self.controls_clicked.swap(false, .acq_rel);
        const in_composer = self.composer_clicked.swap(false, .acq_rel);
        if (self.view_workspace.get()) return;
        if (!in_controls and self.menu_open.get()) {
            self.menu_open.set(false);
            wakeEffects(self);
        }
        if (!in_controls) self.composer_expanded.store(in_composer, .release);
        self.ocean_mutex.lock();
        if (self.ocean.mouse_active) self.ocean.pointerDown(self.ocean.mouse_x, self.ocean.mouse_y);
        self.ocean_mutex.unlock();
    }
};

pub fn wakeEffects(state: *AppState) void {
    if (state.effects_wake) |event| _ = w.SetEvent(event);
}

pub const AttachmentContext = struct {
    state: *AppState,
    index: usize,
};
