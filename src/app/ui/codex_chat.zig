const std = @import("std");
const build_options = @import("build_options");
const motor = @import("motor");
const codex = @import("../codex.zig");
const app_state = @import("app_state.zig");
const agents = @import("agents.zig");
const chat = @import("chat.zig");
const chat_refs = @import("chat_refs.zig");
const chat_scroll = @import("chat_scroll.zig");
const scene = @import("scene.zig");
const codex_live = @import("codex_live.zig");
const codex_status = @import("codex_status.zig");
const deck_host = @import("codex_deck_host.zig");
const codex_pace = @import("codex_pace.zig");
const chat_steer = @import("chat_steer.zig");
const ui = motor.ui;
const AppState = app_state.AppState;

pub const codex_index: usize = 1;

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
    live: codex_live.Live,
    prompt_logged: bool = false,
    pending: ?[]u8 = null,
    pending_files: []codex.wire.FileRef = &.{},
    /// The assistant's batch of edits playing out one by one in the editor.
    pace: codex_pace.Pace = .{},
    /// What the user sent while any agent was working (all three reach the
    /// slides through this engine's bridge).
    steer: chat_steer.Inbox,

    pub fn init(a: std.mem.Allocator) CodexUi {
        return .{
            .engine = codex.Codex.init(a),
            .login_busy = ui.stores(bool, a, false),
            .login_error = ui.stores([]const u8, a, ""),
            .error_shown = ui.stores(bool, a, false),
            .live = codex_live.Live.init(a),
            .steer = chat_steer.Inbox.init(a),
        };
    }

    pub fn deinit(self: *CodexUi) void {
        self.steer.deinit();
        self.pace.drop();
        self.engine.deinit();
        self.dropPending();
        self.login_busy.deinit();
        self.login_error.deinit();
        self.error_shown.deinit();
        self.live.deinit();
    }

    fn showError(self: *CodexUi, text: []const u8) void {
        self.login_error.set(text);
        self.error_shown.set(text.len > 0);
    }

    fn dropPending(self: *CodexUi) void {
        if (self.pending) |p| self.engine.a.free(p);
        self.pending = null;
        codex.attach.freeRefs(self.engine.a, self.pending_files);
        self.pending_files = &.{};
    }
};

fn log(state: *AppState, label: []const u8, text: []const u8) void {
    if (!build_options.devtools) return;
    state.console.write("[codex] ");
    state.console.write(label);
    state.console.write(text);
    state.console.write("\n");
}

fn logConversationStart(state: *AppState, with_tools: bool) void {
    const c = &state.codex_ui;
    if (c.prompt_logged) return;
    c.prompt_logged = true;
    const plan = c.engine.planName(state.a);
    defer if (plan) |p| state.a.free(p);
    log(state, "plan: ", plan orelse "desconocido");
    log(state, "modelo: ", codex.modelForPlan(plan));
    log(state, "system prompt:\n", if (with_tools) codex.instructions_deck else codex.instructions);
    if (with_tools) log(state, "herramientas:\n", codex.tools.tools_json);
}

fn sendToCodex(state: *AppState, text: []const u8, files: []const codex.wire.FileRef) bool {
    const with_tools = deck_host.available(state);
    state.codex_ui.engine.setTools(with_tools);
    logConversationStart(state, with_tools);
    return state.codex_ui.engine.send(text, files);
}

fn logCall(state: *AppState, call: codex.wire.Call, result: []const u8) void {
    if (!build_options.devtools) return;
    log(state, "herramienta: ", call.name);
    log(state, "  argumentos: ", call.arguments);
    log(state, "  resultado: ", result[0..@min(result.len, 600)]);
}

