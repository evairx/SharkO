//! Native prompt UI for choosing a presentation or document.
const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const motor = @import("motor");
const w = motor.win32;
const ui = motor.ui;
const gpu = motor.renderer;
const ocean_mod = @import("ocean.zig");
const motion = @import("motion.zig");

/// The UI's Lato (fonts/, weights 400, 700 and 900). The build stores them as plain TrueType,
/// deflated, beside the models (glbpack: the .pak of a launcher build, embedded otherwise), so
/// reading them needs no DirectWrite on the user's machine.
const models = @import("models");

const ppt_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M14 3v4a1 1 0 0 0 1 1h4"/><path d="M5 18h1.5a1.5 1.5 0 0 0 0 -3h-1.5v6"/><path d="M11 18h1.5a1.5 1.5 0 0 0 0 -3h-1.5v6"/><path d="M16.5 15h3"/><path d="M18 15v6"/><path d="M5 12v-7a2 2 0 0 1 2 -2h7l5 5v4"/></svg>
;

const docx_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M14 3v4a1 1 0 0 0 1 1h4"/><path d="M5 12v-7a2 2 0 0 1 2 -2h7l5 5v4"/><path d="M2 15v6h1a2 2 0 0 0 2 -2v-2a2 2 0 0 0 -2 -2h-1"/><path d="M17 16.5a1.5 1.5 0 0 0 -3 0v3a1.5 1.5 0 0 0 3 0"/><path d="M9.5 15a1.5 1.5 0 0 1 1.5 1.5v3a1.5 1.5 0 0 1 -3 0v-3a1.5 1.5 0 0 1 1.5 -1.5"/><path d="M19.5 15l3 6"/><path d="M19.5 21l3 -6"/></svg>
;

const attach_icon =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="m21.44 11.05-9.19 9.19a6 6 0 0 1-8.49-8.49l8.57-8.57A4 4 0 1 1 18 8.84l-8.59 8.57a2 2 0 0 1-2.83-2.83l8.49-8.48"/></svg>
;

const attachment_count = 4;

/// Messages the chat in the workspace sidebar can hold; the oldest leave first.
const chat_slots = 32;

/// Dev builds open a console behind the app that echoes everything sent from the inputs.
const dev_console = build_options.devtools;

/// Solid fill and border of the controls inside the input (type selector, attach button).
const control_bg: u32 = 0xF2154670;
const control_border: u32 = 0xFF4683BA;
const control_hover_bg: u32 = 0xFF1D5A8C;
const control_hover_border: u32 = 0xFF6AA6DA;
const control_shadow: ui.Shadow = .{ .offset_x = 0, .offset_y = 2, .blur = 8, .spread = 0, .color = .{ .r = 0.004, .g = 0.02, .b = 0.05, .a = 0.45 } };

