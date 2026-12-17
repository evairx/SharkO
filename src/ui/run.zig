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
const store = @import("store.zig");
const rt = @import("render_tree.zig");
const hud_mod = @import("hud.zig");
const profiler = @import("profiler.zig");
const perflog = @import("perflog.zig");
const devtrace = @import("../devtrace.zig");
const fonts = @import("run/fonts.zig");
const damage = @import("run/damage.zig");
const frame = @import("run/frame.zig");
const inspector_impl = @import("run/inspector.zig");

pub var frame_mutex: std.Thread.Mutex = .{};

const CopyCallback = *const fn (?*anyopaque) void;

const FontMapping = fonts.FontMapping;
const loadCustomFont = fonts.loadCustomFont;
const loadSystemFont = fonts.loadSystemFont;

pub const App = struct {
    a: std.mem.Allocator,
    root: *element.Element,
    ts: text.Typesetter,
    in: interact.Interaction = undefined,
    fnt: *font_mod.Font,
    font_data: []const u8,
    font_mapped: bool,
    weight_faces: [2]?FontMapping = .{ null, null },
    title: []const u8,
    width: i32,
    height: i32,
    enable_profiler: bool = build_options.devtools,
    enable_perflog: bool = true,
    ends_process: bool = false,
    maximized: bool = false,
    external_copy_fn: ?CopyCallback = null,
    external_copy_ctx: ?*anyopaque = null,
    window_created_fn: ?*const fn (w.HWND, ?*anyopaque) void = null,
    window_created_ctx: ?*anyopaque = null,
    main_renderer: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    main_renderer_mu: std.Thread.Mutex = .{},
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

    pub fn run(self: *App) !void {
        layout.initScratch(self.a);
        defer layout.deinitScratch();
        self.in = interact.Interaction.init(self.a);
        defer self.in.deinit();

        self.hud = try hud_mod.Hud.init(self.a, &self.ts);
        defer self.hud.deinit();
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
            .maximized = self.maximized,
            .on_render_exit = renderExitThunk,
            .render_exit_ctx = self,
        }, frameThunk, self);
        self.main_renderer.store(0, .release);
        try run_result;
    }

    fn renderExitThunk(ctx: ?*anyopaque) void {
        const app: *App = @ptrCast(@alignCast(ctx.?));
        app.store_queue.setWake(null, null);
        app.main_renderer_mu.lock();
        app.main_renderer.store(0, .release);
        app.main_renderer_mu.unlock();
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

    pub const toggleInspectorWindow = inspector_impl.toggleInspectorWindow;
    pub const requestInspectorClose = inspector_impl.requestInspectorClose;
    pub const closeInspectorAndJoin = inspector_impl.closeInspectorAndJoin;
    pub const onInspectorCreated = inspector_impl.onInspectorCreated;
    pub const closeInspectorThunk = inspector_impl.closeInspectorThunk;

    pub fn copySelectedThunk(ctx: ?*anyopaque) void {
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

const wakeMainThunk = inspector_impl.wakeMainThunk;

const frameThunk = frame.frameThunk;
pub const frameImpl = frame.frameImpl;

pub const toDevClips = damage.toDevClips;
pub const fromDevClips = damage.fromDevClips;
