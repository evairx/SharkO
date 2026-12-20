const layout = @import("../../layout.zig");
const gpu = @import("../../renderer.zig");
const w = @import("../../win32.zig");
const element = @import("../element.zig");
const interact = @import("../interact.zig");
const store = @import("../store.zig");
const rt = @import("../render_tree.zig");
const damage = @import("damage.zig");
const focus_request = @import("../focus_request.zig");
const run = @import("../run.zig");
const win_frame = @import("../../window/frame.zig");
const relayoutDirty = damage.relayoutDirty;
const syncDirtyBounds = damage.syncDirtyBounds;
const collectPartialClips = damage.collectPartialClips;
const growForFrost = damage.growForFrost;
const toDevClips = damage.toDevClips;
const fromDevClips = damage.fromDevClips;
const window_color = gpu.window_background;
const frame_mutex = &run.frame_mutex;
const App = run.App;

fn wakeRendererThunk(ctx: ?*anyopaque) void {
    const rr: *gpu.Renderer = @ptrCast(@alignCast(ctx.?));
    rr.wake();
}

pub fn frameThunk(rr: *gpu.Renderer, ctx: ?*anyopaque) void {
    const app: *App = @ptrCast(@alignCast(ctx.?));
    app.main_renderer.store(@intFromPtr(rr), .release);
    frameImpl(app, rr);
}