const AppState = struct {
    a: std.mem.Allocator,
    is_docx: ui.Store(bool),
    menu_open: ui.Store(bool),
    menu_visible: ui.Store(bool),
    /// Fade, rise and scale of the type menu and of each of its two options.
    menu_motion: ui.Store(ui.Motion),
    option_motion: [2]ui.Store(ui.Motion) = undefined,
    /// Hover lift and press bounce of the type selector and the attach button.
    trigger_motion: ui.Store(ui.Motion),
    attach_motion: ui.Store(ui.Motion),
    trigger_hovered: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    attach_hovered: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// Bumped on each press, so the animation thread plays one bounce per click.
    trigger_presses: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    attach_presses: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    /// Set by the click handlers of the input and its controls; the stage handler, which runs
    /// last for the same click, reads them to decide whether the input grows or the menu closes.
    composer_clicked: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    controls_clicked: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    has_text: ui.Store(bool),
    type_label: ui.Store([]const u8),
    composer_glow: ui.Store(ui.NativeGlow),
    /// Drawn scale of the input: its expand animation times its approach during the opening flight.
    /// Only the ocean paint sets it, so both parts change in the same frame.
    composer_scale: ui.Store(f32),
    /// Expand animation of the input (1.0 or 1.05 at rest), as f32 bits.
    expand_scale_bits: std.atomic.Value(u32) = std.atomic.Value(u32).init(@bitCast(@as(f32, 1.0))),
    composer_visible: ui.Store(bool),
    /// True until the opening flight ends; shows the layer painted over the input.
    intro_active: ui.Store(bool),
    /// The loading spinner in the bottom-right corner while Direct3D 11 loads.
    loader_visible: ui.Store(bool),
    loader_motion: ui.Store(ui.Motion),
    /// The DLL's version, "vX.X.X", in the bottom-left corner once Direct3D 11 has taken over.
    version_motion: ui.Store(ui.Motion),
    /// Set by the ocean paint: the first frame is on screen, and the renderer has settled on its
    /// backend (the opening flight is starting).
    first_frame_painted: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    backend_ready: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    shell_elem: ?*ui.Element = null,
    composer_elem: ?*ui.Element = null,
    composer_hovered: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    composer_expanded: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    pointer_mutex: std.Thread.Mutex = .{},
    pointer_x: f32 = 0,
    pointer_y: f32 = 0,
    attachment_names: [attachment_count]ui.Store([]const u8) = undefined,
    attachment_visible: [attachment_count]ui.Store(bool) = undefined,
    /// Pop-in of each attachment card when a file lands in it.
    card_motion: [attachment_count]ui.Store(ui.Motion) = undefined,
    /// True when the slot shows an image thumbnail, false for a document tile.
    attachment_is_image: [attachment_count]ui.Store(bool) = undefined,
    /// Initial of the document type, drawn on its tile.
    attachment_letters: [attachment_count]ui.Store([]const u8) = undefined,
    attachment_images: [attachment_count]*ui.Element = undefined,
    /// The faint light running slowly around each attachment card, as around the input at rest.
    attachment_glows: [attachment_count]ui.Store(ui.NativeGlow) = undefined,
    attachment_doc_icons: [attachment_count]*ui.Element = undefined,
    attachment_owned_names: [attachment_count]?[]u8 = .{null} ** attachment_count,
    /// Full path of each attached file, written to the dev console when the prompt is sent.
    attachment_paths: [attachment_count]?[]u8 = .{null} ** attachment_count,
    remove_context: [attachment_count]AttachmentContext = undefined,
    chat_input: ?*ui.Element = null,
    last_typing_ns: std.atomic.Value(i64) = std.atomic.Value(i64).init(0),
    ppt_placeholder: ui.Store([]const u8),
    docx_placeholder: ui.Store([]const u8),
    /// True from Enter until the way back: the camera is at the workspace or on its way there.
    view_workspace: ui.Store(bool),
    /// True while the top overlay is up: the whale-shark pass after Enter or a camera pan.
    transition_active: ui.Store(bool),
    /// Where the input and the workspace are drawn, in logical px. Both float in the water at the
    /// same distance, one view width apart, and slide by as the camera pans between them.
    composer_offset: ui.Store([2]f32),
    workspace_offset: ui.Store([2]f32),
    composer_layer_shown: ui.Store(bool),
    workspace_shown: ui.Store(bool),
    /// Messages of the workspace chat, oldest first; slots `0..chat_count` are shown.
    chat_texts: [chat_slots]ui.Store([]const u8) = undefined,
    chat_visible: [chat_slots]ui.Store(bool) = undefined,
    chat_owned: [chat_slots]?[]u8 = .{null} ** chat_slots,
    chat_count: usize = 0,
    chat_rows: [chat_slots]*ui.Element = undefined,
    /// Files attached in the chat input, waiting for the next message.
    chat_file_names: [attachment_count]ui.Store([]const u8) = undefined,
    chat_file_visible: [attachment_count]ui.Store(bool) = undefined,
    chat_file_owned_names: [attachment_count]?[]u8 = .{null} ** attachment_count,
    chat_file_paths: [attachment_count]?[]u8 = .{null} ** attachment_count,
    chat_files_any: ui.Store(bool),
    chat_file_context: [attachment_count]AttachmentContext = undefined,
    /// What was attached to the prompt that opened the workspace, shown above the first message
    /// of the chat. Pictures move here from the input cards without being decoded again.
    first_media_visible: [attachment_count]ui.Store(bool) = undefined,
    first_media_is_image: [attachment_count]ui.Store(bool) = undefined,
    first_media_names: [attachment_count]ui.Store([]const u8) = undefined,
    first_media_owned_names: [attachment_count]?[]u8 = .{null} ** attachment_count,
    first_media_images: [attachment_count]*ui.Element = undefined,
    first_media_any: ui.Store(bool),
    /// The first message's bubble hides when its prompt had files and no text.
    first_text_shown: ui.Store(bool),
    /// Wakes the effects thread as soon as a control is pressed, so the animation starts on the
    /// next frame instead of after the thread's sleep.
    effects_wake: ?w.HANDLE = null,
    /// The space between the sidebar header and its input that the messages must fit in.
    chat_area: ?*ui.Element = null,
    sidebar_input: ?*ui.Element = null,
    console: DevConsole = .{},
    pending_transition_end: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    animation_stopped: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// The file dialog and the reading of the chosen files run on their own thread: the dialog's
    /// message loop would stop the frames, and a big photo takes a while to decode.
    picker_thread: ?std.Thread = null,
    picker_busy: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    picker_thread_id: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    /// Files the picker thread has read and checked, waiting for the UI thread to show them.
    picked_mutex: std.Thread.Mutex = .{},
    picked: [attachment_count]PickedAttachment = undefined,
    picked_count: usize = 0,
    ocean: ocean_mod.Ocean = .{},
    ocean_mutex: std.Thread.Mutex = .{},
    pointer_down_valid: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    pointer_down_x: f32 = 0,
    pointer_down_y: f32 = 0,

    fn deinit(self: *AppState) void {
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
        for (&self.chat_owned) |*message| {
            if (message.*) |owned| self.a.free(owned);
        }
        for (&self.chat_file_names) |*name| name.deinit();
        for (&self.chat_file_visible) |*visible| visible.deinit();
        for (&self.chat_file_owned_names) |*name| {
            if (name.*) |owned| self.a.free(owned);
        }
        for (&self.chat_file_paths) |*path| {
            if (path.*) |owned| self.a.free(owned);
        }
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
        self.ocean_mutex.lock();
        defer self.ocean_mutex.unlock();
        self.ocean.deinit();
    }

    /// Opening the menu leaves the input's size alone: only typing or a click on the text grows it.
    fn onOpenMenu(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        _ = self.trigger_presses.fetchAdd(1, .acq_rel);
        self.menu_open.set(!self.menu_open.get());
        wakeEffects(self);
    }

    /// Any click inside the type selector or its menu.
    fn onControlsClick(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.controls_clicked.store(true, .release);
    }

    fn onTriggerHover(hovered: bool, ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.trigger_hovered.store(hovered, .release);
        wakeEffects(self);
    }

    fn onAttachHover(hovered: bool, ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.attach_hovered.store(hovered, .release);
        wakeEffects(self);
    }

    fn onSelectPpt(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.is_docx.set(false);
        self.type_label.set("Presentación");
        self.menu_open.set(false);
        wakeEffects(self);
    }

    fn onSelectDocx(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.is_docx.set(true);
        self.type_label.set("Documento");
        self.menu_open.set(false);
        wakeEffects(self);
    }

    fn onInputChange(value: []const u8, ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.composer_expanded.store(true, .release);
        self.has_text.set(value.len > 0);
        if (value.len > 0) self.last_typing_ns.store(w.clockNow(), .release);
        if (dev_console) self.console.typing(value);
    }

    /// The sidebar input shows in the dev console as it is typed, as the first input does.
    fn onChatInputChange(value: []const u8, ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        if (dev_console) self.console.typing(value);
    }

    fn onSubmit(value: []const u8, ctx: ?*anyopaque) void {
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
        // A prompt from the input starts a new conversation in the workspace chat; its pictures
        // and files go with it, above the message.
        clearChat(self);
        const has_media = moveAttachmentsToChat(self);
        if (trimmed.len > 0 or has_media) appendChat(self, trimmed);
        self.first_text_shown.set(trimmed.len > 0);

        self.menu_open.set(false);
        self.menu_visible.set(false);
        self.composer_expanded.store(false, .release);
        if (self.chat_input) |input| _ = input.value("");
        self.has_text.set(false);
        self.last_typing_ns.store(0, .release);
        for (0..attachment_count) |index| removeAttachment(self, index);

        // The whale shark passes, then the camera follows it to the workspace. The chaser
        // leaves the pointer: the workspace is for work.
        self.pending_transition_end.store(false, .release);
        self.ocean_mutex.lock();
        self.ocean.startTransition(w.clockNow());
        self.ocean.panTo(1, ocean_mod.pan_after_whale_seconds);
        self.ocean.pointerLeft();
        self.ocean_mutex.unlock();
        self.view_workspace.set(true);
        self.transition_active.set(true);
    }

    /// Enter in the sidebar input sends the message to the chat above it.
    fn onChatSubmit(value: []const u8, ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        sendChatMessage(self, value);
    }

    fn onChatSend(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        const input = self.sidebar_input orelse return;
        sendChatMessage(self, input.getValue());
    }

    /// Opens the file dialog on the picker thread, so the ocean keeps moving behind it. The type
    /// menu closes, as on any click outside it.
    fn onAttachClick(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.controls_clicked.store(true, .release);
        self.menu_open.set(false);
        _ = self.attach_presses.fetchAdd(1, .acq_rel);
        wakeEffects(self);
        startPicker(self, false);
    }

    /// The attach button of the chat input: its files go with the next chat message.
    fn onChatAttachClick(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        startPicker(self, true);
    }

    fn onRemoveChatFile(ctx: ?*anyopaque) void {
        const attachment: *AttachmentContext = @ptrCast(@alignCast(ctx.?));
        removeChatFile(attachment.state, attachment.index);
    }

    fn onRemoveAttachment(ctx: ?*anyopaque) void {
        const attachment: *AttachmentContext = @ptrCast(@alignCast(ctx.?));
        const self = attachment.state;
        removeAttachment(self, attachment.index);
    }

    fn onComposerHover(hovered: bool, ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.composer_hovered.store(hovered, .release);
    }

    fn onComposerClick(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.composer_clicked.store(true, .release);
    }

    fn onComposerPointerMove(x: f32, y: f32, ctx: ?*anyopaque) bool {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.pointer_mutex.lock();
        self.pointer_x = x;
        self.pointer_y = y;
        self.pointer_mutex.unlock();
        return true;
    }

    fn onStagePointerMove(x: f32, y: f32, ctx: ?*anyopaque) bool {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        if (self.view_workspace.get()) return true;
        self.ocean_mutex.lock();
        self.ocean.pointerMoved(x, y, w.clockNow());
        self.ocean_mutex.unlock();
        return true;
    }

    /// The stage root stops being hovered only when the pointer leaves the window.
    fn onStageHover(hovered: bool, ctx: ?*anyopaque) void {
        if (hovered) return;
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.ocean_mutex.lock();
        self.ocean.pointerLeft();
        self.ocean_mutex.unlock();
    }

    /// Runs last for every click, after the handlers of the elements under the pointer.
    /// A click on the type selector, its menu or the attach button keeps the input as it is,
    /// so it does not grow when the menu or the file dialog opens.
    fn onStagePress(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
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

fn wakeEffects(state: *AppState) void {
    if (state.effects_wake) |event| _ = w.SetEvent(event);
}

const AttachmentContext = struct {
    state: *AppState,
    index: usize,
};

pub const panic = if (dev_console)
    std.debug.FullPanic(devPanic)
else if (builtin.mode == .ReleaseSmall)
    std.debug.no_panic
else
    std.debug.FullPanic(std.debug.defaultPanic);

/// Dev builds: a panic is written to the dev console, which stays open until Enter.
fn devPanic(msg: []const u8, first_trace_addr: ?usize) noreturn {
    _ = first_trace_addr;
    crash_console.write("\nLa app se cerró por un error: ");
    crash_console.write(msg);
    crash_console.write("\n");
    crash_console.waitForEnter();
    w.ExitProcess(3);
}

pub fn main() void {
    runMain() catch |err| {
        if (build_options.gui) {
            _ = w.MessageBoxW(null, w.utf16z("Error fatal al iniciar la aplicacion."), w.utf16z("app-html"), w.MB_OK | w.MB_ICONERROR);
            w.ExitProcess(1);
        } else {
            std.debug.panic("error: {s}", .{@errorName(err)});
        }
    };
}

fn paintOcean(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, raw: ?*anyopaque) void {
    const self: *AppState = @ptrCast(@alignCast(raw.?));
    // The ocean paints on the UI thread every frame: files the picker thread has read join the
    // input from here.
    showPickedAttachments(self);
    fitChat(self);
    self.ocean_mutex.lock();
    defer self.ocean_mutex.unlock();
    self.ocean.mouse_in_composer = self.composer_hovered.load(.acquire);
    self.ocean.input_rows = composerRows(self, y, scale);
    ocean_mod.paint(&self.ocean, rr, x, y, width, height, scale, w.clockNow());
    const expand: f32 = @bitCast(self.expand_scale_bits.load(.acquire));
    self.composer_scale.set(expand * ocean_mod.composerScale(&self.ocean));
    // The input and the workspace slide by with the water at their distance; each is shown
    // while the camera is at it or on the way.
    const pan = self.ocean.panShare();
    const target = self.ocean.panTarget();
    const view_w = width / @max(scale, 0.01);
    const pan_px = pan * view_w;
    self.composer_offset.set(.{ -pan_px, 0 });
    self.workspace_offset.set(.{ view_w - pan_px, 0 });
    self.composer_layer_shown.set(pan < 1 or target < 1);
    self.workspace_shown.set(pan > 0 or target > 0);
    if (self.ocean.takeReveal()) self.composer_visible.set(true);
    if (self.ocean.intro.phase == .settled) self.intro_active.set(false);
    self.first_frame_painted.store(true, .release);
    if (self.ocean.intro.phase != .loading) self.backend_ready.store(true, .release);
}

/// Size of the loading spinner, in logical px.
const loader_spinner_size: f32 = 18;
/// One turn of the spinner, in seconds.
const loader_turn_seconds: f32 = 0.9;
/// Where the loader rests and where it fades in from and out to.
const loader_hidden_pose: ui.Motion = .{ .opacity = 0, .scale = 0.94 };
const loader_shown_pose: ui.Motion = .{ .opacity = 1, .scale = 1 };

/// Under the launcher, whose window already shows the spinner where the app draws it, the loader
/// starts shown, so the app's first frame in that same window keeps the same picture.
fn loaderStartPose() ui.Motion {
    return if (motor.window.launchedFromSplash()) loader_shown_pose else loader_hidden_pose;
}

/// The spinner: a faint ring with a bright arc running round it, its tail fading out. Drawn with
/// dots and a ring, which both the CPU path and Direct3D 11 draw.
fn paintLoaderSpinner(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, raw: ?*anyopaque) void {
    _ = raw;
    const size = @min(width, height);
    if (!(size > 0)) return;
    const thick = 2.0 * scale;
    const radius = size * 0.5 - thick;
    if (!(radius > 0)) return;
    const cx = x + width * 0.5;
    const cy = y + height * 0.5;
    rr.circleRing(x, y, width, height, 0, 0, radius, thick, loaderColor(0.16));

    const tau: f32 = 6.28318530718;
    const ns = @as(f64, @floatFromInt(@mod(w.clockNow(), 3600 * std.time.ns_per_s)));
    const turns: f32 = @floatCast(@mod(ns / (@as(f64, loader_turn_seconds) * std.time.ns_per_s), 1.0));
    const head = turns * tau;
    const sweep = tau * 0.72;
    const dots = 30;
    const dot = thick * 0.5;
    var i: usize = 0;
    while (i < dots) : (i += 1) {
        // From the end of the tail (faint) to the head (bright).
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(dots - 1));
        const angle = head - sweep * (1.0 - t) - tau * 0.25;
        const px = cx + @cos(angle) * radius;
        const py = cy + @sin(angle) * radius;
        rr.ellipse(px - dot - 0.5, py - dot - 0.5, dot * 2 + 1, dot * 2 + 1, dot, dot, 0, loaderColor(0.06 + 0.94 * t * t));
    }
}

fn loaderColor(alpha: f32) gpu.Color {
    return .{ .r = 0.80 * alpha, .g = 0.93 * alpha, .b = 1.0 * alpha, .a = alpha };
}

/// The spinner in the bottom-right corner, shown while the window still draws on the CPU and
/// Direct3D 11 loads. No text: nothing is updating by now. The launcher's window draws its
/// spinner in the same place (src/launcher/splash.zig, `layoutLoader`).
fn buildLoader(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const spinner = try ui.canvas(a);
    _ = spinner.w(ui.px(loader_spinner_size)).h(ui.px(loader_spinner_size)).flexShrink(0)
        .with(.{ .pointer = false })
        .paintCanvas(paintLoaderSpinner, state, true);

    const loader = try ui.div(a);
    _ = loader.absolute().right(28).bottom(24).z(120).flex().itemsCenter()
        .with(.{ .pointer = false })
        .children(&.{spinner});
    try ui.motionStore(a, loader, &state.loader_motion);
    try ui.displayStore(a, loader, &state.loader_visible, .flex, .none);
    return loader;
}

/// The DLL's version ("vX.X.X") in the bottom-left corner, across from where the loader was.
/// The launcher's DLL sets it; a plain exe has none and shows nothing.
fn buildVersion(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const label = try ui.textNode(a, motor.window.app_version orelse "");
    _ = label.absolute().left(28).bottom(24).z(120).fontSize(13).fontWeight(700).colorHex(0xDCEFFB)
        .with(.{ .pointer = false });
    try ui.motionStore(a, label, &state.version_motion);
    return label;
}

/// Rows the input covers at rest, in the ocean canvas's pixels (its layout box ignores the
/// approach scale of the opening flight), or null while it is hidden.
fn composerRows(self: *AppState, canvas_y: f32, scale: f32) ?ocean_mod.Rows {
    if (!self.composer_visible.get() or self.ocean.panShare() > 0) return null;
    const composer = self.composer_elem orelse return null;
    const cb = composer.node.getRect();
    if (cb.h <= 0) return null;
    return .{ .top = cb.y * scale - canvas_y, .bottom = (cb.y + cb.h) * scale - canvas_y };
}

/// Paints over the input during the opening flight: the water between the camera and the input,
/// then the kelp and marine snow nearer than it.
fn paintOceanFront(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, raw: ?*anyopaque) void {
    const self: *AppState = @ptrCast(@alignCast(raw.?));
    self.ocean_mutex.lock();
    defer self.ocean_mutex.unlock();
    if (self.composer_visible.get()) {
        if (self.shell_elem) |shell| {
            if (self.composer_elem) |composer| {
                // The shell scales about its centre; this is where the input was drawn this frame.
                const sb = shell.node.getRect();
                const cb = composer.node.getRect();
                const k = shell.scale;
                const ox = sb.x + sb.w * 0.5;
                const oy = sb.y + sb.h * 0.5;
                const expand: f32 = @bitCast(self.expand_scale_bits.load(.acquire));
                ocean_mod.paintComposerHaze(
                    rr,
                    (ox + (cb.x - ox) * k) * scale,
                    (oy + (cb.y - oy) * k) * scale,
                    cb.w * k * scale,
                    cb.h * k * scale,
                    k / @max(expand, 0.01),
                    y,
                    height,
                );
            }
        }
    }
    ocean_mod.paintFront(&self.ocean, rr, x, y, width, height, scale);
}

fn paintTransition(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, raw: ?*anyopaque) void {
    const self: *AppState = @ptrCast(@alignCast(raw.?));
    self.ocean_mutex.lock();
    const ev = ocean_mod.paintTransitionOverlay(&self.ocean, rr, x, y, width, height, scale, w.clockNow());
    self.ocean_mutex.unlock();
    if (ev.finished) self.pending_transition_end.store(true, .release);
}

pub fn buildUi(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const chat_input = try ui.inputText(a);
    _ = chat_input.rows(2).placeholder("").wFull().minH(ui.px(48)).maxH(ui.px(172))
        .bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 }).colorHex(0xF0F9FF)
        .placeholderColorHex(0x799BB8).fontSize(16.5).lineHeightMul(1.5)
        .scrollbarColorHex(0x1E5685)
        .on_change_fn(AppState.onInputChange, state)
        .on_submit_fn(AppState.onSubmit, state);
    if (chat_input.input_state) |is| is.underwater_effect = true;
    state.chat_input = chat_input;

    // A single reactive text run per prompt keeps the line from wrapping: the
    // animated "typing" just swaps the slice, which never changes line count.
    const ppt_placeholder = try ui.textStore([]const u8, a, &state.ppt_placeholder, "", "");
    _ = ppt_placeholder.fontSize(16.5).lineHeightMul(1.5).colorHex(0x799BB8);
    try ui.displayStore(a, ppt_placeholder, &state.is_docx, .none, .block);

    const docx_placeholder = try ui.textStore([]const u8, a, &state.docx_placeholder, "", "");
    _ = docx_placeholder.fontSize(16.5).lineHeightMul(1.5).colorHex(0x799BB8);
    try ui.displayStore(a, docx_placeholder, &state.is_docx, .block, .none);

    const placeholder_overlay = try ui.div(a);
    _ = placeholder_overlay.absolute().top(0).left(0).right(0).fontSize(16.5).lineHeightMul(1.5)
        .colorHex(0x799BB8)
        .children(&.{ ppt_placeholder, docx_placeholder });
    try ui.displayStore(a, placeholder_overlay, &state.has_text, .none, .block);

    // Place placeholder_overlay BEFORE chat_input so hit-testing always lands on
    // chat_input first (even while the placeholder is typing or full).
    const input_area = try ui.div(a);
    _ = input_area.relative().wFull().minH(ui.px(48)).children(&.{ placeholder_overlay, chat_input });

    const ppt_icon = try ui.svg(a, ppt_icon_svg);
    _ = ppt_icon.w(ui.px(16)).h(ui.px(16)).colorHex(0xDDF0FF);
    const ppt_icon_holder = try ui.div(a);
    _ = ppt_icon_holder.flex().itemsCenter().children(&.{ppt_icon});
    try ui.displayStore(a, ppt_icon_holder, &state.is_docx, .none, .flex);

    const docx_icon = try ui.svg(a, docx_icon_svg);
    _ = docx_icon.w(ui.px(16)).h(ui.px(16)).colorHex(0xDDF0FF);
    const docx_icon_holder = try ui.div(a);
    _ = docx_icon_holder.flex().itemsCenter().children(&.{docx_icon});
    try ui.displayStore(a, docx_icon_holder, &state.is_docx, .flex, .none);

    const selected_label = try ui.textStore([]const u8, a, &state.type_label, "", "");
    _ = selected_label.colorHex(0xF4FAFF).fontSize(13);

    const dropdown_arrow = try ui.svg(a,
        \\<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m6 9 6 6 6-6"/></svg>
    );
    _ = dropdown_arrow.w(ui.px(14)).h(ui.px(14)).colorHex(0xBFE2FA);

    const dropdown_trigger = try ui.button(a, "");
    _ = dropdown_trigger.h(ui.px(34)).px(13).rounded(999)
        .bgColor(ui.rgba(control_bg)).border(1, control_border)
        .with(.{ .shadow = control_shadow })
        .colorHex(0xF4FAFF).fontSize(13).gap(7)
        .hover_of(&.{ .{ .bg = ui.rgba(control_hover_bg) }, .{ .border = ui.border(1, control_hover_border) } })
        .children(&.{ ppt_icon_holder, docx_icon_holder, selected_label, dropdown_arrow })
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

    const dropdown_menu = try ui.div(a);
    _ = dropdown_menu.absolute().top(menu_open_y).left(0).z(20).w(ui.px(menu_w)).p(5).rounded(13)
        .bgColor(ui.rgba(0xFA0D2C4B)).border(1, 0xFF3C76AC)
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 12, .blur = 30, .spread = -2, .color = ui.rgba(0xA0010810) } })
        .flexCol().gap(2).children(&.{ ppt_option, docx_option });
    try ui.displayStore(a, dropdown_menu, &state.menu_visible, .flex, .none);
    try ui.motionStore(a, dropdown_menu, &state.menu_motion);

    const dropdown = try ui.div(a);
    _ = dropdown.relative().z(20).flex().itemsCenter().children(&.{ dropdown_trigger, dropdown_menu })
        .on_click_fn(AppState.onControlsClick, state);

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
    _ = controls_row.wFull().flex().itemsCenter().gap(9).children(&.{ dropdown, attach_button });

    const composer = try ui.div(a);
    _ = composer.relative().minH(ui.px(126)).flexCol().with(.{ .justify = .space_between }).gap(14).px(20).py(15)
        .rounded(18).bgColor(ui.rgba(0x9E071E38)).border(1, 0x6E3B72A6)
        .with(.{ .glass = .{ .blur = 18, .specular = 0.42 } })
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 14, .blur = 64, .spread = -4, .color = ui.rgba(0x58010914) } })
        .focus_within_of(&.{.{ .border = ui.border(1.1, 0x9E5094CC) }})
        .on_hover_fn(AppState.onComposerHover, state)
        .on_click_fn(AppState.onComposerClick, state)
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

    // The input floats in the water; the layer moves it as the camera pans away.
    const composer_layer = try ui.div(a);
    _ = composer_layer.absolute().left(0).top(0).wFull().hFull().flex().itemsCenter().justifyCenter()
        .children(&.{shell});
    try ui.positionStore(a, composer_layer, &state.composer_offset);
    try ui.displayStore(a, composer_layer, &state.composer_layer_shown, .flex, .none);

    const workspace_view = try buildWorkspaceView(a, state);
    try ui.positionStore(a, workspace_view, &state.workspace_offset);
    try ui.displayStore(a, workspace_view, &state.workspace_shown, .flex, .none);

    const stage = try ui.div(a);
    _ = stage.relative().wFull().hScreen().bg(0x031528)
        .children(&.{ ocean_canvas, composer_layer, workspace_view, ocean_front });

    const transition_canvas = try ui.canvas(a);
    _ = transition_canvas.absolute().inset(0).z(100).wFull().hFull()
        .with(.{ .pointer = false })
        .paintCanvas(paintTransition, state, true);
    try ui.displayStore(a, transition_canvas, &state.transition_active, .block, .none);

    const loader = try buildLoader(a, state);
    const version_label = try buildVersion(a, state);

    const root = try ui.div(a);
    _ = root.relative().wFull().hScreen().bg(0x031528).colorHex(0xF0F9FF)
        .on_pointer_move_fn(AppState.onStagePointerMove, state)
        .on_hover_fn(AppState.onStageHover, state)
        .on_click_fn(AppState.onStagePress, state)
        .children(&.{ stage, transition_canvas, loader, version_label });
    return root;
}

