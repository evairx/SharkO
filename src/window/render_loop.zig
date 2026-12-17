const std = @import("std");
const w = @import("../win32.zig");
const r = @import("../renderer.zig");
const devtrace = @import("../devtrace.zig");
const cpubackend = @import("../cpubackend.zig");
const d3d11 = @import("../d3d11_backend.zig");
const wndproc = @import("wndproc.zig");
const pacing = @import("pacing.zig");
const window = @import("../window.zig");
const WM_CURSOR = wndproc.WM_CURSOR;
const WM_RENDER_DONE = wndproc.WM_RENDER_DONE;
const WM_SHOW_WINDOW = wndproc.WM_SHOW_WINDOW;
const takeExpose = wndproc.takeExpose;
const framePeriod = pacing.framePeriod;
const RefreshRate = pacing.RefreshRate;
const FramePacer = pacing.FramePacer;
const Key = window.Key;
const InputEvent = window.InputEvent;
const Window = window.Window;
const windowDPI = window.windowDPI;
const run = window.run;
const clientSize = window.clientSize;

const GpuInitState = struct {
    a: std.mem.Allocator,
    win: *Window,
    backend: ?d3d11.Backend = null,
    failure: []const u8 = "",
    ready: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    attach: std.Thread.ResetEvent = .{},
    cancel: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    fn run(self: *GpuInitState) void {
        defer {
            self.ready.store(true, .release);
            self.win.signal();
        }
        var backend = if (window.takePrewarmedGpu()) |pre| switch (pre) {
            .ready => |b| b,
            .failed => |name| {
                self.failure = name;
                return;
            },
        } else d3d11.Backend.initDevice(self.a) catch |err| {
            self.failure = @errorName(err);
            return;
        };
        self.attach.wait();
        if (self.cancel.load(.acquire)) {
            backend.deinit();
            self.failure = "Cancelled";
            return;
        }
        var client: w.RECT = undefined;
        const failure: ?[]const u8 = if (w.GetClientRect(self.win.hwnd, &client) == 0)
            "GetClientRectFailed"
        else if (client.right - client.left <= 0 or client.bottom - client.top <= 0)
            "InvalidInitialClientSize"
        else if (backend.attach(self.win.hwnd, client.right - client.left, client.bottom - client.top)) |_|
            null
        else |err|
            @errorName(err);
        if (failure) |f| {
            backend.deinit();
            self.failure = f;
            return;
        }
        self.backend = backend;
    }
};

fn onCursorThunk(cur: r.Cursor, ctx: ?*anyopaque) void {
    const win: *Window = @ptrCast(@alignCast(ctx.?));
    win.cursor_kind.store(@intFromEnum(cur), .monotonic);
    if (win.has_hwnd.load(.acquire)) {
        _ = w.PostMessageW(win.hwnd, WM_CURSOR, 0, 0);
    }
}

fn onWakeThunk(ctx: ?*anyopaque) void {
    const win: *Window = @ptrCast(@alignCast(ctx.?));
    win.signal();
}

fn canPartialThunk(ctx: ?*anyopaque) bool {
    const win: *const Window = @ptrCast(@alignCast(ctx.?));
    if (win.gpu_active) return false;
    if (win.backend) |*be| return be.canPartial();
    return false;
}

