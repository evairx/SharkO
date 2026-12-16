//! The run loop: map the system font, resolve inherited text styles, lay the
//! tree out incrementally, paint only damaged clips, drive F1 HUD / F2
//! DevTools, and log performance metrics.
const std = @import("std");
const build_options = @import("build_options");
const layout = @import("../layout.zig");
const gpu = @import("../renderer.zig");
const font_mod = @import("../font.zig");
const win_mod = @import("../window.zig");
const w = @import("../win32.zig");
const element = @import("element.zig");
const text = @import("text.zig");
const interact = @import("interact.zig");
const color = @import("color.zig");
const store = @import("store.zig");
const rt = @import("render_tree.zig");
const hud_mod = @import("hud.zig");
const profiler = @import("profiler.zig");
const perflog = @import("perflog.zig");
const devtrace = @import("../devtrace.zig");

const window_color = gpu.Color{ .r = 1, .g = 1, .b = 1, .a = 1 };
var frame_mutex: std.Thread.Mutex = .{};

const CopyCallback = *const fn (?*anyopaque) void;

const FontMapping = struct {
    fnt: *font_mod.Font,
    data: []const u8,
    mapped: bool,
};

pub const App = struct {
    a: std.mem.Allocator,
    root: *element.Element,
    ts: text.Typesetter,
    in: interact.Interaction = undefined,
    fnt: *font_mod.Font,
    font_data: []const u8,
    font_mapped: bool,
    /// Bold (700) and black (900) faces of the same family, when the app embeds them.
    weight_faces: [2]?FontMapping = .{ null, null },
    title: []const u8,
    width: i32,
    height: i32,
    enable_profiler: bool = build_options.devtools,
    enable_perflog: bool = true,
    /// The app's main window: closing it ends the process (src/window.zig, `ends_process`).
    ends_process: bool = false,
    external_copy_fn: ?CopyCallback = null,
    external_copy_ctx: ?*anyopaque = null,
    window_created_fn: ?*const fn (w.HWND, ?*anyopaque) void = null,
    window_created_ctx: ?*anyopaque = null,
    main_renderer: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    inspector_thread: ?std.Thread = null,
    inspector_running: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    inspector_hwnd: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    inspector_close_requested: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    store_queue: store.BindingQueue = .{},

    hud: hud_mod.Hud = undefined,
    prof: profiler.Profiler = undefined,
    perf: perflog.PerfLog = .{},

    laid_w: f32 = 0,
    laid_h: f32 = 0,
    last_scale: f32 = 0,

    overlays: std.ArrayListUnmanaged(layout.Rect) = .{},
    dirty: std.ArrayListUnmanaged(interact.DirtyItem) = .{},
    store_dirty: std.ArrayListUnmanaged(store.DirtyItem) = .{},
    bind_scratch: std.ArrayListUnmanaged(*store.Binding) = .{},
    pending_style_dirty: std.ArrayListUnmanaged(interact.DirtyItem) = .{},
    geom_changed: std.ArrayListUnmanaged(*element.Element) = .{},
    logical_clips: std.ArrayListUnmanaged(layout.Rect) = .{},
    dev_clips: std.ArrayListUnmanaged(gpu.ClipRect) = .{},
    pending_inputs: std.ArrayListUnmanaged(win_mod.InputEvent) = .{},

    pub fn init(a: std.mem.Allocator, root: *element.Element, title: []const u8, width: i32, height: i32) !App {
        return initWithFont(a, root, title, width, height, null);
    }

    pub fn initWithFont(a: std.mem.Allocator, root: *element.Element, title: []const u8, width: i32, height: i32, font_bytes: ?[]const u8) !App {
        const fm = if (font_bytes) |bytes| blk: {
            if (loadCustomFont(a, bytes)) |m| {
                devtrace.mark("fuente de la app (400) lista ({d} KB).", .{m.data.len / 1024});
                break :blk m;
            } else |err| {
                devtrace.mark("ERROR: la fuente de la app (400) no carga ({s}): uso la del sistema.", .{@errorName(err)});
                break :blk try loadSystemFont(a);
            }
        } else try loadSystemFont(a);
        const tsp = text.Typesetter.init(a, fm.fnt);
        return .{
            .a = a,
            .root = root,
            .ts = tsp,
            .fnt = fm.fnt,
            .font_data = fm.data,
            .font_mapped = fm.mapped,
            .title = title,
            .width = width,
            .height = height,
        };
    }

    /// Adds the bold or black face of the app's font from TTF, WOFF or WOFF2 bytes. A face
    /// that fails to load is left out, and text in that weight falls back to the regular face.
    pub fn addFace(self: *App, face: text.Face, raw: []const u8) void {
        if (face == .regular) return;
        const weight: u32 = if (face == .bold) 700 else 900;
        const fm = loadCustomFont(self.a, raw) catch |err| {
            devtrace.mark("ERROR: la fuente de la app ({d}) no carga ({s}): ese peso usa la 400.", .{ weight, @errorName(err) });
            return;
        };
        devtrace.mark("fuente de la app ({d}) lista ({d} KB).", .{ weight, fm.data.len / 1024 });
        const slot = &self.weight_faces[@intFromEnum(face) - 1];
        if (slot.*) |old| {
            self.a.destroy(old.fnt);
            self.a.free(@constCast(old.data));
        }
        slot.* = fm;
        self.ts.setFace(face, fm.fnt);
    }

    pub fn deinit(self: *App) void {
        for (self.weight_faces) |opt| {
            if (opt) |fm| {
                self.a.destroy(fm.fnt);
                self.a.free(@constCast(fm.data));
            }
        }
        self.overlays.deinit(self.a);
        self.dirty.deinit(self.a);
        self.store_dirty.deinit(self.a);
        self.bind_scratch.deinit(self.a);
        self.pending_style_dirty.deinit(self.a);
        self.geom_changed.deinit(self.a);
        self.logical_clips.deinit(self.a);
        self.dev_clips.deinit(self.a);
        self.pending_inputs.deinit(self.a);
        self.ts.deinit();
        self.a.destroy(self.fnt);
        if (self.font_mapped) {
            _ = w.UnmapViewOfFile(self.font_data.ptr);
        } else {
            self.a.free(@constCast(self.font_data));
        }
    }

    /// Runs the app until the window closes.
    pub fn run(self: *App) !void {
        layout.initScratch(self.a);
        defer layout.deinitScratch();
        self.in = interact.Interaction.init(self.a);
        defer self.in.deinit();

        self.hud = try hud_mod.Hud.init(self.a, &self.ts);
        defer self.hud.deinit();
        // Dev builds open with the F1 HUD shown; release builds have no HUD.
        self.hud.toggle();

        self.prof = if (self.enable_profiler)
            try profiler.Profiler.init(self.a, &self.ts, self.root)
        else
            try profiler.Profiler.initWithoutPanel(self.a, &self.ts, self.root);
        defer self.prof.deinit();
        defer self.closeInspectorAndJoin();

        if (self.enable_profiler) {
            self.prof.setNotify(wakeMainThunk, self);
            self.prof.setCloseWindow(closeInspectorThunk, self);
            self.prof.setStyleChange(styleChangeThunk, self);
        }

        frame_mutex.lock();
        rt.resolve(&self.ts, self.root, rt.default_color, rt.default_font_size);
        store.attachBindings(self.root, &self.store_queue);
        frame_mutex.unlock();
        defer {
            frame_mutex.lock();
            store.attachBindings(self.root, &store.dirty_queue);
            self.store_queue.reset();
            frame_mutex.unlock();
        }

        if (self.enable_perflog) {
            self.perf.initInPlace();
            defer self.perf.close();
        }

        const run_result = win_mod.run(self.a, .{
            .title = self.title,
            .width = self.width,
            .height = self.height,
            .on_created = self.window_created_fn,
            .created_ctx = self.window_created_ctx,
            .on_key = onKey,
            .key_ctx = self,
            .on_input = onInput,
            .input_ctx = self,
            .ends_process = self.ends_process,
        }, frameThunk, self);
        self.main_renderer.store(0, .release);
        try run_result;
    }

    fn onInput(ev: win_mod.InputEvent, ctx: ?*anyopaque) void {
        const app: *App = @ptrCast(@alignCast(ctx.?));
        app.pending_inputs.append(app.a, ev) catch {};
    }

    fn onKey(k: win_mod.Key, ctx: ?*anyopaque) void {
        const app: *App = @ptrCast(@alignCast(ctx.?));
        const now = w.clockNow();
        switch (k) {
            .f1 => {
                app.hud.toggle();
                app.hud.markActive(now);
            },
            .f2 => {
                if (build_options.devtools and app.enable_profiler) {
                    app.toggleInspectorWindow();
                    app.hud.markActive(now);
                }
            },
            else => {},
        }
    }

    fn toggleInspectorWindow(self: *App) void {
        if (!build_options.devtools) return;
        if (self.inspector_thread) |thread| {
            if (self.inspector_running.load(.acquire)) {
                self.requestInspectorClose();
                return;
            }
            thread.join();
            self.inspector_thread = null;
        }

        if (self.prof.panelRoot() == null) return;
        self.inspector_close_requested.store(false, .release);
        self.inspector_hwnd.store(0, .release);
        self.inspector_running.store(true, .release);
        self.prof.setVisible(true);
        self.inspector_thread = std.Thread.spawn(.{}, runInspectorWindow, .{self}) catch {
            w.OutputDebugStringW(w.utf16z("Failed to start the F2 DevTools thread"));
            self.inspector_running.store(false, .release);
            self.prof.setVisible(false);
            return;
        };
    }

    fn requestInspectorClose(self: *App) void {
        self.inspector_close_requested.store(true, .release);
        self.prof.setVisible(false);
        const raw = self.inspector_hwnd.load(.acquire);
        if (raw != 0) {
            const hwnd: w.HWND = @ptrFromInt(raw);
            _ = w.PostMessageW(hwnd, w.WM_CLOSE, 0, 0);
        }
    }

    fn closeInspectorAndJoin(self: *App) void {
        if (self.inspector_thread) |thread| {
            self.requestInspectorClose();
            thread.join();
            self.inspector_thread = null;
        }
    }

    fn onInspectorCreated(hwnd: w.HWND, ctx: ?*anyopaque) void {
        const self: *App = @ptrCast(@alignCast(ctx.?));
        self.inspector_hwnd.store(@intFromPtr(hwnd), .release);
        if (self.inspector_close_requested.load(.acquire)) {
            _ = w.PostMessageW(hwnd, w.WM_CLOSE, 0, 0);
        }
    }

    fn closeInspectorThunk(ctx: ?*anyopaque) void {
        const self: *App = @ptrCast(@alignCast(ctx.?));
        self.requestInspectorClose();
    }

    fn copySelectedThunk(ctx: ?*anyopaque) void {
        const owner: *App = @ptrCast(@alignCast(ctx.?));
        owner.prof.copySelected();
    }

    fn styleChangeThunk(target: *element.Element, change: element.Change, ctx: ?*anyopaque) void {
        const owner: *App = @ptrCast(@alignCast(ctx.?));
        for (owner.pending_style_dirty.items) |*dirty| {
            if (dirty.el == target) {
                dirty.ch.merge(change);
                wakeMainThunk(owner);
                return;
            }
        }
        owner.pending_style_dirty.append(owner.a, .{ .el = target, .ch = change }) catch {
            w.OutputDebugStringW(w.utf16z("Could not queue an F2 live style change"));
            return;
        };
        wakeMainThunk(owner);
    }
};