/// Frosted glass of the panels floating in the water, as the input.
const panel_bg: u32 = 0x9E071E38;
const panel_border: u32 = 0x6E3B72A6;
const panel_shadow: ui.Shadow = .{ .offset_x = 0, .offset_y = 14, .blur = 48, .spread = -6, .color = .{ .r = 0.004, .g = 0.035, .b = 0.08, .a = 0.35 } };

fn glassPanel(e: *ui.Element, radius: f32) *ui.Element {
    return e.rounded(radius).bgColor(ui.rgba(panel_bg)).border(1, panel_border)
        .with(.{ .glass = .{ .blur = 18, .specular = 0.42 } })
        .with(.{ .shadow = panel_shadow });
}

/// Colours of the chat sidebar, a dark ocean palette.
const chat_sidebar_bg: u32 = 0xFF041524;
const chat_bubble_bg: u32 = 0xFF0E4A6B;
const chat_bubble_text: u32 = 0xF2FAFD;
const chat_box_bg: u32 = 0xFF072138;
const chat_box_border: u32 = 0xFF1B4B72;
const chat_box_focus_border: u32 = 0xFF2C72A6;
const chat_input_text: u32 = 0xE8F4FA;
const chat_placeholder: u32 = 0x7FA6C2;
const chat_attach_bg: u32 = 0xFF123A5C;
const chat_attach_hover_bg: u32 = 0xFF194D78;
const chat_attach_border: u32 = 0xFF265E8A;
const chat_attach_icon: u32 = 0xD4EBF9;
const chat_send_bg: u32 = 0xFF1583B0;
const chat_send_hover_bg: u32 = 0xFF1B9BD0;
/// Padding of the message list, which `fitChat` keeps clear below the newest message.
const chat_list_pad_bottom: f32 = 14;

const chat_attach_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M18.375 12.739l-7.693 7.693a4.5 4.5 0 01-6.364-6.364l10.94-10.94A3 3 0 1119.5 7.372L8.552 18.32m.009-.01l-.01.01m5.699-9.941l-7.81 7.81a1.5 1.5 0 002.112 2.13"/></svg>
;

const chat_send_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M4.5 10.5L12 3m0 0l7.5 7.5M12 3v18"/></svg>
;

/// The workspace floats in the water one view width to the right of the input; the camera pans
/// to it after Enter. The chat is a solid sidebar on the right edge with a light shadow cast over
/// the ocean, which fills the rest.
fn buildWorkspaceView(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    // Messages stack from the top, each sent message right-aligned in its bubble. The list is
    // absolute in a box that only flex-grow sizes, so it never pushes the input down; `fitChat`
    // drops the oldest when they no longer fit.
    var rows: [chat_slots]*ui.Element = undefined;
    for (0..chat_slots) |i| {
        const message = try ui.textStore([]const u8, a, &state.chat_texts[i], "", "");
        _ = message.fontSize(15).lineHeightMul(1.55).colorHex(chat_bubble_text);
        const bubble = try ui.div(a);
        _ = bubble.maxW(ui.pct(85)).px(16).py(10).bgColor(ui.rgba(chat_bubble_bg))
            .with(.{ .radius = .{ .tl = 18, .tr = 7, .br = 18, .bl = 18 } })
            .fontSize(15).lineHeightMul(1.55).colorHex(chat_bubble_text)
            .children(&.{message});
        const row = try ui.div(a);
        if (i == 0) {
            // The first message carries what was attached to the prompt, above its bubble.
            try ui.displayStore(a, bubble, &state.first_text_shown, .block, .none);
            const media = try buildFirstMessageMedia(a, state);
            _ = row.wFull().flexShrink(0).flexCol().with(.{ .align_items = .end }).gap(8)
                .children(&.{ media, bubble });
        } else {
            _ = row.wFull().flexShrink(0).flex().with(.{ .justify = .end }).children(&.{bubble});
        }
        try ui.displayStore(a, row, &state.chat_visible[i], .flex, .none);
        rows[i] = row;
    }
    state.chat_rows = rows;

    const chat_list = try ui.div(a);
    _ = chat_list.absolute().inset(0).p4(24, 20, chat_list_pad_bottom, 20).flexCol().gap(18)
        .children(&rows);

    const chat_area = try ui.div(a);
    _ = chat_area.relative().wFull().flex1().children(&.{chat_list});
    state.chat_area = chat_area;

    // Files attached in the chat input, as chips above the text.
    var chips: [attachment_count]*ui.Element = undefined;
    for (0..attachment_count) |i| {
        const name = try ui.textStore([]const u8, a, &state.chat_file_names[i], "", "");
        _ = name.fontSize(13).colorHex(chat_attach_icon);
        const remove_label = try ui.textNode(a, "×");
        _ = remove_label.fontSize(14).colorHex(chat_attach_icon);
        state.chat_file_context[i] = .{ .state = state, .index = i };
        const remove = try ui.button(a, "");
        _ = remove.w(ui.px(22)).h(ui.px(22)).rounded(999)
            .hover_of(&.{.{ .bg = ui.rgba(chat_attach_hover_bg) }})
            .children(&.{remove_label})
            .on_click_fn(AppState.onRemoveChatFile, &state.chat_file_context[i]);
        const chip = try ui.div(a);
        _ = chip.h(ui.px(28)).p4(0, 3, 0, 12).gap(4).flex().itemsCenter().rounded(999)
            .bgColor(ui.rgba(chat_attach_bg)).border(1, chat_attach_border)
            .children(&.{ name, remove });
        try ui.displayStore(a, chip, &state.chat_file_visible[i], .flex, .none);
        chips[i] = chip;
    }
    const chips_row = try ui.div(a);
    _ = chips_row.wFull().flex().with(.{ .wrap = true }).gap(8).children(&chips);
    try ui.displayStore(a, chips_row, &state.chat_files_any, .flex, .none);

    const sidebar_input = try ui.inputText(a);
    _ = sidebar_input.rows(1).placeholder("Escribe un mensaje...").wFull().maxH(ui.px(132))
        .bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 }).colorHex(chat_input_text)
        .placeholderColorHex(chat_placeholder).fontSize(15).lineHeightMul(1.4)
        .scrollbarColorHex(0x143A57)
        .on_change_fn(AppState.onChatInputChange, state)
        .on_submit_fn(AppState.onChatSubmit, state);
    state.sidebar_input = sidebar_input;

    const attach_icon_el = try ui.svg(a, chat_attach_icon_svg);
    _ = attach_icon_el.w(ui.px(17)).h(ui.px(17));
    const attach_btn = try ui.button(a, "");
    _ = attach_btn.w(ui.px(34)).h(ui.px(34)).flexShrink(0).rounded(999)
        .bgColor(ui.rgba(chat_attach_bg)).border(1, chat_attach_border).colorHex(chat_attach_icon)
        .hover_of(&.{.{ .bg = ui.rgba(chat_attach_hover_bg) }})
        .children(&.{attach_icon_el})
        .on_click_fn(AppState.onChatAttachClick, state);

    const send_icon = try ui.svg(a, chat_send_icon_svg);
    _ = send_icon.w(ui.px(17)).h(ui.px(17));
    const send_btn = try ui.button(a, "");
    _ = send_btn.w(ui.px(34)).h(ui.px(34)).flexShrink(0).rounded(999)
        .bgColor(ui.rgba(chat_send_bg)).colorHex(0xFFFFFF)
        .hover_of(&.{.{ .bg = ui.rgba(chat_send_hover_bg) }})
        .children(&.{send_icon})
        .on_click_fn(AppState.onChatSend, state);

    const actions = try ui.div(a);
    _ = actions.wFull().flex().itemsCenter().with(.{ .justify = .space_between })
        .children(&.{ attach_btn, send_btn });

    const chat_box = try ui.div(a);
    _ = chat_box.wFull().px(14).py(12).flexCol().gap(10).rounded(18)
        .bgColor(ui.rgba(chat_box_bg)).border(1, chat_box_border)
        .focus_within_of(&.{.{ .border = ui.border(1, chat_box_focus_border) }})
        .children(&.{ chips_row, sidebar_input, actions });

    const chat_footer = try ui.div(a);
    _ = chat_footer.wFull().flexShrink(0).p4(8, 16, 16, 16).children(&.{chat_box});

    const sidebar = try ui.div(a);
    _ = sidebar.w(ui.px(400)).hFull().flexShrink(0).bgColor(ui.rgba(chat_sidebar_bg))
        .with(.{ .shadow = .{ .offset_x = -6, .offset_y = 0, .blur = 24, .spread = -4, .color = .{ .r = 0, .g = 0.02, .b = 0.05, .a = 0.3 } } })
        .flexCol().children(&.{ chat_area, chat_footer });

    const view = try ui.div(a);
    _ = view.absolute().left(0).top(0).wFull().hFull().flex().with(.{ .justify = .end })
        .children(&.{sidebar});
    return view;
}

