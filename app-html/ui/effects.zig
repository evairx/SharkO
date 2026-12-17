const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const motion = @import("../motion.zig");
const agents = @import("agents.zig");
const ui_file = @import("../ui.zig");
const w = motor.win32;
const ui = motor.ui;
const AppState = app_state.AppState;
const attachment_count = ui_file.attachment_count;
const loader_hidden_pose = ui_file.loader_hidden_pose;
const loader_shown_pose = ui_file.loader_shown_pose;
const card_light_strength = ui_file.card_light_strength;
const card_light_lap_seconds = ui_file.card_light_lap_seconds;

pub const menu_open_y: f32 = 42;

pub const menu_from_y: f32 = 34;

pub const menu_from_scale: f32 = 0.9;

pub const menu_w: f32 = 180;

pub const menu_h: f32 = 3 * 36 + 2 * 2 + 2 * 5 + 2;

pub const menu_closed_pose: ui.Motion = menuPose(0, menu_from_scale, menu_from_y);

pub fn menuPose(opacity: f32, scale: f32, y: f32) ui.Motion {
    return .{
        .opacity = opacity,
        .scale = scale,
        .x = -(1 - scale) * menu_w * 0.5,
        .y = y - (1 - scale) * menu_h * 0.5,
        .move = true,
    };
}

pub const option_from_scale: f32 = 0.96;

pub const composer_expanded_scale: f32 = 1.05;

pub const control_hover_scale: f32 = 1.05;

