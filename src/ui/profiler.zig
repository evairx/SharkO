//! F2 DevTools "Componentes" panel: live element tree, hover/selection
//! outlines, and optional GOLAYOUT_PROFILE_CSV frame log.
//! Compiled out cleanly when build_options.devtools is false.
const std = @import("std");
const build_options = @import("build_options");
const layout = @import("../layout.zig");
const gpu = @import("../renderer.zig");
const w = @import("../win32.zig");
const element = @import("element.zig");
const public_ui = @import("primitives.zig");
const text = @import("text.zig");
const color = @import("color.zig");
const rt = @import("render_tree.zig");
const ui_style = @import("style.zig");

const flash_layout: u8 = 0;
const flash_paint: u8 = 1;

const hist_len = 240;
const fps_window_ns: i64 = 500 * std.time.ns_per_ms;
const flash_for_ns: i64 = 1200 * std.time.ns_per_ms;
const label_refresh_ns: i64 = 250 * std.time.ns_per_ms;
const value_runes: usize = 20;
const panel_page_size: usize = 12;
const panel_label_capacity: usize = 192;

const col_name: u32 = 0x61DAFB;
const col_good: u32 = 0x98C379;
const col_panel: u32 = 0x181A20;
const col_panel_hover: u32 = 0x262A33;
const col_panel_selected: u32 = 0x202B3A;
const col_panel_border: u32 = 0x343944;

const StyleField = enum(usize) {
    background = 0,
    text_color = 1,
    font_size = 2,
    radius = 3,
};

