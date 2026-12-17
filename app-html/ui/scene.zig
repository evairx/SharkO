const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const picker = @import("picker.zig");
const chat = @import("chat.zig");
const slide = @import("slide.zig");
const slide_image = @import("slide_image.zig");
const agents = @import("agents.zig");
const ocean_mod = @import("../ocean.zig");
const fx = @import("fx.zig");
const w = motor.win32;
const ui = motor.ui;
const layout = motor.layout;
const gpu = motor.renderer;
const AppState = app_state.AppState;
const fitChat = chat.fitChat;
const showPickedAttachments = picker.showPickedAttachments;

pub fn paintOcean(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, raw: ?*anyopaque) void {
    const self: *AppState = @ptrCast(@alignCast(raw.?));
    showPickedAttachments(self);
    slide_image.showPickedImage(self);
    fitChat(self);
    const now = w.clockNow();
    _ = fx.step(now);
    self.top_bar.animatePanels(now);
    slide.fitSlide(self);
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
    agents.revealWhenWaiting(self);
    if (self.ocean.takeReveal()) self.composer_visible.set(true);
    if (self.ocean.intro.phase == .settled) self.intro_active.set(false);
    self.first_frame_painted.store(true, .release);
    if (self.ocean.intro.phase != .loading) self.backend_ready.store(true, .release);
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

/// First screen and agent picker: the version sits at the bottom left with a
/// free slot after it where the F1 HUD draws, so the two never overlap and
/// nothing of the app lives in that corner. It lives in the first screen's
/// layer, so it slides away with it; the workspace has its own status bar.
pub fn buildVersion(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const label = try ui.textNode(a, motor.window.app_version orelse "");
    _ = label.fontSize(13).fontWeight(700).colorHex(0xDCEFFB).with(.{ .pointer = false });
    try ui.motionStore(a, label, &state.version_motion);

    const slot = try ui.div(a);
    _ = slot.w(ui.px(1)).h(ui.px(status_row_h)).flexShrink(0).with(.{ .pointer = false });
    state.hud_slot_intro = slot;

    const row = try ui.div(a);
    _ = row.absolute().left(28).bottom(24 - (status_row_h - 16) * 0.5).h(ui.px(status_row_h))
        .flex().itemsCenter().gap(12)
        .with(.{ .pointer = false })
        .children(&.{ label, slot });

    return row;
}

/// Workspace: a slim bar along the bottom of the window, part of the layout,
/// so every mode (presentation, document, board) ends above it and nothing
/// can sit under the version or the F1 HUD.
pub fn buildStatusBar(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const label = try ui.textNode(a, motor.window.app_version orelse "");
    _ = label.fontSize(12).fontWeight(700).colorHex(0x8FB8D6);

    const slot = try ui.div(a);
    _ = slot.w(ui.px(1)).h(ui.px(status_row_h)).flexShrink(0);
    state.hud_slot_bar = slot;

    const bar = try ui.div(a);
    _ = bar.wFull().h(ui.px(status_row_h)).flexShrink(0).px(14).flex().itemsCenter().gap(12)
        .bgColor(ui.rgba(0xFF03111E))
        .with(.{ .pointer = false })
        .children(&.{ label, slot });
    return bar;
}

/// Tells the F1 HUD which free slot to use: the first screen's row while it
/// is on screen, the workspace status bar once the view has moved over.
pub fn hudAnchor(raw: ?*anyopaque) ?layout.Rect {
    const self: *AppState = @ptrCast(@alignCast(raw orelse return null));
    // Past the middle of the slide between the two views, the workspace wins.
    const in_workspace = self.workspace_shown.get() and
        (!self.composer_layer_shown.get() or self.workspace_offset.get()[0] < -self.composer_offset.get()[0]);
    const slot = (if (in_workspace) self.hud_slot_bar else self.hud_slot_intro) orelse return null;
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