fn wakeRendererThunk(ctx: ?*anyopaque) void {
    const rr: *gpu.Renderer = @ptrCast(@alignCast(ctx.?));
    rr.wake();
}

fn wakeMainThunk(ctx: ?*anyopaque) void {
    const app: *App = @ptrCast(@alignCast(ctx.?));
    const raw = app.main_renderer.load(.acquire);
    if (raw != 0) {
        const rr: *gpu.Renderer = @ptrFromInt(raw);
        rr.wake();
    }
}

fn runInspectorWindow(ctx: ?*anyopaque) void {
    const owner: *App = @ptrCast(@alignCast(ctx.?));
    defer {
        owner.inspector_hwnd.store(0, .release);
        owner.prof.setVisible(false);
        owner.inspector_running.store(false, .release);
        wakeMainThunk(owner);
    }

    const root = owner.prof.panelRoot() orelse return;
    var inspector = App.init(owner.a, root, "Componentes", 420, 680) catch {
        w.OutputDebugStringW(w.utf16z("Failed to initialize the F2 DevTools window"));
        return;
    };
    defer inspector.deinit();
    inspector.enable_profiler = false;
    inspector.enable_perflog = false;
    inspector.external_copy_fn = App.copySelectedThunk;
    inspector.external_copy_ctx = owner;
    inspector.window_created_fn = App.onInspectorCreated;
    inspector.window_created_ctx = owner;
    inspector.run() catch {
        w.OutputDebugStringW(w.utf16z("The F2 DevTools window stopped with an error"));
    };
}