pub const Phase = enum(usize) {
    layout = 0,
    paint = 1,
    overlay = 2,
    swapchain = 3,
    submit = 4,
    wait = 5,
    outside = 6,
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

const TreeRow = struct {
    el: *element.Element,
    collapsed_text: ?*element.Element,
    depth: usize,
};

const PanelRow = struct {
    state: *PanelState,
    el: *element.Element,
    index: usize,
    depth: usize,
    label_buffers: [2][panel_label_capacity]u8,
    active_label: usize,
    label_store: public_ui.Store([]const u8),
    dynamic_source: ?*element.Element,
    dynamic_name: []const u8,
    dynamic_key: []const u8,
    visible: public_ui.Store(bool),
    selected: public_ui.Store(bool),
};

const PanelState = struct {
    const StyleFieldContext = struct {
        state: *PanelState,
        field: StyleField,
    };

    a: std.mem.Allocator,
    visible: public_ui.Store(bool),
    selected_index: public_ui.Store(usize),
    hovered_index: public_ui.Store(usize),
    page: public_ui.Store(usize),
    hint_visible: public_ui.Store(bool),
    copied: public_ui.Store(bool),
    copy_failed: public_ui.Store(bool),
    style_error: public_ui.Store(bool),
    rows: []PanelRow,
    style_inputs: [4]*element.Element = undefined,
    style_fields: [4]StyleFieldContext = undefined,
    page_count: usize,
    rows_initialized: usize = 0,
    last_label_refresh_ns: i64 = 0,
    notify_fn: ?*const fn (?*anyopaque) void = null,
    notify_ctx: ?*anyopaque = null,
    close_fn: ?*const fn (?*anyopaque) void = null,
    close_ctx: ?*anyopaque = null,
    style_change_fn: ?*const fn (*element.Element, element.Change, ?*anyopaque) void = null,
    style_change_ctx: ?*anyopaque = null,

    fn notify(self: *PanelState) void {
        if (self.notify_fn) |f| f(self.notify_ctx);
    }

    fn setVisible(self: *PanelState, value: bool) void {
        self.visible.set(value);
        self.notify();
    }

    fn setPage(self: *PanelState, requested: usize) void {
        const page = std.math.clamp(requested, 1, self.page_count);
        self.page.set(page);
        for (self.rows) |*row| row.visible.set(row.index / panel_page_size + 1 == page);
    }

    fn deinit(self: *PanelState) void {
        for (self.rows[0..self.rows_initialized]) |*row| {
            row.visible.deinit();
            row.selected.deinit();
            row.label_store.deinit();
        }
        if (self.rows.len > 0) self.a.free(self.rows);
        self.visible.deinit();
        self.selected_index.deinit();
        self.hovered_index.deinit();
        self.page.deinit();
        self.hint_visible.deinit();
        self.copied.deinit();
        self.copy_failed.deinit();
        self.style_error.deinit();
        self.a.destroy(self);
    }
};

fn destroyPanelState(ctx: ?*anyopaque, _: std.mem.Allocator) void {
    const state: *PanelState = @ptrCast(@alignCast(ctx.?));
    state.deinit();
}

fn destroyElement(a: std.mem.Allocator, e: *element.Element) void {
    e.deinit();
    a.destroy(e);
}

fn closePanel(ctx: ?*anyopaque) void {
    const state: *PanelState = @ptrCast(@alignCast(ctx.?));
    state.setVisible(false);
    if (state.close_fn) |f| f(state.close_ctx);
}

fn previousPage(ctx: ?*anyopaque) void {
    const state: *PanelState = @ptrCast(@alignCast(ctx.?));
    const current = state.page.get();
    if (current > 1) state.setPage(current - 1);
}

fn nextPage(ctx: ?*anyopaque) void {
    const state: *PanelState = @ptrCast(@alignCast(ctx.?));
    const current = state.page.get();
    if (current < state.page_count) state.setPage(current + 1);
}

fn selectPanelRow(ctx: ?*anyopaque) void {
    const row: *PanelRow = @ptrCast(@alignCast(ctx.?));
    row.state.selected_index.set(row.index + 1);
    updateStyleInputs(row.state, row.el);
    row.state.hint_visible.set(true);
    row.state.copied.set(false);
    row.state.copy_failed.set(false);
    for (row.state.rows) |*candidate| candidate.selected.set(candidate.index == row.index);
    row.state.notify();
}

fn formatColorHex(value: color.Rgba, buf: *[7]u8) []const u8 {
    const r: u32 = @intFromFloat(@round(std.math.clamp(value.r, 0, 1) * 255));
    const g: u32 = @intFromFloat(@round(std.math.clamp(value.g, 0, 1) * 255));
    const b: u32 = @intFromFloat(@round(std.math.clamp(value.b, 0, 1) * 255));
    const rgb = (r << 16) | (g << 8) | b;
    const digits = "0123456789ABCDEF";
    buf[0] = '#';
    for (0..6) |i| {
        const shift: u5 = @intCast((5 - i) * 4);
        buf[i + 1] = digits[@intCast((rgb >> shift) & 0xF)];
    }
    return buf[0..7];
}

fn setFloatInput(input: *element.Element, value: f32, allow_zero: bool) void {
    if ((!allow_zero and value <= 0) or !std.math.isFinite(value)) {
        _ = input.value("");
        return;
    }
    var buf: [32]u8 = undefined;
    const formatted = std.fmt.bufPrint(&buf, "{d:.1}", .{value}) catch return;
    _ = input.value(formatted);
}

fn updateStyleInputs(state: *PanelState, target: *element.Element) void {
    if (target.bg_color.a > 0) {
        var buf: [7]u8 = undefined;
        _ = state.style_inputs[@intFromEnum(StyleField.background)].value(formatColorHex(target.bg_color, &buf));
    } else {
        _ = state.style_inputs[@intFromEnum(StyleField.background)].value("");
    }
    if (target.user_color) |value| {
        var buf: [7]u8 = undefined;
        _ = state.style_inputs[@intFromEnum(StyleField.text_color)].value(formatColorHex(value, &buf));
    } else {
        _ = state.style_inputs[@intFromEnum(StyleField.text_color)].value("");
    }
    setFloatInput(state.style_inputs[@intFromEnum(StyleField.font_size)], target.font_size_user, false);
    setFloatInput(state.style_inputs[@intFromEnum(StyleField.radius)], target.radius.tl, true);
    state.style_error.set(false);
}

fn parseColorHex(value: []const u8) ?color.Rgba {
    const trimmed = std.mem.trim(u8, value, " \t\r\n");
    const hex = if (std.mem.startsWith(u8, trimmed, "#")) trimmed[1..] else trimmed;
    if (hex.len != 6) return null;
    const parsed = std.fmt.parseInt(u32, hex, 16) catch return null;
    return element.hexColor(parsed);
}

fn parseStyleFloat(value: []const u8, min: f32, max: f32) ?f32 {
    const trimmed = std.mem.trim(u8, value, " \t\r\n");
    const parsed = std.fmt.parseFloat(f32, trimmed) catch return null;
    if (!std.math.isFinite(parsed) or parsed < min or parsed > max) return null;
    return parsed;
}

fn styleInputChanged(value: []const u8, ctx: ?*anyopaque) void {
    const field_ctx: *PanelState.StyleFieldContext = @ptrCast(@alignCast(ctx.?));
    const state = field_ctx.state;
    const selected = state.selected_index.get();
    if (selected == 0 or selected > state.rows.len) return;
    const target = state.rows[selected - 1].el;
    const trimmed = std.mem.trim(u8, value, " \t\r\n");

    const change: ?element.Change = switch (field_ctx.field) {
        .background => if (trimmed.len == 0)
            target.clearBaseStyle(.bg)
        else if (parseColorHex(trimmed)) |parsed|
            target.setBaseStyle(.{ .bg = parsed }) catch null
        else
            null,
        .text_color => if (trimmed.len == 0)
            target.clearBaseStyle(.color)
        else if (parseColorHex(trimmed)) |parsed|
            target.setBaseStyle(.{ .color = parsed }) catch null
        else
            null,
        .font_size => if (trimmed.len == 0)
            target.clearBaseStyle(.font_size)
        else if (parseStyleFloat(trimmed, 4, 96)) |parsed|
            target.setBaseStyle(.{ .font_size = parsed }) catch null
        else
            null,
        .radius => if (trimmed.len == 0)
            target.clearBaseStyle(.radius)
        else if (parseStyleFloat(trimmed, 0, 96)) |parsed|
            target.setBaseStyle(.{ .radius = .{ .tl = parsed, .tr = parsed, .br = parsed, .bl = parsed } }) catch null
        else
            null,
    };

    if (change) |applied| {
        state.style_error.set(false);
        if (applied.any()) {
            if (state.style_change_fn) |f| f(target, applied, state.style_change_ctx);
        }
    } else {
        state.style_error.set(true);
    }
}

fn hoverPanelRow(hovered: bool, ctx: ?*anyopaque) void {
    const row: *PanelRow = @ptrCast(@alignCast(ctx.?));
    if (hovered) {
        row.state.hovered_index.set(row.index + 1);
    } else if (row.state.hovered_index.get() == row.index + 1) {
        row.state.hovered_index.set(0);
    }
    row.state.notify();
}

pub const Profiler = if (!build_options.devtools) struct {
    visible: bool = false,
    pub fn init(_: std.mem.Allocator, _: *text.Typesetter, _: *element.Element) !Profiler {
        return .{};
    }
    pub fn initWithoutPanel(_: std.mem.Allocator, _: *text.Typesetter, _: *element.Element) !Profiler {
        return .{};
    }
    pub fn deinit(_: *Profiler) void {}
    pub fn toggle(_: *Profiler) void {}
    pub fn setVisible(_: *Profiler, _: bool) void {}
    pub fn setNotify(_: *Profiler, _: ?*const fn (?*anyopaque) void, _: ?*anyopaque) void {}
    pub fn setCloseWindow(_: *Profiler, _: ?*const fn (?*anyopaque) void, _: ?*anyopaque) void {}
    pub fn setStyleChange(_: *Profiler, _: ?*const fn (*element.Element, element.Change, ?*anyopaque) void, _: ?*anyopaque) void {}
    pub fn panelRoot(_: *const Profiler) ?*element.Element {
        return null;
    }
    pub fn copySelected(_: *Profiler) void {}
    pub fn begin(_: *Profiler, _: *const gpu.Renderer) void {}
    pub fn endFrame(_: *Profiler, _: bool) void {}
    pub fn recordLayout(_: *Profiler, _: i64, _: bool) void {}
    pub fn recordResize(_: *Profiler, _: i64) void {}
    pub fn paintedApp(_: *Profiler, _: i64) void {}
    pub fn setOverlayTime(_: *Profiler, _: i64) void {}
    pub fn markPartial(_: *Profiler) void {}
    pub fn sync(_: *Profiler, _: i64) bool {
        return false;
    }
    pub fn syncFallbackNeeded(_: *const Profiler, _: []const layout.Rect, _: i64) bool {
        return false;
    }
    pub fn animating(_: *const Profiler, _: i64) bool {
        return false;
    }
    pub fn needsRedraw(_: *const Profiler, _: i64) bool {
        return false;
    }
    pub fn box(_: *const Profiler) layout.Rect {
        return .{};
    }
    pub fn collectDirtyClips(_: *Profiler, _: *std.ArrayListUnmanaged(layout.Rect), _: std.mem.Allocator, _: bool, _: i64) void {}
    pub fn draw(_: *Profiler, _: *gpu.Renderer, _: *text.Typesetter, _: f32, _: f32, _: f32, _: i64) bool {
        return false;
    }
} else struct {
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

    fn collectElems(a: std.mem.Allocator, e: *element.Element, out: *std.ArrayListUnmanaged(*element.Element)) !void {
        try out.append(a, e);
        for (e.kids.items) |c| try collectElems(a, c, out);
    }

    const Desc = struct {
        name: []const u8,
        key: []const u8,
        value: []const u8,
        owned_val: ?[]u8 = null,
        kids: []const *element.Element,
    };

    fn describe(a: std.mem.Allocator, e: *const element.Element, is_root: bool, buf: []u8) Desc {
        if (e.kind == .text) {
            return .{ .name = "Text", .key = "text", .value = clipText(e.text, buf), .kids = &.{} };
        }
        if (e.kind == .image) {
            return .{ .name = "Image", .key = "src", .value = "", .kids = &.{} };
        }
        if (e.kind == .svg) {
            return .{ .name = "Svg", .key = "", .value = "", .kids = &.{} };
        }
        if (e.kind == .input_text) {
            return .{ .name = "InputText", .key = "value", .value = clipText(e.getValue(), buf), .kids = &.{} };
        }
        const name: []const u8 = if (is_root) "App" else if (e.kind == .button) "Button" else "Div";
        if (!is_root and e.kids.items.len == 1 and e.kids.items[0].kind == .text and e.kids.items[0].bindings.items.len == 0) {
            return .{ .name = name, .key = "text", .value = clipText(e.kids.items[0].text, buf), .kids = &.{} };
        }
        if (!is_root and e.bg_color.a > 0) {
            const hex = color.toHex(a, e.bg_color) catch null;
            if (hex) |h| {
                return .{ .name = name, .key = "bg", .value = h, .owned_val = h, .kids = e.kids.items };
            }
        }
        return .{ .name = name, .key = "", .value = "", .kids = e.kids.items };
    }

    fn clipText(s: []const u8, buf: []u8) []const u8 {
        var out_len: usize = 0;
        var in_space = true;
        var rune_count: usize = 0;
        var i: usize = 0;
        while (i < s.len) {
            const c = s[i];
            if (c == ' ' or c == '\t' or c == '\n' or c == '\r') {
                if (!in_space and out_len < buf.len) {
                    if (rune_count >= value_runes - 1) break;
                    buf[out_len] = ' ';
                    out_len += 1;
                    rune_count += 1;
                    in_space = true;
                }
                i += 1;
                continue;
            }
            in_space = false;
            const seq_len = std.unicode.utf8ByteSequenceLength(c) catch 1;
            const end = @min(i + seq_len, s.len);
            if (rune_count >= value_runes - 1) {
                const ell = "…";
                if (out_len + ell.len <= buf.len) {
                    @memcpy(buf[out_len .. out_len + ell.len], ell);
                    out_len += ell.len;
                }
                return buf[0..out_len];
            }
            if (out_len + (end - i) <= buf.len) {
                @memcpy(buf[out_len .. out_len + (end - i)], s[i..end]);
                out_len += end - i;
            }
            rune_count += 1;
            i = end;
        }
        while (out_len > 0 and buf[out_len - 1] == ' ') out_len -= 1;
        return buf[0..out_len];
    }

    fn addRows(self: *Profiler, e: *element.Element, depth: usize, is_root: bool) !void {
        var tmp: [128]u8 = undefined;
        const desc = describe(self.a, e, is_root, &tmp);
        defer if (desc.owned_val) |ov| self.a.free(ov);

        var collapsed: ?*element.Element = null;
        if (!is_root and e.kind != .text and e.kind != .image and e.kids.items.len == 1 and
            e.kids.items[0].kind == .text and e.kids.items[0].bindings.items.len == 0)
        {
            collapsed = e.kids.items[0];
        }
        try self.rows.append(self.a, .{
            .el = e,
            .collapsed_text = collapsed,
            .depth = depth,
        });
        for (desc.kids) |k| try self.addRows(k, depth + 1, false);
    }

    fn panelRowLabel(self: *Profiler, row: TreeRow) ![]u8 {
        var value_buf: [128]u8 = undefined;
        const desc = describe(self.a, row.el, row.el == self.app_root, &value_buf);
        defer if (desc.owned_val) |value| self.a.free(value);
        var line_buf: [panel_label_capacity]u8 = undefined;
        const line = if (desc.key.len == 0)
            desc.name
        else
            try std.fmt.bufPrint(&line_buf, "{s} {s}=\"{s}\"", .{ desc.name, desc.key, desc.value });
        return self.a.dupe(u8, line);
    }

    const DynamicLabel = struct {
        source: *element.Element,
        name: []const u8,
        key: []const u8,
    };

    fn dynamicLabel(row: TreeRow, is_root: bool) ?DynamicLabel {
        if (row.el.kind == .text) return .{ .source = row.el, .name = "Text", .key = "text" };
        if (row.el.kind == .input_text) return .{ .source = row.el, .name = "InputText", .key = "value" };
        if (row.collapsed_text) |source| {
            return .{
                .source = source,
                .name = if (is_root) "App" else if (row.el.kind == .button) "Button" else "Div",
                .key = "text",
            };
        }
        return null;
    }

    fn refreshPanelLabels(state: *PanelState, now_ns: i64) void {
        if (state.last_label_refresh_ns != 0 and now_ns - state.last_label_refresh_ns < label_refresh_ns) return;
        state.last_label_refresh_ns = now_ns;
        for (state.rows) |*row| {
            const source = row.dynamic_source orelse continue;
            var value_buf: [128]u8 = undefined;
            const value = clipText(source.getValue(), &value_buf);
            var line_buf: [panel_label_capacity]u8 = undefined;
            const line = std.fmt.bufPrint(&line_buf, "{s} {s}=\"{s}\"", .{
                row.dynamic_name,
                row.dynamic_key,
                value,
            }) catch continue;
            const current = row.label_store.get();
            if (std.mem.eql(u8, current, line)) continue;
            const next = 1 - row.active_label;
            @memcpy(row.label_buffers[next][0..line.len], line);
            row.active_label = next;
            row.label_store.set(row.label_buffers[next][0..line.len]);
        }
    }

    fn buildPanel(self: *Profiler) !void {
        const a = self.a;
        const row_count = self.rows.items.len;
        const state = try a.create(PanelState);
        state.* = .{
            .a = a,
            .visible = public_ui.stores(bool, a, false),
            .selected_index = public_ui.stores(usize, a, 0),
            .hovered_index = public_ui.stores(usize, a, 0),
            .page = public_ui.stores(usize, a, 1),
            .hint_visible = public_ui.stores(bool, a, true),
            .copied = public_ui.stores(bool, a, false),
            .copy_failed = public_ui.stores(bool, a, false),
            .style_error = public_ui.stores(bool, a, false),
            .rows = &.{},
            .page_count = @max(1, (row_count + panel_page_size - 1) / panel_page_size),
        };
        state.style_fields = .{
            .{ .state = state, .field = .background },
            .{ .state = state, .field = .text_color },
            .{ .state = state, .field = .font_size },
            .{ .state = state, .field = .radius },
        };
        var state_owned = true;
        errdefer if (state_owned) state.deinit();
        state.rows = try a.alloc(PanelRow, row_count);

        for (self.rows.items, 0..) |tree_row, index| {
            const label = try self.panelRowLabel(tree_row);
            defer a.free(label);
            const label_len = @min(label.len, panel_label_capacity);
            const dynamic = dynamicLabel(tree_row, tree_row.el == self.app_root);
            state.rows[index] = .{
                .state = state,
                .el = tree_row.el,
                .index = index,
                .depth = tree_row.depth,
                .label_buffers = undefined,
                .active_label = 0,
                .label_store = public_ui.stores([]const u8, a, ""),
                .dynamic_source = if (dynamic) |value| value.source else null,
                .dynamic_name = if (dynamic) |value| value.name else "",
                .dynamic_key = if (dynamic) |value| value.key else "",
                .visible = public_ui.stores(bool, a, index < panel_page_size),
                .selected = public_ui.stores(bool, a, false),
            };
            @memcpy(state.rows[index].label_buffers[0][0..label_len], label[0..label_len]);
            state.rows[index].label_store.set(state.rows[index].label_buffers[0][0..label_len]);
            state.rows_initialized += 1;
        }

        const panel = try public_ui.div(a);
        var panel_owned = true;
        errdefer if (panel_owned) destroyElement(a, panel);
        _ = panel.wFull().hScreen().flexCol().bg(col_panel).borderLeft(1, col_panel_border);

        const header = try public_ui.div(a);
        panel.add(header);
        _ = header.wFull().h(public_ui.px(52)).flex().itemsCenter().with(.{ .justify = .space_between }).px(14).border(1, col_panel_border);

        const title = try public_ui.textNode(a, "COMPONENTES");
        _ = title.fontSize(13).colorHex(0xF2F4F8);
        header.add(title);

        const close = try public_ui.button(a, "×");
        _ = close.w(public_ui.px(28)).h(public_ui.px(28)).rounded(6).colorHex(0xAAB1BD)
            .hover_of(&.{ .{ .bg = public_ui.rgb(col_panel_hover) }, .{ .color = public_ui.rgb(0xFFFFFF) } })
            .on_click_fn(closePanel, state);
        header.add(close);

        const status = try public_ui.div(a);
        _ = status.wFull().h(public_ui.px(36)).px(14).flex().itemsCenter();
        panel.add(status);

        const hint = try public_ui.textNode(a, "Pasa el cursor · clic para seleccionar");
        _ = hint.fontSize(11).colorHex(0x9BA3B2);
        status.add(hint);
        try public_ui.displayStore(a, hint, &state.hint_visible, .flex, .none);

        const copied = try public_ui.textNode(a, "Código Zig copiado");
        _ = copied.fontSize(11).colorHex(0x78C9FF);
        status.add(copied);
        try public_ui.displayStore(a, copied, &state.copied, .flex, .none);

        const copy_failed = try public_ui.textNode(a, "No se pudo copiar");
        _ = copy_failed.fontSize(11).colorHex(0xFF8F8F);
        status.add(copy_failed);
        try public_ui.displayStore(a, copy_failed, &state.copy_failed, .flex, .none);

        const style_error = try public_ui.textNode(a, "Valor de estilo inválido");
        _ = style_error.fontSize(11).colorHex(0xFF8F8F);
        status.add(style_error);
        try public_ui.displayStore(a, style_error, &state.style_error, .flex, .none);

        const editor = try public_ui.div(a);
        _ = editor.wFull().h(public_ui.px(166)).flexCol().gap(4).px(12).py(7);
        panel.add(editor);

        const editor_title = try public_ui.textNode(a, "ESTILOS EN VIVO");
        _ = editor_title.h(public_ui.px(18)).fontSize(10).colorHex(0x9BA3B2);
        editor.add(editor_title);

        const field_names = [_][]const u8{ "Fondo", "Texto", "Tamaño", "Radio" };
        const field_hints = [_][]const u8{ "#RRGGBB", "#RRGGBB", "px", "px" };
        for (0..state.style_inputs.len) |index| {
            const field_row = try public_ui.div(a);
            _ = field_row.wFull().h(public_ui.px(28)).flex().itemsCenter().with(.{ .justify = .space_between }).gap(8);
            editor.add(field_row);

            const field_name = try public_ui.textNode(a, field_names[index]);
            _ = field_name.w(public_ui.px(72)).fontSize(11).colorHex(0xC6CCD6);
            field_row.add(field_name);

            const input = try public_ui.inputText(a);
            _ = input.multiline(false).rows(1).w(public_ui.px(112)).h(public_ui.px(25))
                .px(7).rounded(4).bg(0x22252D).colorHex(0xF2F4F8).fontSize(11)
                .placeholder(field_hints[index]).placeholderColorHex(0x6E7685)
                .on_change_fn(styleInputChanged, &state.style_fields[index]);
            field_row.add(input);
            state.style_inputs[index] = input;
        }

        const list = try public_ui.div(a);
        _ = list.flex1().wFull().flexCol().gap(2).px(8);
        panel.add(list);

        for (state.rows) |*row| {
            const row_button = try public_ui.button(a, "");
            _ = row_button.wFull().h(public_ui.px(26)).flexShrink(0).with(.{ .justify = .start }).itemsCenter()
                .padding(.{ .top = 0, .right = 8, .bottom = 0, .left = 8 + @as(f32, @floatFromInt(@min(row.depth, @as(usize, 12)))) * 11 })
                .rounded(5).colorHex(0xD5DAE3)
                .hover_of(&.{.{ .bg = public_ui.rgb(col_panel_hover) }})
                .active_of(&.{.{ .bg = public_ui.rgb(0x303743) }})
                .on_click_fn(selectPanelRow, row)
                .on_hover_fn(hoverPanelRow, row);
            list.add(row_button);

            const selected_bg = try public_ui.div(a);
            row_button.add(selected_bg);
            _ = selected_bg.absolute().inset(0).z(-1).rounded(5).bg(col_panel_selected);
            try public_ui.displayStore(a, selected_bg, &row.selected, .block, .none);

            const marker = try public_ui.div(a);
            row_button.add(marker);
            _ = marker.w(public_ui.px(3)).h(public_ui.px(14)).rounded(2).bg(0x78C9FF);
            try public_ui.displayStore(a, marker, &row.selected, .flex, .none);

            const label = try public_ui.textStore([]const u8, a, &row.label_store, "", "");
            _ = label.flex1().fontSize(12).colorHex(0xD5DAE3);
            row_button.add(label);
            try public_ui.displayStore(a, row_button, &row.visible, .flex, .none);
        }

        const footer = try public_ui.div(a);
        _ = footer.wFull().h(public_ui.px(50)).flex().itemsCenter().with(.{ .justify = .space_between }).px(12).border(1, col_panel_border);
        panel.add(footer);

        const previous = try public_ui.button(a, "Anterior");
        _ = previous.px(9).py(5).rounded(5).colorHex(0xC6CCD6)
            .hover_of(&.{.{ .bg = public_ui.rgb(col_panel_hover) }})
            .on_click_fn(previousPage, state);
        footer.add(previous);

        const next = try public_ui.button(a, "Siguiente");
        _ = next.px(9).py(5).rounded(5).colorHex(0xC6CCD6)
            .hover_of(&.{.{ .bg = public_ui.rgb(col_panel_hover) }})
            .on_click_fn(nextPage, state);
        footer.add(next);

        const page_label = try public_ui.textStore(usize, a, &state.page, "Página ", "");
        _ = page_label.fontSize(11).colorHex(0x9BA3B2);
        footer.add(page_label);

        panel.free_measure_ctx = destroyPanelState;
        panel.node.measure_ctx = state;
        self.panel_state = state;
        self.panel_root = panel;
        state_owned = false;
        panel_owned = false;
    }

    fn openCSV(self: *Profiler) void {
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

    fn logFrame(self: *Profiler, file: w.HANDLE, rec: *const FrameRec) void {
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

    fn updateInspectionState(self: *Profiler) void {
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

fn appendFmt(a: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), comptime fmt: []const u8, args: anytype) !void {
    const value = try std.fmt.allocPrint(a, fmt, args);
    defer a.free(value);
    try out.appendSlice(a, value);
}

fn appendFloat(a: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), value: f32) !void {
    try appendFmt(a, out, "{d:.6}", .{value});
}

fn appendColor(a: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), value: color.Rgba) !void {
    try out.appendSlice(a, ".{ .r = ");
    try appendFloat(a, out, value.r);
    try out.appendSlice(a, ", .g = ");
    try appendFloat(a, out, value.g);
    try out.appendSlice(a, ", .b = ");
    try appendFloat(a, out, value.b);
    try out.appendSlice(a, ", .a = ");
    try appendFloat(a, out, value.a);
    try out.appendSlice(a, " }");
}

fn appendQuoted(a: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), value: []const u8) !void {
    try out.append(a, '"');
    for (value) |byte| {
        switch (byte) {
            '"' => try out.appendSlice(a, "\\\""),
            '\\' => try out.appendSlice(a, "\\\\"),
            '\n' => try out.appendSlice(a, "\\n"),
            '\r' => try out.appendSlice(a, "\\r"),
            '\t' => try out.appendSlice(a, "\\t"),
            0...8, 11...12, 14...31, 127 => {
                const digits = "0123456789ABCDEF";
                try out.appendSlice(a, "\\x");
                try out.append(a, digits[byte >> 4]);
                try out.append(a, digits[byte & 0x0F]);
            },
            else => try out.append(a, byte),
        }
    }
    try out.append(a, '"');
}

fn appendDim(a: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), value: ui_style.Dim) !void {
    try out.appendSlice(a, ".{ .unit = .");
    try out.appendSlice(a, @tagName(value.unit));
    try out.appendSlice(a, ", .v = ");
    try appendFloat(a, out, value.v);
    try out.appendSlice(a, ", .offset = ");
    try appendFloat(a, out, value.offset);
    try out.appendSlice(a, " }");
}

