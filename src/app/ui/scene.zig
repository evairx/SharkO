const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const picker = @import("picker.zig");
const slides = @import("slides.zig");
const agents = @import("agents.zig");
const codex_chat = @import("codex_chat.zig");
const cmdc_chat = @import("cmdc_chat.zig");
const agy_chat = @import("agy_chat.zig");
const agent_badge = @import("agent_badge.zig");
const chat_refs = @import("chat_refs.zig");
const chat = @import("chat.zig");
const ocean_mod = @import("../ocean.zig");
const fx = @import("fx.zig");
const w = motor.win32;
const ui = motor.ui;
const layout = motor.layout;
const gpu = motor.renderer;
const AppState = app_state.AppState;
const showPickedAttachments = picker.showPickedAttachments;

pub fn paintOcean(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, raw: ?*anyopaque) void {
    const self: *AppState = @ptrCast(@alignCast(raw.?));
    showPickedAttachments(self);
    codex_chat.pump(self);
    cmdc_chat.pump(self);
    agy_chat.pump(self);
    agent_badge.pump(self);
    chat.pump(self);
    chat_refs.prune(self);
    const now = w.clockNow();
    _ = fx.step(now);
    self.top_bar.animatePanels(now);
    slides.tick(self, now);
    self.ocean_mutex.lock();
    defer self.ocean_mutex.unlock();
    self.ocean.mouse_in_composer = self.composer_hovered.load(.acquire);
    self.ocean.input_rows = composerRows(self, y, scale);
    ocean_mod.paint(&self.ocean, rr, x, y, width, height, scale, w.clockNow());
    const expand: f32 = @bitCast(self.expand_scale_bits.load(.acquire));
    self.composer_scale.set(expand * ocean_mod.composerScale(&self.ocean));
    const pan = self.ocean.panShare();
    const target = self.ocean.panTarget();
    const view_w = width / @max(scale, 0.01);
    const pan_px = pan * view_w;
    self.composer_offset.set(.{ -pan_px, 0 });
    self.workspace_offset.set(.{ view_w - pan_px, 0 });
    self.composer_layer_shown.set(pan < 1 or target < 1);
    self.workspace_shown.set(pan > 0 or target > 0);
    // The workspace's own buttons wait until it has fully arrived and stands still.
    const settled = self.view_workspace.get() and !self.transition_active.get() and pan >= 1 and target >= 1;
    self.top_bar.sync(settled, self.is_ppt.get(), self.is_board.get(), now);
    agents.revealWhenWaiting(self);
    if (self.ocean.takeReveal()) self.composer_visible.set(true);
    if (self.ocean.intro.phase == .settled) self.intro_active.set(false);
    if (!self.first_frame_painted.load(.acquire)) {
        motor.devtrace.ram("al pintar el primer cuadro");
        self.ram_t0 = now;
    }
    self.first_frame_painted.store(true, .release);
    ramMarks(self, settled, now);
    if (self.ocean.intro.phase != .loading) self.backend_ready.store(true, .release);
}

/// Dev console RAM lines after startup, to see where memory goes.
fn ramMarks(self: *AppState, settled: bool, now: i64) void {
    const since = now - self.ram_t0;
    if (self.ram_marks & 1 == 0 and since > 5 * std.time.ns_per_s) {
        self.ram_marks |= 1;
        motor.devtrace.ram("5 s después del primer cuadro");
    }
    if (self.ram_marks & 2 == 0 and since > 30 * std.time.ns_per_s) {
        self.ram_marks |= 2;
        motor.devtrace.ram("30 s después del primer cuadro");
    }
    if (self.ram_marks & 4 == 0 and settled) {
        self.ram_marks |= 4;
        motor.devtrace.ram("al llegar al espacio de trabajo");
    }
}

pub const loader_spinner_size: f32 = 18;

pub const loader_turn_seconds: f32 = 0.9;

pub const loader_hidden_pose: ui.Motion = .{ .opacity = 0, .scale = 0.94 };

pub const loader_shown_pose: ui.Motion = .{ .opacity = 1, .scale = 1 };

pub fn loaderStartPose() ui.Motion {
    return if (motor.window.launchedFromSplash()) loader_shown_pose else loader_hidden_pose;
}

pub fn paintLoaderSpinner(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, raw: ?*anyopaque) void {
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
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(dots - 1));
        const angle = head - sweep * (1.0 - t) - tau * 0.25;
        const px = cx + @cos(angle) * radius;
        const py = cy + @sin(angle) * radius;
        rr.ellipse(px - dot - 0.5, py - dot - 0.5, dot * 2 + 1, dot * 2 + 1, dot, dot, 0, loaderColor(0.06 + 0.94 * t * t));
    }
}

pub fn loaderColor(alpha: f32) gpu.Color {
    return .{ .r = 0.80 * alpha, .g = 0.93 * alpha, .b = 1.0 * alpha, .a = alpha };
}

pub fn buildLoader(a: std.mem.Allocator, state: *AppState) !*ui.Element {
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

/// Height of the row that holds the version and, after F1, the HUD.
pub const status_row_h: f32 = 24;

/// The F1 HUD's spot at the bottom left, the same on every screen. The
/// version shows only inside the HUD, after FPS, ms and the render API.
pub fn buildVersion(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const slot = try ui.div(a);
    _ = slot.w(ui.px(1)).h(ui.px(status_row_h)).flexShrink(0).with(.{ .pointer = false });
    state.hud_slot_intro = slot;

    const row = try ui.div(a);
    _ = row.absolute().left(16).bottom(0).h(ui.px(status_row_h))
        .flex().itemsCenter().gap(12)
        .with(.{ .pointer = false })
        .children(&.{slot});

    return row;
}

/// Tells the F1 HUD where to draw: right of the version, the same spot on
/// every screen.
pub fn hudAnchor(raw: ?*anyopaque) ?layout.Rect {
    const self: *AppState = @ptrCast(@alignCast(raw orelse return null));
    const slot = self.hud_slot_intro orelse return null;
    const r = slot.node.getRect();
    if (r.h <= 0) return null;
    return .{ .x = r.x, .y = r.y, .w = 0, .h = r.h };
}

pub fn composerRows(self: *AppState, canvas_y: f32, scale: f32) ?ocean_mod.Rows {
    if (!self.composer_visible.get() or self.ocean.panShare() > 0) return null;
    const composer = self.composer_elem orelse return null;
    const cb = composer.node.getRect();
    if (cb.h <= 0) return null;
    return .{ .top = cb.y * scale - canvas_y, .bottom = (cb.y + cb.h) * scale - canvas_y };
}

pub fn paintOceanFront(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, raw: ?*anyopaque) void {
    const self: *AppState = @ptrCast(@alignCast(raw.?));
    self.ocean_mutex.lock();
    defer self.ocean_mutex.unlock();
    if (self.composer_visible.get()) {
        if (self.shell_elem) |shell| {
            if (self.composer_elem) |composer| {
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

pub fn paintTransition(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, raw: ?*anyopaque) void {
    const self: *AppState = @ptrCast(@alignCast(raw.?));
    self.ocean_mutex.lock();
    const ev = ocean_mod.paintTransitionOverlay(&self.ocean, rr, x, y, width, height, scale, w.clockNow());
    self.ocean_mutex.unlock();
    if (ev.finished) self.pending_transition_end.store(true, .release);
}