pub fn renderLoop(win: *Window) void {
    var gpu_init = GpuInitState{ .a = win.a, .win = win };
    var gpu_init_thread: ?std.Thread = null;
    var gpu_attach_sent = false;
    var cpu_backend_active = false;
    defer {
        if (gpu_init_thread) |thread| {
            gpu_init.cancel.store(true, .release);
            gpu_init.attach.set();
            thread.join();
        }
        if (gpu_init.backend) |*be| be.deinit();
        gpu_init.backend = null;
        if (win.gpu_backend) |*be| be.deinit();
        win.gpu_backend = null;
        if (cpu_backend_active) {
            if (win.backend) |*b| b.deinit();
        }
        win.backend = null;
        win.render_done.store(true, .release);
        if (win.has_hwnd.load(.acquire)) _ = w.PostMessageW(win.hwnd, WM_RENDER_DONE, 0, 0);
    }

    var renderer = r.Renderer.init(win.a);
    defer renderer.deinit();
    win.renderer = &renderer;
    defer {
        if (win.on_render_exit) |f| f(win.render_exit_ctx);
        win.renderer = null;
    }

    win.backend = cpubackend.Backend.init(win.a, win.hwnd) catch |e| {
        win.err = e;
        return;
    };
    cpu_backend_active = true;
    const be = &win.backend.?;
    devtrace.mark("empiezo a preparar DX11 en otro hilo.", .{});
    gpu_init_thread = std.Thread.spawn(.{}, GpuInitState.run, .{&gpu_init}) catch |err| blk: {
        gpu_init.failure = @errorName(err);
        gpu_init.ready.store(true, .release);
        break :blk null;
    };
    const info = be.info();
    renderer.be_info = .{ .api = info.api, .device = info.device };
    renderer.vsync_on = be.vsync();
    renderer.on_cursor = onCursorThunk;
    renderer.cursor_ctx = win;
    renderer.on_wake = onWakeThunk;
    renderer.wake_ctx = win;
    renderer.can_partial_fn = canPartialThunk;
    renderer.can_partial_ctx = win;

    var pacer = FramePacer.init();
    defer pacer.deinit();
    var refresh = RefreshRate{};

    var tmp_keys = std.ArrayListUnmanaged(Key){};
    defer tmp_keys.deinit(win.a);
    var tmp_inputs = std.ArrayListUnmanaged(InputEvent){};
    defer tmp_inputs.deinit(win.a);

    var cpu_frame_shown = false;
    var visible_cpu_frame = false;
    var gpu_init_handled = false;
    while (!win.quit.load(.monotonic)) {
        const size_now = clientSize(win);
        const size_pending = win.size_move.load(.monotonic) and size_now.w > 0 and size_now.h > 0 and !win.presentedMatches(size_now.w, size_now.h);
        if (!size_pending) {
            const hz = refresh.get(win.hwnd);
            const moving = win.size_move.load(.monotonic);
            const foreground = pacing.isForeground();
            if (win.gpu_active) win.gpu_backend.?.present_interval = pacing.vsyncInterval(hz);
            if (win.gpu_active and foreground and !moving and win.gpu_backend.?.hasFrameWait()) {
                win.gpu_backend.?.waitForFrame(pacing.frame_wait_timeout_ms);
            } else pacer.wait(framePeriod(hz, moving, foreground));
        }

        if (win.quit.load(.monotonic)) break;

        tmp_keys.clearRetainingCapacity();
        tmp_inputs.clearRetainingCapacity();
        win.mutex.lock();
        std.mem.swap(std.ArrayListUnmanaged(Key), &win.keys, &tmp_keys);
        std.mem.swap(std.ArrayListUnmanaged(InputEvent), &win.inputs, &tmp_inputs);
        win.mutex.unlock();
        for (tmp_keys.items) |k| {
            if (win.on_key) |f| f(k, win.key_ctx);
        }
        for (tmp_inputs.items) |ev| {
            if (win.on_input) |f| f(ev, win.input_ctx);
        }

        if (cpu_frame_shown and !gpu_init_handled and gpu_init.ready.load(.acquire)) {
            if (gpu_init_thread) |thread| {
                thread.join();
                gpu_init_thread = null;
            }
            gpu_init_handled = true;
            renderer.backend_settled = true;
            if (gpu_init.backend) |backend| {
                win.gpu_backend = backend;
                gpu_init.backend = null;
                win.gpu_active = true;
                renderer.gpu_since_ns = w.clockNow();
                devtrace.mark("la app pasa a dibujar con DX11.", .{});
                win.gpu_backend.?.setVSync(be.vsync());
                const gpu_info = win.gpu_backend.?.info();
                renderer.be_info = .{ .api = gpu_info.api, .device = gpu_info.device, .driver = gpu_info.driver };
                renderer.vsync_on = win.gpu_backend.?.isVSync();
                renderer.resetAtlas();
                be.deinit();
                cpu_backend_active = false;
            } else {
                const cpu_info = be.info();
                renderer.be_info = .{ .api = cpu_info.api, .device = cpu_info.device, .driver = gpu_init.failure };
                devtrace.mark("DX11 no arrancó ({s}): sigo con la CPU.", .{gpu_init.failure});
            }
        }

        const inv = win.invalid.swap(false, .monotonic);
        if (inv) be.invalidate();
        var exposed_visible = false;
        if (takeExpose(win)) |rc| {
            be.addExpose(rc.left, rc.top, rc.right, rc.bottom);
            exposed_visible = win.visible.load(.acquire);
        }

        const drawn = if (win.gpu_active) blk: {
            break :blk frame(win, &renderer, be, &win.gpu_backend.?, inv) catch |gpu_err| {
                win.gpu_backend.?.deinit();
                win.gpu_backend = null;
                win.gpu_active = false;
                if (!cpu_backend_active) {
                    be.* = cpubackend.Backend.init(win.a, win.hwnd) catch |cpu_init_err| {
                        win.err = cpu_init_err;
                        return;
                    };
                    cpu_backend_active = true;
                }
                be.setVSync(renderer.vsync_on);
                be.invalidate();
                renderer.resetAtlas();
                const cpu_info = be.info();
                renderer.be_info = .{ .api = cpu_info.api, .device = cpu_info.device, .driver = @errorName(gpu_err) };
                break :blk frame(win, &renderer, be, null, inv) catch |cpu_err| {
                    win.err = cpu_err;
                    return;
                };
            };
        } else frame(win, &renderer, be, null, inv) catch |e| {
            win.err = e;
            return;
        };
        if (drawn) {
            if (renderer.first_present_ns == 0) {
                renderer.first_present_ns = w.clockNow();
                devtrace.mark("primer cuadro de la app en pantalla ({s}).", .{if (win.gpu_active) "GPU" else "CPU"});
            }
            if (!win.shown.swap(true, .acq_rel) and w.PostMessageW(win.hwnd, WM_SHOW_WINDOW, 0, 0) == 0) {
                if (w.IsWindow(win.hwnd) == 0) break;
                win.shown.store(false, .release);
            }
            if (!win.gpu_active) {
                cpu_frame_shown = true;
                if (exposed_visible) visible_cpu_frame = true;
                if (visible_cpu_frame and !gpu_attach_sent) {
                    gpu_attach_sent = true;
                    devtrace.mark("primer cuadro visible: DX11 ya puede crear la swapchain.", .{});
                    gpu_init.attach.set();
                }
            }
        } else if (inv) {
            win.invalid.store(true, .monotonic);
        }
        const size_after = clientSize(win);
        const still_pending = win.size_move.load(.monotonic) and size_after.w > 0 and size_after.h > 0 and !win.presentedMatches(size_after.w, size_after.h);
        if (still_pending) continue;
        if (drawn and renderer.want_redraw and !win.quit.load(.monotonic)) continue;
        win.waitWake();
    }
}

