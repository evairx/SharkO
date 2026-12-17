const std = @import("std");
const element = @import("../element.zig");
const public_ui = @import("../primitives.zig");
const color = @import("../color.zig");
const constants = @import("constants.zig");
const panel_page_size = constants.panel_page_size;
const panel_label_capacity = constants.panel_label_capacity;

const StyleField = enum(usize) {
    background = 0,
    text_color = 1,
    font_size = 2,
    radius = 3,
};

pub const TreeRow = struct {
    el: *element.Element,
    collapsed_text: ?*element.Element,
    depth: usize,
};

pub const PanelRow = struct {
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

pub const PanelState = struct {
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

    pub fn setVisible(self: *PanelState, value: bool) void {
        self.visible.set(value);
        self.notify();
    }

    fn setPage(self: *PanelState, requested: usize) void {
        const page = std.math.clamp(requested, 1, self.page_count);
        self.page.set(page);
        for (self.rows) |*row| row.visible.set(row.index / panel_page_size + 1 == page);
    }

    pub fn deinit(self: *PanelState) void {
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

pub fn destroyPanelState(ctx: ?*anyopaque, _: std.mem.Allocator) void {
    const state: *PanelState = @ptrCast(@alignCast(ctx.?));
    state.deinit();
}

pub fn destroyElement(a: std.mem.Allocator, e: *element.Element) void {
    e.deinit();
    a.destroy(e);
}

pub fn closePanel(ctx: ?*anyopaque) void {
    const state: *PanelState = @ptrCast(@alignCast(ctx.?));
    state.setVisible(false);
    if (state.close_fn) |f| f(state.close_ctx);
}

pub fn previousPage(ctx: ?*anyopaque) void {
    const state: *PanelState = @ptrCast(@alignCast(ctx.?));
    const current = state.page.get();
    if (current > 1) state.setPage(current - 1);
}

pub fn nextPage(ctx: ?*anyopaque) void {
    const state: *PanelState = @ptrCast(@alignCast(ctx.?));
    const current = state.page.get();
    if (current < state.page_count) state.setPage(current + 1);
}

pub fn selectPanelRow(ctx: ?*anyopaque) void {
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

pub fn styleInputChanged(value: []const u8, ctx: ?*anyopaque) void {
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

pub fn hoverPanelRow(hovered: bool, ctx: ?*anyopaque) void {
    const row: *PanelRow = @ptrCast(@alignCast(ctx.?));
    if (hovered) {
        row.state.hovered_index.set(row.index + 1);
    } else if (row.state.hovered_index.get() == row.index + 1) {
        row.state.hovered_index.set(0);
    }
    row.state.notify();
}
