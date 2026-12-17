const tw = @import("../tailwind.zig");
const syntax = @import("syntax.zig");
const style_expr = @import("style_expr.zig");
const codegen = @import("../codegen.zig");
const emitWidth = style_expr.emitWidth;
const emitHeight = style_expr.emitHeight;
const emitStateList = style_expr.emitStateList;
const emitDimExpr = style_expr.emitDimExpr;
const writeFloat = syntax.writeFloat;
const Generator = codegen.Generator;

pub fn emitStyleChain(self: *Generator, ps: *const tw.ParsedStyle) !void {
    const w = self.writer();

    if (ps.position) |pos| {
        switch (pos) {
            .static => try w.writeAll(".static()"),
            .relative => try w.writeAll(".relative()"),
            .absolute => try w.writeAll(".absolute()"),
            .fixed => try w.writeAll(".fixed()"),
            .sticky => try w.writeAll(".sticky()"),
        }
    }
    if (ps.top != null and ps.right != null and ps.bottom != null and ps.left != null and
        ps.top.? == ps.right.? and ps.top.? == ps.bottom.? and ps.top.? == ps.left.?)
    {
        try w.writeAll(".inset(");
        try writeFloat(w, ps.top.?);
        try w.writeAll(")");
    } else {
        if (ps.top != null and ps.bottom != null and ps.top.? == ps.bottom.?) {
            try w.writeAll(".insetY(");
            try writeFloat(w, ps.top.?);
            try w.writeAll(")");
        } else {
            if (ps.top) |v| {
                try w.writeAll(".top(");
                try writeFloat(w, v);
                try w.writeAll(")");
            }
            if (ps.bottom) |v| {
                try w.writeAll(".bottom(");
                try writeFloat(w, v);
                try w.writeAll(")");
            }
        }
        if (ps.left != null and ps.right != null and ps.left.? == ps.right.?) {
            try w.writeAll(".insetX(");
            try writeFloat(w, ps.left.?);
            try w.writeAll(")");
        } else {
            if (ps.left) |v| {
                try w.writeAll(".left(");
                try writeFloat(w, v);
                try w.writeAll(")");
            }
            if (ps.right) |v| {
                try w.writeAll(".right(");
                try writeFloat(w, v);
                try w.writeAll(")");
            }
        }
    }

    if (ps.has_z) {
        if (ps.z) |zv| {
            try w.print(".z({d})", .{zv});
        } else {
            try w.writeAll(".zAuto()");
        }
    }

    if (ps.width) |wd| try emitWidth(w, wd);
    if (ps.height) |ht| try emitHeight(w, ht);
    if (ps.min_width) |d| {
        try w.writeAll(".minW(");
        try emitDimExpr(w, d);
        try w.writeAll(")");
    }
    if (ps.min_height) |d| {
        try w.writeAll(".minH(");
        try emitDimExpr(w, d);
        try w.writeAll(")");
    }
    if (ps.max_width) |d| {
        try w.writeAll(".maxW(");
        try emitDimExpr(w, d);
        try w.writeAll(")");
    }
    if (ps.max_height) |d| {
        try w.writeAll(".maxH(");
        try emitDimExpr(w, d);
        try w.writeAll(")");
    }
    if (ps.aspect_ratio) |ratio| {
        try w.writeAll(".aspectRatio(");
        try writeFloat(w, ratio);
        try w.writeAll(")");
    }
    if (ps.shadow_2xl) {
        try w.writeAll(".with(.{ .shadow = .{ .offset_x = 0, .offset_y = 25, .blur = 50, .spread = -12, .color = ui.rgba(0x40000000) } })");
    }

    const is_flex_1 = (ps.flex_grow != null and ps.flex_grow.? == 1) and
        (ps.flex_shrink != null and ps.flex_shrink.? == 1) and
        (ps.flex_basis != null and ps.flex_basis.? == .pct and ps.flex_basis.?.pct == 0);
    if (is_flex_1) {
        try w.writeAll(".flex1()");
    } else {
        if (ps.flex_grow) |g| {
            try w.writeAll(".flexGrow(");
            try writeFloat(w, g);
            try w.writeAll(")");
        }
        if (ps.flex_shrink) |sh| {
            try w.writeAll(".flexShrink(");
            try writeFloat(w, sh);
            try w.writeAll(")");
        }
        if (ps.flex_basis) |fb| {
            try w.writeAll(".flexBasis(");
            try emitDimExpr(w, fb);
            try w.writeAll(")");
        }
    }

    if (ps.display == .flex and ps.direction == .column) {
        try w.writeAll(".flexCol()");
    } else {
        if (ps.display) |d| {
            switch (d) {
                .block => try w.writeAll(".with(.{ .display = .block })"),
                .flex => try w.writeAll(".flex()"),
                .none => try w.writeAll(".hiddenOf()"),
                .@"inline" => try w.writeAll(".with(.{ .display = .@\"inline\" })"),
            }
        }
        if (ps.direction) |dir| {
            switch (dir) {
                .row => try w.writeAll(".with(.{ .direction = .row })"),
                .column => try w.writeAll(".with(.{ .direction = .column })"),
            }
        }
    }
    if (ps.wrap) |wr| {
        try w.print(".with(.{{ .wrap = {} }})", .{wr});
    }
    if (ps.justify) |j| {
        switch (j) {
            .center => try w.writeAll(".justifyCenter()"),
            else => try w.print(".with(.{{ .justify = .{s} }})", .{@tagName(j)}),
        }
    }
    if (ps.align_items) |ai| {
        switch (ai) {
            .center => try w.writeAll(".itemsCenter()"),
            .start => try w.writeAll(".itemsStart()"),
            else => try w.print(".with(.{{ .align_items = .{s} }})", .{@tagName(ai)}),
        }
    }
    if (ps.align_self) |as| {
        try w.print(".with(.{{ .align_self = .{s} }})", .{@tagName(as)});
    }

    if (ps.gap) |g| {
        try w.writeAll(".gap(");
        try writeFloat(w, g);
        try w.writeAll(")");
    }
    if (ps.has_padding) {
        const p = ps.padding;
        if (p.top == p.right and p.top == p.bottom and p.top == p.left) {
            try w.writeAll(".p(");
            try writeFloat(w, p.top);
            try w.writeAll(")");
        } else if (p.top == p.bottom and p.left == p.right) {
            if (p.top == 0) {
                try w.writeAll(".px(");
                try writeFloat(w, p.left);
                try w.writeAll(")");
            } else if (p.left == 0) {
                try w.writeAll(".py(");
                try writeFloat(w, p.top);
                try w.writeAll(")");
            } else {
                try w.writeAll(".py(");
                try writeFloat(w, p.top);
                try w.writeAll(").px(");
                try writeFloat(w, p.left);
                try w.writeAll(")");
            }
        } else {
            try w.writeAll(".p4(");
            try writeFloat(w, p.top);
            try w.writeAll(", ");
            try writeFloat(w, p.right);
            try w.writeAll(", ");
            try writeFloat(w, p.bottom);
            try w.writeAll(", ");
            try writeFloat(w, p.left);
            try w.writeAll(")");
        }
    }
    if (ps.has_margin) {
        const m = ps.margin;
        if (m.right == 0 and m.bottom == 0 and m.left == 0 and m.top != 0) {
            try w.writeAll(".mt(");
            try writeFloat(w, m.top);
            try w.writeAll(")");
        } else if (m.top == 0 and m.right == 0 and m.left == 0 and m.bottom != 0) {
            try w.writeAll(".mb(");
            try writeFloat(w, m.bottom);
            try w.writeAll(")");
        } else {
            try w.writeAll(".margin(.{ .top = ");
            try writeFloat(w, m.top);
            try w.writeAll(", .right = ");
            try writeFloat(w, m.right);
            try w.writeAll(", .bottom = ");
            try writeFloat(w, m.bottom);
            try w.writeAll(", .left = ");
            try writeFloat(w, m.left);
            try w.writeAll(" })");
        }
    }

    if (ps.has_radius) {
        const r = ps.radius;
        if (r.tl == r.tr and r.tl == r.br and r.tl == r.bl) {
            if (r.tl == 6) {
                try w.writeAll(".roundedMd()");
            } else {
                try w.writeAll(".rounded(");
                try writeFloat(w, r.tl);
                try w.writeAll(")");
            }
        } else {
            try w.writeAll(".with(.{ .radius = .{ .tl = ");
            try writeFloat(w, r.tl);
            try w.writeAll(", .tr = ");
            try writeFloat(w, r.tr);
            try w.writeAll(", .br = ");
            try writeFloat(w, r.br);
            try w.writeAll(", .bl = ");
            try writeFloat(w, r.bl);
            try w.writeAll(" } })");
        }
    }

    if (ps.bg) |c| {
        if (c.a == 0) {
            try w.writeAll(".bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 })");
        } else if (c.a == 255) {
            try w.print(".bg(0x{X:0>6})", .{c.toHex24()});
        } else {
            try w.print(".bg(0x{X:0>8})", .{c.toHex32()});
        }
    }
    if (ps.color) |c| {
        if (c.a == 0) {
            try w.writeAll(".colorOf(.{ .r = 0, .g = 0, .b = 0, .a = 0 })");
        } else if (c.a == 255) {
            try w.print(".colorHex(0x{X:0>6})", .{c.toHex24()});
        } else {
            try w.print(".colorHex(0x{X:0>8})", .{c.toHex32()});
        }
    }
    if (ps.placeholder_color) |c| {
        if (c.a == 0) {
            try w.writeAll(".placeholderColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 })");
        } else if (c.a == 255) {
            try w.print(".placeholderColorHex(0x{X:0>6})", .{c.toHex24()});
        } else {
            try w.print(".placeholderColorHex(0x{X:0>8})", .{c.toHex32()});
        }
    }
    if (ps.font_size) |fs| {
        try w.writeAll(".fontSize(");
        try writeFloat(w, fs);
        try w.writeAll(")");
    }
    if (ps.line_height) |lh| {
        switch (lh) {
            .mult => |m| {
                try w.writeAll(".lineHeightMul(");
                try writeFloat(w, m);
                try w.writeAll(")");
            },
            .px => |px| {
                try w.writeAll(".lineHeightPx(");
                try writeFloat(w, px);
                try w.writeAll(")");
            },
        }
    }
    if (ps.scrollbar_color) |c| {
        if (c.a == 255) {
            try w.print(".scrollbarColorHex(0x{X:0>6})", .{c.toHex24()});
        } else if (c.a > 0) {
            try w.print(".scrollbarColorHex(0x{X:0>8})", .{c.toHex32()});
        }
    }
    if (ps.scale) |sc| {
        try w.writeAll(".scaleBy(");
        try writeFloat(w, sc);
        try w.writeAll(")");
    }
    if ((ps.border_color != null and ps.border_left_width == null) or
        (ps.border_width != null and ps.border_width.? > 0))
    {
        const bw = ps.border_width orelse 1;
        const bc = ps.border_color orelse tw.ColorVal.fromHex24(0xE5E7EB);
        if (bc.a == 0) {
            try w.writeAll(".borderColor(");
            try writeFloat(w, bw);
            try w.writeAll(", .{ .r = 0, .g = 0, .b = 0, .a = 0 })");
        } else if (bc.a == 255) {
            try w.writeAll(".border(");
            try writeFloat(w, bw);
            try w.print(", 0x{X:0>6})", .{bc.toHex24()});
        } else {
            try w.writeAll(".border(");
            try writeFloat(w, bw);
            try w.print(", 0x{X:0>8})", .{bc.toHex32()});
        }
    }
    if (ps.border_left_width) |blw| {
        const bc = ps.border_color orelse tw.ColorVal.fromHex24(0xE5E7EB);
        if (bc.a == 0) {
            try w.writeAll(".with(.{ .border_left = .{ .width = ");
            try writeFloat(w, blw);
            try w.writeAll(", .color = .{ .r = 0, .g = 0, .b = 0, .a = 0 } } })");
        } else if (bc.a == 255) {
            try w.writeAll(".borderLeft(");
            try writeFloat(w, blw);
            try w.print(", 0x{X:0>6})", .{bc.toHex24()});
        } else {
            try w.writeAll(".borderLeft(");
            try writeFloat(w, blw);
            try w.print(", 0x{X:0>8})", .{bc.toHex32()});
        }
    }
    if (ps.outline_color != null or (ps.outline_width != null and ps.outline_width.? > 0)) {
        const ow = ps.outline_width orelse 1;
        const oc = ps.outline_color orelse tw.ColorVal.fromHex24(0xE5E7EB);
        if (oc.a == 0) {
            try w.writeAll(".with(.{ .outline = .{ .width = ");
            try writeFloat(w, ow);
            try w.writeAll(", .color = .{ .r = 0, .g = 0, .b = 0, .a = 0 } } })");
        } else if (oc.a == 255) {
            try w.writeAll(".outline(");
            try writeFloat(w, ow);
            try w.print(", 0x{X:0>6})", .{oc.toHex24()});
        } else {
            try w.writeAll(".outline(");
            try writeFloat(w, ow);
            try w.print(", 0x{X:0>8})", .{oc.toHex32()});
        }
    }
    if (ps.cursor) |cur| {
        switch (cur) {
            .pointer => try w.writeAll(".cursorPointer()"),
            .grab => try w.writeAll(".cursorGrab()"),
            .grabbing => try w.writeAll(".cursorGrabbing()"),
            .default => try w.writeAll(".with(.{ .cursor = .default })"),
        }
    }

    if (ps.hover.items.len > 0) {
        try w.writeAll(".hover_of(&.{ ");
        try emitStateList(w, ps.hover.items);
        try w.writeAll(" })");
    }
    if (ps.focus.items.len > 0) {
        try w.writeAll(".focus_of(&.{ ");
        try emitStateList(w, ps.focus.items);
        try w.writeAll(" })");
    }
    if (ps.focus_within.items.len > 0) {
        try w.writeAll(".focus_within_of(&.{ ");
        try emitStateList(w, ps.focus_within.items);
        try w.writeAll(" })");
    }
    if (ps.active.items.len > 0) {
        try w.writeAll(".active_of(&.{ ");
        try emitStateList(w, ps.active.items);
        try w.writeAll(" })");
    }
}