fn frameThunk(rr: *gpu.Renderer, ctx: ?*anyopaque) void {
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
    app.dirty.appendSlice(app.a, app.in.dirty.items) catch {};
    for (app.pending_style_dirty.items) |dirty| {
        changed.merge(dirty.ch);
        app.dirty.append(app.a, dirty) catch {};
    }
    app.pending_style_dirty.clearRetainingCapacity();
    rr.setCursor(app.in.cursor);

    if (app.in.input_pointer_ev) |pe| {
        app.in.input_pointer_ev = null;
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
        if (we.el.input_state) |is| {
            if (is.handleWheel(we.delta, &app.ts, we.el)) {
                we.el.invalidatePaint();
                changed.paint = true;
                app.dirty.append(app.a, .{ .el = we.el, .ch = .{ .paint = true } }) catch {};
            }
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

    // A live canvas repaints the whole tree every tick, so skip partial mode
    // entirely and keep the loop awake with `will_redraw`.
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
        // Align logical clips to the exact rounded device clips so paintClipped
        // never culls an element covering a pixel inside dev_clips.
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

fn containsElem(list: []const *element.Element, target: *element.Element) bool {
    for (list) |e| if (e == target) return true;
    return false;
}

fn relayoutDirty(
    a: std.mem.Allocator,
    root: *element.Element,
    dirty: []const interact.DirtyItem,
    vw: f32,
    vh: f32,
    geom_changed: *std.ArrayListUnmanaged(*element.Element),
) void {
    var need_root = false;
    var boundaries = std.ArrayListUnmanaged(*element.Element){};
    defer boundaries.deinit(a);
    var tails = std.ArrayListUnmanaged(*element.Element){};
    defer tails.deinit(a);

    for (dirty) |d| {
        if (!d.ch.layout or !d.el.layout_dirty) continue;
        d.el.layout_dirty = false;
        if (d.el.flexTailTarget(root)) |tail| {
            if (!containsElem(tails.items, tail)) tails.append(a, tail) catch {};
            continue;
        }
        const b = d.el.relayoutRoot();
        if (b == root) {
            need_root = true;
            continue;
        }
        if (!containsElem(boundaries.items, b)) boundaries.append(a, b) catch {};
    }

    for (tails.items) |tail| {
        if (need_root) {
            var cur = tail.parent;
            while (cur) |c| : (cur = c.parent) c.node.markDirty();
            continue;
        }
        if (layout.computeFlexTailItem(tail.parent.?.node, tail.node)) {
            if (!tail.parent.?.layout_dirty) tail.parent.?.node.clearDirty();
            rt.syncLayoutRects(tail, geom_changed, a);
        } else {
            var cur: ?*element.Element = tail;
            while (cur) |c| : (cur = c.parent) c.node.markDirty();
            need_root = true;
        }
    }

    for (boundaries.items) |b| {
        if (need_root) {
            var cur = b.parent;
            while (cur) |c| : (cur = c.parent) c.node.markDirty();
            continue;
        }
        if (layout.computeSubtree(b.node)) {
            rt.syncLayoutRects(b, geom_changed, a);
        } else {
            var cur: ?*element.Element = b;
            while (cur) |c| : (cur = c.parent) c.node.markDirty();
            need_root = true;
        }
    }

    if (need_root) {
        layout.computeIncremental(root.node, vw, vh);
        rt.syncLayoutRects(root, geom_changed, a);
    }
}

fn syncDirtyBounds(root: *element.Element, dirty: []const interact.DirtyItem, geom_changed: []const *element.Element) void {
    var need_full = geom_changed.len > 0;
    if (!need_full) {
        for (dirty) |d| {
            if (d.el.scale != d.el.last_painted_scale or d.el.outline_width != d.el.last_painted_outline_w or d.ch.layout or d.ch.moved) {
                need_full = true;
                break;
            }
        }
    }
    if (need_full) {
        _ = rt.syncVisualBounds(root, interact.identity);
    } else {
        for (dirty) |d| {
            d.el.prev_vis_bounds = d.el.vis_bounds;
        }
    }
}

fn tightElementDamage(e: *const element.Element) layout.Rect {
    if (e.kind == .text and e.scale == 1 and element.rectEql(e.vis_bounds, e.prev_vis_bounds)) {
        const b = e.node.getRect();
        const max_w = @max(e.prev_nat_w, e.nat_w);
        if (max_w > 0 and max_w + 4 <= b.w) {
            return .{ .x = b.x - 1, .y = b.y, .w = max_w + 6, .h = b.h };
        }
    }
    return rt.unionRect(e.prev_vis_bounds, e.vis_bounds);
}

fn collectPartialClips(
    dst: *std.ArrayListUnmanaged(layout.Rect),
    a: std.mem.Allocator,
    dirty: []const interact.DirtyItem,
    geom_changed: []const *element.Element,
    prof: *profiler.Profiler,
    hud: *hud_mod.Hud,
    rr: *const gpu.Renderer,
    now_ns: i64,
) void {
    const outline_pad: f32 = if (prof.visible) 4 else 0;
    for (dirty) |d| {
        if (d.ch.moved) {
            if (d.el.prev_vis_bounds.w > 0 and d.el.prev_vis_bounds.h > 0) {
                dst.append(a, rt.expandRect(d.el.prev_vis_bounds, outline_pad)) catch {};
            }
            if (d.el.vis_bounds.w > 0 and d.el.vis_bounds.h > 0) {
                dst.append(a, rt.expandRect(d.el.vis_bounds, outline_pad)) catch {};
            }
            continue;
        }
        var box = tightElementDamage(d.el);
        if (outline_pad > 0) {
            const fb = rt.elemFlashBox(d.el);
            box = rt.unionRect(box, rt.expandRect(fb.rect, outline_pad));
        }
        if (box.w > 0 and box.h > 0) dst.append(a, box) catch {};
    }
    for (geom_changed) |e| {
        var box = rt.unionRect(e.prev_vis_bounds, e.vis_bounds);
        if (outline_pad > 0) box = rt.expandRect(box, outline_pad);
        if (box.w > 0 and box.h > 0) dst.append(a, box) catch {};
    }
    prof.collectDirtyClips(dst, a, dirty.len > 0 or geom_changed.len > 0, now_ns);
    hud.collectDirtyClips(dst, a, rr, now_ns);
}

pub fn toDevClips(dst: *std.ArrayListUnmanaged(gpu.ClipRect), a: std.mem.Allocator, logical: []const layout.Rect, s: f32, max_w: i32, max_h: i32) void {
    dst.clearRetainingCapacity();
    for (logical) |rc| {
        if (rc.w <= 0 or rc.h <= 0) continue;
        const x0 = @max(@as(i32, @intFromFloat(@floor(rc.x * s))), 0);
        const y0 = @max(@as(i32, @intFromFloat(@floor(rc.y * s))), 0);
        const x1 = @min(@as(i32, @intFromFloat(@ceil((rc.x + rc.w) * s))), max_w);
        const y1 = @min(@as(i32, @intFromFloat(@ceil((rc.y + rc.h) * s))), max_h);
        if (x1 > x0 and y1 > y0) dst.append(a, .{ .x0 = x0, .y0 = y0, .x1 = x1, .y1 = y1 }) catch {};
    }
}

pub fn fromDevClips(dst: *std.ArrayListUnmanaged(layout.Rect), a: std.mem.Allocator, dev: []const gpu.ClipRect, s: f32) void {
    dst.clearRetainingCapacity();
    const inv_s: f32 = 1.0 / s;
    for (dev) |c| {
        if (c.x1 <= c.x0 or c.y1 <= c.y0) continue;
        dst.append(a, .{
            .x = @as(f32, @floatFromInt(c.x0)) * inv_s,
            .y = @as(f32, @floatFromInt(c.y0)) * inv_s,
            .w = @as(f32, @floatFromInt(c.x1 - c.x0)) * inv_s,
            .h = @as(f32, @floatFromInt(c.y1 - c.y0)) * inv_s,
        }) catch {};
    }
}

fn mapFileReadOnlyW(path_w: [*:0]const u16) ?[]const u8 {
    const h_raw = w.CreateFileW(path_w, w.GENERIC_READ, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, w.FILE_ATTRIBUTE_NORMAL, null);
    if (h_raw == w.INVALID_HANDLE_VALUE) return null;
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(h_raw)));
    defer _ = w.CloseHandle(h);

    var sz: w.LARGE_INTEGER = undefined;
    if (w.GetFileSizeEx(h, &sz) == 0 or sz.QuadPart <= 0 or sz.QuadPart > (64 << 20)) return null;
    const mapping = w.CreateFileMappingW(h, null, w.PAGE_READONLY, 0, 0, null) orelse return null;
    defer _ = w.CloseHandle(mapping);
    const view = w.MapViewOfFile(mapping, w.FILE_MAP_READ, 0, 0, 0) orelse return null;
    const ptr: [*]const u8 = @ptrCast(view);
    return ptr[0..@intCast(sz.QuadPart)];
}

fn readFileAllocW(a: std.mem.Allocator, path_w: [*:0]const u16) ?[]u8 {
    const h_raw = w.CreateFileW(path_w, w.GENERIC_READ, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, w.FILE_ATTRIBUTE_NORMAL, null);
    if (h_raw == w.INVALID_HANDLE_VALUE) return null;
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(h_raw)));
    defer _ = w.CloseHandle(h);

    var sz: w.LARGE_INTEGER = undefined;
    if (w.GetFileSizeEx(h, &sz) == 0 or sz.QuadPart <= 0 or sz.QuadPart > (64 << 20)) return null;
    const total: usize = @intCast(sz.QuadPart);
    const buf = a.alloc(u8, total) catch return null;
    var off: usize = 0;
    while (off < total) {
        const chunk: u32 = @intCast(@min(total - off, 1 << 24));
        var got: u32 = 0;
        if (w.ReadFile(h, buf.ptr + off, chunk, &got, null) == 0 or got == 0) {
            a.free(buf);
            return null;
        }
        off += got;
    }
    return buf;
}