/// Side of a picture shown in the chat, in logical px: small, so it stays out of the
/// conversation's way; all four attachments fit on one line of the sidebar.
const chat_media_px: f32 = 56;

/// Pictures and file names of the first message, right-aligned above its bubble.
fn buildFirstMessageMedia(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    var items: [attachment_count]*ui.Element = undefined;
    for (0..attachment_count) |i| {
        const picture = try ui.image(a, "");
        _ = picture.w(ui.px(chat_media_px)).h(ui.px(chat_media_px)).flexShrink(0).rounded(10)
            .bgColor(ui.rgba(chat_box_bg)).border(1, chat_box_border)
            .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 3, .blur = 10, .spread = -4, .color = ui.rgba(0x80010810) } });
        try ui.displayStore(a, picture, &state.first_media_is_image[i], .block, .none);
        state.first_media_images[i] = picture;

        const name = try ui.textStore([]const u8, a, &state.first_media_names[i], "", "");
        _ = name.fontSize(13).colorHex(chat_attach_icon);
        const chip = try ui.div(a);
        _ = chip.h(ui.px(30)).px(12).flex().itemsCenter().rounded(999)
            .bgColor(ui.rgba(chat_attach_bg)).border(1, chat_attach_border)
            .children(&.{name});
        try ui.displayStore(a, chip, &state.first_media_is_image[i], .none, .flex);

        const item = try ui.div(a);
        _ = item.flex().itemsCenter().children(&.{ picture, chip });
        try ui.displayStore(a, item, &state.first_media_visible[i], .flex, .none);
        items[i] = item;
    }
    const strip = try ui.div(a);
    _ = strip.maxW(ui.pct(85)).flex().with(.{ .wrap = true }).with(.{ .justify = .end })
        .itemsCenter().gap(8).children(&items);
    try ui.displayStore(a, strip, &state.first_media_any, .flex, .none);
    return strip;
}

/// Moves the files attached to the input into the first message of the chat: a picture hands
/// its decoded thumbnail over, a document shows its name. Returns true when there was any.
fn moveAttachmentsToChat(state: *AppState) bool {
    var shown: usize = 0;
    for (0..attachment_count) |i| {
        if (!state.attachment_visible[i].get()) continue;
        const is_image = state.attachment_is_image[i].get();
        state.first_media_names[shown].set("");
        if (state.first_media_owned_names[shown]) |old| state.a.free(old);
        state.first_media_owned_names[shown] = null;
        if (is_image) {
            state.first_media_images[shown].moveImageFrom(state.attachment_images[i]) catch continue;
        } else {
            const path = state.attachment_paths[i] orelse continue;
            const label = state.a.dupe(u8, baseName(path)) catch continue;
            state.first_media_owned_names[shown] = label;
            state.first_media_names[shown].set(label);
        }
        state.first_media_is_image[shown].set(is_image);
        state.first_media_visible[shown].set(true);
        shown += 1;
    }
    state.first_media_any.set(shown > 0);
    return shown > 0;
}

/// Empties the pictures and names of the first message, when it leaves the chat.
fn clearFirstMedia(state: *AppState) void {
    for (0..attachment_count) |i| {
        state.first_media_visible[i].set(false);
        state.first_media_names[i].set("");
        if (state.first_media_owned_names[i]) |owned| state.a.free(owned);
        state.first_media_owned_names[i] = null;
        state.first_media_images[i].setImageSource("") catch {};
    }
    state.first_media_any.set(false);
    state.first_text_shown.set(true);
}

/// Sends the chat input: its files and text go to the dev console, the message joins the chat
/// and the input is cleared. Nothing is sent with neither text nor files.
fn sendChatMessage(state: *AppState, value: []const u8) void {
    const trimmed = std.mem.trim(u8, value, " \t\r\n");
    const has_files = state.chat_files_any.get();
    if (trimmed.len == 0 and !has_files) return;
    if (dev_console) {
        for (state.chat_file_paths, 0..) |path, index| {
            if (!state.chat_file_visible[index].get()) continue;
            if (path) |full| state.console.attachment(baseName(full), full);
        }
        state.console.message(trimmed);
    }
    // Copied before the input is cleared: `value` may point into the input's own buffer.
    if (trimmed.len > 0) {
        appendChat(state, trimmed);
    } else {
        appendChatFileNames(state);
    }
    for (0..attachment_count) |index| removeChatFile(state, index);
    if (state.sidebar_input) |input| _ = input.value("");
}

/// A message with files and no text shows the names of its files.
fn appendChatFileNames(state: *AppState) void {
    var names = std.ArrayListUnmanaged(u8){};
    defer names.deinit(state.a);
    for (state.chat_file_paths, 0..) |path, index| {
        if (!state.chat_file_visible[index].get()) continue;
        const full = path orelse continue;
        if (names.items.len > 0) names.appendSlice(state.a, ", ") catch return;
        names.appendSlice(state.a, baseName(full)) catch return;
    }
    if (names.items.len > 0) appendChat(state, names.items);
}

/// Puts a file the picker thread read in the first free chip of the chat input; on success
/// the chip owns its memory.
fn showChatFile(state: *AppState, item: *PickedAttachment) !void {
    const index = for (&state.chat_file_visible, 0..) |*visible, i| {
        if (!visible.get()) break i;
    } else return error.NoFreeSlot;
    const name = baseName(item.path);
    const ext_at = std.mem.lastIndexOfScalar(u8, name, '.') orelse name.len;
    const label = try std.mem.concat(state.a, u8, &.{ item.short_name, name[ext_at..] });
    // Frees the name and the unused thumbnail; the path moves to the chip.
    const path = item.path;
    item.path = item.path[0..0];
    item.deinit(state.a);

    state.chat_file_names[index].set("");
    if (state.chat_file_owned_names[index]) |old| state.a.free(old);
    state.chat_file_owned_names[index] = label;
    state.chat_file_names[index].set(label);
    if (state.chat_file_paths[index]) |old| state.a.free(old);
    state.chat_file_paths[index] = path;
    state.chat_file_visible[index].set(true);
    state.chat_files_any.set(true);
}

fn removeChatFile(state: *AppState, index: usize) void {
    state.chat_file_visible[index].set(false);
    state.chat_file_names[index].set("");
    if (state.chat_file_owned_names[index]) |name| state.a.free(name);
    state.chat_file_owned_names[index] = null;
    if (state.chat_file_paths[index]) |path| state.a.free(path);
    state.chat_file_paths[index] = null;
    var any = false;
    for (&state.chat_file_visible) |*visible| any = any or visible.get();
    state.chat_files_any.set(any);
}

fn appendChat(state: *AppState, text: []const u8) void {
    const copy = state.a.dupe(u8, text) catch return;
    var dropped: ?[]u8 = null;
    if (state.chat_count == chat_slots) {
        dropped = state.chat_owned[0];
        std.mem.copyForwards(?[]u8, state.chat_owned[0 .. chat_slots - 1], state.chat_owned[1..]);
        state.chat_count -= 1;
        clearFirstMedia(state);
    }
    state.chat_owned[state.chat_count] = copy;
    state.chat_count += 1;
    syncChat(state, dropped);
}

fn dropOldestChat(state: *AppState) void {
    if (state.chat_count == 0) return;
    const dropped = state.chat_owned[0];
    std.mem.copyForwards(?[]u8, state.chat_owned[0 .. chat_slots - 1], state.chat_owned[1..]);
    state.chat_owned[chat_slots - 1] = null;
    state.chat_count -= 1;
    // Only the first message carries pictures, and it is the one that leaves.
    clearFirstMedia(state);
    syncChat(state, dropped);
}

fn clearChat(state: *AppState) void {
    for (&state.chat_texts) |*chat_text| chat_text.set("");
    for (&state.chat_owned) |*message| {
        if (message.*) |owned| state.a.free(owned);
        message.* = null;
    }
    state.chat_count = 0;
    for (&state.chat_visible) |*visible| visible.set(false);
    clearFirstMedia(state);
}

/// Shows the messages in `chat_owned`, then frees `dropped`. Every slot is emptied first: a store
/// keeps its old slice when the new text is equal, so a freed slice must not stay in any store.
fn syncChat(state: *AppState, dropped: ?[]u8) void {
    for (&state.chat_texts) |*chat_text| chat_text.set("");
    if (dropped) |owned| state.a.free(owned);
    for (0..chat_slots) |i| {
        state.chat_texts[i].set(state.chat_owned[i] orelse "");
        state.chat_visible[i].set(i < state.chat_count);
    }
}

/// Drops the oldest message while the newest no longer fits above the input. Runs on the UI
/// thread once a frame, after layout; one message per frame is enough to settle.
fn fitChat(state: *AppState) void {
    if (state.chat_count < 2 or !state.workspace_shown.get()) return;
    const area = state.chat_area orelse return;
    const ab = area.node.getRect();
    if (ab.h <= 0) return;
    const last = state.chat_rows[state.chat_count - 1].node.getRect();
    if (last.h > 0 and last.y + last.h > ab.y + ab.h - chat_list_pad_bottom + 0.5) dropOldestChat(state);
}

