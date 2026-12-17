const std = @import("std");
const tw = @import("../tailwind.zig");
const syntax = @import("syntax.zig");
const writeFloat = syntax.writeFloat;

pub fn isHandledTextOverflow(is_textarea: bool, tok: []const u8) bool {
    return is_textarea and
        (std.mem.eql(u8, tok, "overflow-y-auto") or std.mem.eql(u8, tok, "overflow-auto"));
}

pub fn emitWidth(w: anytype, d: tw.DimVal) !void {
    switch (d) {
        .auto => try w.writeAll(".w(.{})"),
        .pct => |v| {
            if (v == 100) {
                try w.writeAll(".wFull()");
            } else {
                try w.writeAll(".w(ui.pct(");
                try writeFloat(w, v);
                try w.writeAll("))");
            }
        },
        .px => |v| {
            try w.writeAll(".w(ui.px(");
            try writeFloat(w, v);
            try w.writeAll("))");
        },
        .rem => |v| {
            try w.writeAll(".w(ui.rem(");
            try writeFloat(w, v);
            try w.writeAll("))");
        },
        .vw => |v| {
            try w.writeAll(".w(ui.vw(");
            try writeFloat(w, v);
            try w.writeAll("))");
        },
        .vh => |v| {
            try w.writeAll(".w(ui.vh(");
            try writeFloat(w, v);
            try w.writeAll("))");
        },
        .vh_offset => |v| {
            try w.writeAll(".w(ui.vh(");
            try writeFloat(w, v.percent);
            try w.writeAll(").offsetPx(");
            try writeFloat(w, v.px);
            try w.writeAll("))");
        },
    }
}

pub fn emitHeight(w: anytype, d: tw.DimVal) !void {
    switch (d) {
        .auto => try w.writeAll(".h(.{})"),
        .pct => |v| {
            if (v == 100) {
                try w.writeAll(".hFull()");
            } else {
                try w.writeAll(".h(ui.pct(");
                try writeFloat(w, v);
                try w.writeAll("))");
            }
        },
        .vh => |v| {
            if (v == 100) {
                try w.writeAll(".hScreen()");
            } else {
                try w.writeAll(".h(ui.vh(");
                try writeFloat(w, v);
                try w.writeAll("))");
            }
        },
        .px => |v| {
            try w.writeAll(".h(ui.px(");
            try writeFloat(w, v);
            try w.writeAll("))");
        },
        .rem => |v| {
            try w.writeAll(".h(ui.rem(");
            try writeFloat(w, v);
            try w.writeAll("))");
        },
        .vw => |v| {
            try w.writeAll(".h(ui.vw(");
            try writeFloat(w, v);
            try w.writeAll("))");
        },
        .vh_offset => |v| {
            try w.writeAll(".h(ui.vh(");
            try writeFloat(w, v.percent);
            try w.writeAll(").offsetPx(");
            try writeFloat(w, v.px);
            try w.writeAll("))");
        },
    }
}