fn loadCustomFont(a: std.mem.Allocator, raw: []const u8) !FontMapping {
    const owned: []u8 = if (font_mod.isWoffContainer(raw))
        try font_mod.unpackWoff(a, raw)
    else
        try a.dupe(u8, raw);
    errdefer a.free(owned);
    const f = try a.create(font_mod.Font);
    errdefer a.destroy(f);
    f.* = try font_mod.Font.parse(owned);
    return .{ .fnt = f, .data = owned, .mapped = false };
}

fn loadSystemFont(a: std.mem.Allocator) !FontMapping {
    var path_buf: [512]u16 = undefined;
    var base_len: usize = w.GetEnvironmentVariableW(w.utf16z("WINDIR"), &path_buf, 384);
    if (base_len == 0 or base_len >= 384) {
        const def = std.unicode.utf8ToUtf16LeStringLiteral("C:\\Windows");
        @memcpy(path_buf[0..def.len], def);
        base_len = def.len;
    }
    const suffixes = [_][]const u16{
        std.unicode.utf8ToUtf16LeStringLiteral("\\Fonts\\segoeui.ttf"),
        std.unicode.utf8ToUtf16LeStringLiteral("\\Fonts\\arial.ttf"),
    };
    for (suffixes) |suf| {
        if (base_len + suf.len + 1 > path_buf.len) continue;
        @memcpy(path_buf[base_len .. base_len + suf.len], suf);
        path_buf[base_len + suf.len] = 0;
        const path_w: [*:0]const u16 = @ptrCast(&path_buf[0]);
        if (mapFileReadOnlyW(path_w)) |mapped| {
            const f = a.create(font_mod.Font) catch {
                _ = w.UnmapViewOfFile(mapped.ptr);
                return error.OutOfMemory;
            };
            f.* = font_mod.Font.parse(mapped) catch {
                a.destroy(f);
                _ = w.UnmapViewOfFile(mapped.ptr);
                continue;
            };
            return .{ .fnt = f, .data = mapped, .mapped = true };
        }
        if (readFileAllocW(a, path_w)) |data| {
            const f = a.create(font_mod.Font) catch {
                a.free(data);
                return error.OutOfMemory;
            };
            f.* = font_mod.Font.parse(data) catch {
                a.destroy(f);
                a.free(data);
                continue;
            };
            return .{ .fnt = f, .data = data, .mapped = false };
        }
    }
    return error.NoFont;
}
