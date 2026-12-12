//! F1 HUD overlay: live FPS, CPU load of the whole machine and of one core,
//! RAM as Task Manager shows it, graphics API, first frame and CPU -> DX11
//! switch times, graphics card and VSync status. Dev builds open with it shown.
//! Keeps its last snapshot cached when the app is idle.
//! Compiled out cleanly when build_options.devtools is false.
const std = @import("std");
const build_options = @import("build_options");
const layout = @import("../layout.zig");
const gpu = @import("../renderer.zig");
const w = @import("../win32.zig");
const element = @import("element.zig");
const text = @import("text.zig");
const color = @import("color.zig");
const rt = @import("render_tree.zig");

const hud_refresh_every_ns: i64 = 250 * std.time.ns_per_ms;
const hud_idle_after_ns: i64 = 1200 * std.time.ns_per_ms;

const col_cpu_good: u32 = 0xA6E3A1;
const col_cpu_warn: u32 = 0xFB923C;
const col_cpu_bad: u32 = 0xF87171;
const col_cpu_idle: u32 = 0x9DA5B4;

pub const Hud = if (!build_options.devtools) struct {
    visible: bool = false,
    pub fn init(_: std.mem.Allocator, _: *text.Typesetter) !Hud {
        return .{};
    }
    pub fn deinit(_: *Hud) void {}
    pub fn toggle(_: *Hud) void {}
    pub fn markActive(_: *Hud, _: i64) void {}
    pub fn countFrame(_: *Hud) void {}
    pub fn needsRedraw(_: *const Hud, _: i64) bool {
        return false;
    }
    pub fn box(_: *const Hud) layout.Rect {
        return .{};
    }
    pub fn collectDirtyClips(_: *Hud, _: *std.ArrayListUnmanaged(layout.Rect), _: std.mem.Allocator, _: *const gpu.Renderer, _: i64) void {}
    pub fn frame(_: *Hud, _: *gpu.Renderer, _: *text.Typesetter, _: f32, _: f32, _: f32, _: i64, _: bool) bool {
        return false;
    }
} else struct {
    a: std.mem.Allocator,
    root: *element.Element,
    fps_el: *element.Element,
    cpu_el: *element.Element,
    ram_el: *element.Element,
    api_el: *element.Element,
    start_el: *element.Element,
    gpu_el: *element.Element,
    vsync_el: *element.Element,

    /// Logical processors, to turn one-core load into a share of the whole machine.
    cpus: f64,
    /// Process creation on the `clockNow` clock: start times count from it.
    process_start_ns: i64,
    shown_first_ns: i64 = -1,
    shown_gpu_ns: i64 = -1,
    shown_settled: bool = false,

    vsync_on: bool = true,
    frames: i32 = 0,
    since_ns: i64 = 0,
    last_cpu_ns: i64 = 0,
    last_active_ns: i64 = 0,
    started: bool = false,
    visible: bool = false,
    paused: bool = false,
    resumed: bool = false,
    gen: i32 = -1,

    dirty: bool = false,
    lw: f32 = 0,
    lh: f32 = 0,
    prev_visible: bool = false,
    prev_box: layout.Rect = .{},

    fn makeLine(a: std.mem.Allocator, txt: []const u8, hex: u32) !*element.Element {
        const t = try element.Element.create(a, .text);
        t.text = txt;
        _ = t.colorHex(hex);
        const box_el = try element.Element.create(a, .div);
        _ = box_el.p2(1, 0).children(&.{t});
        return box_el;
    }

    pub fn init(a: std.mem.Allocator, ts: *text.Typesetter) !Hud {
        const labels = try element.Element.create(a, .div);
        _ = labels.children(&.{
            try makeLine(a, "FPS", col_cpu_good),
            try makeLine(a, "CPU", col_cpu_good),
            try makeLine(a, "RAM", col_cpu_good),
            try makeLine(a, "API", col_cpu_good),
            try makeLine(a, "START", col_cpu_good),
            try makeLine(a, "GPU", col_cpu_good),
            try makeLine(a, "VSYNC", col_cpu_good),
        });

        const v_fps = try makeLine(a, "", 0xFFFFFF);
        const v_cpu = try makeLine(a, "", col_cpu_good);
        const v_ram = try makeLine(a, "", 0xFFFFFF);
        const v_api = try makeLine(a, "", 0xFFFFFF);
        const v_start = try makeLine(a, "", 0xFFFFFF);
        const v_gpu = try makeLine(a, "", 0xFFFFFF);
        const v_vsync = try makeLine(a, "", 0xFFFFFF);

        const values = try element.Element.create(a, .div);
        _ = values.children(&.{ v_fps, v_cpu, v_ram, v_api, v_start, v_gpu, v_vsync });

        const panel = try element.Element.create(a, .div);
        _ = panel.flex().gap(6).p2(5, 10).bg(0xB4000000).children(&.{ labels, values });

        const root = try element.Element.create(a, .div);
        _ = root.flex().itemsStart().p(8).fontSize(13).children(&.{panel});

        rt.resolve(ts, root, rt.default_color, rt.default_font_size);

        return .{
            .a = a,
            .root = root,
            .fps_el = v_fps.kids.items[0],
            .cpu_el = v_cpu.kids.items[0],
            .ram_el = v_ram.kids.items[0],
            .api_el = v_api.kids.items[0],
            .start_el = v_start.kids.items[0],
            .gpu_el = v_gpu.kids.items[0],
            .vsync_el = v_vsync.kids.items[0],
            .cpus = @floatFromInt(@max(std.Thread.getCpuCount() catch 1, 1)),
            .process_start_ns = w.processStartClockNs(),
        };
    }

    pub fn deinit(self: *Hud) void {
        self.root.deinit();
        self.a.destroy(self.root);
    }

    pub fn toggle(self: *Hud) void {
        self.visible = !self.visible;
        self.started = false;
        self.paused = false;
        self.resumed = false;
        self.frames = 0;
        self.last_cpu_ns = 0;
        self.last_active_ns = 0;
    }

    pub fn markActive(self: *Hud, now_ns: i64) void {
        self.last_active_ns = now_ns;
        if (self.paused) {
            self.paused = false;
            self.resumed = true;
            self.frames = 0;
            self.since_ns = now_ns;
            self.last_cpu_ns = w.processCpuTimeNs();
        }
    }

    pub fn countFrame(self: *Hud) void {
        if (self.visible and self.started and !self.paused) {
            self.frames += 1;
        }
    }

    pub fn needsRedraw(self: *const Hud, now_ns: i64) bool {
        if (!self.visible or self.paused) return false;
        return !self.started or self.last_active_ns == 0 or (now_ns - self.last_active_ns) < hud_idle_after_ns;
    }

    pub fn box(self: *const Hud) layout.Rect {
        return self.root.kids.items[0].node.getRect();
    }

    pub fn collectDirtyClips(self: *Hud, dst: *std.ArrayListUnmanaged(layout.Rect), a: std.mem.Allocator, rr: *const gpu.Renderer, now_ns: i64) void {
        if (!self.visible) {
            if (self.prev_visible) {
                if (self.prev_box.w > 0 and self.prev_box.h > 0) {
                    dst.append(a, rt.expandRect(self.prev_box, 2)) catch {};
                }
                self.prev_visible = false;
            }
            return;
        }
        const toggled_on = !self.prev_visible;
        if (toggled_on) self.prev_visible = true;
        const entering_pause = !self.paused and self.last_active_ns != 0 and (now_ns - self.last_active_ns) >= hud_idle_after_ns;
        const needs_update = toggled_on or !self.started or self.resumed or self.dirty or entering_pause or
            rr.atlasGeneration() != self.gen or rr.isVSync() != self.vsync_on or
            (!self.paused and (now_ns - self.since_ns) >= hud_refresh_every_ns);
        if (needs_update) {
            const b = self.box();
            if (b.w > 0 and b.h > 0) {
                dst.append(a, rt.expandRect(b, 2)) catch {};
            } else {
                dst.append(a, .{ .x = 0, .y = 0, .w = 1, .h = 1 }) catch {};
            }
            if (self.prev_box.w > 0 and self.prev_box.h > 0) {
                dst.append(a, rt.expandRect(self.prev_box, 2)) catch {};
            }
        }
    }

    pub fn frame(self: *Hud, rr: *gpu.Renderer, ts: *text.Typesetter, vw: f32, vh: f32, s: f32, now_ns: i64, count_frame: bool) bool {
        if (!self.visible) return false;
        self.prev_visible = true;

        const g = rr.atlasGeneration();
        if (!self.started or g != self.gen) {
            self.gen = g;
            const inf = rr.getInfo();
            self.setStatic(ts, self.api_el, inf.api);
            // The device name lives in the backend, which can go away: keep a copy.
            self.setOwned(ts, self.gpu_el, inf.device);
        }
        if (rr.first_present_ns != self.shown_first_ns or rr.gpu_since_ns != self.shown_gpu_ns or rr.backend_settled != self.shown_settled) {
            self.showStart(ts, rr);
        }

        var just_started = false;
        if (!self.started) {
            self.setStatic(ts, self.fps_el, "measuring…");
            self.setColor(self.cpu_el, col_cpu_idle);
            self.setStatic(ts, self.cpu_el, "measuring…");
            self.showRam(ts);
            self.frames = 0;
            self.since_ns = now_ns;
            self.started = true;
            self.last_cpu_ns = w.processCpuTimeNs();
            self.resumed = false;
            just_started = true;
            if (self.last_active_ns == 0) self.last_active_ns = now_ns;
        }

        const vs = rr.isVSync();
        if (self.vsync_el.text.len == 0 or vs != self.vsync_on) {
            self.vsync_on = vs;
            self.setStatic(ts, self.vsync_el, if (vs) "on · max 120 FPS" else "off");
        }

        if (self.last_active_ns != 0 and (now_ns - self.last_active_ns) >= hud_idle_after_ns) {
            if (!self.paused) {
                self.paused = true;
                self.resumed = false;
                self.frames = 0;
            }
        } else {
            self.paused = false;
            if (self.resumed) {
                self.resumed = false;
                self.setStatic(ts, self.fps_el, "measuring…");
                self.setColor(self.cpu_el, col_cpu_idle);
                self.setStatic(ts, self.cpu_el, "measuring…");
                self.last_cpu_ns = w.processCpuTimeNs();
            } else if (count_frame and !just_started) {
                self.frames += 1;
            }

            const elapsed = now_ns - self.since_ns;
            if (elapsed >= hud_refresh_every_ns and self.frames > 0) {
                const elapsed_s = @as(f64, @floatFromInt(elapsed)) / 1_000_000_000.0;
                const fps = @as(f64, @floatFromInt(self.frames)) / elapsed_s;
                const ms = 1000.0 / fps;
                var buf: [64]u8 = undefined;
                const fps_str = std.fmt.bufPrint(&buf, "{d:.0}  ·  {d:.2} ms", .{ fps, ms }) catch "0";
                self.setOwned(ts, self.fps_el, fps_str);

                const cur_cpu = w.processCpuTimeNs();
                const d_cpu = @max(cur_cpu - self.last_cpu_ns, 0);
                self.last_cpu_ns = cur_cpu;
                // Share of one core, and of the whole machine as Task Manager shows it.
                const pct = @as(f64, @floatFromInt(d_cpu)) / @as(f64, @floatFromInt(elapsed)) * 100.0;
                const cpu_col: u32 = if (pct < 10.0) col_cpu_good else if (pct < 45.0) col_cpu_warn else col_cpu_bad;
                self.setColor(self.cpu_el, cpu_col);
                const cpu_str = std.fmt.bufPrint(&buf, "{d:.1} % total  ·  {d:.1} % of 1 core", .{ pct / self.cpus, pct }) catch "0.0 %";
                self.setOwned(ts, self.cpu_el, cpu_str);
                self.showRam(ts);

                self.frames = 0;
                self.since_ns = now_ns;
            }
        }

        if (self.dirty or vw != self.lw or vh != self.lh) {
            layout.compute(self.root.node, vw, vh);
            rt.syncLayoutRects(self.root, null, self.a);
            self.dirty = false;
            self.lw = vw;
            self.lh = vh;
        }
        rt.paint(rr, ts, self.root, s);
        const cur_box = self.box();
        const resized = !element.rectEql(cur_box, self.prev_box);
        self.prev_box = cur_box;
        return resized;
    }

    fn showRam(self: *Hud, ts: *text.Typesetter) void {
        const bytes = w.privateWorkingSetBytes() orelse {
            self.setStatic(ts, self.ram_el, "unavailable");
            return;
        };
        var buf: [48]u8 = undefined;
        const mb = @as(f64, @floatFromInt(bytes)) / (1024.0 * 1024.0);
        const str = std.fmt.bufPrint(&buf, "{d:.1} MB", .{mb}) catch return;
        self.setOwned(ts, self.ram_el, str);
    }

    /// First frame time and, once it happens, when the window switched from CPU to Direct3D 11,
    /// both counted from the process start.
    fn showStart(self: *Hud, ts: *text.Typesetter, rr: *const gpu.Renderer) void {
        self.shown_first_ns = rr.first_present_ns;
        self.shown_gpu_ns = rr.gpu_since_ns;
        self.shown_settled = rr.backend_settled;
        var buf: [96]u8 = undefined;
        var n: usize = 0;
        if (rr.first_present_ns > 0) {
            const ms = @as(f64, @floatFromInt(rr.first_present_ns - self.process_start_ns)) / 1_000_000.0;
            n += (std.fmt.bufPrint(buf[n..], "1st frame {d:.0} ms", .{ms}) catch return).len;
        } else {
            n += (std.fmt.bufPrint(buf[n..], "1st frame …", .{}) catch return).len;
        }
        if (rr.gpu_since_ns > 0) {
            const ms = @as(f64, @floatFromInt(rr.gpu_since_ns - self.process_start_ns)) / 1_000_000.0;
            n += (std.fmt.bufPrint(buf[n..], "  ·  CPU → DX11 at {d:.0} ms", .{ms}) catch return).len;
        } else if (rr.backend_settled) {
            n += (std.fmt.bufPrint(buf[n..], "  ·  no DX11, staying on CPU", .{}) catch return).len;
        } else {
            n += (std.fmt.bufPrint(buf[n..], "  ·  on CPU, waiting for DX11…", .{}) catch return).len;
        }
        self.setOwned(ts, self.start_el, buf[0..n]);
    }

    fn setColor(self: *Hud, leaf: *element.Element, hex: u32) void {
        _ = self;
        const c = element.hexColor(hex);
        if (!color.eql(leaf.used_color, c)) {
            leaf.user_color = c;
            leaf.used_color = c;
            leaf.invalidatePaint();
        }
    }

    fn setStatic(self: *Hud, ts: *text.Typesetter, leaf: *element.Element, txt: []const u8) void {
        if (std.mem.eql(u8, leaf.text, txt)) return;
        if (leaf.text_owned) {
            self.a.free(leaf.text);
            leaf.text_owned = false;
        }
        leaf.text = txt;
        ts.prepare(leaf);
        leaf.invalidatePaint();
        self.dirty = true;
    }

    fn setOwned(self: *Hud, ts: *text.Typesetter, leaf: *element.Element, txt: []const u8) void {
        if (std.mem.eql(u8, leaf.text, txt)) return;
        const duped = self.a.dupe(u8, txt) catch return;
        leaf.replaceTextSlice(duped);
        ts.prepare(leaf);
        leaf.invalidatePaint();
        self.dirty = true;
    }
};