/// Dev builds only: a console window opened behind the app. What is being typed in either input
/// shows live on its last line, after `> `. Each prompt sent replaces that line with its attached
/// files, one `[name.extension](full path)` per line, then the message itself.
const DevConsole = struct {
    out: ?w.HANDLE = null,
    allocated: bool = false,
    /// Where the live line of the text being typed starts, while one is shown.
    live_at: ?w.COORD = null,

    fn open(self: *DevConsole) void {
        if (!dev_console) return;
        // Fails when the app already runs in a console (a build without -Dgui); that one is used.
        self.allocated = w.AllocConsole() != 0;
        const raw = w.CreateFileW(w.utf16z("CONOUT$"), w.GENERIC_READ | w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, 0, null);
        if (raw != w.INVALID_HANDLE_VALUE) self.out = @ptrFromInt(@as(usize, @bitCast(raw)));
        if (!self.allocated) return;
        _ = w.SetConsoleTitleW(w.utf16z("app-html · consola dev"));
        // Ctrl+C or the close button of a console end its process, and this console is the app's.
        _ = w.SetConsoleCtrlHandler(null, 1);
        const hwnd = w.GetConsoleWindow() orelse return;
        if (w.GetSystemMenu(hwnd, 0)) |menu| _ = w.DeleteMenu(menu, w.SC_CLOSE, w.MF_BYCOMMAND);
        // Behind every other window, without taking the focus: the app opens in front of it.
        _ = w.SetWindowPos(hwnd, w.HWND_BOTTOM, 0, 0, 0, 0, w.SWP_NOMOVE | w.SWP_NOSIZE | w.SWP_NOACTIVATE);
    }

    /// Reports crashes in this console instead of closing it with the app.
    fn watchCrashes(self: *const DevConsole) void {
        if (!dev_console) return;
        crash_console = self.*;
        _ = w.SetUnhandledExceptionFilter(onCrash);
        self.write("Consola dev de app-html: aquí se ve lo que escribes, lo que envías y cualquier error.\n\n");
    }

    /// Keeps the console open until Enter is pressed, so a fatal error can be read.
    fn waitForEnter(self: *const DevConsole) void {
        if (self.out == null) return;
        self.write("Presiona Enter para cerrar esta ventana.\n");
        const raw = w.CreateFileW(w.utf16z("CONIN$"), w.GENERIC_READ | w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, 0, null);
        if (raw == w.INVALID_HANDLE_VALUE) return;
        const in: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
        defer _ = w.CloseHandle(in);
        var buf: [64]u16 = undefined;
        var got: u32 = 0;
        _ = w.ReadConsoleW(in, &buf, buf.len, &got, null);
    }

    fn close(self: *DevConsole) void {
        if (!dev_console) return;
        if (self.out) |out| _ = w.CloseHandle(out);
        self.out = null;
        if (self.allocated) _ = w.FreeConsole();
        self.allocated = false;
    }

    fn hex(self: *const DevConsole, v: usize) void {
        var buf: [2 + 16]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "0x{X}", .{v}) catch return;
        self.write(text);
    }

    /// Shows `text`, the input as it is now, on the live line, in place of what it showed before.
    fn typing(self: *DevConsole, text: []const u8) void {
        const out = self.out orelse return;
        self.clearLive();
        if (text.len == 0) return;
        var info: w.CONSOLE_SCREEN_BUFFER_INFO = undefined;
        if (w.GetConsoleScreenBufferInfo(out, &info) == 0) return;
        self.live_at = info.dwCursorPosition;
        self.write("> ");
        self.write(text);
    }

    /// Blanks the live line and puts the cursor back where it started.
    fn clearLive(self: *DevConsole) void {
        const out = self.out orelse return;
        const at = self.live_at orelse return;
        self.live_at = null;
        var info: w.CONSOLE_SCREEN_BUFFER_INFO = undefined;
        if (w.GetConsoleScreenBufferInfo(out, &info) == 0) return;
        const width: i32 = info.dwSize.X;
        const cur = info.dwCursorPosition;
        const cells = (@as(i32, cur.Y) - at.Y) * width + (@as(i32, cur.X) - at.X);
        if (cells > 0) {
            var filled: u32 = 0;
            _ = w.FillConsoleOutputCharacterW(out, ' ', @intCast(cells), at, &filled);
        }
        _ = w.SetConsoleCursorPosition(out, at);
    }

    fn attachment(self: *DevConsole, name: []const u8, path: []const u8) void {
        self.clearLive();
        self.write("[");
        self.write(name);
        self.write("](");
        self.write(path);
        self.write(")\n");
    }

    /// The message line; a blank line closes the entry.
    fn message(self: *DevConsole, text: []const u8) void {
        self.clearLive();
        if (text.len > 0) {
            self.write(text);
            self.write("\n");
        }
        self.write("\n");
    }

    /// Writes UTF-8 `text` through a stack buffer of UTF-16, so any language shows as typed.
    fn write(self: *const DevConsole, text: []const u8) void {
        const out = self.out orelse return;
        var buf: [256]u16 = undefined;
        var len: usize = 0;
        var it = (std.unicode.Utf8View.init(text) catch return).iterator();
        while (it.nextCodepoint()) |cp| {
            if (len + 2 > buf.len) {
                _ = w.WriteConsoleW(out, &buf, @intCast(len), null, null);
                len = 0;
            }
            if (cp < 0x10000) {
                buf[len] = @intCast(cp);
                len += 1;
            } else {
                const v: u32 = cp - 0x10000;
                buf[len] = @intCast(0xD800 + (v >> 10));
                buf[len + 1] = @intCast(0xDC00 + (v & 0x3FF));
                len += 2;
            }
        }
        if (len > 0) _ = w.WriteConsoleW(out, &buf, @intCast(len), null, null);
    }
};

/// The dev console that crash reports go to; set once the console is open.
var crash_console: DevConsole = .{};

/// Dev builds: an unhandled exception (an access violation, say) is written to the dev console
/// with where it happened, and the console waits for Enter instead of vanishing with the app.
fn onCrash(info: *w.EXCEPTION_POINTERS) callconv(.winapi) i32 {
    const rec = info.ExceptionRecord;
    const at = @intFromPtr(rec.ExceptionAddress);
    // The module this code lives in: the exe, or the app DLL when a launcher runs it.
    // GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT
    var module: ?w.HINSTANCE = null;
    _ = w.GetModuleHandleExW(0x4 | 0x2, @ptrCast(&onCrash), &module);
    const base = @intFromPtr(module orelse w.GetModuleHandleW(null));
    crash_console.write("\nLa app se cerró por un error: código ");
    crash_console.hex(rec.ExceptionCode);
    if (at >= base and at - base < 64 << 20) {
        crash_console.write(" en app+");
        crash_console.hex(at - base);
    } else {
        crash_console.write(" en ");
        crash_console.hex(at);
    }
    crash_console.write("\n");
    crash_console.waitForEnter();
    return w.EXCEPTION_EXECUTE_HANDLER;
}

/// Brightness and lap time of the light going round an attachment card.
const card_light_strength: f32 = 0.3;
const card_light_lap_seconds: f32 = 7.0;

/// Logical size of an attachment card.
const attachment_card_px: f32 = 76;
/// Image thumbnails are decoded at twice the card size so they stay sharp up to 200 % scaling.
const attachment_thumb_px: u32 = 2 * @as(u32, @intFromFloat(attachment_card_px));
const attachment_max_bytes: u64 = 25 * 1024 * 1024;

fn buildAttachmentPreview(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    var cards: [attachment_count]*ui.Element = undefined;
    for (0..attachment_count) |i| {
        const preview_image = try ui.image(a, "");
        _ = preview_image.absolute().inset(0).wFull().hFull().rounded(13);
        try ui.displayStore(a, preview_image, &state.attachment_is_image[i], .block, .none);
        state.attachment_images[i] = preview_image;

        // Document tile: a page in the colour of its type with the type's initial on it.
        const doc_icon = try ui.svg(a, "");
        _ = doc_icon.absolute().inset(0).wFull().hFull();
        state.attachment_doc_icons[i] = doc_icon;
        const letter = try ui.textStore([]const u8, a, &state.attachment_letters[i], "", "");
        _ = letter.fontSize(16).colorHex(0xFFFFFF).mt(5);
        const page = try ui.div(a);
        _ = page.relative().w(ui.px(32)).h(ui.px(38)).flex().itemsCenter().justifyCenter()
            .children(&.{ doc_icon, letter });
        const name = try ui.textStore([]const u8, a, &state.attachment_names[i], "", "");
        _ = name.fontSize(10).lineHeightPx(12).colorHex(0xD8EAF8);
        const doc_tile = try ui.div(a);
        _ = doc_tile.absolute().inset(0).flexCol().itemsCenter().justifyCenter().gap(5).px(4)
            .children(&.{ page, name });
        try ui.displayStore(a, doc_tile, &state.attachment_is_image[i], .none, .flex);

        const remove_label = try ui.textNode(a, "×");
        _ = remove_label.fontSize(13).colorHex(0xFFFFFF);
        const remove = try ui.button(a, "");
        state.remove_context[i] = .{ .state = state, .index = i };
        _ = remove.absolute().top(4).right(4).z(2).w(ui.px(20)).h(ui.px(20))
            .rounded(999).bgColor(ui.rgba(0xE6061829)).border(1, 0xFF4B7FB2)
            .hover_of(&.{.{ .bg = ui.rgb(0x1D5A8C) }})
            .children(&.{remove_label})
            .on_click_fn(AppState.onRemoveAttachment, &state.remove_context[i]);

        // Drawn over the thumbnail, so the light shows on images too.
        const light = try ui.div(a);
        _ = light.absolute().inset(0).rounded(14);
        try ui.nativeGlowStore(a, light, &state.attachment_glows[i]);

        const card = try ui.div(a);
        _ = card.relative().w(ui.px(attachment_card_px)).h(ui.px(attachment_card_px)).rounded(14)
            .bgColor(ui.rgba(0xFF0E2D4C)).border(1, 0xFF3A73A8)
            .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 6, .blur = 16, .spread = -4, .color = ui.rgba(0x80010810) } })
            .children(&.{ preview_image, doc_tile, light, remove });
        try ui.displayStore(a, card, &state.attachment_visible[i], .block, .none);
        try ui.motionStore(a, card, &state.card_motion[i]);
        cards[i] = card;
    }

    const row = try ui.div(a);
    _ = row.wFull().flex().itemsCenter().with(.{ .justify = .end }).gap(8).children(&.{
        cards[0], cards[1], cards[2], cards[3],
    });
    return row;
}

fn firstFreeAttachment(state: *AppState) ?usize {
    for (&state.attachment_visible, 0..) |*visible, i| {
        if (!visible.get()) return i;
    }
    return null;
}

fn removeAttachment(state: *AppState, index: usize) void {
    state.attachment_visible[index].set(false);
    state.attachment_names[index].set("");
    state.attachment_letters[index].set("");
    // Frees the thumbnail now rather than when the slot is reused.
    state.attachment_images[index].setImageThumbnail("", attachment_thumb_px) catch {};
    if (state.attachment_owned_names[index]) |name| state.a.free(name);
    state.attachment_owned_names[index] = null;
    if (state.attachment_paths[index]) |path| state.a.free(path);
    state.attachment_paths[index] = null;
}

const AttachmentKind = enum { image, svg, pdf, office, text };

const AttachmentType = struct {
    ext: []const u8,
    kind: AttachmentKind,
    /// Initial and page colour of a document tile.
    letter: []const u8 = "",
    page_svg: []const u8 = "",
};

fn pageSvg(comptime fill: []const u8, comptime fold: []const u8) []const u8 {
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"32\" height=\"38\" viewBox=\"0 0 32 38\">" ++
        "<path d=\"M5 0h16l11 11v22a5 5 0 0 1-5 5H5a5 5 0 0 1-5-5V5a5 5 0 0 1 5-5z\" fill=\"" ++ fill ++ "\"/>" ++
        "<path d=\"M21 0l11 11h-7a4 4 0 0 1-4-4z\" fill=\"" ++ fold ++ "\"/></svg>";
}

const pdf_page = pageSvg("#D9434B", "#F09A9E");
const word_page = pageSvg("#2F6FE0", "#93B6F2");
const slides_page = pageSvg("#E0762F", "#F2B88F");
const sheet_page = pageSvg("#25935A", "#8DD0AB");
const text_page = pageSvg("#5D7690", "#AFC0D1");

/// The only files that can be attached. Executables, scripts, shortcuts and macro-enabled
/// Office files are not on the list, and every file must also look like its type inside.
const attachment_types = [_]AttachmentType{
    .{ .ext = ".png", .kind = .image },
    .{ .ext = ".jpg", .kind = .image },
    .{ .ext = ".jpeg", .kind = .image },
    .{ .ext = ".gif", .kind = .image },
    .{ .ext = ".bmp", .kind = .image },
    .{ .ext = ".tif", .kind = .image },
    .{ .ext = ".tiff", .kind = .image },
    .{ .ext = ".svg", .kind = .svg },
    .{ .ext = ".pdf", .kind = .pdf, .letter = "P", .page_svg = pdf_page },
    .{ .ext = ".docx", .kind = .office, .letter = "D", .page_svg = word_page },
    .{ .ext = ".pptx", .kind = .office, .letter = "P", .page_svg = slides_page },
    .{ .ext = ".xlsx", .kind = .office, .letter = "X", .page_svg = sheet_page },
    .{ .ext = ".csv", .kind = .text, .letter = "C", .page_svg = sheet_page },
    .{ .ext = ".txt", .kind = .text, .letter = "T", .page_svg = text_page },
    .{ .ext = ".md", .kind = .text, .letter = "M", .page_svg = text_page },
};

/// File-dialog filter built from `attachment_types`.
const picker_filter = blk: {
    var all: []const u8 = "";
    var images: []const u8 = "";
    var documents: []const u8 = "";
    for (attachment_types) |t| {
        const pattern = "*" ++ t.ext;
        all = all ++ (if (all.len > 0) ";" else "") ++ pattern;
        if (t.kind == .image or t.kind == .svg) {
            images = images ++ (if (images.len > 0) ";" else "") ++ pattern;
        } else {
            documents = documents ++ (if (documents.len > 0) ";" else "") ++ pattern;
        }
    }
    const utf8 = "Imágenes y documentos\x00" ++ all ++ "\x00Imágenes\x00" ++ images ++
        "\x00Documentos\x00" ++ documents ++ "\x00\x00";
    @setEvalBranchQuota(20_000);
    break :blk std.unicode.utf8ToUtf16LeStringLiteral(utf8);
};