pub fn frame(win: *Window, renderer: *r.Renderer, cpu: *cpubackend.Backend, gpu: ?*d3d11.Backend, inv: bool) !bool {
    _ = inv;
    var rc: w.RECT = undefined;
    _ = w.GetClientRect(win.hwnd, &rc);
    const cw = rc.right - rc.left;
    const ch = rc.bottom - rc.top;
    if (cw <= 0 or ch <= 0) return false;

    const start = w.clockNow();
    renderer.frame_start = start;
    const ok = if (gpu) |be| try be.prepare(cw, ch) else try cpu.prepare(cw, ch);
    const swapchain_ns = w.clockNow() - start;
    if (!ok) return false;
    renderer.begin(cw, ch, @as(f32, @floatFromInt(windowDPI(win.hwnd))) / 96);

    win.mutex.lock();
    const m = win.mouse;
    win.mouse.wheel = 0;
    win.mutex.unlock();
    renderer.mouse = .{ .x = m.x, .y = m.y, .inside = m.inside, .down = m.down, .shift = m.shift, .wheel = m.wheel };
    renderer.win = .{
        .size_move = win.size_move.load(.monotonic),
        .win_x = win.win_x.load(.monotonic),
        .win_y = win.win_y.load(.monotonic),
        .moves = win.moves.swap(0, .monotonic),
        .resizes = win.resizes.swap(0, .monotonic),
    };

    renderer.clearColor(win.window_color);
    renderer.gpu_active = win.gpu_active;
    win.paint(renderer, win.ctx);

    if (renderer.win.size_move) {
        const now_size = clientSize(win);
        if (now_size.w != cw or now_size.h != ch) return false;
    }

    const counts = renderer.getCounts();
    const submit_start = w.clockNow();
    renderer.wait_ns = 0;
    if (win.release_launcher) |release| {
        win.release_launcher = null;
        release();
    }
    if (gpu) |be| {
        try be.present(renderer);
    } else {
        try cpu.present(renderer);
    }
    win.notePresented(cw, ch);
    const submit_ns = w.clockNow() - submit_start;
    renderer.stats = .{
        .start_ns = start,
        .quads = counts.quads,
        .uploads = counts.uploads,
        .damaged_px = renderer.damaged_px,
        .swapchain_ns = swapchain_ns,
        .submit_ns = submit_ns,
        .wait_ns = renderer.wait_ns,
        .surfaces = if (gpu) |be| be.surfaces() else cpu.surfaces(),
        .size_move = renderer.win.size_move,
    };
    return true;
}
