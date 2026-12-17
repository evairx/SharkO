const std = @import("std");
const layout = @import("../../layout.zig");
const gpu = @import("../../renderer.zig");
const w = @import("../../win32.zig");
const element = @import("../element.zig");
const text = @import("../text.zig");
const color = @import("../color.zig");
const rt = @import("../render_tree.zig");
const serialize = @import("serialize.zig");
const panel_state_impl = @import("panel_state.zig");
const profiler = @import("../profiler.zig");
const constants = @import("constants.zig");
const panel_build = @import("panel_build.zig");
const TreeRow = panel_state_impl.TreeRow;
const PanelState = panel_state_impl.PanelState;
const destroyElement = panel_state_impl.destroyElement;
const elementZigSource = serialize.elementZigSource;
const flash_layout = constants.flash_layout;
const flash_paint = constants.flash_paint;
const hist_len = constants.hist_len;
const flash_for_ns = constants.flash_for_ns;
const col_name = constants.col_name;
const col_good = constants.col_good;
const Phase = profiler.Phase;

pub const Profiler = struct {
    a: std.mem.Allocator,
    visible: bool = false,
    csv_file: ?w.HANDLE = null,
    app_root: *element.Element,
    elems: std.ArrayListUnmanaged(*element.Element) = .{},

    hist: [hist_len]FrameRec = [_]FrameRec{.{}} ** hist_len,
    n: usize = 0,
    next: usize = 0,
    cur: FrameRec = .{},
    open: bool = false,
    frames: i32 = 0,
    layouts: i32 = 0,
    last_stats: gpu.FrameStats = .{},

    rows: std.ArrayListUnmanaged(TreeRow) = .{},
    panel_state: ?*PanelState = null,
    panel_root: ?*element.Element = null,
    hover_el: ?*element.Element = null,
    selected_el: ?*element.Element = null,
    prev_hover_el: ?*element.Element = null,
    prev_selected_el: ?*element.Element = null,

    outline: color.Rgba,
    paint_outline: color.Rgba,

    prev_flash_rects: std.ArrayListUnmanaged(layout.Rect) = .{},

    pub fn init(a: std.mem.Allocator, ts: *text.Typesetter, app_root: *element.Element) !Profiler {
        return initWithPanel(a, ts, app_root, true);
    }

    pub fn initWithoutPanel(a: std.mem.Allocator, _: *text.Typesetter, app_root: *element.Element) !Profiler {
        return .{
            .a = a,
            .app_root = app_root,
            .outline = element.hexColor(col_name),
            .paint_outline = element.hexColor(col_good),
        };
    }

    fn initWithPanel(a: std.mem.Allocator, ts: *text.Typesetter, app_root: *element.Element, with_panel: bool) !Profiler {
        var p = Profiler{
            .a = a,
            .app_root = app_root,
            .outline = element.hexColor(col_name),
            .paint_outline = element.hexColor(col_good),
        };
        errdefer p.deinit();
        p.openCSV();

        try collectElems(a, app_root, &p.elems);
        try p.addRows(app_root, 0, true);
        if (with_panel) try p.buildPanel();
        _ = ts;
        return p;
    }

    pub fn deinit(self: *Profiler) void {
        if (self.csv_file) |f| _ = w.CloseHandle(f);
        if (self.panel_root) |root| destroyElement(self.a, root);
        self.panel_root = null;
        self.panel_state = null;
        self.elems.deinit(self.a);
        self.rows.deinit(self.a);
        self.prev_flash_rects.deinit(self.a);
    }

    pub const collectElems = panel_build.collectElems;
    pub const Desc = panel_build.Desc;
    pub const describe = panel_build.describe;
    pub const clipText = panel_build.clipText;
    pub const addRows = panel_build.addRows;
    pub const panelRowLabel = panel_build.panelRowLabel;
    pub const DynamicLabel = panel_build.DynamicLabel;
    pub const dynamicLabel = panel_build.dynamicLabel;
    pub const refreshPanelLabels = panel_build.refreshPanelLabels;
    pub const buildPanel = panel_build.buildPanel;

    pub fn openCSV(self: *Profiler) void {
        var path_buf: [512]u16 = undefined;
        const len = w.GetEnvironmentVariableW(w.utf16z("GOLAYOUT_PROFILE_CSV"), &path_buf, @intCast(path_buf.len - 1));
        if (len == 0 or len >= path_buf.len) return;
        path_buf[len] = 0;
        const f = w.createFileWriteW(@ptrCast(&path_buf[0])) orelse return;
        w.writeAllHandle(f, "frame,start_ms,total_ms,layout_ms,pintar_ms,overlay_ms,swapchain_ms,enviar_ms,espera_ms,fuera_ms,size_move,relaid\n");
        self.csv_file = f;
    }

    pub fn begin(self: *Profiler, rr: *gpu.Renderer) void {
        const requested = if (self.panel_state) |state| state.visible.get() else false;
        if (requested != self.visible) {
            self.visible = requested;
        }
        self.updateInspectionState();
        const now = rr.frameStart();
        if (self.open) {
            var f = &self.cur;
            f.total_ns = now - f.start_ns;
            const g = rr.getStats();
            if (g.start_ns == f.start_ns) {
                f.t[@intFromEnum(Phase.swapchain)] = g.swapchain_ns;
                f.t[@intFromEnum(Phase.submit)] = g.submit_ns - g.wait_ns;
                f.t[@intFromEnum(Phase.wait)] = g.wait_ns;
                f.size_move = g.size_move;
                self.last_stats = g;
            }
            var known: i64 = 0;
            for (0..@intFromEnum(Phase.outside)) |i| known += f.t[i];
            f.t[@intFromEnum(Phase.outside)] = @max(f.total_ns - known, 0);
            self.hist[self.next] = f.*;
            self.next = (self.next + 1) % hist_len;
            self.n = @min(self.n + 1, hist_len);
            self.frames += 1;
            if (self.csv_file) |cf| self.logFrame(cf, f);
        }
        self.cur = .{ .start_ns = now };
        self.open = true;
    }

    pub fn logFrame(self: *Profiler, file: w.HANDLE, rec: *const FrameRec) void {
        var buf: [512]u8 = undefined;
        const ms = struct {
            fn f(ns: i64) f64 {
                return @as(f64, @floatFromInt(ns)) / 1_000_000.0;
            }
        }.f;
        const line = std.fmt.bufPrint(&buf, "{d},{d:.3},{d:.3},{d:.3},{d:.3},{d:.3},{d:.3},{d:.3},{d:.3},{d:.3},{},{}\n", .{
            self.frames,
            ms(rec.start_ns),
            ms(rec.total_ns),
            ms(rec.t[0]),
            ms(rec.t[1]),
            ms(rec.t[2]),
            ms(rec.t[3]),
            ms(rec.t[4]),
            ms(rec.t[5]),
            ms(rec.t[6]),
            rec.size_move,
            rec.relaid,
        }) catch return;
        w.writeAllHandle(file, line);
    }

    pub fn toggle(self: *Profiler) void {
        const state = self.panel_state orelse return;
        state.setVisible(!state.visible.get());
    }

    pub fn setVisible(self: *Profiler, value: bool) void {
        const state = self.panel_state orelse return;
        state.setVisible(value);
    }

    pub fn setNotify(self: *Profiler, callback: ?*const fn (?*anyopaque) void, ctx: ?*anyopaque) void {
        const state = self.panel_state orelse return;
        state.notify_fn = callback;
        state.notify_ctx = ctx;
    }

    pub fn setCloseWindow(self: *Profiler, callback: ?*const fn (?*anyopaque) void, ctx: ?*anyopaque) void {
        const state = self.panel_state orelse return;
        state.close_fn = callback;
        state.close_ctx = ctx;
    }

    pub fn setStyleChange(self: *Profiler, callback: ?*const fn (*element.Element, element.Change, ?*anyopaque) void, ctx: ?*anyopaque) void {
        const state = self.panel_state orelse return;
        state.style_change_fn = callback;
        state.style_change_ctx = ctx;
    }

    pub fn panelRoot(self: *const Profiler) ?*element.Element {
        return self.panel_root;
    }

    pub fn copySelected(self: *Profiler) void {
        const state = self.panel_state orelse return;
        const selected_index = state.selected_index.get();
        if (!state.visible.get() or selected_index == 0 or selected_index > self.rows.items.len) return;
        const selected = self.rows.items[selected_index - 1].el;
        const source = elementZigSource(self.a, selected) catch {
            state.hint_visible.set(false);
            state.copied.set(false);
            state.copy_failed.set(true);
            return;
        };
        defer self.a.free(source);
        const copied = w.setClipboardUtf8(self.a, source);
        state.hint_visible.set(false);
        state.copied.set(copied);
        state.copy_failed.set(!copied);
    }

    pub fn updateInspectionState(self: *Profiler) void {
        const state = self.panel_state orelse return;
        const selected_index = state.selected_index.get();
        const hovered_index = state.hovered_index.get();
        const panel_visible = state.visible.get();
        self.selected_el = if (panel_visible and selected_index > 0 and selected_index <= self.rows.items.len)
            self.rows.items[selected_index - 1].el
        else
            null;
        self.hover_el = if (panel_visible and hovered_index > 0 and hovered_index <= self.rows.items.len)
            self.rows.items[hovered_index - 1].el
        else
            null;
    }

    pub fn endFrame(self: *Profiler, will_redraw: bool) void {
        self.cur.slept = !will_redraw;
    }

    pub fn recordLayout(self: *Profiler, d_ns: i64, full: bool) void {
        self.cur.t[@intFromEnum(Phase.layout)] += d_ns;
        if (full) self.cur.relaid = true else self.cur.partial = true;
        self.layouts += 1;
    }

    pub fn recordResize(self: *Profiler, d_ns: i64) void {
        self.recordLayout(d_ns, true);
        self.cur.resized = true;
    }

    pub fn paintedApp(self: *Profiler, d_ns: i64) void {
        self.cur.t[@intFromEnum(Phase.paint)] = d_ns;
    }

    pub fn setOverlayTime(self: *Profiler, d_ns: i64) void {
        self.cur.t[@intFromEnum(Phase.overlay)] = d_ns;
    }

    pub fn markPartial(self: *Profiler) void {
        self.cur.partial = true;
    }

    pub fn sync(self: *Profiler, now_ns: i64) bool {
        var changed = false;
        const cur_frame = self.frames + 1;
        for (self.elems.items) |e| {
            const c = e.node.stats.computes;
            const pr = e.paint_runs;
            if (c > e.prof.computes) {
                e.prof.computes = c;
                e.prof.paints = pr;
                e.prof.renders += 1;
                e.prof.sync_frame = cur_frame;
                e.prof.flash_at = now_ns;
                e.prof.flash_kind = flash_layout;
                changed = true;
            } else if (pr > e.prof.paints) {
                e.prof.paints = pr;
                if (e.prof.sync_frame != cur_frame or e.prof.flash_at != now_ns or e.prof.flash_kind != flash_layout) {
                    e.prof.renders += 1;
                    e.prof.sync_frame = cur_frame;
                    e.prof.flash_at = now_ns;
                    e.prof.flash_kind = flash_paint;
                    changed = true;
                }
            }
        }
        for (self.rows.items) |r| {
            if (r.collapsed_text) |ct| {
                if (ct.prof.sync_frame == cur_frame and ct.prof.flash_at == now_ns and ct.prof.flash_kind == flash_paint and
                    (r.el.prof.sync_frame != cur_frame or r.el.prof.flash_at != now_ns))
                {
                    r.el.prof.renders += 1;
                    r.el.prof.sync_frame = cur_frame;
                    r.el.prof.flash_at = now_ns;
                    r.el.prof.flash_kind = flash_paint;
                    changed = true;
                }
            }
        }
        return changed;
    }

    pub fn syncFallbackNeeded(self: *const Profiler, clips: []const layout.Rect, now_ns: i64) bool {
        if (!self.visible) return false;
        for (self.rows.items) |r| {
            if (r.el.prof.flash_at == now_ns) {
                const fb = rt.elemFlashBox(r.el);
                if (fb.rect.w > 0 and fb.rect.h > 0 and !rt.rectCoveredBy(rt.expandRect(fb.rect, 4), clips)) return true;
            }
        }
        return false;
    }

    pub fn animating(self: *const Profiler, now_ns: i64) bool {
        if (!self.visible) return false;
        for (self.rows.items) |r| {
            if (fade(r.el, now_ns) > 0) return true;
        }
        return false;
    }

    pub fn needsRedraw(self: *const Profiler, now_ns: i64) bool {
        if (!self.visible) return false;
        return self.animating(now_ns) or self.prev_flash_rects.items.len > 0;
    }

    pub fn box(_: *const Profiler) layout.Rect {
        return .{};
    }

    pub fn collectDirtyClips(self: *Profiler, dst: *std.ArrayListUnmanaged(layout.Rect), a: std.mem.Allocator, _: bool, _: i64) void {
        dst.appendSlice(a, self.prev_flash_rects.items) catch {};
        self.prev_flash_rects.clearRetainingCapacity();

        self.updateInspectionState();
        const old_hover = self.prev_hover_el;
        const old_selected = self.prev_selected_el;
        const new_hover = if (self.visible) self.hover_el else null;
        const new_selected = if (self.visible) self.selected_el else null;
        const inspect_changed = old_hover != new_hover or old_selected != new_selected;
        self.prev_hover_el = new_hover;
        self.prev_selected_el = new_selected;

        if (!inspect_changed) return;
        appendInspectClip(dst, a, old_hover);
        if (old_selected != old_hover) appendInspectClip(dst, a, old_selected);
        if (new_hover != old_hover) appendInspectClip(dst, a, new_hover);
        if (new_selected != old_selected and new_selected != new_hover) appendInspectClip(dst, a, new_selected);
    }

    pub fn draw(self: *Profiler, rr: *gpu.Renderer, _: *text.Typesetter, _: f32, _: f32, s: f32, now_ns: i64) bool {
        if (!self.visible) return false;

        if (self.panel_state) |state| refreshPanelLabels(state, now_ns);
        self.prev_flash_rects.clearRetainingCapacity();
        for (self.rows.items) |r| {
            const f = fade(r.el, now_ns);
            const is_paint = r.el.prof.flash_kind == flash_paint;
            const out = if (is_paint) self.paint_outline else self.outline;
            if (f > 0) {
                const oc = color.Rgba{ .r = out.r, .g = out.g, .b = out.b, .a = f };
                const fb = rt.elemFlashBox(r.el);
                rr.rectRounded(fb.rect.x * s, fb.rect.y * s, fb.rect.w * s, fb.rect.h * s, rt.scaleRadii(fb.rad, fb.k * s), 2 * s, .{}, oc.premul());
                self.prev_flash_rects.append(self.a, rt.expandRect(fb.rect, 4)) catch {};
            }
        }
        self.updateInspectionState();
        const hover = self.hover_el;
        const selected = self.selected_el;
        if (selected) |e| drawInspectOutline(rr, e, s, 0xE5C07B, 2.5);
        if (hover) |e| {
            if (e != selected) drawInspectOutline(rr, e, s, 0x61DAFB, 2);
        }
        return false;
    }

    fn fade(e: *const element.Element, now_ns: i64) f32 {
        const age = now_ns - e.prof.flash_at;
        if (e.prof.renders == 0 or age < 0 or age >= flash_for_ns) return 0;
        return 1.0 - @as(f32, @floatFromInt(age)) / @as(f32, @floatFromInt(flash_for_ns));
    }
};