pub fn emitStateList(w: anytype, items: []const tw.StateStyle) !void {
    for (items, 0..) |st, i| {
        if (i > 0) try w.writeAll(", ");
        switch (st) {
            .bg => |c| {
                try w.writeAll(".{ .bg = ");
                try emitColorExpr(w, c);
                try w.writeAll(" }");
            },
            .color => |c| {
                try w.writeAll(".{ .color = ");
                try emitColorExpr(w, c);
                try w.writeAll(" }");
            },
            .font_size => |fs| {
                try w.writeAll(".{ .font_size = ");
                try writeFloat(w, fs);
                try w.writeAll(" }");
            },
            .scale => |sc| {
                try w.writeAll(".{ .scale = ");
                try writeFloat(w, sc);
                try w.writeAll(" }");
            },
            .radius => |r| {
                try w.writeAll(".{ .radius = .{ .tl = ");
                try writeFloat(w, r.tl);
                try w.writeAll(", .tr = ");
                try writeFloat(w, r.tr);
                try w.writeAll(", .br = ");
                try writeFloat(w, r.br);
                try w.writeAll(", .bl = ");
                try writeFloat(w, r.bl);
                try w.writeAll(" } }");
            },
            .border => |b| {
                if (b.color.a == 0) {
                    try w.writeAll(".{ .border = .{ .width = ");
                    try writeFloat(w, b.width);
                    try w.writeAll(", .color = .{ .r = 0, .g = 0, .b = 0, .a = 0 } } }");
                } else {
                    try w.writeAll(".{ .border = ui.border(");
                    try writeFloat(w, b.width);
                    if (b.color.a == 255) {
                        try w.print(", 0x{X:0>6}) }}", .{b.color.toHex24()});
                    } else {
                        try w.print(", 0x{X:0>8}) }}", .{b.color.toHex32()});
                    }
                }
            },
            .outline => |o| {
                if (o.color.a == 0) {
                    try w.writeAll(".{ .outline = .{ .width = ");
                    try writeFloat(w, o.width);
                    try w.writeAll(", .color = .{ .r = 0, .g = 0, .b = 0, .a = 0 } } }");
                } else {
                    try w.writeAll(".{ .outline = ui.outline(");
                    try writeFloat(w, o.width);
                    if (o.color.a == 255) {
                        try w.print(", 0x{X:0>6}) }}", .{o.color.toHex24()});
                    } else {
                        try w.print(", 0x{X:0>8}) }}", .{o.color.toHex32()});
                    }
                }
            },
            .width => |d| {
                try w.writeAll(".{ .width = ");
                try emitDimExpr(w, d);
                try w.writeAll(" }");
            },
            .height => |d| {
                try w.writeAll(".{ .height = ");
                try emitDimExpr(w, d);
                try w.writeAll(" }");
            },
            .gap => |g| {
                try w.writeAll(".{ .gap = ");
                try writeFloat(w, g);
                try w.writeAll(" }");
            },
            .z => |zv| {
                if (zv) |n| {
                    try w.print(".{{ .z = {d} }}", .{n});
                } else {
                    try w.writeAll(".{ .z = null }");
                }
            },
            .cursor => |c| {
                try w.print(".{{ .cursor = .{s} }}", .{@tagName(c)});
            },
            .display => |d| {
                if (d == .@"inline") {
                    try w.writeAll(".{ .display = .@\"inline\" }");
                } else {
                    try w.print(".{{ .display = .{s} }}", .{@tagName(d)});
                }
            },
        }
    }
}

pub fn emitColorExpr(w: anytype, c: tw.ColorVal) !void {
    if (c.a == 0) {
        try w.writeAll(".{ .r = 0, .g = 0, .b = 0, .a = 0 }");
    } else if (c.a == 255) {
        try w.print("ui.rgb(0x{X:0>6})", .{c.toHex24()});
    } else {
        try w.print("ui.rgba(0x{X:0>8})", .{c.toHex32()});
    }
}

pub fn emitDimExpr(w: anytype, d: tw.DimVal) !void {
    switch (d) {
        .auto => try w.writeAll(".{}"),
        .px => |v| {
            try w.writeAll("ui.px(");
            try writeFloat(w, v);
            try w.writeAll(")");
        },
        .pct => |v| {
            try w.writeAll("ui.pct(");
            try writeFloat(w, v);
            try w.writeAll(")");
        },
        .rem => |v| {
            try w.writeAll("ui.rem(");
            try writeFloat(w, v);
            try w.writeAll(")");
        },
        .vw => |v| {
            try w.writeAll("ui.vw(");
            try writeFloat(w, v);
            try w.writeAll(")");
        },
        .vh => |v| {
            try w.writeAll("ui.vh(");
            try writeFloat(w, v);
            try w.writeAll(")");
        },
        .vh_offset => |v| {
            try w.writeAll("ui.vh(");
            try writeFloat(w, v.percent);
            try w.writeAll(").offsetPx(");
            try writeFloat(w, v.px);
            try w.writeAll(")");
        },
    }
}
