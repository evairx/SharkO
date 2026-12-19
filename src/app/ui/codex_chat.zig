const std = @import("std");
const build_options = @import("build_options");
const motor = @import("motor");
const codex = @import("../codex.zig");
const app_state = @import("app_state.zig");
const agents = @import("agents.zig");
const chat = @import("chat.zig");
const scene = @import("scene.zig");
const ui = motor.ui;
const AppState = app_state.AppState;

pub const codex_index: usize = 1;

pub const text_thinking = "Pensando…";
pub const text_compacting = "Resumiendo la conversación…";
pub const text_signing_in = "Abriendo el navegador para iniciar sesión en Codex…";
pub const text_login_canceled = "No se inició sesión en Codex.";
pub const text_busy = "Codex todavía está respondiendo.";
const login_start_failed = "No se pudo iniciar sesión en Codex. Vuelve a intentarlo.";

pub const CodexUi = struct {
    engine: codex.Codex,
    login_busy: ui.Store(bool),
    login_error: ui.Store([]const u8),
    error_shown: ui.Store(bool),
    seen_seq: u32 = 0,
    live_row: bool = false,
    prompt_logged: bool = false,
    pending: ?[]u8 = null,

    pub fn init(a: std.mem.Allocator) CodexUi {
        return .{
            .engine = codex.Codex.init(a),
            .login_busy = ui.stores(bool, a, false),
            .login_error = ui.stores([]const u8, a, ""),
            .error_shown = ui.stores(bool, a, false),
        };
    }

    pub fn deinit(self: *CodexUi) void {
        self.engine.deinit();
        if (self.pending) |p| self.engine.a.free(p);
        self.pending = null;
        self.login_busy.deinit();
        self.login_error.deinit();
        self.error_shown.deinit();
    }

    fn showError(self: *CodexUi, text: []const u8) void {
        self.login_error.set(text);
        self.error_shown.set(text.len > 0);
    }

    fn dropPending(self: *CodexUi) void {
        if (self.pending) |p| self.engine.a.free(p);
        self.pending = null;
    }
};

fn log(state: *AppState, label: []const u8, text: []const u8) void {
    if (!build_options.devtools) return;
    state.console.write("[codex] ");
    state.console.write(label);
    state.console.write(text);
    state.console.write("\n");
}

fn logConversationStart(state: *AppState) void {
    const c = &state.codex_ui;
    if (c.prompt_logged) return;
    c.prompt_logged = true;
    const plan = c.engine.planName(state.a);
    defer if (plan) |p| state.a.free(p);
    log(state, "plan: ", plan orelse "desconocido");
    log(state, "modelo: ", codex.modelForPlan(plan));
    log(state, "system prompt:\n", codex.instructions);
}

fn sendToCodex(state: *AppState, text: []const u8) bool {
    logConversationStart(state);
    return state.codex_ui.engine.send(text);
}

pub fn codexChosen(state: *AppState) bool {
    return state.agents_phase.load(.acquire) == @intFromEnum(agents.Phase.chosen) and
        state.chosen_agent.load(.acquire) == codex_index;
}

pub fn select(state: *AppState, index: usize) bool {
    const c = &state.codex_ui;
    c.showError("");
    if (index != codex_index) {
        c.engine.cancelLogin();
        return true;
    }
    if (c.engine.loginBusy()) {
        c.engine.cancelLogin();
        return false;
    }
    if (c.engine.hasCredentials()) return true;
    if (!c.engine.startLogin()) {
        c.showError(login_start_failed);
        return false;
    }
    motor.devtrace.mark("codex: abro el navegador para iniciar sesión.", .{});
    c.login_busy.set(true);
    return false;
}

pub fn blocksSend(state: *AppState) bool {
    if (!codexChosen(state)) return false;
    const c = &state.codex_ui;
    return c.engine.isBusy() or c.engine.loginBusy();
}

pub fn restart(state: *AppState) void {
    const c = &state.codex_ui;
    c.engine.reset();
    c.dropPending();
    c.live_row = false;
    c.prompt_logged = false;
}