fn attachmentType(name: []const u8) ?AttachmentType {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return null;
    for (attachment_types) |t| {
        if (std.ascii.eqlIgnoreCase(name[dot..], t.ext)) return t;
    }
    return null;
}

fn baseName(path: []const u8) []const u8 {
    const separator = std.mem.lastIndexOfAny(u8, path, "\\/");
    return if (separator) |at| path[at + 1 ..] else path;
}

/// A chosen file, read, checked and decoded on the picker thread.
const PickedAttachment = struct {
    kind: AttachmentType,
    short_name: []u8,
    /// The full path the file was chosen from.
    path: []u8,
    /// The thumbnail of an image; null for a document, which shows the tile of its type.
    image: ?ui.PreparedImage,
    for_chat: bool,

    fn deinit(self: *PickedAttachment, a: std.mem.Allocator) void {
        a.free(self.short_name);
        a.free(self.path);
        if (self.image) |*image| image.deinit();
    }
};

/// The window of this program the user is working in, to own the dialogs; null when another
/// program has the foreground.
fn appWindow() ?w.HWND {
    const fg = w.GetForegroundWindow() orelse return null;
    var pid: u32 = 0;
    _ = w.GetWindowThreadProcessId(fg, &pid);
    return if (pid == w.GetCurrentProcessId()) fg else null;
}

/// Runs on the picker thread: the dialog, then reading, checking and decoding each chosen file.
/// Each file is handed to the UI thread as soon as it is ready (`showPickedAttachments`).
fn startPicker(state: *AppState, for_chat: bool) void {
    if (state.picker_busy.load(.acquire)) return;
    // A finished picker thread is joined here, before the next one starts.
    if (state.picker_thread) |thread| thread.join();
    state.picker_thread = null;
    state.picker_busy.store(true, .release);
    state.picker_thread = std.Thread.spawn(.{}, pickAttachments, .{ state, appWindow(), for_chat }) catch {
        state.picker_busy.store(false, .release);
        return;
    };
}

/// Runs on the picker thread for the input (`for_chat` false) or the chat input (true).
fn pickAttachments(state: *AppState, owner: ?w.HWND, for_chat: bool) void {
    defer state.picker_busy.store(false, .release);
    state.picker_thread_id.store(w.GetCurrentThreadId(), .release);
    const a = state.a;
    const picked = openFilePicker(a, owner) catch |err| {
        const text: []const u8 = if (err == error.TooManyFiles)
            "Puedes elegir como máximo cuatro archivos a la vez."
        else
            "No se pudieron leer los archivos elegidos.";
        showWarning(a, owner, text);
        return;
    } orelse return;
    defer picked.deinit(a);

    var report = std.ArrayListUnmanaged(u8){};
    defer report.deinit(a);
    for (picked.paths[0..picked.count]) |path| {
        var item = prepareAttachment(a, path, for_chat) catch |err| {
            appendRefusal(a, &report, baseName(path), err);
            continue;
        };
        if (!queuePicked(state, item)) {
            item.deinit(a);
            appendReportLine(a, &report, "Solo caben cuatro archivos adjuntos; el resto no se añadió.", .{});
            break;
        }
    }
    if (report.items.len > 0) showWarning(a, owner, report.items);
}

/// The chat shows a file by its name only, so `for_chat` skips decoding a thumbnail.
fn prepareAttachment(a: std.mem.Allocator, path: []const u8, for_chat: bool) !PickedAttachment {
    const name = baseName(path);
    const kind = attachmentType(name) orelse return error.AttachmentTypeNotAllowed;
    {
        const bytes = try readAttachment(a, path);
        defer a.free(bytes);
        try checkAttachmentContent(kind.kind, bytes);
    }

    var image: ?ui.PreparedImage = null;
    if (!for_chat and (kind.kind == .image or kind.kind == .svg)) {
        var prepared = try ui.prepareImageThumbnail(a, path, attachment_thumb_px);
        if (!prepared.decoded()) {
            prepared.deinit();
            return error.AttachmentUnreadable;
        }
        image = prepared;
    }
    errdefer if (image) |*prepared| prepared.deinit();

    const stem_end = std.mem.lastIndexOfScalar(u8, name, '.') orelse name.len;
    const short_name = try shortenedFileName(a, name[0..stem_end]);
    errdefer a.free(short_name);
    return .{
        .kind = kind,
        .short_name = short_name,
        .path = try a.dupe(u8, path),
        .image = image,
        .for_chat = for_chat,
    };
}

/// Hands `item` to the UI thread, unless the slots are all taken by shown or waiting files.
fn queuePicked(state: *AppState, item: PickedAttachment) bool {
    // Under the lock the UI thread shows files with, so shown and waiting files are not
    // counted twice or missed.
    state.picked_mutex.lock();
    defer state.picked_mutex.unlock();
    if (state.picked_count == attachment_count) return false;
    var taken: usize = 0;
    for (state.picked[0..state.picked_count]) |waiting| {
        if (waiting.for_chat == item.for_chat) taken += 1;
    }
    const shown_slots = if (item.for_chat) &state.chat_file_visible else &state.attachment_visible;
    for (shown_slots) |*shown| {
        if (shown.get()) taken += 1;
    }
    if (taken >= attachment_count) return false;
    state.picked[state.picked_count] = item;
    state.picked_count += 1;
    return true;
}

/// Shows the files the picker thread has made ready. Runs on the UI thread, once a frame.
fn showPickedAttachments(state: *AppState) void {
    state.picked_mutex.lock();
    defer state.picked_mutex.unlock();
    for (state.picked[0..state.picked_count]) |*item| {
        if (item.for_chat) {
            showChatFile(state, item) catch item.deinit(state.a);
            continue;
        }
        const slot = firstFreeAttachment(state) orelse {
            item.deinit(state.a);
            continue;
        };
        showAttachment(state, slot, item) catch item.deinit(state.a);
    }
    state.picked_count = 0;
}

/// Puts `item` in slot `index`; on success the slot owns its memory.
fn showAttachment(state: *AppState, index: usize, item: *PickedAttachment) !void {
    const image = state.attachment_images[index];
    const shows_image = item.image != null;
    if (item.image) |*prepared| {
        try image.setImagePrepared(prepared);
    } else {
        try image.setImageThumbnail("", attachment_thumb_px);
        try state.attachment_doc_icons[index].setImageSource(item.kind.page_svg);
    }

    if (state.attachment_owned_names[index]) |old| state.a.free(old);
    state.attachment_owned_names[index] = item.short_name;
    if (state.attachment_paths[index]) |old| state.a.free(old);
    state.attachment_paths[index] = item.path;
    state.attachment_names[index].set(item.short_name);
    state.attachment_letters[index].set(item.kind.letter);
    state.attachment_is_image[index].set(shows_image);
    state.attachment_visible[index].set(true);
}

/// Closes a dialog the picker thread still shows and waits for the thread, before the elements
/// it hands files to are freed. Files it read after the window closed are dropped.
fn stopPicker(state: *AppState) void {
    const thread = state.picker_thread orelse return;
    // Dialogs close on WM_CLOSE; the bound only keeps a stuck dialog from holding up the exit.
    var tries: usize = 0;
    while (state.picker_busy.load(.acquire)) : (tries += 1) {
        if (tries == 150) {
            thread.detach();
            state.picker_thread = null;
            return;
        }
        const id = state.picker_thread_id.load(.acquire);
        if (id != 0) _ = w.EnumThreadWindows(id, closeShownWindow, 0);
        std.Thread.sleep(20 * std.time.ns_per_ms);
    }
    thread.join();
    state.picker_thread = null;
    for (state.picked[0..state.picked_count]) |*item| item.deinit(state.a);
    state.picked_count = 0;
}

fn closeShownWindow(hwnd: w.HWND, _: w.LPARAM) callconv(.winapi) i32 {
    if (w.IsWindowVisible(hwnd) != 0) _ = w.PostMessageW(hwnd, w.WM_CLOSE, 0, 0);
    return 1;
}

fn readAttachment(a: std.mem.Allocator, path: []const u8) ![]u8 {
    const path_w = try std.unicode.utf8ToUtf16LeAllocZ(a, path);
    defer a.free(path_w);
    const raw = w.CreateFileW(path_w, w.GENERIC_READ, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, w.FILE_ATTRIBUTE_NORMAL, null);
    if (raw == w.INVALID_HANDLE_VALUE) return error.AttachmentOpenFailed;
    const file: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    defer _ = w.CloseHandle(file);
    var file_size: w.LARGE_INTEGER = undefined;
    if (w.GetFileSizeEx(file, &file_size) == 0 or file_size.QuadPart < 0) return error.AttachmentOpenFailed;
    if (file_size.QuadPart == 0) return error.AttachmentEmpty;
    if (file_size.QuadPart > attachment_max_bytes) return error.AttachmentTooLarge;

    const total: usize = @intCast(file_size.QuadPart);
    const bytes = try a.alloc(u8, total);
    errdefer a.free(bytes);
    var done: usize = 0;
    while (done < total) {
        var got: u32 = 0;
        const chunk: u32 = @intCast(@min(total - done, 1 << 24));
        if (w.ReadFile(file, bytes.ptr + done, chunk, &got, null) == 0 or got == 0) return error.AttachmentOpenFailed;
        done += got;
    }
    return bytes;
}

/// Refuses files whose bytes are not what their extension says (a renamed program, for
/// example), Office files with macros and PDFs that run code or carry files.
fn checkAttachmentContent(kind: AttachmentKind, bytes: []const u8) !void {
    switch (kind) {
        .image => if (!isRasterImage(bytes)) return error.AttachmentContentMismatch,
        .svg => if (!motor.media.looksLikeSvgBytes(bytes)) return error.AttachmentContentMismatch,
        .pdf => {
            if (std.mem.indexOf(u8, bytes[0..@min(bytes.len, 1024)], "%PDF-") == null) return error.AttachmentContentMismatch;
            for ([_][]const u8{ "/JavaScript", "/JS", "/Launch", "/EmbeddedFile" }) |name| {
                if (hasPdfName(bytes, name)) return error.AttachmentActiveContent;
            }
        },
        .office => {
            if (!std.mem.startsWith(u8, bytes, "PK\x03\x04")) return error.AttachmentContentMismatch;
            if (std.ascii.indexOfIgnoreCase(bytes, "vbaProject.bin") != null) return error.AttachmentHasMacros;
        },
        .text => {
            const utf16 = std.mem.startsWith(u8, bytes, "\xFF\xFE") or std.mem.startsWith(u8, bytes, "\xFE\xFF");
            if (!utf16 and std.mem.indexOfScalar(u8, bytes[0..@min(bytes.len, 64 * 1024)], 0) != null) {
                return error.AttachmentContentMismatch;
            }
        },
    }
}

fn isRasterImage(bytes: []const u8) bool {
    const signatures = [_][]const u8{
        "\x89PNG\r\n\x1a\n", "\xFF\xD8\xFF", "GIF87a", "GIF89a", "BM", "II*\x00", "MM\x00*",
    };
    for (signatures) |signature| {
        if (std.mem.startsWith(u8, bytes, signature)) return true;
    }
    return false;
}

/// True when the PDF name `name` appears as a whole name (not as the start of a longer one).
fn hasPdfName(bytes: []const u8, name: []const u8) bool {
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, bytes, from, name)) |at| {
        const next = at + name.len;
        if (next >= bytes.len or !std.ascii.isAlphanumeric(bytes[next])) return true;
        from = next;
    }
    return false;
}

fn shortenedFileName(a: std.mem.Allocator, name: []const u8) ![]u8 {
    var index: usize = 0;
    var chars: usize = 0;
    while (index < name.len and chars < 11) : (chars += 1) {
        index += 1;
        while (index < name.len and name[index] & 0xC0 == 0x80) : (index += 1) {}
    }
    if (index == name.len) return a.dupe(u8, name);
    return std.fmt.allocPrint(a, "{s}…", .{name[0..index]});
}

fn appendReportLine(a: std.mem.Allocator, report: *std.ArrayListUnmanaged(u8), comptime fmt: []const u8, args: anytype) void {
    if (report.items.len > 0) report.appendSlice(a, "\n\n") catch return;
    report.writer(a).print(fmt, args) catch {};
}

