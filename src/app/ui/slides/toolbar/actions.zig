const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const ops = motor.deck.ops;
const state = @import("../state.zig");
const text_layout = @import("../text_layout.zig");
const edit = @import("../text_edit/edit.zig");
const keys = @import("../input/keys.zig");
const palette = @import("palette.zig");

const SlidesState = state.SlidesState;

pub const Menu = enum(u8) { none, fill, text, border };

pub const Pick = struct {
    s: *SlidesState,
    i: u8 = 0,
};

pub fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

fn pickOf(ctx: ?*anyopaque) *Pick {
    return @ptrCast(@alignCast(ctx.?));
}

fn refit(s: *SlidesState) void {
    const sl = s.slide() orelse return;
    for (s.sel.items) |id| {
        const e = sl.find(id) orelse continue;
        switch (e.body) {
            .text => |*t| if (t.auto_height) text_layout.fitHeight(s, e),
            .table => text_layout.fitHeight(s, e),
            else => {},
        }
    }
}

fn range(s: *SlidesState) ?[2]u32 {
    const f = s.editing orelse return null;
    return f.range();
}

pub fn summary(s: *SlidesState) ops.StyleSummary {
    const sl = s.slide() orelse return .{};
    if (s.editingText()) |t| {
        const f = s.editing.?;
        const r = f.range();
        if (r[0] == r[1]) {
            const st = f.pending orelse ops.styleAt(t, f.caret);
            return .{ .font = st.font, .size = st.size, .bold = st.bold, .italic = st.italic, .underline = st.underline, .strike = st.strike, .color = st.color };
        }
        return ops.summary(t, r[0], r[1]);
    }
    return ops.textSummary(sl, s.sel.items);
}

pub fn style(s: *SlidesState, change: ops.StyleChange) void {
    const sl = s.slide() orelse return;
    if (s.editingText()) |t| {
        const f = &s.editing.?;
        const r = f.range();
        if (r[0] == r[1]) {
            var st = f.pending orelse ops.styleAt(t, f.caret);
            switch (change) {
                .font => |v| st.font = v,
                .size => |v| st.size = v,
                .bold => |v| st.bold = v,
                .italic => |v| st.italic = v,
                .underline => |v| st.underline = v,
                .strike => |v| st.strike = v,
                .color => |v| st.color = v,
                .spacing => |v| st.spacing = v,
            }
            f.pending = st;
            s.selectionChanged();
            return;
        }
        s.record(state.editKey("bar-style", f.id));
        ops.applyStyle(s.a, t, r[0], r[1], change) catch return;
        edit.finish(s);
        return;
    }
    if (s.sel.items.len == 0) return;
    s.record(state.editKey("bar-style", s.sel.items[0]));
    ops.applyTextStyle(s.a, sl, s.sel.items, change) catch return;
    refit(s);
    s.changed();
}

fn toggle(s: *SlidesState, comptime field: []const u8) void {
    const sum = summary(s);
    const now = !(@field(sum, field) orelse false);
    style(s, @unionInit(ops.StyleChange, field, now));
}

pub fn onBold(ctx: ?*anyopaque) void {
    toggle(of(ctx), "bold");
}

pub fn onItalic(ctx: ?*anyopaque) void {
    toggle(of(ctx), "italic");
}

pub fn onUnderline(ctx: ?*anyopaque) void {
    toggle(of(ctx), "underline");
}

const sizes = [_]f32{ 8, 10, 12, 14, 16, 18, 20, 24, 28, 32, 36, 40, 48, 56, 64, 72, 88, 96, 120 };

fn stepSize(s: *SlidesState, up: bool) void {
    const cur = summary(s).size orelse 24;
    var next = cur;
    if (up) {
        next = sizes[sizes.len - 1];
        for (sizes) |v| if (v > cur + 0.01) {
            next = v;
            break;
        };
    } else {
        next = sizes[0];
        var i: usize = sizes.len;
        while (i > 0) {
            i -= 1;
            if (sizes[i] < cur - 0.01) {
                next = sizes[i];
                break;
            }
        }
    }
    style(s, .{ .size = next });
}

pub fn onBigger(ctx: ?*anyopaque) void {
    stepSize(of(ctx), true);
}

pub fn onSmaller(ctx: ?*anyopaque) void {
    stepSize(of(ctx), false);
}

fn setAlign(s: *SlidesState, v: model.Align) void {
    const sl = s.slide() orelse return;
    if (s.sel.items.len == 0) return;
    s.record(state.editKey("bar-align", 0));
    ops.setAlign(sl, s.sel.items, v);
    s.changed();
}

pub fn onAlign(ctx: ?*anyopaque) void {
    const p = pickOf(ctx);
    setAlign(p.s, @enumFromInt(p.i));
}

pub fn listNow(s: *SlidesState) model.ListKind {
    const sl = s.slide() orelse return .none;
    for (s.sel.items) |id| {
        const e = sl.find(id) orelse continue;
        switch (e.body) {
            .text => |*t| return t.list,
            else => {},
        }
    }
    return .none;
}

