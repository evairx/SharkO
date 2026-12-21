const std = @import("std");
const build_options = @import("build_options");
const motor = @import("motor");
const codex = @import("../codex.zig");
const agy = @import("../agy.zig");
const mcp = @import("../mcp.zig");
const app_state = @import("app_state.zig");
const agents = @import("agents.zig");
const chat = @import("chat.zig");
const codex_chat = @import("codex_chat.zig");
const codex_deck_host = @import("codex_deck_host.zig");
const codex_live = @import("codex_live.zig");
const scene = @import("scene.zig");
const ui = motor.ui;
const w = motor.win32;
const AppState = app_state.AppState;

pub const agy_index: usize = 0;

const label_select = "Seleccionar";
const label_install = "Instalar";
const text_busy = "Antigravity todavía está respondiendo.";
const text_refused = "No se pudo abrir Antigravity. Revisa que la CLI de Antigravity (agy) esté instalada.";
const text_login_failed = "No se pudo iniciar sesión en Antigravity. Vuelve a intentarlo.";
const text_install_failed = "No se pudo abrir la página de instalación de Antigravity.";

const ShellExecute = *const fn (?*anyopaque, [*:0]const u16, [*:0]const u16, ?[*:0]const u16, ?[*:0]const u16, i32) callconv(.winapi) usize;

pub const AgyUi = struct {
    engine: agy.Agy,
    mcp: mcp.Server,
    label: ui.Store([]const u8),
    busy: ui.Store(bool),
    installed: bool = false,
    checked: bool = false,
    failure_logged: bool = false,

    pub fn init(a: std.mem.Allocator) AgyUi {
        return .{
            .engine = agy.Agy.init(a),
            .mcp = mcp.Server.init(a),
            .label = ui.stores([]const u8, a, label_select),
            .busy = ui.stores(bool, a, false),
        };
    }

    pub fn deinit(self: *AgyUi) void {
        self.engine.deinit();
        self.mcp.deinit();
        self.label.deinit();
        self.busy.deinit();
    }
};

fn log(state: *AppState, label: []const u8, text: []const u8) void {
    if (!build_options.devtools) return;
    state.console.write("[antigravity] ");
    state.console.write(label);
    state.console.write(text);
    state.console.write("\n");
}

fn logTurn(state: *AppState, with_slides: bool) void {
    log(state, "modelo pedido: ", agy.model_label);
    log(state, "esfuerzo de razonamiento pedido: ", agy.effort_label);
    log(state, "herramientas de diapositivas: ", if (with_slides) "sí" else "no");
}

/// Every line to and from `agy acp` since the last frame, for the dev
/// console.
fn logCapture(state: *AppState) void {
    if (!build_options.devtools) return;
    const text = state.agy_ui.engine.takeCapture(state.a) orelse return;
    defer state.a.free(text);
    state.console.write(text);
}

fn logFailure(state: *AppState) void {
    if (!build_options.devtools) return;
    const g = &state.agy_ui;
    if (g.failure_logged or state.codex_ui.engine.phase.load(.acquire) != .failed) return;
    if (!chosen(state) or g.engine.isBusy()) return;
    g.failure_logged = true;
    const tail = g.engine.stderrTail(state.a) orelse return;
    defer state.a.free(tail);
    log(state, "stderr: ", tail);
}

pub fn chosen(state: *AppState) bool {
    return state.agents_phase.load(.acquire) == @intFromEnum(agents.Phase.chosen) and
        state.chosen_agent.load(.acquire) == agy_index;
}

fn openUrl(a: std.mem.Allocator, url: []const u8) bool {
    const wide = std.unicode.utf8ToUtf16LeAllocZ(a, url) catch return false;
    defer a.free(wide);
    const dll = w.LoadLibraryW(w.utf16z("shell32.dll")) orelse return false;
    const shell_execute: ShellExecute = @ptrCast(w.GetProcAddress(dll, "ShellExecuteW") orelse return false);
    const apartment = w.Apartment.enter();
    defer apartment.leave();
    return shell_execute(null, w.utf16z("open"), wide.ptr, null, null, 1) > 32;
}

