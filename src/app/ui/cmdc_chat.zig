const std = @import("std");
const build_options = @import("build_options");
const motor = @import("motor");
const codex = @import("../codex.zig");
const cmdc = @import("../cmdc.zig");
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

pub const cmdc_index: usize = 3;

const label_select = "Seleccionar";
const label_install = "Instalar";
const reprobe_ns: i64 = 3 * std.time.ns_per_s;
const text_busy = "CommandCode todavía está respondiendo.";
const text_refused = "No se pudo abrir CommandCode. Revisa que esté instalado.";
const text_login_failed = "No se pudo iniciar sesión en CommandCode. Vuelve a intentarlo.";
const text_install_failed = "No se pudo abrir la página de instalación de CommandCode.";
const text_sign_in_first = "Inicia sesión en CommandCode: se abrió el navegador. Envía tu mensaje otra vez cuando termines.";

const ShellExecute = *const fn (?*anyopaque, [*:0]const u16, [*:0]const u16, ?[*:0]const u16, ?[*:0]const u16, i32) callconv(.winapi) usize;

pub const CmdcUi = struct {
    engine: cmdc.Cmdc,
    mcp: mcp.Server,
    label: ui.Store([]const u8),
    busy: ui.Store(bool),
    waiting_choose: bool = false,
    install_clicked_ns: i64 = 0,
    last_probe_ns: i64 = 0,
    failure_logged: bool = false,

    pub fn init(a: std.mem.Allocator) CmdcUi {
        return .{
            .engine = cmdc.Cmdc.init(a),
            .mcp = mcp.Server.init(a),
            .label = ui.stores([]const u8, a, label_select),
            .busy = ui.stores(bool, a, false),
        };
    }

    pub fn deinit(self: *CmdcUi) void {
        self.engine.deinit();
        self.mcp.deinit();
        self.label.deinit();
        self.busy.deinit();
    }
};

fn log(state: *AppState, label: []const u8, text: []const u8) void {
    if (!build_options.devtools) return;
    state.console.write("[commandcode] ");
    state.console.write(label);
    state.console.write(text);
    state.console.write("\n");
}

fn logTurn(state: *AppState, with_slides: bool) void {
    log(state, "modelo: ", cmdc.model);
    log(state, "esfuerzo de razonamiento: ", cmdc.effort);
    log(state, "herramientas de diapositivas: ", if (with_slides) "sí" else "no");
}

/// Everything the CLI wrote since the last frame (each stdout line of
/// `cmdc -p --output-format json` and its stderr), as it came, so a turn
/// can be studied afterwards from the dev console.
fn logCapture(state: *AppState) void {
    if (!build_options.devtools) return;
    const text = state.cmdc_ui.engine.takeCapture(state.a) orelse return;
    defer state.a.free(text);
    state.console.write(text);
}

fn logFailure(state: *AppState) void {
    if (!build_options.devtools) return;
    const c = &state.cmdc_ui;
    if (c.failure_logged or state.codex_ui.engine.phase.load(.acquire) != .failed) return;
    if (!chosen(state) or c.engine.isBusy()) return;
    c.failure_logged = true;
    const tail = c.engine.stderrTail(state.a) orelse return;
    defer state.a.free(tail);
    log(state, "stderr: ", tail);
}

fn pickerShown(state: *AppState) bool {
    return state.agents_phase.load(.acquire) == @intFromEnum(agents.Phase.shown);
}

