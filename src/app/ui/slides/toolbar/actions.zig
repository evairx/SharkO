const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const ops = motor.deck.ops;
const state = @import("../state.zig");
const text_layout = @import("../text_layout.zig");
const edit = @import("../text_edit/edit.zig");
const keys = @import("../input/keys.zig");
const files = @import("../shell/files.zig");

const SlidesState = state.SlidesState;
const BarState = @import("state.zig").BarState;

pub fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

pub fn single(s: *SlidesState) ?*model.Element {
    if (s.sel.items.len != 1) return null;
    const sl = s.slide() orelse return null;
    return sl.find(s.sel.items[0]);
}

fn refit(s: *SlidesState) void {
    const sl = s.slide() orelse return;
    for (s.sel.items) |id| {
        const e = sl.find(id) orelse continue;
        switch (e.body) {
            .text => |*t| if (t.auto_height or t.auto_width) text_layout.fit(s, e),
            .table => text_layout.fit(s, e),
            else => {},
        }
    }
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

pub fn toggle(s: *SlidesState, comptime field: []const u8) void {
    const now = !(@field(summary(s), field) orelse false);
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

pub fn sizeNow(s: *SlidesState) f32 {
    return summary(s).size orelse 16;
}

pub fn setSize(s: *SlidesState, v: f32) void {
    style(s, .{ .size = std.math.clamp(@round(v), 1, 500) });
}

pub fn setFont(s: *SlidesState, name: []const u8) void {
    style(s, .{ .font = model.FontName.of(name) });
}

pub fn textColor(s: *SlidesState) u32 {
    return summary(s).color orelse 0xFF0F172A;
}

fn textOf(e: *model.Element) ?*model.Text {
    return switch (e.body) {
        .text => |*t| t,
        else => null,
    };
}

pub fn listNow(s: *SlidesState) model.ListKind {
    const e = single(s) orelse return .none;
    const t = textOf(e) orelse return .none;
    return t.list;
}

pub fn setList(s: *SlidesState, v: model.ListKind) void {
    const sl = s.slide() orelse return;
    if (s.sel.items.len == 0) return;
    s.record(state.editKey("bar-list", 0));
    ops.setList(sl, s.sel.items, v);
    refit(s);
    s.changed();
}

pub fn alignNow(s: *SlidesState) model.Align {
    if (s.editingText()) |t| return t.@"align";
    const e = single(s) orelse return .left;
    return switch (e.body) {
        .text => |*t| t.@"align",
        .table => |*tb| if (tb.cells.items.len > 0) tb.cells.items[0].text.@"align" else .left,
        else => .left,
    };
}

pub fn setAlign(s: *SlidesState, v: model.Align) void {
    const sl = s.slide() orelse return;
    if (s.sel.items.len == 0) return;
    s.record(state.editKey("bar-align", 0));
    if (s.editingText()) |t| {
        t.@"align" = v;
    } else ops.setAlign(sl, s.sel.items, v);
    s.changed();
}

fn linkRange(s: *SlidesState, t: *const model.Text) [2]u32 {
    if (s.editing) |f| {
        const r = f.range();
        if (r[0] != r[1]) return r;
    }
    return .{ 0, @intCast(t.str().len) };
}

pub fn linkNow(s: *SlidesState) ?[]const u8 {
    const e = single(s) orelse return null;
    const t = textOf(e) orelse return null;
    const r = linkRange(s, t);
    return ops.linkAt(t, r[0]);
}

pub fn setLink(s: *SlidesState, url: []const u8) void {
    const e = single(s) orelse return;
    const t = textOf(e) orelse return;
    const r = linkRange(s, t);
    if (r[0] == r[1]) return;
    s.record(state.editKey("bar-link", e.id));
    ops.setLink(s.a, t, r[0], r[1], std.mem.trim(u8, url, " \t")) catch return;
    s.changed();
}

pub fn layerNum(s: *SlidesState) usize {
    const sl = s.slide() orelse return 1;
    if (s.sel.items.len == 0) return 1;
    for (sl.elements.items, 0..) |*e, i| if (e.id == s.sel.items[0]) return i + 1;
    return 1;
}

pub fn order(s: *SlidesState, o: ops.Order) void {
    _ = keys.run(s, .{ .order = o });
}

pub fn svgColor(s: *SlidesState) u32 {
    const e = single(s) orelse return 0xFF35547E;
    return switch (e.body) {
        .svg => |*v| v.color,
        else => 0xFF35547E,
    };
}

pub fn setSvgColor(s: *SlidesState, c: u32) void {
    const sl = s.slide() orelse return;
    s.record(state.editKey("bar-svg-color", 0));
    ops.setSvgColor(sl, s.sel.items, c);
    s.changed();
}

pub fn elemW(s: *SlidesState) f32 {
    const e = single(s) orelse return 24;
    return e.w;
}

pub fn setSvgSize(s: *SlidesState, v: f32) void {
    const e = single(s) orelse return;
    const nw = std.math.clamp(@round(v), 1, 1280);
    if (e.w <= 0) return;
    const ratio = e.h / e.w;
    s.record(state.editKey("bar-svg-size", e.id));
    const cx = e.x + e.w / 2;
    const cy = e.y + e.h / 2;
    e.w = nw;
    e.h = nw * ratio;
    e.x = cx - e.w / 2;
    e.y = cy - e.h / 2;
    s.changed();
}

pub fn fillNow(s: *SlidesState) model.Fill {
    const e = single(s) orelse return .none;
    return e.fill;
}

pub fn setFill(s: *SlidesState, fill: model.Fill) void {
    const sl = s.slide() orelse return;
    s.record(state.editKey("bar-fill", 0));
    ops.setFill(sl, s.sel.items, fill);
    s.changed();
}

pub fn sideOf(i: u8) ?model.Side {
    return switch (i) {
        1 => .top,
        2 => .right,
        3 => .bottom,
        4 => .left,
        else => null,
    };
}

pub fn lineNow(s: *SlidesState, side: ?model.Side) model.Line {
    const e = single(s) orelse return .{};
    if (side) |sd| return e.borders.side(sd);
    if (e.borders.uniform()) |l| return l;
    for (e.borders.sides) |l| if (l.visible()) return l;
    return e.borders.sides[0];
}

pub fn defaultSide(s: *SlidesState) u8 {
    const e = single(s) orelse return 0;
    if (e.borders.uniform() != null) return 0;
    var n: u8 = 0;
    var last: u8 = 0;
    for (e.borders.sides, 0..) |l, i| {
        if (l.visible()) {
            n += 1;
            last = @intCast(i + 1);
        }
    }
    return if (n == 1) last else 0;
}

pub fn setLine(s: *SlidesState, side: ?model.Side, line: model.Line) void {
    const sl = s.slide() orelse return;
    s.record(state.editKey("bar-border", 0));
    ops.setBorder(sl, s.sel.items, side, line);
    s.changed();
}

pub fn radiiNow(s: *SlidesState) model.Radii {
    const e = single(s) orelse return .{};
    return e.radii;
}

pub fn setRadii(s: *SlidesState, r: model.Radii) void {
    const sl = s.slide() orelse return;
    s.record(state.editKey("bar-radius", 0));
    ops.setRadii(sl, s.sel.items, r);
    s.changed();
}

fn cellRef(s: *SlidesState, tb: *const model.Table) ?ops.CellRef {
    const f = s.editing orelse return null;
    const c = f.cell orelse return null;
    if (c.r >= tb.rows or c.c >= tb.cols) return null;
    return c;
}

pub fn cellFill(s: *SlidesState) u32 {
    const e = single(s) orelse return 0;
    const tb = switch (e.body) {
        .table => |*t| t,
        else => return 0,
    };
    const c = cellRef(s, tb) orelse return if (tb.cells.items.len > 0) tb.cells.items[0].fill else 0;
    return tb.cell(c.r, c.c).fill;
}

pub fn setCellFill(s: *SlidesState, argb: u32) void {
    const e = single(s) orelse return;
    const tb = switch (e.body) {
        .table => |*t| t,
        else => return,
    };
    s.record(state.editKey("bar-cell", e.id));
    if (cellRef(s, tb)) |c| {
        tb.cell(c.r, c.c).fill = argb;
    } else for (tb.cells.items) |*c| {
        c.fill = argb;
    }
    s.changed();
}

pub fn addRows(s: *SlidesState, count: u16) void {
    const e = single(s) orelse return;
    const tb = switch (e.body) {
        .table => |*t| t,
        else => return,
    };
    const at: usize = if (cellRef(s, tb)) |c| c.r + 1 else tb.rows;
    s.record(state.editKey("bar-rows", e.id));
    ops.tableInsertRows(s.a, tb, at, std.math.clamp(count, 1, 50)) catch return;
    text_layout.fit(s, e);
    s.changed();
}

pub fn deleteRow(s: *SlidesState) void {
    const e = single(s) orelse return;
    const tb = switch (e.body) {
        .table => |*t| t,
        else => return,
    };
    const c = cellRef(s, tb) orelse return;
    if (tb.rows <= 1) return;
    var total: f32 = 0;
    for (tb.row_h.items) |h| total += h;
    const share = if (total > 0) tb.row_h.items[c.r] / total else 0;
    s.record(state.editKey("bar-del-row", e.id) +% s.revision);
    e.h = @max(20, e.h - e.h * share);
    ops.tableDeleteRow(s.a, tb, c.r);
    text_layout.fit(s, e);
    s.startEditing(e.id, .{ .r = @min(c.r, tb.rows - 1), .c = c.c }, 0);
    s.changed();
}

pub fn cellDeletable(s: *SlidesState) ?ops.Box {
    const e = single(s) orelse return null;
    if (e.rot != 0) return null;
    const tb = switch (e.body) {
        .table => |*t| t,
        else => return null,
    };
    const c = cellRef(s, tb) orelse return null;
    if (tb.rows <= 1) return null;
    return ops.tableCellBox(e, c.r, c.c);
}

pub fn remove(s: *SlidesState) void {
    if (s.editing != null) s.stopEditing();
    _ = keys.run(s, .delete);
    s.selectionChanged();
}

pub fn shapeKind(s: *SlidesState) ?model.ShapeKind {
    const e = single(s) orelse return null;
    return switch (e.body) {
        .shape => |k| k,
        else => null,
    };
}

/// True when the selected element (or every selected one) is locked.
pub fn lockedNow(s: *SlidesState) bool {
    const sl = s.slide() orelse return false;
    if (s.sel.items.len == 0) return false;
    for (s.sel.items) |id| {
        const e = sl.find(id) orelse continue;
        if (!e.locked) return false;
    }
    return true;
}

/// Locks the selection, or unlocks it when it is all locked (Figma's
/// Ctrl+Shift+L). A locked element cannot be moved, resized, rotated,
/// edited or deleted until it is unlocked.
pub fn toggleLock(s: *SlidesState) void {
    const sl = s.slide() orelse return;
    if (s.sel.items.len == 0) return;
    const lock = !lockedNow(s);
    if (lock and s.editing != null) s.stopEditing();
    s.record(state.editKey("bar-lock", 0));
    ops.setLocked(sl, s.sel.items, lock);
    s.changed();
}

/// The current slide's background as a fill (an image shows as none).
pub fn slideFill(s: *SlidesState) model.Fill {
    const sl = s.slide() orelse return .none;
    return switch (s.doc.background(sl)) {
        .solid => |c| .{ .solid = c },
        .gradient => |g| .{ .gradient = g },
        .theme => .{ .solid = s.doc.theme.bg },
        .image => .none,
    };
}

pub fn slideImage(s: *SlidesState) bool {
    const sl = s.slide() orelse return false;
    return sl.bg == .image;
}

/// Sets the current slide's background. A clear color goes back to the
/// theme's background.
pub fn setSlideFill(s: *SlidesState, fill: model.Fill) void {
    const sl = s.slide() orelse return;
    s.record(state.editKey("bar-slide-bg", 0));
    sl.bg = switch (fill) {
        .none => .theme,
        .solid => |c| if ((c >> 24) == 0) .theme else .{ .solid = c | 0xFF000000 },
        .gradient => |g| .{ .gradient = g },
    };
    s.changed();
}

/// Gives every slide the current slide's background.
pub fn backgroundToAll(s: *SlidesState) void {
    const sl = s.slide() orelse return;
    const bg = sl.bg;
    s.record(0);
    for (s.doc.slides.items) |*o| o.bg = bg;
    s.changed();
}

pub fn pickBackgroundImage(s: *SlidesState) void {
    files.pickBackground(s);
}

/// The selected SVG's line thickness (its viewBox units): the one set in
/// the editor, else the markup's own (0 when it has no lines). The markup is
/// parsed only when its source changed.
pub fn svgStrokeNow(s: *SlidesState, b: *BarState) f32 {
    const e = single(s) orelse return 0;
    const sv = switch (e.body) {
        .svg => |*v| v,
        else => return 0,
    };
    if (sv.strokeSet()) return sv.stroke_width;
    const key = std.hash.Wyhash.hash(0x57e0, sv.source.items) | 1;
    if (b.svg_stroke_key != key) {
        b.svg_stroke_key = key;
        b.svg_stroke_markup = 0;
        if (motor.svg.parse(s.a, sv.source.items)) |parsed| {
            var doc = parsed;
            defer doc.deinit();
            b.svg_stroke_markup = motor.svg.strokeWidthOf(&doc) orelse 0;
        } else |_| {}
    }
    return b.svg_stroke_markup;
}

/// Sets the selected SVGs' line thickness (viewBox units).
pub fn setSvgStroke(s: *SlidesState, v: f32) void {
    const sl = s.slide() orelse return;
    s.record(state.editKey("bar-svg-stroke", 0));
    ops.setSvgStrokeWidth(sl, s.sel.items, std.math.clamp(v, 0, ops.max_svg_stroke));
    s.changed();
}