/// The model's tool calls: with the editor open they play out one by one
/// (see codex_pace.zig), so the user watches every edit land; without it
/// every call is refused at once.
fn drainTools(state: *AppState) void {
    const engine = &state.codex_ui.engine;
    const pace = &state.codex_ui.pace;
    if (!pace.active) {
        const calls = engine.bridge.take() orelse return;
        if (!deck_host.available(state)) {
            const results = deck_host.refuse(engine.a, calls.len) catch {
                engine.bridge.abort();
                return;
            };
            for (calls, results) |call, result| logCall(state, call, result);
            if (!engine.bridge.complete(results)) codex.bridge.freeResults(engine.a, results);
            return;
        }
        pace.start(state.a, calls) catch {
            engine.bridge.abort();
            return;
        };
    }
    // The turn was stopped while the edits played: drop the rest.
    if (!engine.bridge.waiting()) {
        pace.drop();
        return;
    }
    const now = motor.win32.clockNow();
    while (pace.due(now)) |call| {
        if (followSlide(state, call)) {
            pace.holdFor(now, codex_pace.follow_ms);
            break;
        }
        var scope_buf: [chat_refs.max_refs]@import("codex_deck_tools.zig").Scoped = undefined;
        const scope = chat_refs.turnScope(state, &scope_buf);
        const result = (if (deck_host.available(state)) deck_host.executeOne(state, call, scope) else state.a.dupe(u8, deck_host.unavailable_reply)) catch {
            pace.drop();
            engine.bridge.abort();
            return;
        };
        const reply = handOver(state, deck_host.sharedReply(state, state.a, call.name, result));
        logCall(state, call, reply);
        pace.ran(reply, now);
    }
    if (pace.finished()) {
        const results = pace.takeResults();
        if (!engine.bridge.complete(results)) codex.bridge.freeResults(engine.a, results);
    }
}

/// The messages the user sent while the agent worked go to it with this
/// reply (see chat_steer.zig).
fn handOver(state: *AppState, result: []u8) []u8 {
    const box = &state.codex_ui.steer;
    if (box.isEmpty()) return result;
    const out = box.deliverInto(result, deck_host.userSlide(state)) catch return result;
    chat.markHandedOver(state);
    return out;
}

/// While the user watches the assistant's slide, an edit for another slide
/// takes the editor there first, so the change lands in view (true when it
/// moved). A user working on another slide stays there.
fn followSlide(state: *AppState, call: codex.wire.Call) bool {
    if (!deck_host.available(state)) return false;
    const target = codex_pace.targetSlide(state.a, call) orelse return false;
    const s = &state.slides;
    if (target >= s.doc.slides.items.len or target == s.agent) return false;
    if (!deck_host.following(s)) return false;
    s.goTo(target);
    s.agent = target;
    s.agent_seen = target;
    deck_host.holdAgentSlide(s);
    return true;
}