pub fn chosen(state: *AppState) bool {
    return state.agents_phase.load(.acquire) == @intFromEnum(agents.Phase.chosen) and
        state.chosen_agent.load(.acquire) == cmdc_index;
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

fn reprobe(c: *CmdcUi, now: i64) void {
    const probe = c.engine.probe();
    const due = now - c.last_probe_ns >= reprobe_ns;
    if (probe == .idle or (probe == .missing and c.install_clicked_ns != 0 and due)) {
        c.last_probe_ns = now;
        c.engine.startProbe();
    }
}

fn loginDone(state: *AppState, result: cmdc.LoginResult) void {
    if (result == .none) return;
    const c = &state.cmdc_ui;
    const waiting = c.waiting_choose;
    c.waiting_choose = false;
    if (result == .failed) {
        codex_chat.showCardError(state, text_login_failed);
        return;
    }
    c.engine.startProbe();
    if (waiting and pickerShown(state)) agents.choose(state, cmdc_index);
}

fn follow(state: *AppState, probe: cmdc.Probe) void {
    const c = &state.cmdc_ui;
    switch (probe) {
        .ready => {
            c.waiting_choose = false;
            if (pickerShown(state)) agents.choose(state, cmdc_index);
        },
        .signed_out => {
            if (c.engine.loginBusy() or c.engine.startLogin()) return;
            c.waiting_choose = false;
            codex_chat.showCardError(state, text_login_failed);
        },
        .missing => {
            c.waiting_choose = false;
        },
        .idle, .checking => {},
    }
}

pub fn select(state: *AppState, index: usize) bool {
    const c = &state.cmdc_ui;
    if (index != cmdc_index) {
        c.engine.cancelLogin();
        c.waiting_choose = false;
        return true;
    }
    codex_chat.showCardError(state, "");
    c.waiting_choose = false;
    switch (c.engine.probe()) {
        .missing => {
            if (!openUrl(state.a, cmdc.install_url)) codex_chat.showCardError(state, text_install_failed);
            c.install_clicked_ns = w.clockNow();
            return false;
        },
        .ready => return true,
        .signed_out => {
            if (c.engine.loginBusy()) {
                c.engine.cancelLogin();
                return false;
            }
            if (!c.engine.startLogin()) {
                codex_chat.showCardError(state, text_login_failed);
                return false;
            }
            c.waiting_choose = true;
            return false;
        },
        .idle, .checking => {
            c.engine.startProbe();
            c.waiting_choose = true;
            return false;
        },
    }
}

/// Signing in: nothing can be sent until it ends.
pub fn signingIn(state: *AppState) bool {
    return chosen(state) and state.cmdc_ui.engine.loginBusy();
}

pub fn blocksSend(state: *AppState) bool {
    if (!chosen(state)) return false;
    const c = &state.cmdc_ui;
    return c.engine.isBusy() or state.codex_ui.engine.isBusy() or c.engine.loginBusy();
}

pub fn restart(state: *AppState) void {
    state.cmdc_ui.engine.reset(&state.codex_ui.engine);
}

pub fn cutHistory(state: *AppState, turns: usize) void {
    const c = &state.cmdc_ui;
    if (turns == 0) c.engine.stopTurn(&state.codex_ui.engine) else c.engine.dropLastUserTurns(&state.codex_ui.engine, turns);
    codex_live.drop(state);
}

/// The stop button: the CLI's turn ends where it is.
pub fn stop(state: *AppState) void {
    state.cmdc_ui.engine.stopTurn(&state.codex_ui.engine);
    codex_live.stopped(state);
}

pub fn afterUserMessage(state: *AppState, text: []const u8, files: []const codex.wire.FileRef) void {
    if (!chosen(state) or (text.len == 0 and files.len == 0)) return;
    const c = &state.cmdc_ui;
    const cx = &state.codex_ui;
    chat.appendAgentChat(state, "");
    codex_live.start(state);
    cx.seen_seq = cx.engine.reply_seq.load(.acquire);
    if (c.engine.probe() == .signed_out) {
        codex_live.finish(state, text_sign_in_first);
        if (!c.engine.loginBusy()) _ = c.engine.startLogin();
        return;
    }
    _ = c.mcp.start();
    c.mcp.setTarget(&cx.engine);
    const with_slides = codex_deck_host.available(state);
    const server: cmdc.Mcp = .{ .port = c.mcp.port(), .token = c.mcp.token() };
    c.failure_logged = false;
    if (c.engine.send(&cx.engine, text, files, server, with_slides)) {
        logTurn(state, with_slides);
        codex_chat.markSent(state);
        return;
    }
    codex_live.finish(state, if (c.engine.isBusy()) text_busy else text_refused);
}

pub fn pump(state: *AppState) void {
    const c = &state.cmdc_ui;
    if (pickerShown(state)) reprobe(c, w.clockNow());
    loginDone(state, c.engine.takeLoginResult());
    const probe = c.engine.probe();
    if (c.waiting_choose) follow(state, probe);
    switch (probe) {
        .idle, .checking => {},
        .missing => c.label.set(label_install),
        .signed_out, .ready => c.label.set(label_select),
    }
    c.busy.set((c.waiting_choose and probe == .checking) or c.engine.loginBusy());
    logCapture(state);
    logFailure(state);
}

pub fn buildSelectButtonContent(a: std.mem.Allocator, state: *AppState, index: usize, button: *ui.Element) !void {
    if (index != cmdc_index) return;
    const label = try ui.textStore([]const u8, a, &state.cmdc_ui.label, "", "");
    _ = label.fontSize(14).fontWeight(700).colorHex(0xF4FAFF).with(.{ .pointer = false });
    try ui.displayStore(a, label, &state.cmdc_ui.busy, .none, .block);
    const spinner = try ui.canvas(a);
    _ = spinner.w(ui.px(scene.loader_spinner_size)).h(ui.px(scene.loader_spinner_size)).flexShrink(0)
        .with(.{ .pointer = false })
        .paintCanvas(scene.paintLoaderSpinner, state, true);
    try ui.displayStore(a, spinner, &state.cmdc_ui.busy, .block, .none);
    _ = button.children(&.{ label, spinner });
}

test "the commandcode card is the one that runs the CLI" {
    try std.testing.expectEqualStrings("CommandCode", agents.agents[cmdc_index].name);
}
