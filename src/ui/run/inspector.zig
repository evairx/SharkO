const std = @import("std");
const build_options = @import("build_options");
const gpu = @import("../../renderer.zig");
const w = @import("../../win32.zig");
const run = @import("../run.zig");
const App = run.App;

pub fn wakeMainThunk(ctx: ?*anyopaque) void {
    const app: *App = @ptrCast(@alignCast(ctx.?));
    app.main_renderer_mu.lock();
    defer app.main_renderer_mu.unlock();
    const raw = app.main_renderer.load(.acquire);
    if (raw != 0) {
        const rr: *gpu.Renderer = @ptrFromInt(raw);
        rr.wake();
    }
}

pub fn runInspectorWindow(ctx: ?*anyopaque) void {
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

pub fn toggleInspectorWindow(self: *App) void {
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

pub fn requestInspectorClose(self: *App) void {
    self.inspector_close_requested.store(true, .release);
    self.prof.setVisible(false);
    const raw = self.inspector_hwnd.load(.acquire);
    if (raw != 0) {
        const hwnd: w.HWND = @ptrFromInt(raw);
        _ = w.PostMessageW(hwnd, w.WM_CLOSE, 0, 0);
    }
}

pub fn closeInspectorAndJoin(self: *App) void {
    if (self.inspector_thread) |thread| {
        self.requestInspectorClose();
        thread.join();
        self.inspector_thread = null;
    }
}

pub fn onInspectorCreated(hwnd: w.HWND, ctx: ?*anyopaque) void {
    const self: *App = @ptrCast(@alignCast(ctx.?));
    self.inspector_hwnd.store(@intFromPtr(hwnd), .release);
    if (self.inspector_close_requested.load(.acquire)) {
        _ = w.PostMessageW(hwnd, w.WM_CLOSE, 0, 0);
    }
}

pub fn closeInspectorThunk(ctx: ?*anyopaque) void {
    const self: *App = @ptrCast(@alignCast(ctx.?));
    self.requestInspectorClose();
}