/// The Antigravity card: with the CLI installed it is chosen at once (the
/// sign-in, when needed, comes with the first message); without it, its
/// install page opens.
pub fn select(state: *AppState, index: usize) bool {
    const g = &state.agy_ui;
    if (index != agy_index) {
        g.engine.cancelLogin();
        return true;
    }
    codex_chat.showCardError(state, "");
    g.installed = g.engine.installed();
    g.checked = true;
    if (g.installed) return true;
    if (!openUrl(state.a, agy.install_url)) codex_chat.showCardError(state, text_install_failed);
    return false;
}

/// Signing in: nothing can be sent until it ends.
pub fn signingIn(state: *AppState) bool {
    return chosen(state) and state.agy_ui.engine.loginBusy();
}

pub fn blocksSend(state: *AppState) bool {
    if (!chosen(state)) return false;
    const g = &state.agy_ui;
    return g.engine.isBusy() or state.codex_ui.engine.isBusy() or g.engine.loginBusy();
}

pub fn restart(state: *AppState) void {
    state.agy_ui.engine.reset(&state.codex_ui.engine);
}

pub fn cutHistory(state: *AppState, turns: usize) void {
    const g = &state.agy_ui;
    if (turns == 0) g.engine.stopTurn(&state.codex_ui.engine) else g.engine.dropLastUserTurns(&state.codex_ui.engine, turns);
    codex_live.drop(state);
}

pub fn stop(state: *AppState) void {
    state.agy_ui.engine.stopTurn(&state.codex_ui.engine);
    codex_live.stopped(state);
}

pub fn afterUserMessage(state: *AppState, text: []const u8, files: []const codex.wire.FileRef) void {
    if (!chosen(state) or (text.len == 0 and files.len == 0)) return;
    const g = &state.agy_ui;
    const cx = &state.codex_ui;
    chat.appendAgentChat(state, "");
    codex_live.start(state);
    cx.seen_seq = cx.engine.reply_seq.load(.acquire);
    _ = g.mcp.start();
    g.mcp.setTarget(&cx.engine);
    const with_slides = codex_deck_host.available(state);
    const server: agy.Mcp = .{ .port = g.mcp.port(), .token = g.mcp.token(), .listed = &g.mcp.gate.listed };
    g.failure_logged = false;
    if (g.engine.send(&cx.engine, text, files, server, with_slides)) {
        logTurn(state, with_slides);
        codex_chat.markSent(state);
        return;
    }
    codex_live.finish(state, if (g.engine.isBusy()) text_busy else text_refused);
}

pub fn pump(state: *AppState) void {
    const g = &state.agy_ui;
    if (g.engine.takeSignedOut() and !g.engine.loginBusy()) {
        if (!g.engine.startLogin()) log(state, "", "no se pudo abrir el inicio de sesión");
    }
    switch (g.engine.takeLoginResult()) {
        .none, .ok => {},
        .failed => if (chosen(state)) codex_chat.showCardError(state, text_login_failed),
    }
    if (!g.checked) {
        g.installed = g.engine.installed();
        g.checked = true;
    }
    g.label.set(if (g.installed) label_select else label_install);
    g.busy.set(g.engine.loginBusy());
    logCapture(state);
    logFailure(state);
}

pub fn buildSelectButtonContent(a: std.mem.Allocator, state: *AppState, index: usize, button: *ui.Element) !void {
    if (index != agy_index) return;
    const label = try ui.textStore([]const u8, a, &state.agy_ui.label, "", "");
    _ = label.fontSize(14).fontWeight(700).colorHex(0xF4FAFF).with(.{ .pointer = false });
    try ui.displayStore(a, label, &state.agy_ui.busy, .none, .block);
    const spinner = try ui.canvas(a);
    _ = spinner.w(ui.px(scene.loader_spinner_size)).h(ui.px(scene.loader_spinner_size)).flexShrink(0)
        .with(.{ .pointer = false })
        .paintCanvas(scene.paintLoaderSpinner, state, true);
    try ui.displayStore(a, spinner, &state.agy_ui.busy, .block, .none);
    _ = button.children(&.{ label, spinner });
}

test "the antigravity card is the one that runs agy acp" {
    try std.testing.expectEqualStrings("Antigravity", agents.agents[agy_index].name);
}