fn appendRefusal(a: std.mem.Allocator, report: *std.ArrayListUnmanaged(u8), name: []const u8, err: anyerror) void {
    switch (err) {
        error.AttachmentTypeNotAllowed => appendReportLine(a, report, "«{s}» no se puede adjuntar. Solo se admiten imágenes (PNG, JPG, GIF, BMP, TIFF, SVG), PDF, Word, PowerPoint, Excel y texto (TXT, MD, CSV).", .{name}),
        error.AttachmentContentMismatch => appendReportLine(a, report, "«{s}» no es lo que dice su extensión, así que se bloqueó por seguridad.", .{name}),
        error.AttachmentHasMacros => appendReportLine(a, report, "«{s}» contiene macros, así que se bloqueó por seguridad.", .{name}),
        error.AttachmentActiveContent => appendReportLine(a, report, "«{s}» contiene código que se ejecuta solo o archivos incrustados, así que se bloqueó por seguridad.", .{name}),
        error.AttachmentTooLarge => appendReportLine(a, report, "«{s}» pesa más de 25 MB.", .{name}),
        error.AttachmentEmpty => appendReportLine(a, report, "«{s}» está vacío.", .{name}),
        error.AttachmentUnreadable => appendReportLine(a, report, "No se pudo leer la imagen «{s}».", .{name}),
        else => appendReportLine(a, report, "No se pudo abrir «{s}».", .{name}),
    }
}

fn showWarning(a: std.mem.Allocator, owner: ?w.HWND, text: []const u8) void {
    const text_w = std.unicode.utf8ToUtf16LeAllocZ(a, text) catch return;
    defer a.free(text_w);
    _ = w.MessageBoxW(owner, text_w, w.utf16z("Adjuntar archivos"), w.MB_OK | w.MB_ICONWARNING);
}

const PickedFiles = struct {
    paths: [attachment_count][]u8 = undefined,
    count: usize = 0,

    fn deinit(self: *const PickedFiles, a: std.mem.Allocator) void {
        for (self.paths[0..self.count]) |path| a.free(path);
    }
};

fn openFilePicker(a: std.mem.Allocator, owner: ?w.HWND) !?PickedFiles {
    const filter: [*:0]const u16 = picker_filter;
    var file_path = [_]u16{0} ** 16384;
    var dialog = w.OPENFILENAMEW{
        .lStructSize = @sizeOf(w.OPENFILENAMEW),
        .hwndOwner = owner,
        .hInstance = null,
        .lpstrFilter = filter,
        .lpstrCustomFilter = null,
        .nMaxCustFilter = 0,
        .nFilterIndex = 1,
        .lpstrFile = file_path[0..].ptr,
        .nMaxFile = @intCast(file_path.len),
        .lpstrFileTitle = null,
        .nMaxFileTitle = 0,
        .lpstrInitialDir = null,
        .lpstrTitle = w.utf16z("Adjuntar archivos"),
        .Flags = w.OFN_FILEMUSTEXIST | w.OFN_PATHMUSTEXIST | w.OFN_NOCHANGEDIR | w.OFN_EXPLORER | w.OFN_ALLOWMULTISELECT,
        .nFileOffset = 0,
        .nFileExtension = 0,
        .lpstrDefExt = null,
        .lCustData = 0,
        .lpfnHook = null,
        .lpTemplateName = null,
        .pvReserved = null,
        .dwReserved = 0,
        .FlagsEx = 0,
    };
    if (w.GetOpenFileNameW(&dialog) == 0) return null;

    var picked = PickedFiles{};
    errdefer picked.deinit(a);
    const first_end = std.mem.indexOfScalar(u16, &file_path, 0) orelse return error.InvalidFileDialogResult;
    if (first_end == 0) return error.InvalidFileDialogResult;
    const multi = first_end + 1 < file_path.len and file_path[first_end + 1] != 0;
    if (!multi) {
        picked.paths[0] = try std.unicode.utf16LeToUtf8Alloc(a, file_path[0..first_end]);
        picked.count = 1;
        return picked;
    }

    const directory = file_path[0..first_end];
    var cursor = first_end + 1;
    while (cursor < file_path.len and file_path[cursor] != 0) {
        if (picked.count == attachment_count) return error.TooManyFiles;
        const name_end = cursor + (std.mem.indexOfScalar(u16, file_path[cursor..], 0) orelse return error.InvalidFileDialogResult);
        var full_path = std.ArrayListUnmanaged(u16){};
        defer full_path.deinit(a);
        try full_path.appendSlice(a, directory);
        if (directory.len > 0 and directory[directory.len - 1] != '\\' and directory[directory.len - 1] != '/') {
            try full_path.append(a, '\\');
        }
        try full_path.appendSlice(a, file_path[cursor..name_end]);
        picked.paths[picked.count] = try std.unicode.utf16LeToUtf8Alloc(a, full_path.items);
        picked.count += 1;
        cursor = name_end + 1;
    }
    if (picked.count == 0) return error.InvalidFileDialogResult;
    return picked;
}

fn runMain() !void {
    var console = DevConsole{};
    console.open();
    defer console.close();
    console.watchCrashes();
    runApp(console) catch |err| {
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
        .view_workspace = ui.stores(bool, a, false),
        .transition_active = ui.stores(bool, a, false),
        .composer_offset = ui.stores([2]f32, a, .{ 0, 0 }),
        .workspace_offset = ui.stores([2]f32, a, .{ 0, 0 }),
        .composer_layer_shown = ui.stores(bool, a, true),
        .workspace_shown = ui.stores(bool, a, false),
        .chat_files_any = ui.stores(bool, a, false),
        .first_media_any = ui.stores(bool, a, false),
        .first_text_shown = ui.stores(bool, a, true),
    };
    for (&state.attachment_names) |*name| name.* = ui.stores([]const u8, a, "");
    for (&state.attachment_visible) |*visible| visible.* = ui.stores(bool, a, false);
    for (&state.card_motion) |*m| m.* = ui.stores(ui.Motion, a, .{});
    for (&state.option_motion) |*m| m.* = ui.stores(ui.Motion, a, .{ .opacity = 0 });
    for (&state.attachment_is_image) |*is_image| is_image.* = ui.stores(bool, a, false);
    for (&state.attachment_letters) |*letter| letter.* = ui.stores([]const u8, a, "");
    for (&state.attachment_glows) |*glow| glow.* = ui.stores(ui.NativeGlow, a, .{});
    for (&state.chat_texts) |*chat_text| chat_text.* = ui.stores([]const u8, a, "");
    for (&state.chat_visible) |*visible| visible.* = ui.stores(bool, a, false);
    for (&state.chat_file_names) |*name| name.* = ui.stores([]const u8, a, "");
    for (&state.chat_file_visible) |*visible| visible.* = ui.stores(bool, a, false);
    for (&state.first_media_visible) |*visible| visible.* = ui.stores(bool, a, false);
    for (&state.first_media_is_image) |*is_image| is_image.* = ui.stores(bool, a, false);
    for (&state.first_media_names) |*name| name.* = ui.stores([]const u8, a, "");
    state.effects_wake = w.CreateEventW(null, 0, 0, null);
    defer if (state.effects_wake) |event| {
        _ = w.CloseHandle(event);
    };
    state.console = console;
    motor.devtrace.mark("la app carga el océano y sus modelos...", .{});
    try state.ocean.init(a, 1000, 640);
    defer state.deinit();
    motor.devtrace.mark("océano listo.", .{});

    const root = try buildUi(a, &state);
    motor.devtrace.mark("interfaz armada; abro la ventana.", .{});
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

    var win = ui.window("Crear un documento");
    _ = win.size(1240, 680).fontWeightBytes(lato_bold, lato_black);
    if (lato_regular) |f| _ = win.fontBytes(f);
    try win.run(a, root);
}

/// One weight of the UI's Lato as plain TrueType, or null (the dev console says why; the UI then
/// uses the system font for that weight).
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

/// Where the type menu rests open, below the selector, and where it starts from and goes back to.
const menu_open_y: f32 = 42;
const menu_from_y: f32 = 34;
const menu_from_scale: f32 = 0.9;
/// Size of the type menu: two 36 px options, a 2 px gap, 5 px padding and a 1 px border.
const menu_w: f32 = 180;
const menu_h: f32 = 2 * 36 + 2 + 2 * 5 + 2;
const menu_closed_pose: ui.Motion = menuPose(0, menu_from_scale, menu_from_y);

/// The menu scales from its top-left corner, under the selector: the engine scales around the
/// centre, so the corner is held in place by moving the menu by what the scale takes away.
fn menuPose(opacity: f32, scale: f32, y: f32) ui.Motion {
    return .{
        .opacity = opacity,
        .scale = scale,
        .x = -(1 - scale) * menu_w * 0.5,
        .y = y - (1 - scale) * menu_h * 0.5,
        .move = true,
    };
}
/// The options of the type menu grow in from this scale.
const option_from_scale: f32 = 0.96;
/// The input grows a little while it is in use.
const composer_expanded_scale: f32 = 1.05;
/// The type selector and the attach button lift this much under the pointer.
const control_hover_scale: f32 = 1.05;