pub fn afterUserMessage(state: *AppState, text: []const u8) void {
    if (!codexChosen(state) or text.len == 0) return;
    const c = &state.codex_ui;
    chat.appendAgentChat(state, text_thinking);
    c.live_row = true;
    c.seen_seq = c.engine.reply_seq.load(.acquire);
    if (!c.engine.hasCredentials()) {
        c.dropPending();
        c.pending = state.a.dupe(u8, text) catch null;
        if (c.pending == null or !c.engine.startLogin()) {
            c.dropPending();
            finishLive(state, login_start_failed);
            return;
        }
        c.login_busy.set(true);
        chat.replaceLastChat(state, text_signing_in);
        return;
    }
    if (!sendToCodex(state, text)) finishLive(state, codex.send_failed);
}

fn finishLive(state: *AppState, text: []const u8) void {
    chat.replaceLastChat(state, text);
    state.codex_ui.live_row = false;
}

pub fn pump(state: *AppState) void {
    const c = &state.codex_ui;
    switch (c.engine.takeLoginResult()) {
        .none => {},
        else => |result| loginDone(state, result),
    }
    if (!c.live_row) return;
    const seq = c.engine.reply_seq.load(.acquire);
    if (seq == c.seen_seq) return;
    c.seen_seq = seq;
    switch (c.engine.phase.load(.acquire)) {
        .idle => {},
        .thinking => chat.replaceLastChat(state, text_thinking),
        .compacting => chat.replaceLastChat(state, text_compacting),
        .streaming => showReply(state),
        .done => {
            showReply(state);
            c.live_row = false;
        },
        .failed => {
            const failure = c.engine.copyFailure(state.a) orelse {
                c.live_row = false;
                return;
            };
            defer state.a.free(failure);
            log(state, "error: ", failure);
            finishLive(state, failure);
        },
    }
}

fn showReply(state: *AppState) void {
    const reply = state.codex_ui.engine.copyReply(state.a) orelse return;
    defer state.a.free(reply);
    chat.replaceLastChat(state, if (reply.len > 0) reply else text_thinking);
}

fn loginDone(state: *AppState, result: codex.LoginResult) void {
    const c = &state.codex_ui;
    const failure: ?[]const u8 = switch (result) {
        .ok, .none => null,
        .canceled => text_login_canceled,
        .failed => c.engine.login_message,
    };
    c.login_busy.set(false);
    if (c.pending) |text| {
        c.pending = null;
        defer state.a.free(text);
        if (failure) |message| {
            finishLive(state, message);
        } else if (sendToCodex(state, text)) {
            chat.replaceLastChat(state, text_thinking);
            c.seen_seq = c.engine.reply_seq.load(.acquire);
        } else {
            finishLive(state, codex.send_failed);
        }
        return;
    }
    if (failure) |message| {
        if (result == .failed) {
            log(state, "error al iniciar sesión: ", message);
            c.showError(message);
        }
        return;
    }
    motor.devtrace.mark("codex: sesión iniciada.", .{});
    if (state.agents_phase.load(.acquire) == @intFromEnum(agents.Phase.shown)) agents.choose(state, codex_index);
}

pub fn buildSelectButtonContent(a: std.mem.Allocator, state: *AppState, index: usize, button: *ui.Element) !void {
    const label = try ui.textNode(a, "Seleccionar");
    _ = label.fontSize(14).fontWeight(700).colorHex(0xF4FAFF).with(.{ .pointer = false });
    if (index != codex_index) {
        _ = button.children(&.{label});
        return;
    }
    try ui.displayStore(a, label, &state.codex_ui.login_busy, .none, .block);
    const spinner = try ui.canvas(a);
    _ = spinner.w(ui.px(scene.loader_spinner_size)).h(ui.px(scene.loader_spinner_size)).flexShrink(0)
        .with(.{ .pointer = false })
        .paintCanvas(scene.paintLoaderSpinner, state, true);
    try ui.displayStore(a, spinner, &state.codex_ui.login_busy, .block, .none);
    _ = button.children(&.{ label, spinner });
}

pub fn buildLoginError(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const text = try ui.textStore([]const u8, a, &state.codex_ui.login_error, "", "");
    _ = text.fontSize(14).lineHeightMul(1.45).colorHex(0xFFC9C2);
    const box = try ui.div(a);
    _ = box.absolute().left(0).top(agents.card_h + 18).w(ui.px(agents.page_w)).flex().justifyCenter()
        .with(.{ .pointer = false })
        .children(&.{text});
    try ui.displayStore(a, box, &state.codex_ui.error_shown, .flex, .none);
    return box;
}

test "the codex card is the one that signs in" {
    try std.testing.expectEqualStrings("Codex", agents.agents[codex_index].name);
}