fn appendStyle(a: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), id: usize, value: ui_style.Style) !void {
    try appendFmt(a, out, "    _ = element_{d}.with(", .{id});
    try appendStyleValue(a, out, value);
    try out.appendSlice(a, ");\n");
}

fn appendStyleList(a: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), id: usize, method: []const u8, values: []const ui_style.Style) !void {
    if (values.len == 0) return;
    try appendFmt(a, out, "    _ = element_{d}.{s}(&.{{", .{ id, method });
    for (values, 0..) |value, index| {
        try out.appendSlice(a, "\n        ");
        try appendStyleValue(a, out, value);
        if (index + 1 < values.len) try out.append(a, ',');
    }
    try out.appendSlice(a, "\n    });\n");
}

fn appendStyleValue(a: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), value: ui_style.Style) !void {
    try out.appendSlice(a, ".{ .");
    switch (value) {
        .bg, .color, .placeholder_color, .scrollbar_color => |v| {
            const name = @tagName(std.meta.activeTag(value));
            try out.appendSlice(a, name);
            try out.appendSlice(a, " = ");
            try appendColor(a, out, v);
        },
        .font_size, .scale, .opacity, .gap, .top, .right, .bottom, .left, .inset, .flex_grow, .flex_shrink, .aspect_ratio => |v| {
            try out.appendSlice(a, @tagName(std.meta.activeTag(value)));
            try out.appendSlice(a, " = ");
            try appendFloat(a, out, v);
        },
        .font_weight => |v| {
            try out.appendSlice(a, "font_weight = ");
            try out.writer(a).print("{d}", .{v});
        },
        .line_height => |v| {
            try out.appendSlice(a, "line_height = .{ .kind = .");
            try out.appendSlice(a, @tagName(v.kind));
            try out.appendSlice(a, ", .v = ");
            try appendFloat(a, out, v.v);
            try out.appendSlice(a, " }");
        },
        .padding, .margin => |v| {
            try out.appendSlice(a, @tagName(std.meta.activeTag(value)));
            try out.appendSlice(a, " = .{ .top = ");
            try appendFloat(a, out, v.top);
            try out.appendSlice(a, ", .right = ");
            try appendFloat(a, out, v.right);
            try out.appendSlice(a, ", .bottom = ");
            try appendFloat(a, out, v.bottom);
            try out.appendSlice(a, ", .left = ");
            try appendFloat(a, out, v.left);
            try out.appendSlice(a, " }");
        },
        .display => |v| {
            try out.appendSlice(a, "display = .");
            if (v == .@"inline") {
                try out.appendSlice(a, "@\"inline\"");
            } else {
                try out.appendSlice(a, @tagName(v));
            }
        },
        .position => |v| {
            try out.appendSlice(a, "position = .");
            try out.appendSlice(a, @tagName(v));
        },
        .direction => |v| {
            try out.appendSlice(a, "direction = .");
            try out.appendSlice(a, @tagName(v));
        },
        .justify => |v| {
            try out.appendSlice(a, "justify = .");
            try out.appendSlice(a, @tagName(v));
        },
        .align_items => |v| {
            try out.appendSlice(a, "align_items = .");
            try out.appendSlice(a, @tagName(v));
        },
        .align_self => |v| {
            try out.appendSlice(a, "align_self = .");
            try out.appendSlice(a, @tagName(v));
        },
        .cursor => |v| {
            try out.appendSlice(a, "cursor = .");
            try out.appendSlice(a, @tagName(v));
        },
        .wrap, .pointer => |v| {
            try out.appendSlice(a, @tagName(std.meta.activeTag(value)));
            try appendFmt(a, out, " = {}", .{v});
        },
        .flex_basis, .width, .height, .min_width, .min_height, .max_width, .max_height => |v| {
            try out.appendSlice(a, @tagName(std.meta.activeTag(value)));
            try out.appendSlice(a, " = ");
            try appendDim(a, out, v);
        },
        .radius => |v| {
            try out.appendSlice(a, "radius = .{ .tl = ");
            try appendFloat(a, out, v.tl);
            try out.appendSlice(a, ", .tr = ");
            try appendFloat(a, out, v.tr);
            try out.appendSlice(a, ", .br = ");
            try appendFloat(a, out, v.br);
            try out.appendSlice(a, ", .bl = ");
            try appendFloat(a, out, v.bl);
            try out.appendSlice(a, " }");
        },
        .border, .border_left => |v| {
            try out.appendSlice(a, @tagName(std.meta.activeTag(value)));
            try out.appendSlice(a, " = .{ .width = ");
            try appendFloat(a, out, v.width);
            try out.appendSlice(a, ", .color = ");
            try appendColor(a, out, v.color);
            try out.appendSlice(a, " }");
        },
        .shadow => |v| {
            try out.appendSlice(a, "shadow = .{ .offset_x = ");
            try appendFloat(a, out, v.offset_x);
            try out.appendSlice(a, ", .offset_y = ");
            try appendFloat(a, out, v.offset_y);
            try out.appendSlice(a, ", .blur = ");
            try appendFloat(a, out, v.blur);
            try out.appendSlice(a, ", .spread = ");
            try appendFloat(a, out, v.spread);
            try out.appendSlice(a, ", .color = ");
            try appendColor(a, out, v.color);
            try out.appendSlice(a, " }");
        },
        .glass => |v| {
            try out.appendSlice(a, "glass = .{ .blur = ");
            try appendFloat(a, out, v.blur);
            try out.appendSlice(a, ", .specular = ");
            try appendFloat(a, out, v.specular);
            try out.appendSlice(a, " }");
        },
        .outline => |v| {
            try out.appendSlice(a, "outline = .{ .width = ");
            try appendFloat(a, out, v.width);
            try out.appendSlice(a, ", .color = ");
            try appendColor(a, out, v.color);
            try out.appendSlice(a, " }");
        },
        .pos => |v| {
            try out.appendSlice(a, "pos = .{ .x = ");
            try appendFloat(a, out, v.x);
            try out.appendSlice(a, ", .y = ");
            try appendFloat(a, out, v.y);
            try out.appendSlice(a, " }");
        },
        .z => |v| {
            try out.appendSlice(a, "z = ");
            if (v) |z| try appendFmt(a, out, "{d}", .{z}) else try out.appendSlice(a, "null");
        },
    }
    try out.appendSlice(a, " }");
}