pub const Motions = struct {
    menu_opacity: motion.Tween = motion.Tween.init(0),
    menu_scale: motion.Tween = motion.Tween.init(menu_from_scale),
    menu_y: motion.Tween = motion.Tween.init(menu_from_y),
    option_opacity: [3]motion.Tween = .{ motion.Tween.init(0), motion.Tween.init(0), motion.Tween.init(0) },
    option_scale: [3]motion.Tween = .{ motion.Tween.init(option_from_scale), motion.Tween.init(option_from_scale), motion.Tween.init(option_from_scale) },
    trigger_scale: motion.Tween = motion.Tween.init(1),
    attach_scale: motion.Tween = motion.Tween.init(1),
    card_opacity: [attachment_count]motion.Tween = .{motion.Tween.init(1)} ** attachment_count,
    card_scale: [attachment_count]motion.Tween = .{motion.Tween.init(1)} ** attachment_count,
    composer_scale: motion.Tween = motion.Tween.init(1),
    loader_opacity: motion.Tween = motion.Tween.init(loader_hidden_pose.opacity),
    loader_scale: motion.Tween = motion.Tween.init(loader_hidden_pose.scale),
    version_opacity: motion.Tween = motion.Tween.init(0),
    agents_opacity: motion.Tween = motion.Tween.init(agents.hidden_pose.opacity),
    agents_scale: motion.Tween = motion.Tween.init(agents.hidden_pose.scale),
    agents_seen: agents.Phase = .hidden,
    agents_page_t: motion.Tween = motion.Tween.init(0),
    agents_page_seen: u8 = 0,

    menu_open: bool = false,
    trigger_hovered: bool = false,
    attach_hovered: bool = false,
    trigger_presses: u32 = 0,
    attach_presses: u32 = 0,
    card_shown: [attachment_count]bool = .{false} ** attachment_count,
    composer_expanded: bool = false,
    loader_shown: bool = false,
    loader_done: bool = false,

    fn retarget(m: *Motions, state: *AppState, now: i64) void {
        const wants_menu = state.menu_open.get();
        if (wants_menu != m.menu_open) {
            m.menu_open = wants_menu;
            if (wants_menu) {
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

        const agents_now: agents.Phase = @enumFromInt(state.agents_phase.load(.acquire));
        if (agents_now != m.agents_seen) {
            if (m.agents_seen == .hidden) {
                m.agents_opacity.animate(1, 320, .power2_out, now);
                m.agents_scale.animate(1, 520, .expo_out, now);
            }
            if (agents_now == .chosen) {
                m.agents_opacity.animate(0, 220, .power2_in, now);
                m.agents_scale.animate(1.03, 260, .power2_in, now);
            }
            m.agents_seen = agents_now;
        }
        const page_now = state.agents_page.load(.acquire);
        if (page_now != m.agents_page_seen) {
            m.agents_page_seen = page_now;
            m.agents_page_t.animate(@floatFromInt(page_now), agents.page_ms, .expo_out, now);
        }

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
            if (motor.window.app_version != null) m.version_opacity.animate(1, 320, .power2_out, now);
        }
        const agents_fading = m.agents_opacity.update(now);
        const agents_scaling = m.agents_scale.update(now);
        if (agents_fading or agents_scaling) {
            running = true;
            state.agents_motion.set(.{ .opacity = m.agents_opacity.value, .scale = m.agents_scale.value });
        }
        if (m.agents_page_t.update(now)) {
            running = true;
            agents.applyPage(state, m.agents_page_t.value);
        }
        if (m.agents_seen == .chosen and !m.agents_opacity.active and !m.agents_scale.active and state.agents_visible.get()) {
            state.agents_visible.set(false);
        }
        if (m.version_opacity.update(now)) {
            running = true;
            state.version_motion.set(.{ .opacity = m.version_opacity.value });
        }
        return running;
    }
};

pub fn nativeEffectsAnimation(state: *AppState) void {
    var previous_ns = w.clockNow();
    var motions: Motions = .{};
    if (motor.window.launchedFromSplash()) {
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

        const wait_ms: u32 = if (tweening) 4 else if (state.transition_active.get()) 8 else 16;
        effectsWait(state, timer, wait_ms);
    }
}

pub fn effectsWait(state: *AppState, timer: ?w.HANDLE, ms: u32) void {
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

pub fn approach(current: f32, target: f32, amount: f32) f32 {
    if (current < target) return @min(current + amount, target);
    if (current > target) return @max(current - amount, target);
    return current;
}

pub fn placeholderAnimation(state: *AppState) void {
    const ppt_text = "Quiero una presentación sobre .....";
    const docx_text = "Quiero un documento sobre .....";
    const board_text = "Quiero planificar un mapa de .....";
    while (!state.animation_stopped.load(.acquire)) {
        if (state.has_text.get()) {
            std.Thread.sleep(20 * std.time.ns_per_ms);
            continue;
        }

        const is_docx = modeOf(state);
        const value = switch (is_docx) {
            1 => docx_text,
            2 => board_text,
            else => ppt_text,
        };
        const store = switch (is_docx) {
            1 => &state.docx_placeholder,
            2 => &state.board_placeholder,
            else => &state.ppt_placeholder,
        };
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

pub fn sleepWhileCurrent(state: *AppState, is_docx: u8, milliseconds: u64) void {
    var remaining = milliseconds;
    while (remaining > 0 and animationIsCurrent(state, is_docx)) {
        const slice: u64 = @min(remaining, 20);
        std.Thread.sleep(slice * std.time.ns_per_ms);
        remaining -= slice;
    }
}

/// 0 presentation, 1 document, 2 planning board.
pub fn modeOf(state: *AppState) u8 {
    if (state.is_board.get()) return 2;
    if (state.is_docx.get()) return 1;
    return 0;
}

pub fn animationIsCurrent(state: *AppState, is_docx: u8) bool {
    return !state.animation_stopped.load(.acquire) and
        !state.has_text.get() and modeOf(state) == is_docx;
}

pub fn nextUtf8Boundary(value: []const u8, index: usize) usize {
    var next = index + 1;
    while (next < value.len and value[next] & 0xC0 == 0x80) : (next += 1) {}
    return next;
}

pub fn prevUtf8Boundary(value: []const u8, index: usize) usize {
    var prev = if (index > 0) index - 1 else 0;
    while (prev > 0 and value[prev] & 0xC0 == 0x80) : (prev -= 1) {}
    return prev;
}