pub fn showCardError(state: *AppState, text: []const u8) void {
    state.codex_ui.showError(text);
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

/// Signing in: nothing can be sent until it ends.
pub fn signingIn(state: *AppState) bool {
    return codexChosen(state) and state.codex_ui.engine.loginBusy();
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
    codex_live.finish(state, null);
    c.prompt_logged = false;
}

pub fn afterUserMessage(state: *AppState, text: []const u8, files: []const codex.wire.FileRef) void {
    if (!codexChosen(state) or (text.len == 0 and files.len == 0)) return;
    const c = &state.codex_ui;
    chat.appendAgentChat(state, "");
    codex_live.start(state);
    c.seen_seq = c.engine.reply_seq.load(.acquire);
    if (!c.engine.hasCredentials()) {
        c.dropPending();
        c.pending = state.a.dupe(u8, text) catch null;
        c.pending_files = codex.attach.dupeRefs(state.a, files) catch &.{};
        if (c.pending == null or (c.pending_files.len != files.len) or !c.engine.startLogin()) {
            c.dropPending();
            finishLive(state, login_start_failed);
            return;
        }
        c.login_busy.set(true);
        codex_live.showText(state, text_signing_in);
        return;
    }
    if (sendToCodex(state, text, files)) markSent(state) else finishLive(state, codex.send_failed);
}

/// The user's message before the reply now being written is in Codex's
/// history (undo and regenerate count these).
pub fn markSent(state: *AppState) void {
    var i = state.chat_log.len();
    while (i > 0) {
        i -= 1;
        const m = state.chat_log.at(i);
        if (!m.agent) {
            m.in_history = true;
            return;
        }
    }
}

/// A failed turn may leave nothing of the user's message in the history.
fn unmarkSent(state: *AppState) void {
    if (!state.codex_ui.engine.turn_dropped_user) return;
    var i = state.chat_log.len();
    while (i > 0) {
        i -= 1;
        const m = state.chat_log.at(i);
        if (!m.agent and m.in_history) {
            m.in_history = false;
            return;
        }
    }
}

/// Cuts Codex's conversation back by `turns` user messages and drops the
/// reply being written (undo and regenerate).
pub fn cutHistory(state: *AppState, turns: usize) void {
    const c = &state.codex_ui;
    if (c.pending != null) {
        c.engine.cancelLogin();
        c.dropPending();
        c.login_busy.set(false);
    }
    if (turns == 0) c.engine.stopTurn() else c.engine.dropLastUserTurns(turns);
    codex_live.drop(state);
}

/// The stop button: the turn ends where it is (a sign-in still waiting for
/// the browser is dropped too).
pub fn stop(state: *AppState) void {
    const c = &state.codex_ui;
    if (c.pending != null) {
        c.engine.cancelLogin();
        c.dropPending();
        c.login_busy.set(false);
    }
    c.engine.stopTurn();
    unmarkSent(state);
    codex_live.stopped(state);
}

fn finishLive(state: *AppState, text: []const u8) void {
    codex_live.finish(state, text);
}

/// A question the agent asks shows above the message box; the chat opens
/// for it if it was closed. A question the agent stopped waiting for leaves.
fn drainQuestions(state: *AppState) void {
    const engine = &state.codex_ui.engine;
    state.questions.sync();
    const taken = engine.questions.take(state.a) orelse return;
    state.questions.show(&engine.questions, taken);
    log(state, "pregunta al usuario: ", taken.request.questions[0].question);
    state.top_bar.showChat(true);
    chat_scroll.jumpToLatest();
}

pub fn pump(state: *AppState) void {
    const c = &state.codex_ui;
    drainTools(state);
    drainQuestions(state);
    switch (c.engine.takeLoginResult()) {
        .none => {},
        else => |result| loginDone(state, result),
    }
    if (!c.live.active) return;
    const seq = c.engine.reply_seq.load(.acquire);
    if (seq != c.seen_seq) {
        c.seen_seq = seq;
        codex_live.sync(state);
        var label_buf: [codex_status.max_label]u8 = undefined;
        switch (c.engine.phase.load(.acquire)) {
            // Until the agent shows anything (its first words or step), it is
            // thinking (developer, 2026-12-20: the first message said
            // "Trabajando").
            .idle, .streaming => codex_live.quietLabel(state, workingLabel(state)),
            .thinking => codex_live.pauseStatus(state, codex_live.heading(state) orelse thinkingLabel(state, &label_buf)),
            .working => codex_live.pauseStatus(state, workingLabel(state)),
            .composing => codex_live.pauseStatus(state, composingLabel(state)),
            .compacting => codex_live.setStatus(state, codex_status.label_compacting),
            .editing => codex_live.pauseStatus(state, codex_status.label_editing),
            .asking => codex_live.setStatus(state, codex_status.label_asking),
            .done => c.live.stream_done = true,
            .failed => {
                const failure = c.engine.copyFailure(state.a) orelse {
                    codex_live.finish(state, null);
                    return;
                };
                defer state.a.free(failure);
                log(state, "error: ", failure);
                unmarkSent(state);
                finishLive(state, failure);
                return;
            },
        }
    }
    codex_live.frame(state);
}

/// "Pensando" while it reads and lays out its plan, "Trabajando" once it has
/// its plan or changes the presentation (developer, 2026-12-20: "Armando el
/// plan" felt odd).
fn workingLabel(state: *AppState) []const u8 {
    if (codex_live.hasActed(state) or codex_live.hasPlan(state)) return codex_status.label_working;
    return codex_status.label_thinking;
}

/// What its reasoning is about, from where the turn stands (the reasoning's
/// own heading wins when it has one): the plan, once it has read the deck
/// and has none; the step at work ("Diseñando: Portada"), once it has one.
fn thinkingLabel(state: *AppState, buf: *[codex_status.max_label]u8) []const u8 {
    if (codex_live.planStepNow(state)) |step| return codex_status.designing(buf, step);
    if (codex_live.hasRead(state) and !codex_live.hasPlan(state)) return codex_status.label_planning;
    return codex_status.label_thinking;
}

/// What the calls it is writing are for: the plan, or a step's edits.
fn composingLabel(state: *AppState) []const u8 {
    if (codex_live.planStepNow(state) != null) return codex_status.label_composing;
    if (codex_live.hasRead(state) and !codex_live.hasPlan(state)) return codex_status.label_planning;
    return workingLabel(state);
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
        defer c.dropPending();
        defer state.a.free(text);
        if (failure) |message| {
            finishLive(state, message);
        } else if (sendToCodex(state, text, c.pending_files)) {
            codex_live.start(state);
            markSent(state);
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