/// The tweens behind the motion stores; only the effects thread touches them.
const Motions = struct {
    menu_opacity: motion.Tween = motion.Tween.init(0),
    menu_scale: motion.Tween = motion.Tween.init(menu_from_scale),
    menu_y: motion.Tween = motion.Tween.init(menu_from_y),
    option_opacity: [2]motion.Tween = .{ motion.Tween.init(0), motion.Tween.init(0) },
    option_scale: [2]motion.Tween = .{ motion.Tween.init(option_from_scale), motion.Tween.init(option_from_scale) },
    trigger_scale: motion.Tween = motion.Tween.init(1),
    attach_scale: motion.Tween = motion.Tween.init(1),
    card_opacity: [attachment_count]motion.Tween = .{motion.Tween.init(1)} ** attachment_count,
    card_scale: [attachment_count]motion.Tween = .{motion.Tween.init(1)} ** attachment_count,
    composer_scale: motion.Tween = motion.Tween.init(1),
    loader_opacity: motion.Tween = motion.Tween.init(loader_hidden_pose.opacity),
    loader_scale: motion.Tween = motion.Tween.init(loader_hidden_pose.scale),
    version_opacity: motion.Tween = motion.Tween.init(0),

    menu_open: bool = false,
    trigger_hovered: bool = false,
    attach_hovered: bool = false,
    trigger_presses: u32 = 0,
    attach_presses: u32 = 0,
    card_shown: [attachment_count]bool = .{false} ** attachment_count,
    composer_expanded: bool = false,
    loader_shown: bool = false,
    loader_done: bool = false,

    /// Starts tweens for whatever changed since the last frame.
    fn retarget(m: *Motions, state: *AppState, now: i64) void {
        const wants_menu = state.menu_open.get();
        if (wants_menu != m.menu_open) {
            m.menu_open = wants_menu;
            if (wants_menu) {
                // Opens from the selector's corner: fades in at once and unfolds down with a long
                // expo tail and no overshoot; the options follow one after the other.
                if (!state.menu_visible.get()) {
                    m.menu_y.set(menu_from_y);
                    m.menu_scale.set(menu_from_scale);
                }
                state.menu_visible.set(true);
                m.menu_opacity.animate(1, 140, .power2_out, now);
                m.menu_y.animate(menu_open_y, 360, .expo_out, now);
                m.menu_scale.animate(1, 360, .expo_out, now);
                for (&m.option_opacity, &m.option_scale, 0..) |*o, *sc, i| {
                    const delay: f32 = 40 + 45 * @as(f32, @floatFromInt(i));
                    o.animateDelayed(1, 200, delay, .power2_out, now);
                    sc.animateDelayed(1, 320, delay, .expo_out, now);
                }
            } else {
                // Closing is short and folds back into the selector.
                m.menu_opacity.animate(0, 130, .power2_in, now);
                m.menu_y.animate(menu_from_y + 3, 150, .power2_in, now);
                m.menu_scale.animate(0.95, 150, .power2_in, now);
                for (&m.option_opacity, &m.option_scale) |*o, *sc| {
                    o.animate(0, 100, .power2_in, now);
                    sc.animate(option_from_scale, 130, .power2_in, now);
                }
            }
        }

        const trigger_hovered = state.trigger_hovered.load(.acquire);
        const trigger_presses = state.trigger_presses.load(.acquire);
        const trigger_rest: f32 = if (trigger_hovered) control_hover_scale else 1;
        if (trigger_presses != m.trigger_presses) {
            m.trigger_presses = trigger_presses;
            // A short, firm press: a long elastic wobble made the click feel late.
            m.trigger_scale.play(0.95, trigger_rest, 320, .back_out, now);
        } else if (trigger_hovered != m.trigger_hovered) {
            m.trigger_scale.animate(trigger_rest, if (trigger_hovered) 360 else 280, if (trigger_hovered) .back_out else .power3_out, now);
        }
        m.trigger_hovered = trigger_hovered;

        const attach_hovered = state.attach_hovered.load(.acquire);
        const attach_presses = state.attach_presses.load(.acquire);
        const attach_rest: f32 = if (attach_hovered) control_hover_scale else 1;
        if (attach_presses != m.attach_presses) {
            m.attach_presses = attach_presses;
            m.attach_scale.play(0.9, attach_rest, 600, .elastic_out, now);
        } else if (attach_hovered != m.attach_hovered) {
            m.attach_scale.animate(attach_rest, if (attach_hovered) 360 else 280, if (attach_hovered) .back_out else .power3_out, now);
        }
        m.attach_hovered = attach_hovered;

        // Cards that got a file this frame pop in one after the other.
        var popped: f32 = 0;
        for (0..attachment_count) |i| {
            const shown = state.attachment_visible[i].get();
            if (shown == m.card_shown[i]) continue;
            m.card_shown[i] = shown;
            if (shown) {
                const delay = 70 * popped;
                popped += 1;
                m.card_opacity[i].set(0);
                m.card_scale[i].set(0.6);
                m.card_opacity[i].animateDelayed(1, 240, delay, .power2_out, now);
                m.card_scale[i].animateDelayed(1, 520, delay, .back_out, now);
            } else {
                m.card_opacity[i].set(1);
                m.card_scale[i].set(1);
            }
        }

        // The loader fades in once the first frame is on screen and fades away as soon as
        // Direct3D 11 is ready, while the opening flight starts.
        if (!m.loader_done and state.backend_ready.load(.acquire)) {
            m.loader_done = true;
            m.loader_opacity.animate(loader_hidden_pose.opacity, 260, .power2_in, now);
            m.loader_scale.animate(loader_hidden_pose.scale, 260, .power2_in, now);
        } else if (!m.loader_done and !m.loader_shown and state.first_frame_painted.load(.acquire)) {
            m.loader_shown = true;
            m.loader_opacity.animate(loader_shown_pose.opacity, 280, .power2_out, now);
            m.loader_scale.animate(loader_shown_pose.scale, 420, .back_out_soft, now);
        }

        const expanded = state.composer_expanded.load(.acquire);
        if (expanded != m.composer_expanded) {
            m.composer_expanded = expanded;
            if (expanded) {
                m.composer_scale.animate(composer_expanded_scale, 560, .back_out_soft, now);
            } else {
                m.composer_scale.animate(1, 420, .power3_out, now);
            }
        }
    }

    /// Advances every tween and writes the ones that moved. Returns true while any still runs.
    fn step(m: *Motions, state: *AppState, now: i64) bool {
        var running = false;
        const menu_fading = m.menu_opacity.update(now);
        const menu_moving = m.menu_y.update(now);
        const menu_scaling = m.menu_scale.update(now);
        if (menu_fading or menu_moving or menu_scaling) running = true;
        state.menu_motion.set(menuPose(m.menu_opacity.value, m.menu_scale.value, m.menu_y.value));
        if (!m.menu_open and !m.menu_opacity.active and !m.menu_y.active and !m.menu_scale.active and
            state.menu_visible.get())
        {
            state.menu_visible.set(false);
            m.menu_y.set(menu_from_y);
            m.menu_scale.set(menu_from_scale);
            state.menu_motion.set(menu_closed_pose);
        }
        for (&m.option_opacity, &m.option_scale, 0..) |*o, *sc, i| {
            const a = o.update(now);
            const b = sc.update(now);
            if (a or b) running = true;
            state.option_motion[i].set(.{ .opacity = o.value, .scale = sc.value });
        }
        if (m.trigger_scale.update(now)) running = true;
        state.trigger_motion.set(.{ .scale = m.trigger_scale.value });
        if (m.attach_scale.update(now)) running = true;
        state.attach_motion.set(.{ .scale = m.attach_scale.value });
        for (&m.card_opacity, &m.card_scale, 0..) |*o, *sc, i| {
            const a = o.update(now);
            const b = sc.update(now);
            if (a or b) running = true;
            state.card_motion[i].set(.{ .opacity = o.value, .scale = sc.value });
        }
        if (m.composer_scale.update(now)) {
            running = true;
            state.expand_scale_bits.store(@bitCast(m.composer_scale.value), .release);
        }
        const loader_fading = m.loader_opacity.update(now);
        const loader_scaling = m.loader_scale.update(now);
        if (loader_fading or loader_scaling) {
            running = true;
            state.loader_motion.set(.{ .opacity = m.loader_opacity.value, .scale = m.loader_scale.value });
        }
        if (m.loader_done and !m.loader_opacity.active and !m.loader_scale.active and state.loader_visible.get()) {
            state.loader_visible.set(false);
            // The loader is gone: the version takes its turn, bottom left.
            if (motor.window.app_version != null) m.version_opacity.animate(1, 320, .power2_out, now);
        }
        if (m.version_opacity.update(now)) {
            running = true;
            state.version_motion.set(.{ .opacity = m.version_opacity.value });
        }
        return running;
    }
};

fn nativeEffectsAnimation(state: *AppState) void {
    var previous_ns = w.clockNow();
    var motions: Motions = .{};
    if (motor.window.launchedFromSplash()) {
        // The launcher's window already shows the loader, so it starts on screen.
        motions.loader_opacity = motion.Tween.init(loader_shown_pose.opacity);
        motions.loader_scale = motion.Tween.init(loader_shown_pose.scale);
        motions.loader_shown = true;
    }
    const timer = w.CreateWaitableTimerExW(null, null, w.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, w.TIMER_ALL_ACCESS);
    defer if (timer) |t| {
        _ = w.CloseHandle(t);
    };
    var glow = state.composer_glow.get();
    var light_speed: f32 = 0;
    var card_light_angle: f32 = 0;
    const tau: f32 = 6.28318530718;
    while (!state.animation_stopped.load(.acquire)) {
        const now = w.clockNow();
        const elapsed_ns = @max(now - previous_ns, 0);
        previous_ns = now;
        const dt = @min(@as(f32, @floatFromInt(elapsed_ns)) / @as(f32, @floatFromInt(std.time.ns_per_s)), 0.05);

        motions.retarget(state, now);
        const tweening = motions.step(state, now);

        const last_typing = state.last_typing_ns.load(.acquire);
        const typing = state.has_text.get() and last_typing != 0 and
            now - last_typing < 750 * std.time.ns_per_ms;
        const hovered = state.composer_hovered.load(.acquire);
        const hover_target: f32 = if (hovered) 1 else 0;
        // A light runs around the input border: faint and slow at rest, a little brighter
        // under the pointer or with text in it, full and fast while typing.
        const shown = state.composer_visible.get() and !state.view_workspace.get();
        const light_target: f32 = if (!shown) 0 else if (typing) 1 else if (hovered or state.has_text.get()) 0.42 else 0.26;
        const speed_target: f32 = if (typing) tau / 1.75 else if (hovered) tau / 5.0 else tau / 7.0;

        state.pointer_mutex.lock();
        const pointer_x = state.pointer_x;
        const pointer_y = state.pointer_y;
        state.pointer_mutex.unlock();
        const prev_glow = glow;
        glow.x = approach(glow.x, pointer_x, dt / 0.25);
        glow.y = approach(glow.y, pointer_y, dt / 0.25);
        glow.hover_strength = approach(glow.hover_strength, hover_target, dt / 0.35);
        glow.typing_strength = approach(
            glow.typing_strength,
            light_target,
            dt / (if (light_target > glow.typing_strength) @as(f32, 0.25) else 0.95),
        );
        if (glow.typing_strength > 0) {
            light_speed += (speed_target - light_speed) * @min(1.0, 3.0 * dt);
            glow.angle += light_speed * dt;
            if (glow.angle >= tau) glow.angle -= tau;
        }
        if (glow.x != prev_glow.x or glow.y != prev_glow.y or
            glow.hover_strength != prev_glow.hover_strength or
            glow.typing_strength != prev_glow.typing_strength or
            glow.angle != prev_glow.angle)
        {
            state.composer_glow.set(glow);
        }

        // Each attachment card has a faint light going slowly round it, like the input at rest,
        // a little behind the card before, so the lights do not move in step.
        card_light_angle += tau / card_light_lap_seconds * dt;
        if (card_light_angle >= tau) card_light_angle -= tau;
        for (&state.attachment_glows, 0..) |*card_store, i| {
            const old = card_store.get();
            var card_glow = old;
            const card_target: f32 = if (shown and state.attachment_visible[i].get()) card_light_strength else 0;
            card_glow.typing_strength = approach(card_glow.typing_strength, card_target, dt / 0.6);
            if (card_glow.typing_strength > 0) card_glow.angle = @mod(card_light_angle + @as(f32, @floatFromInt(i)) * 1.1, tau);
            if (!std.meta.eql(card_glow, old)) card_store.set(card_glow);
        }

        if (state.pending_transition_end.swap(false, .acq_rel)) {
            state.transition_active.set(false);
        }

        // A tween is sampled every 4 ms, so each 60 to 120 Hz frame shows it at most 4 ms old.
        const wait_ms: u32 = if (tweening) 4 else if (state.transition_active.get()) 8 else 16;
        effectsWait(state, timer, wait_ms);
    }
}

/// Waits `ms`, or less when a control wakes the thread. A high-resolution timer keeps the wait
/// exact: a plain sleep on Windows rounds up to the 15.6 ms system tick, so 4 ms became 15.6 and
/// 16 ms became 31, and the menu moved in uneven steps and started late.
fn effectsWait(state: *AppState, timer: ?w.HANDLE, ms: u32) void {
    const t = timer orelse {
        std.Thread.sleep(@as(u64, ms) * std.time.ns_per_ms);
        return;
    };
    const due: i64 = -@as(i64, ms) * 10_000;
    if (w.SetWaitableTimer(t, &due, 0, null, null, 0) == 0) {
        std.Thread.sleep(@as(u64, ms) * std.time.ns_per_ms);
        return;
    }
    if (state.effects_wake) |event| {
        const handles = [2]w.HANDLE{ t, event };
        _ = w.WaitForMultipleObjects(2, &handles, 0, w.INFINITE);
    } else {
        _ = w.WaitForSingleObject(t, w.INFINITE);
    }
}

fn approach(current: f32, target: f32, amount: f32) f32 {
    if (current < target) return @min(current + amount, target);
    if (current > target) return @max(current - amount, target);
    return current;
}

fn placeholderAnimation(state: *AppState) void {
    const ppt_text = "Quiero una presentación sobre .....";
    const docx_text = "Quiero un documento sobre .....";
    while (!state.animation_stopped.load(.acquire)) {
        if (state.has_text.get()) {
            std.Thread.sleep(20 * std.time.ns_per_ms);
            continue;
        }

        const is_docx = state.is_docx.get();
        const value = if (is_docx) docx_text else ppt_text;
        const store = if (is_docx) &state.docx_placeholder else &state.ppt_placeholder;
        var slice_len: usize = 0;
        while (slice_len < value.len and animationIsCurrent(state, is_docx)) {
            slice_len = nextUtf8Boundary(value, slice_len);
            store.set(value[0..slice_len]);
            sleepWhileCurrent(state, is_docx, 65);
        }
        if (!animationIsCurrent(state, is_docx)) continue;

        sleepWhileCurrent(state, is_docx, 1800);
        while (slice_len > 0 and animationIsCurrent(state, is_docx)) {
            slice_len = prevUtf8Boundary(value, slice_len);
            store.set(value[0..slice_len]);
            sleepWhileCurrent(state, is_docx, 30);
        }
        sleepWhileCurrent(state, is_docx, 400);
    }
}

fn sleepWhileCurrent(state: *AppState, is_docx: bool, milliseconds: u64) void {
    var remaining = milliseconds;
    while (remaining > 0 and animationIsCurrent(state, is_docx)) {
        const slice: u64 = @min(remaining, 20);
        std.Thread.sleep(slice * std.time.ns_per_ms);
        remaining -= slice;
    }
}

fn animationIsCurrent(state: *AppState, is_docx: bool) bool {
    return !state.animation_stopped.load(.acquire) and
        !state.has_text.get() and state.is_docx.get() == is_docx;
}

fn nextUtf8Boundary(value: []const u8, index: usize) usize {
    var next = index + 1;
    while (next < value.len and value[next] & 0xC0 == 0x80) : (next += 1) {}
    return next;
}

fn prevUtf8Boundary(value: []const u8, index: usize) usize {
    var prev = if (index > 0) index - 1 else 0;
    while (prev > 0 and value[prev] & 0xC0 == 0x80) : (prev -= 1) {}
    return prev;
}