fn appendElement(a: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), e: *element.Element, next_id: *usize) !usize {
    const id = next_id.*;
    next_id.* += 1;
    try appendFmt(a, out, "    const element_{d} = try ui.", .{id});
    switch (e.kind) {
        .div => try out.appendSlice(a, "div(a)"),
        .button => try out.appendSlice(a, "button(a, \"\")"),
        .text => {
            try out.appendSlice(a, "textNode(a, ");
            try appendQuoted(a, out, e.getValue());
            try out.append(a, ')');
        },
        .input_text => try out.appendSlice(a, "inputText(a)"),
        .image, .svg => {
            try out.appendSlice(a, if (e.kind == .svg) "svg(a, " else "image(a, ");
            const source = if (e.media_state) |ms| ms.source else "";
            try appendQuoted(a, out, source);
            try out.append(a, ')');
        },
        .canvas => try out.appendSlice(a, "canvas(a)"),
    }
    try out.appendSlice(a, ";\n");
    for (e.base.items) |base_style| try appendStyle(a, out, id, base_style);
    try appendStyleList(a, out, id, "hover_of", e.hover.items);
    try appendStyleList(a, out, id, "focus_of", e.focus.items);
    try appendStyleList(a, out, id, "focus_within_of", e.focus_within.items);
    try appendStyleList(a, out, id, "active_of", e.active.items);
    if (e.kind == .input_text) {
        try appendFmt(a, out, "    _ = element_{d}.value(", .{id});
        try appendQuoted(a, out, e.getValue());
        try out.appendSlice(a, ");\n");
    }
    for (e.kids.items) |child| {
        const child_id = try appendElement(a, out, child, next_id);
        try appendFmt(a, out, "    element_{d}.add(element_{d});\n", .{ id, child_id });
    }
    return id;
}