pub fn alignNow(s: *SlidesState) model.Align {
    const sl = s.slide() orelse return .left;
    for (s.sel.items) |id| {
        const e = sl.find(id) orelse continue;
        switch (e.body) {
            .text => |*t| return t.@"align",
            .table => |*tb| if (tb.cells.items.len > 0) return tb.cells.items[0].text.@"align",
            else => {},
        }
    }
    return .left;
}

fn setList(s: *SlidesState, v: model.ListKind) void {
    const sl = s.slide() orelse return;
    if (s.sel.items.len == 0) return;
    const next: model.ListKind = if (listNow(s) == v) .none else v;
    s.record(state.editKey("bar-list", 0));
    ops.setList(sl, s.sel.items, next);
    refit(s);
    s.changed();
}

pub fn onBullets(ctx: ?*anyopaque) void {
    setList(of(ctx), .bullet);
}

pub fn onNumbers(ctx: ?*anyopaque) void {
    setList(of(ctx), .number);
}

pub fn onFront(ctx: ?*anyopaque) void {
    _ = keys.run(of(ctx), .{ .order = .front });
}

pub fn onBack(ctx: ?*anyopaque) void {
    _ = keys.run(of(ctx), .{ .order = .back });
}

pub fn onDuplicate(ctx: ?*anyopaque) void {
    _ = keys.run(of(ctx), .duplicate);
}

pub fn onDelete(ctx: ?*anyopaque) void {
    const s = of(ctx);
    s.stopEditing();
    _ = keys.run(s, .delete);
}

fn uniformLine(s: *SlidesState) model.Line {
    const sl = s.slide() orelse return .{};
    for (s.sel.items) |id| {
        const e = sl.find(id) orelse continue;
        if (e.borders.uniform()) |l| {
            if (l.visible()) return l;
        }
    }
    return .{};
}

pub fn applyColor(s: *SlidesState, menu: Menu, argb: u32) void {
    const sl = s.slide() orelse return;
    switch (menu) {
        .none => {},
        .text => style(s, .{ .color = if (argb == 0) 0xFF0F172A else argb }),
        .fill => {
            if (s.sel.items.len == 0) return;
            s.record(state.editKey("bar-fill", 0));
            for (s.sel.items) |id| {
                const e = sl.find(id) orelse continue;
                switch (e.body) {
                    .svg => |*v| v.color = if (argb == 0) 0xFF0F172A else argb,
                    .table => |*tb| {
                        if (s.editing) |f| {
                            if (f.cell) |c| {
                                if (c.r < tb.rows and c.c < tb.cols) {
                                    tb.cell(c.r, c.c).fill = argb;
                                    continue;
                                }
                            }
                        }
                        e.fill = if (argb == 0) .none else .{ .solid = argb };
                    },
                    else => e.fill = if (argb == 0) .none else .{ .solid = argb },
                }
            }
            s.changed();
        },
        .border => {
            if (s.sel.items.len == 0) return;
            var l = uniformLine(s);
            if (argb == 0) {
                l.width = 0;
            } else {
                l.color = argb;
                if (l.width <= 0) l.width = 2;
            }
            s.record(state.editKey("bar-border", 0));
            ops.setBorder(sl, s.sel.items, null, l);
            s.changed();
        },
    }
}

pub fn applyGradient(s: *SlidesState, i: usize) void {
    const sl = s.slide() orelse return;
    if (s.sel.items.len == 0 or i >= palette.gradients.len) return;
    const g = palette.gradients[i];
    s.record(state.editKey("bar-grad", 0));
    for (s.sel.items) |id| {
        const e = sl.find(id) orelse continue;
        if (e.body == .svg) continue;
        const angle: f32 = switch (e.fill) {
            .gradient => |old| old.angle,
            else => 135,
        };
        e.fill = .{ .gradient = model.Gradient.two(g[0], g[1], angle) };
    }
    s.changed();
}

pub fn turnGradient(s: *SlidesState) void {
    const sl = s.slide() orelse return;
    s.record(state.editKey("bar-turn", 0));
    var any = false;
    for (s.sel.items) |id| {
        const e = sl.find(id) orelse continue;
        switch (e.fill) {
            .gradient => |*g| {
                if (g.kind == .radial) {
                    g.kind = .linear;
                    g.angle = 0;
                } else if (g.angle >= 315) {
                    g.kind = .radial;
                } else g.angle = @mod(g.angle + 45, 360);
                any = true;
            },
            else => {},
        }
    }
    if (any) s.changed();
}

pub fn applyWidth(s: *SlidesState, i: usize) void {
    const sl = s.slide() orelse return;
    if (s.sel.items.len == 0 or i >= palette.widths.len) return;
    var l = uniformLine(s);
    l.width = palette.widths[i];
    if ((l.color >> 24) == 0) l.color = 0xFF0F172A;
    s.record(state.editKey("bar-width", 0));
    ops.setBorder(sl, s.sel.items, null, l);
    s.changed();
}
