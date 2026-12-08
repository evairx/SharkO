//! Event-driven buffered performance log (golayout.log next to the exe,
//! or GOLAYOUT_LOG). Zero allocations during idle/hot frames.
//! Compiled out cleanly when build_options.perflog is false.
const std = @import("std");
const build_options = @import("build_options");
const gpu = @import("../renderer.zig");
const w = @import("../win32.zig");

const log_move_sample_ns: i64 = 250 * std.time.ns_per_ms;
const log_resize_sample_ns: i64 = 250 * std.time.ns_per_ms;
const log_ui_event_ns: i64 = 300 * std.time.ns_per_ms;

pub const PerfLog = if (!build_options.perflog) struct {
    pub fn initInPlace(_: *PerfLog) void {}
    pub fn close(_: *PerfLog) void {}
    pub fn beginFrame(_: *PerfLog, _: *const gpu.Renderer, _: i64) void {}
    pub fn recordFrame(_: *PerfLog, _: *const gpu.Renderer, _: i64, _: f32, _: f32, _: f32, _: i64, _: bool, _: bool, _: bool, _: bool, _: bool) void {}
} else struct {
    f: ?w.HANDLE = null,
    cpus: usize = 1,

    start_wall_ns: i64 = 0,
    start_cpu_ns: i64 = 0,
    last_wall_ns: i64 = 0,
    last_cpu_ns: i64 = 0,

    backend_api: []const u8 = "",
    started: bool = false,
    has_frame: bool = false,
    first_logged: bool = false,

    total_frames: i32 = 0,
    total_layouts: i32 = 0,
    total_damaged_px: i64 = 0,
    last_w: f32 = 0,
    last_h: f32 = 0,
    last_scale: f32 = 0,

    drag_active: bool = false,
    drag_kind: []const u8 = "mover",
    drag_start_wall_ns: i64 = 0,
    drag_start_cpu_ns: i64 = 0,
    drag_start_w: f32 = 0,
    drag_start_h: f32 = 0,
    drag_frames: i32 = 0,
    drag_layouts: i32 = 0,
    drag_moves: i32 = 0,
    drag_damaged_px: i64 = 0,
    last_sample_at: i64 = 0,
    last_sample_cpu: i64 = 0,
    last_ui_at: i64 = 0,
    last_ui_cpu: i64 = 0,
    last_layout_ns: i64 = 0,
    was_idle: bool = false,

    buf: [4096]u8 = undefined,
    n: usize = 0,

    pub fn initInPlace(self: *PerfLog) void {
        var path_buf: [544]u16 = undefined;
        const env_len = w.GetEnvironmentVariableW(w.utf16z("GOLAYOUT_LOG"), &path_buf, @intCast(path_buf.len - 1));
        if (env_len > 0 and env_len < path_buf.len) {
            path_buf[env_len] = 0;
            if (w.createFileWriteW(@ptrCast(&path_buf[0]))) |file| {
                self.openHandle(file);
            }
            return;
        }

        if (exeLogPathW(&path_buf)) |path_w| {
            if (w.createFileWriteW(path_w)) |file| {
                self.openHandle(file);
                return;
            }
        }
        if (w.createFileWriteW(w.utf16z("golayout.log"))) |file| {
            self.openHandle(file);
        }
    }

    fn openHandle(self: *PerfLog, file: w.HANDLE) void {
        const now = w.clockNow();
        const cpu = w.processCpuTimeNs();
        const cpus = std.Thread.getCpuCount() catch 1;
        self.f = file;
        self.cpus = @max(cpus, 1);
        self.start_wall_ns = now;
        self.start_cpu_ns = cpu;
        self.last_wall_ns = now;
        self.last_cpu_ns = cpu;
    }

    pub fn close(self: *PerfLog) void {
        const file = self.f orelse return;
        const now = w.clockNow();
        const cpu = w.processCpuTimeNs();
        const dur = now - self.start_wall_ns;
        const pcts = self.cpuPct(cpu - self.start_cpu_ns, dur);
        self.writeFmt(now, "cierre dur_s={d:.2} frames={d} layouts={d} px_total={d} cpu_total_prom={d:.1}% cpu_1nucleo_prom={d:.1}%\n", .{
            nsToSec(dur),
            self.total_frames,
            self.total_layouts,
            self.total_damaged_px,
            pcts.tot,
            pcts.core,
        });
        self.flush();
        _ = w.CloseHandle(file);
        self.f = null;
    }

    pub fn beginFrame(self: *PerfLog, rr: *const gpu.Renderer, now_ns: i64) void {
        if (self.f == null) return;
        if (!self.has_frame) {
            self.has_frame = true;
            return;
        }
        if (self.was_idle) {
            self.last_wall_ns = now_ns;
            self.last_cpu_ns = w.processCpuTimeNs();
        }
        const st = rr.getStats();
        self.total_damaged_px += st.damaged_px;
        if (self.drag_active) self.drag_damaged_px += st.damaged_px;
        if (!self.first_logged) {
            self.first_logged = true;
            const cpu = w.processCpuTimeNs();
            const pcts = self.cpuPct(cpu - self.last_cpu_ns, now_ns - self.last_wall_ns);
            self.last_wall_ns = now_ns;
            self.last_cpu_ns = cpu;
            self.writeFmt(now_ns, "primer_frame dur_ms={d:.1} layout_ms={d:.2} quads={d} px={d} cpu_total={d:.1}% cpu_1nucleo={d:.1}%\n", .{
                nsToMs(now_ns - self.start_wall_ns),
                nsToMs(self.last_layout_ns),
                st.quads,
                st.damaged_px,
                pcts.tot,
                pcts.core,
            });
            self.flush();
        }
    }

    pub fn recordFrame(
        self: *PerfLog,
        rr: *const gpu.Renderer,
        now_ns: i64,
        vw: f32,
        vh: f32,
        s: f32,
        layout_ns: i64,
        initial: bool,
        resized: bool,
        partial: bool,
        dirty_any: bool,
        will_redraw: bool,
    ) void {
        if (self.f == null) return;
        const info = rr.getInfo();
        const win = rr.win;
        const st = rr.getStats();

        self.total_frames += 1;
        if (initial or resized or layout_ns > 0) self.total_layouts += 1;
        self.last_layout_ns = layout_ns;

        if (!self.started) {
            self.started = true;
            self.backend_api = info.api;
            const cpu = w.processCpuTimeNs();
            const pcts = self.cpuPct(cpu - self.last_cpu_ns, now_ns - self.last_wall_ns);
            self.last_wall_ns = now_ns;
            self.last_cpu_ns = cpu;
            self.last_w = vw;
            self.last_h = vh;
            self.last_scale = s;
            self.writeFmt(now_ns, "inicio backend=\"{s}\" tam={d}x{d} escala={d:.2} nucleos={d} cpu_total={d:.1}% cpu_1nucleo={d:.1}%\n", .{
                info.api,
                roundInt(vw),
                roundInt(vh),
                s,
                self.cpus,
                pcts.tot,
                pcts.core,
            });
        }

        if (win.size_move) {
            self.was_idle = false;
            if (!self.drag_active) {
                self.drag_active = true;
                self.drag_kind = if (resized or win.resizes > 0) "escala" else "mover";
                const cpu = w.processCpuTimeNs();
                self.drag_start_wall_ns = now_ns;
                self.drag_start_cpu_ns = cpu;
                self.drag_start_w = if (self.last_w == 0) vw else self.last_w;
                self.drag_start_h = if (self.last_h == 0) vh else self.last_h;
                self.drag_frames = 0;
                self.drag_layouts = 0;
                self.drag_moves = 0;
                self.drag_damaged_px = 0;
                self.last_sample_at = now_ns;
                self.last_sample_cpu = cpu;
                self.writeFmt(now_ns, "drag_inicio modo={s} pos=({d},{d}) tam={d}x{d}\n", .{
                    self.drag_kind,
                    win.win_x,
                    win.win_y,
                    roundInt(vw),
                    roundInt(vh),
                });
            } else if ((resized or win.resizes > 0) and std.mem.eql(u8, self.drag_kind, "mover")) {
                self.drag_kind = "escala";
                self.writeFmt(now_ns, "drag_modo modo=escala pos=({d},{d}) tam={d}x{d}\n", .{
                    win.win_x,
                    win.win_y,
                    roundInt(vw),
                    roundInt(vh),
                });
            }
            self.drag_frames += 1;
            if (resized or layout_ns > 0) self.drag_layouts += 1;
            self.drag_moves += win.moves;

            if (std.mem.eql(u8, self.drag_kind, "escala") and (resized or vw != self.last_w or vh != self.last_h)) {
                if (now_ns - self.last_sample_at >= log_resize_sample_ns) {
                    const cpu = w.processCpuTimeNs();
                    const pcts = self.cpuPct(cpu - self.last_sample_cpu, now_ns - self.last_sample_at);
                    self.last_sample_at = now_ns;
                    self.last_sample_cpu = cpu;
                    self.logScale(now_ns, self.last_w, self.last_h, vw, vh, s, layout_ns, st.damaged_px, pcts.tot, pcts.core);
                }
            } else if (std.mem.eql(u8, self.drag_kind, "mover") and now_ns - self.last_sample_at >= log_move_sample_ns) {
                const cpu = w.processCpuTimeNs();
                const pcts = self.cpuPct(cpu - self.last_sample_cpu, now_ns - self.last_sample_at);
                self.last_sample_at = now_ns;
                self.last_sample_cpu = cpu;
                self.writeFmt(now_ns, "drag_mover pos=({d},{d}) movs={d} frames={d} px_ant={d} cpu_total={d:.1}% cpu_1nucleo={d:.1}%\n", .{
                    win.win_x,
                    win.win_y,
                    self.drag_moves,
                    self.drag_frames,
                    st.damaged_px,
                    pcts.tot,
                    pcts.core,
                });
            }
        } else {
            if (self.drag_active) {
                self.drag_active = false;
                const cpu = w.processCpuTimeNs();
                const dur = now_ns - self.drag_start_wall_ns;
                const pcts = self.cpuPct(cpu - self.drag_start_cpu_ns, dur);
                const fps: f64 = if (dur > 0) @as(f64, @floatFromInt(self.drag_frames)) / nsToSec(dur) else 0;
                if (std.mem.eql(u8, self.drag_kind, "escala")) {
                    self.writeFmt(now_ns, "drag_fin modo=escala pos=({d},{d}) tam={d}x{d}->{d}x{d} dur_ms={d:.0} frames={d} layouts={d} px_total={d} fps={d:.1} cpu_total={d:.1}% cpu_1nucleo={d:.1}%\n", .{
                        win.win_x,
                        win.win_y,
                        roundInt(self.drag_start_w),
                        roundInt(self.drag_start_h),
                        roundInt(vw),
                        roundInt(vh),
                        nsToMs(dur),
                        self.drag_frames,
                        self.drag_layouts,
                        self.drag_damaged_px,
                        fps,
                        pcts.tot,
                        pcts.core,
                    });
                } else {
                    self.writeFmt(now_ns, "drag_fin modo=mover pos=({d},{d}) movs={d} dur_ms={d:.0} frames={d} layouts={d} px_total={d} fps={d:.1} cpu_total={d:.1}% cpu_1nucleo={d:.1}%\n", .{
                        win.win_x,
                        win.win_y,
                        self.drag_moves,
                        nsToMs(dur),
                        self.drag_frames,
                        self.drag_layouts,
                        self.drag_damaged_px,
                        fps,
                        pcts.tot,
                        pcts.core,
                    });
                }
                self.flush();
                self.last_wall_ns = now_ns;
                self.last_cpu_ns = cpu;
            } else if (resized) {
                const cpu = w.processCpuTimeNs();
                const pcts = self.cpuPct(cpu - self.last_cpu_ns, now_ns - self.last_wall_ns);
                self.last_wall_ns = now_ns;
                self.last_cpu_ns = cpu;
                self.logScale(now_ns, self.last_w, self.last_h, vw, vh, s, layout_ns, st.damaged_px, pcts.tot, pcts.core);
            } else if ((dirty_any or partial or layout_ns > 0) and !initial) {
                self.was_idle = false;
                if (self.last_ui_at == 0) {
                    self.last_ui_at = now_ns;
                    self.last_ui_cpu = w.processCpuTimeNs();
                } else if (now_ns - self.last_ui_at >= log_ui_event_ns) {
                    const cpu = w.processCpuTimeNs();
                    const pcts = self.cpuPct(cpu - self.last_ui_cpu, now_ns - self.last_ui_at);
                    self.last_ui_at = now_ns;
                    self.last_ui_cpu = cpu;
                    self.writeFmt(now_ns, "interaccion parcial={} layout_ms={d:.2} px_ant={d} cpu_total={d:.1}% cpu_1nucleo={d:.1}%\n", .{
                        partial,
                        nsToMs(layout_ns),
                        st.damaged_px,
                        pcts.tot,
                        pcts.core,
                    });
                }
            }
        }

        self.last_w = vw;
        self.last_h = vh;
        self.last_scale = s;
        if (!self.drag_active and !will_redraw and !self.was_idle and self.first_logged) {
            self.was_idle = true;
            const cpu = w.processCpuTimeNs();
            const d_wall = now_ns - self.last_wall_ns;
            var pcts = CpuPct{};
            if (d_wall >= 80 * std.time.ns_per_ms) pcts = self.cpuPct(cpu - self.last_cpu_ns, d_wall);
            self.last_wall_ns = now_ns;
            self.last_cpu_ns = cpu;
            self.writeFmt(now_ns, "reposo frames={d} layouts={d} px_total={d} cpu_total={d:.1}% cpu_1nucleo={d:.1}%\n", .{
                self.total_frames,
                self.total_layouts,
                self.total_damaged_px,
                pcts.tot,
                pcts.core,
            });
            self.flush();
        } else if (will_redraw or self.drag_active) {
            self.was_idle = false;
        }
    }

    fn logScale(self: *PerfLog, now_ns: i64, fw: f32, fh: f32, tw: f32, th: f32, s: f32, layout_ns: i64, damaged_px: i32, tot: f64, core: f64) void {
        self.writeFmt(now_ns, "escala tam={d}x{d}->{d}x{d} escala={d:.2} layout_ms={d:.2} px_ant={d} cpu_total={d:.1}% cpu_1nucleo={d:.1}%\n", .{
            roundInt(fw),
            roundInt(fh),
            roundInt(tw),
            roundInt(th),
            s,
            nsToMs(layout_ns),
            damaged_px,
            tot,
            core,
        });
    }

    const CpuPct = struct { tot: f64 = 0, core: f64 = 0 };

    fn cpuPct(self: *const PerfLog, d_cpu: i64, d_wall: i64) CpuPct {
        if (d_wall <= 0 or d_cpu <= 0) return .{};
        const core = @as(f64, @floatFromInt(d_cpu)) / @as(f64, @floatFromInt(d_wall)) * 100.0;
        const tot = core / @as(f64, @floatFromInt(self.cpus));
        return .{ .tot = tot, .core = core };
    }

    fn writeFmt(self: *PerfLog, now_ns: i64, comptime fmt: []const u8, args: anytype) void {
        if (self.buf.len - self.n < 512) self.flush();
        const ts_s = nsToSec(now_ns - self.start_wall_ns);
        const prefix = std.fmt.bufPrint(self.buf[self.n..], "[{d:.3}s] ", .{ts_s}) catch return;
        self.n += prefix.len;
        const body = std.fmt.bufPrint(self.buf[self.n..], fmt, args) catch return;
        self.n += body.len;
    }

    fn flush(self: *PerfLog) void {
        if (self.f) |file| {
            if (self.n > 0) {
                w.writeAllHandle(file, self.buf[0..self.n]);
                self.n = 0;
            }
        }
    }
};

fn nsToSec(ns: i64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1_000_000_000.0;
}

fn nsToMs(ns: i64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1_000_000.0;
}

fn roundInt(v: f32) i32 {
    return @intFromFloat(v + 0.5);
}

fn exeLogPathW(buf: *[544]u16) ?[*:0]const u16 {
    const len = w.GetModuleFileNameW(null, buf, 512);
    if (len == 0 or len >= 512) return null;
    var i: usize = len;
    while (i > 0) {
        i -= 1;
        if (buf[i] == '\\' or buf[i] == '/') {
            const suf = std.unicode.utf8ToUtf16LeStringLiteral("\\golayout.log");
            if (i + suf.len + 1 > buf.len) return null;
            @memcpy(buf[i .. i + suf.len], suf);
            buf[i + suf.len] = 0;
            return @ptrCast(&buf[0]);
        }
    }
    return null;
}