const num_phases = 7;

const FrameRec = struct {
    start_ns: i64 = 0,
    total_ns: i64 = 0,
    t: [num_phases]i64 = [_]i64{0} ** num_phases,
    size_move: bool = false,
    relaid: bool = false,
    resized: bool = false,
    partial: bool = false,
    slept: bool = false,
};

fn appendInspectClip(dst: *std.ArrayListUnmanaged(layout.Rect), a: std.mem.Allocator, e: ?*element.Element) void {
    const target = e orelse return;
    const fb = rt.elemFlashBox(target);
    if (fb.rect.w > 0 and fb.rect.h > 0) dst.append(a, rt.expandRect(fb.rect, 4)) catch {};
}

fn drawInspectOutline(rr: *gpu.Renderer, e: *element.Element, scale: f32, hex: u32, width: f32) void {
    const fb = rt.elemFlashBox(e);
    if (fb.rect.w <= 0 or fb.rect.h <= 0) return;
    const outline = element.hexColor(hex);
    rr.rectRounded(
        fb.rect.x * scale,
        fb.rect.y * scale,
        fb.rect.w * scale,
        fb.rect.h * scale,
        rt.scaleRadii(fb.rad, fb.k * scale),
        width * scale,
        .{},
        outline.premul(),
    );
}