fn elementZigSource(a: std.mem.Allocator, root: *element.Element) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a,
        \\const std = @import("std");
        \\const ui = @import("motor").ui;
        \\
        \\pub fn component(a: std.mem.Allocator) !*ui.Element {
        \\
    );
    var next_id: usize = 0;
    const root_id = try appendElement(a, &out, root, &next_id);
    try appendFmt(a, &out, "    return element_{d};\n}}\n", .{root_id});
    return out.toOwnedSlice(a);
}

test "selected component serializes its styles and escaped child text" {
    const a = std.testing.allocator;
    const root = try element.Element.create(a, .div);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.bg(0x191919);
    _ = root.hover_of(&.{.{ .bg = element.hexColor(0xFFFFFF) }});
    const child = try element.Element.create(a, .text);
    child.text = "copied \"text\"\n";
    root.add(child);

    const source = try elementZigSource(a, root);
    defer a.free(source);

    try std.testing.expect(std.mem.indexOf(u8, source, "const element_0 = try ui.div(a);") != null);
    try std.testing.expect(std.mem.indexOf(u8, source, ".bg = .{ .r = ") != null);
    try std.testing.expect(std.mem.indexOf(u8, source, ".hover_of(&.{") != null);
    try std.testing.expect(std.mem.indexOf(u8, source, "copied \\\"text\\\"\\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, source, "element_0.add(element_1);") != null);
}
