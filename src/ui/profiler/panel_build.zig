const std = @import("std");
const element = @import("../element.zig");
const public_ui = @import("../primitives.zig");
const color = @import("../color.zig");
const panel_state_impl = @import("panel_state.zig");
const constants = @import("constants.zig");
const enabled = @import("enabled.zig");
const TreeRow = panel_state_impl.TreeRow;
const PanelRow = panel_state_impl.PanelRow;
const PanelState = panel_state_impl.PanelState;
const destroyPanelState = panel_state_impl.destroyPanelState;
const destroyElement = panel_state_impl.destroyElement;
const closePanel = panel_state_impl.closePanel;
const previousPage = panel_state_impl.previousPage;
const nextPage = panel_state_impl.nextPage;
const selectPanelRow = panel_state_impl.selectPanelRow;
const styleInputChanged = panel_state_impl.styleInputChanged;
const hoverPanelRow = panel_state_impl.hoverPanelRow;
const label_refresh_ns = constants.label_refresh_ns;
const value_runes = constants.value_runes;
const panel_page_size = constants.panel_page_size;
const panel_label_capacity = constants.panel_label_capacity;
const col_panel = constants.col_panel;
const col_panel_hover = constants.col_panel_hover;
const col_panel_selected = constants.col_panel_selected;
const col_panel_border = constants.col_panel_border;
const Profiler = enabled.Profiler;

pub fn collectElems(a: std.mem.Allocator, e: *element.Element, out: *std.ArrayListUnmanaged(*element.Element)) !void {
    try out.append(a, e);
    for (e.kids.items) |c| try collectElems(a, c, out);
}

pub const Desc = struct {
    name: []const u8,
    key: []const u8,
    value: []const u8,
    owned_val: ?[]u8 = null,
    kids: []const *element.Element,
};

pub fn describe(a: std.mem.Allocator, e: *const element.Element, is_root: bool, buf: []u8) Desc {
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

pub fn clipText(s: []const u8, buf: []u8) []const u8 {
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

pub fn addRows(self: *Profiler, e: *element.Element, depth: usize, is_root: bool) !void {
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

pub fn panelRowLabel(self: *Profiler, row: TreeRow) ![]u8 {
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

pub const DynamicLabel = struct {
    source: *element.Element,
    name: []const u8,
    key: []const u8,
};

pub fn dynamicLabel(row: TreeRow, is_root: bool) ?DynamicLabel {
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

pub fn refreshPanelLabels(state: *PanelState, now_ns: i64) void {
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

pub fn buildPanel(self: *Profiler) !void {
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
