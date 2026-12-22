const std = @import("std");
const element = @import("../element.zig");
const color = @import("../color.zig");
const ui_style = @import("../style.zig");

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
            if (v.feather_x != 0) {
                try out.appendSlice(a, ", .feather_x = ");
                try appendFloat(a, out, v.feather_x);
            }
            if (v.bend != 0) {
                try out.appendSlice(a, ", .bend = ");
                try appendFloat(a, out, v.bend);
            }
            if (v.frost != 0) {
                try out.appendSlice(a, ", .frost = ");
                try appendFloat(a, out, v.frost);
            }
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

pub fn elementZigSource(a: std.mem.Allocator, root: *element.Element) ![]u8 {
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