pub fn frameImpl(app: *App, rr: *gpu.Renderer) void {
    frame_mutex.lock();
    defer frame_mutex.unlock();
    app.store_queue.setWake(wakeRendererThunk, rr);

    const now_ns = w.clockNow();
    app.perf.beginFrame(rr, now_ns);
    app.prof.begin(rr);

    const sz = rr.getSize();
    const dw = sz.w;
    const dh = sz.h;
    const s = rr.scale;
    const vw = @as(f32, @floatFromInt(dw)) / s;
    const vh = @as(f32, @floatFromInt(dh)) / s;

    app.overlays.clearRetainingCapacity();
    if (app.hud.visible) app.overlays.append(app.a, app.hud.box()) catch {};
    if (app.prof.visible) app.overlays.append(app.a, app.prof.box()) catch {};

    if (vw != element.viewW or vh != element.viewH) {
        element.viewW = vw;
        element.viewH = vh;
        element.syncViewport(app.root);
    }

    app.dirty.clearRetainingCapacity();
    app.store_dirty.clearRetainingCapacity();
    app.store_queue.beginFrame();

    var changed = app.in.update(app.root, rr.getMouse(), s, app.overlays.items);
    win_frame.setPlain(app.in.plain);
    app.dirty.appendSlice(app.a, app.in.dirty.items) catch {};
    for (app.pending_style_dirty.items) |dirty| {
        changed.merge(dirty.ch);
        app.dirty.append(app.a, dirty) catch {};
    }
    app.pending_style_dirty.clearRetainingCapacity();
    rr.setCursor(app.in.cursor);

    if (app.in.input_pointer_ev) |pe| {
        app.in.input_pointer_ev = null;
        if (pe.el.text_sink) |sink| {
            const r = pe.el.node.getRect();
            const kind: element.TextPointerKind = switch (pe.kind) {
                .down => .down,
                .drag => .drag,
                .up => .up,
            };
            sink.on_pointer(kind, pe.x - r.x, pe.y - r.y, pe.shift, pe.click_count, sink.ctx);
            pe.el.invalidatePaint();
            changed.paint = true;
            app.dirty.append(app.a, .{ .el = pe.el, .ch = .{ .paint = true } }) catch {};
        }
        if (pe.el.input_state) |is| {
            const did_change = switch (pe.kind) {
                .down => is.handlePointerDown(pe.x, pe.y, pe.shift, pe.click_count, &app.ts, pe.el),
                .drag => is.handlePointerDrag(pe.x, pe.y, &app.ts, pe.el),
                .up => blk: {
                    is.handlePointerUp();
                    break :blk false;
                },
            };
            if (did_change) {
                pe.el.invalidatePaint();
                changed.paint = true;
                app.dirty.append(app.a, .{ .el = pe.el, .ch = .{ .paint = true } }) catch {};
            }
        }
    }

    if (app.in.wheel_ev) |we| {
        app.in.wheel_ev = null;
        if (we.el.text_sink) |sink| {
            sink.on_wheel(we.delta, sink.ctx);
            we.el.invalidatePaint();
            changed.paint = true;
            app.dirty.append(app.a, .{ .el = we.el, .ch = .{ .paint = true } }) catch {};
        } else if (we.el.on_wheel) |f| {
            f(we.delta, we.el.wheel_ctx);
        } else if (we.el.input_state) |is| {
            if (is.handleWheel(we.delta, &app.ts, we.el)) {
                we.el.invalidatePaint();
                changed.paint = true;
                app.dirty.append(app.a, .{ .el = we.el, .ch = .{ .paint = true } }) catch {};
            }
        }
    }

    if (focus_request.take()) |target| {
        if (!target.hidden) {
            app.in.dirty.clearRetainingCapacity();
            changed.merge(app.in.setFocus(target));
            app.dirty.appendSlice(app.a, app.in.dirty.items) catch {};
        }
    }

    if (app.pending_inputs.items.len > 0) {
        for (app.pending_inputs.items) |ev| {
            switch (ev) {
                .key => |key| {
                    if (app.prof.visible and key.ctrl and key.vk == w.VK_C) {
                        app.prof.copySelected();
                        continue;
                    }
                    if (app.external_copy_fn) |copy| {
                        if (key.ctrl and key.vk == w.VK_C) {
                            copy(app.external_copy_ctx);
                            continue;
                        }
                    }
                },
                else => {},
            }
            if (app.in.focused) |fe| {
                if (fe.text_sink) |sink| {
                    sink.on_input(ev, sink.ctx);
                    fe.invalidatePaint();
                    changed.paint = true;
                    app.dirty.append(app.a, .{ .el = fe, .ch = .{ .paint = true } }) catch {};
                }
                if (fe.input_state) |is| {
                    const ich = is.handleEvent(ev, &app.ts, fe);
                    if (ich.any()) {
                        fe.invalidatePaint();
                        changed.merge(ich);
                        app.dirty.append(app.a, .{ .el = fe, .ch = ich }) catch {};
                    }
                    if (!is.focused) {
                        app.in.dirty.clearRetainingCapacity();
                        const fc = app.in.setFocus(null);
                        changed.merge(fc);
                        app.dirty.appendSlice(app.a, app.in.dirty.items) catch {};
                    }
                }
            }
        }
        app.pending_inputs.clearRetainingCapacity();
    }

    const store_ch = store.flushBindingsFrom(&app.store_queue, app.a, &app.ts, &app.bind_scratch, &app.store_dirty);
    changed.merge(store_ch);
    for (app.store_dirty.items) |sd| {
        app.dirty.append(app.a, .{ .el = sd.el, .ch = sd.ch }) catch {};
    }
    app.store_queue.endFrame();

    if (changed.text) {
        for (app.dirty.items) |d| {
            if (d.ch.text) rt.resolveSubtree(&app.ts, d.el);
        }
    }

    const animating_canvas = app.root.wantsAnimation();

    var relaid = false;
    var initial_layout = false;
    var resized = false;
    var need_hover_redraw = false;
    var layout_dur: i64 = 0;
    const full_frame = animating_canvas or rr.takeFullFrameRequest() or vw != app.laid_w or vh != app.laid_h or s != app.last_scale;
    const size_changed = vw != app.laid_w or vh != app.laid_h;
    app.geom_changed.clearRetainingCapacity();

    if (size_changed) {
        relaid = true;
        const t0 = w.clockNow();
        if (app.laid_w == 0 and app.laid_h == 0) {
            layout.compute(app.root.node, vw, vh);
            initial_layout = true;
        } else {
            layout.computeIncremental(app.root.node, vw, vh);
            resized = true;
        }
        rt.syncLayoutRects(app.root, null, app.a);
        layout_dur = w.clockNow() - t0;
        if (initial_layout) {
            app.prof.recordLayout(layout_dur, true);
        } else {
            app.prof.recordResize(layout_dur);
        }
        app.laid_w = vw;
        app.laid_h = vh;
        app.in.invalidate();
    } else if (changed.layout) {
        relaid = true;
        if (changed.moved) {
            for (app.dirty.items) |d| {
                if (d.ch.moved) rt.syncLayoutRects(d.el, null, app.a);
            }
        }
        const t0 = w.clockNow();
        relayoutDirty(app.a, app.root, app.dirty.items, vw, vh, &app.geom_changed);
        layout_dur = w.clockNow() - t0;
        app.prof.recordLayout(layout_dur, false);
        if (app.in.focused) |fe| {
            if (fe.input_state) |is| is.ensureCaretVisible(&app.ts, fe);
        }
        app.in.invalidate();
    } else if (app.dirty.items.len > 0) {
        if (changed.moved) {
            for (app.dirty.items) |d| {
                if (d.ch.moved) rt.syncLayoutRects(d.el, null, app.a);
            }
        }
        syncDirtyBounds(app.root, app.dirty.items, &.{});
        if (changed.z or changed.moved) app.in.invalidate();
        app.prof.markPartial();
    }

    if (relaid and rr.getMouse().inside) {
        const ch2 = app.in.update(app.root, rr.getMouse(), s, app.overlays.items);
        win_frame.setPlain(app.in.plain);
        rr.setCursor(app.in.cursor);
        if (ch2.any()) {
            app.dirty.appendSlice(app.a, app.in.dirty.items) catch {};
            if (ch2.text) {
                for (app.in.dirty.items) |d| {
                    if (d.ch.text) rt.resolveSubtree(&app.ts, d.el);
                }
            }
            if (ch2.layout) need_hover_redraw = true;
        }
    }

    if (size_changed) {
        _ = rt.syncVisualBounds(app.root, interact.identity);
    } else if (relaid) {
        syncDirtyBounds(app.root, app.dirty.items, app.geom_changed.items);
    }
    app.last_scale = s;

    const now_qpc = w.clockNow();
    if (!full_frame and rr.canPartial()) {
        _ = app.prof.sync(now_qpc);
    }
    if (app.dirty.items.len > 0 or app.geom_changed.items.len > 0 or relaid or full_frame or
        app.prof.animating(now_qpc) or resized or rr.win.resizes > 0)
    {
        app.hud.markActive(now_qpc);
    }

    if (!full_frame and rr.canPartial()) {
        app.logical_clips.clearRetainingCapacity();
        collectPartialClips(&app.logical_clips, app.a, app.dirty.items, app.geom_changed.items, &app.prof, &app.hud, rr, now_qpc);
        growForFrost(&app.logical_clips, app.a, app.root);
        toDevClips(&app.dev_clips, app.a, app.logical_clips.items, s, dw, dh);
        if (app.dev_clips.items.len == 0) {
            rr.setPartial(&.{});
            app.prof.paintedApp(0);
            app.prof.setOverlayTime(0);
            app.hud.countFrame();
            const will_redraw = app.hud.needsRedraw(now_qpc) or app.prof.needsRedraw(now_qpc) or need_hover_redraw;
            app.prof.endFrame(will_redraw);
            app.perf.recordFrame(rr, now_qpc, vw, vh, s, layout_dur, initial_layout, resized, app.prof.visible, app.dirty.items.len > 0 or app.geom_changed.items.len > 0, will_redraw);
            if (will_redraw) rr.redraw();
            return;
        }
        fromDevClips(&app.logical_clips, app.a, app.dev_clips.items, s);
        const atlas_before = rr.atlasGeneration();
        const t_paint = w.clockNow();
        rr.clearColor(window_color);
        rt.paintClipped(rr, &app.ts, app.root, s, interact.identity, app.logical_clips.items);
        app.prof.paintedApp(w.clockNow() - t_paint);

        const paint_changed = app.prof.sync(now_qpc);
        const need_full = paint_changed and app.prof.syncFallbackNeeded(app.logical_clips.items, now_qpc);
        const t_ov = w.clockNow();
        const panel_resized = app.prof.draw(rr, &app.ts, vw, vh, s, now_qpc);
        const hud_resized = app.hud.frame(rr, &app.ts, vw, vh, s, now_qpc, true);
        app.prof.setOverlayTime(w.clockNow() - t_ov);

        if (rr.atlasGeneration() != atlas_before or panel_resized or hud_resized or need_full) {
            rr.clearColor(window_color);
            rt.paint(rr, &app.ts, app.root, s);
            _ = app.prof.sync(now_qpc);
            _ = app.prof.draw(rr, &app.ts, vw, vh, s, now_qpc);
            _ = app.hud.frame(rr, &app.ts, vw, vh, s, now_qpc, false);
        } else {
            rr.setPartial(app.dev_clips.items);
        }
    } else {
        const t_paint = w.clockNow();
        rr.clearColor(window_color);
        rt.paint(rr, &app.ts, app.root, s);
        app.prof.paintedApp(w.clockNow() - t_paint);

        _ = app.prof.sync(now_qpc);
        const t_ov = w.clockNow();
        _ = app.prof.draw(rr, &app.ts, vw, vh, s, now_qpc);
        _ = app.hud.frame(rr, &app.ts, vw, vh, s, now_qpc, true);
        app.prof.setOverlayTime(w.clockNow() - t_ov);
    }

    const will_redraw = animating_canvas or app.hud.needsRedraw(now_qpc) or app.prof.needsRedraw(now_qpc) or need_hover_redraw;
    app.prof.endFrame(will_redraw);
    app.perf.recordFrame(
        rr,
        now_qpc,
        vw,
        vh,
        s,
        layout_dur,
        initial_layout,
        resized,
        !full_frame and (app.dirty.items.len > 0 or app.geom_changed.items.len > 0),
        app.dirty.items.len > 0 or app.geom_changed.items.len > 0,
        will_redraw,
    );
    if (will_redraw) rr.redraw();
}
