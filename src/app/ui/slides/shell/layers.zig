//! Layers ("Capas"), as in Photoshop: the elements of the slide from the
//! front (top row) to the back, each with a small picture of itself. A click
//! selects it (Shift adds), dragging a row changes its place in the stack, the
//! eye on the right hides or shows it and the lock locks or unlocks it. Opens
//! from the presentation's pill in the top bar and drops down under it.

const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const model = motor.deck.model;
const ops = motor.deck.ops;
const w32 = motor.win32;
const fx = @import("../../fx.zig");
const kit = @import("../kit.zig");
const anchor = @import("anchor.zig");
const insert = @import("insert.zig");
const paint = @import("../paint.zig");
const element = @import("../paint/element.zig");
const gfx = @import("../toolbar/gfx.zig");
const icons = @import("../toolbar/icons.zig");
const theme = @import("../toolbar/theme.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

pub const panel_w: f32 = 272;
pub const row_h: f32 = 44;
pub const max_rows: usize = 8;
const thumb_x: f32 = 8;
const thumb_w: f32 = 44;
const thumb_h: f32 = 30;
const name_x: f32 = thumb_x + thumb_w + 10;
const lock_w: f32 = 30;
const eye_w: f32 = 28;
const drag_start: f32 = 5;
const wheel_step: f32 = 44;

const row_sel_bg: u32 = 0x3338BDF8;
const row_hover_bg: u32 = 0x14FFFFFF;
const thumb_bg: u32 = 0xFFF4F8FB;
const thumb_ring: u32 = 0x40FFFFFF;
const thumb_ring_sel: u32 = 0xFF38BDF8;
const drop_line: u32 = 0xFF38BDF8;
const lock_hover_bg: u32 = 0x26FFFFFF;

const Hit = union(enum) { none, row: usize, eye: usize, lock: usize };

pub const Layers = struct {
    open: ui.Store(bool) = undefined,
    list_h: ui.Store(f32) = undefined,
    count: ui.Store([]const u8) = undefined,
    count_text: kit.Label = .{},
    anchor: anchor.Anchor = .{},
    keep: bool = false,
    /// A press on the list is under way: the stage's click for it comes
    /// before the list sees the release and must not close the panel.
    pressing: bool = false,
    hits: gfx.Hits = .{},
    hover: ?[2]f32 = null,
    press: ?usize = null,
    press_y: f32 = 0,
    dragging: bool = false,
    drag_y: f32 = 0,
    scroll: f32 = 0,
    view_w: f32 = panel_w - 20,
    view_h: f32 = row_h,
    seen_n: usize = std.math.maxInt(usize),
    inited: bool = false,

    pub fn init(self: *Layers, a: std.mem.Allocator) void {
        self.* = .{ .inited = true };
        self.open = ui.Store(bool).init(a, false);
        self.list_h = ui.Store(f32).init(a, row_h);
        self.count = ui.Store([]const u8).init(a, "");
        self.anchor.init(a);
    }

    pub fn deinit(self: *Layers) void {
        if (!self.inited) return;
        self.anchor.deinit();
        self.count.deinit();
        self.list_h.deinit();
        self.open.deinit();
        self.inited = false;
    }

    pub fn close(self: *Layers) bool {
        if (!self.inited) return false;
        if (self.keep) {
            self.keep = false;
            return false;
        }
        if (self.pressing) return false;
        if (!self.open.get()) return false;
        self.open.set(false);
        return true;
    }
};

fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

pub fn button(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const l = &s.frame.layers;
    const b = try kit.pillIcon(a, kit.svg_decks, &l.open);
    _ = kit.act(b, onToggle, s);
    if (s.canvas) |c| _ = b.focusTo(c);
    l.anchor.button = b;
    return kit.tipBelow(a, s, b, "Capas de la diapositiva", &l.open);
}

pub fn build(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const l = &s.frame.layers;
    const head_text = try kit.caption(a, "Capas");
    const count = try ui.textStore([]const u8, a, &l.count, "", "");
    _ = count.fontSize(11).fontWeight(700).colorHex(kit.label);
    const head = try ui.div(a);
    _ = head.wFull().flex().itemsCenter().with(.{ .justify = .space_between }).children(&.{ head_text, count });
    const canvas = try ui.canvas(a);
    _ = canvas.wFull().flexShrink(0).cursorPointer()
        .paintCanvasText(paintList, s, true)
        .on_pointer_move_fn(onMove, s)
        .on_hover_fn(onHover, s)
        .textSink(.{ .on_input = onInput, .on_pointer = onPointer, .on_wheel = onWheel, .on_focus = onFocus, .ctx = s });
    if (s.canvas) |c| _ = canvas.focusTo(c);
    try ui.heightStore(a, canvas, &l.list_h);
    const hint = try ui.textNode(a, "Arrastra una capa para cambiar su orden");
    _ = hint.fontSize(11).colorHex(kit.label);
    const pop = try kit.darkShell(a);
    _ = pop.w(ui.px(panel_w)).p(10).flex().flexCol().gap(8).children(&.{ head, canvas, hint })
        .on_click_fn(onKeep, s);
    _ = try fx.presence(a, pop, &l.open, .flex, kit.panel_in);
    const wrap = try ui.div(a);
    _ = wrap.absolute().left(0).top(0).z(30).flex().passThrough().children(&.{pop});
    try l.anchor.bindMenu(a, wrap);
    return wrap;
}

/// Every frame: the list's height follows the number of elements.
pub fn tick(s: *SlidesState) void {
    const l = &s.frame.layers;
    if (!l.inited) return;
    l.anchor.tick();
    const n = if (s.slide()) |sl| sl.elements.items.len else 0;
    if (n == l.seen_n) return;
    l.seen_n = n;
    const rows: f32 = @floatFromInt(@max(1, @min(n, max_rows)));
    l.list_h.set(rows * row_h);
    switch (n) {
        0 => l.count_text.copy(&l.count, "Vacía"),
        1 => l.count_text.copy(&l.count, "1 elemento"),
        else => l.count_text.print(&l.count, "{d} elementos", .{n}),
    }
}

fn onToggle(ctx: ?*anyopaque) void {
    const s = of(ctx);
    const l = &s.frame.layers;
    l.keep = true;
    s.frame.insert.shapes_open.set(false);
    s.frame.qr.open.set(false);
    s.frame.export_menu.open.set(false);
    l.scroll = 0;
    l.open.set(!l.open.get());
}

fn onKeep(ctx: ?*anyopaque) void {
    of(ctx).frame.layers.keep = true;
}

fn elementCount(s: *SlidesState) usize {
    return if (s.slide()) |sl| sl.elements.items.len else 0;
}

fn rowTop(l: *const Layers, d: usize) f32 {
    return @as(f32, @floatFromInt(d)) * row_h - l.scroll;
}

fn maxScroll(l: *const Layers, n: usize) f32 {
    return @max(@as(f32, @floatFromInt(n)) * row_h - l.view_h, 0);
}

/// Row `d` counts from the top (the front); the slide keeps its elements
/// back to front.
fn elementIndex(n: usize, d: usize) usize {
    return n - 1 - d;
}

fn hitAt(s: *SlidesState, x: f32, y: f32) Hit {
    const l = &s.frame.layers;
    const n = elementCount(s);
    if (x < 0 or x > l.view_w or y < 0 or y > l.view_h) return .none;
    const raw = (y + l.scroll) / row_h;
    if (raw < 0) return .none;
    const d: usize = @intFromFloat(@floor(raw));
    if (d >= n) return .none;
    if (x >= l.view_w - lock_w - 4) return .{ .lock = d };
    if (x >= l.view_w - lock_w - eye_w - 4) return .{ .eye = d };
    return .{ .row = d };
}

/// The gap a dragged row would drop into (0 = above the first row).
pub fn dropSlot(n: usize, y: f32, scroll: f32) usize {
    const raw = (y + scroll + row_h / 2) / row_h;
    if (raw <= 0) return 0;
    return @min(@as(usize, @intFromFloat(@floor(raw))), n);
}

/// Moves the element shown in row `from` to the gap `slot` (both counted
/// from the top). Returns false when nothing moves.
pub fn moveRow(items: []model.Element, from: usize, slot: usize) bool {
    const n = items.len;
    if (from >= n) return false;
    var to = @min(slot, n);
    if (to > from) to -= 1;
    if (to == from) return false;
    const fi = elementIndex(n, from);
    const ti = elementIndex(n, to);
    if (fi < ti) {
        std.mem.rotate(model.Element, items[fi .. ti + 1], 1);
    } else {
        std.mem.rotate(model.Element, items[ti .. fi + 1], fi - ti);
    }
    return true;
}

fn onMove(x: f32, y: f32, ctx: ?*anyopaque) bool {
    of(ctx).frame.layers.hover = .{ x, y };
    return true;
}

fn onHover(hovered: bool, ctx: ?*anyopaque) void {
    if (!hovered) of(ctx).frame.layers.hover = null;
}

fn onFocus(_: bool, _: ?*anyopaque) void {}

fn onInput(_: motor.window.InputEvent, _: ?*anyopaque) void {}

fn onWheel(notches: f32, ctx: ?*anyopaque) void {
    const s = of(ctx);
    const l = &s.frame.layers;
    l.scroll = std.math.clamp(l.scroll - notches * wheel_step, 0, maxScroll(l, elementCount(s)));
    s.touch();
}

fn onPointer(kind: ui.TextPointerKind, x: f32, y: f32, shift: bool, _: u8, ctx: ?*anyopaque) void {
    const s = of(ctx);
    const l = &s.frame.layers;
    l.hover = .{ x, y };
    const sl = s.slide() orelse return;
    const n = sl.elements.items.len;
    switch (kind) {
        .down => {
            l.pressing = true;
            l.keep = false;
            switch (hitAt(s, x, y)) {
                .none => {},
                .eye => |d| {
                    const e = &sl.elements.items[elementIndex(n, d)];
                    s.record(0);
                    if (!e.hidden and s.isSelected(e.id)) {
                        if (s.editing != null) s.stopEditing();
                        s.toggle(e.id);
                    }
                    ops.setHidden(sl, &.{e.id}, !e.hidden);
                    s.changed();
                },
                .lock => |d| {
                    const e = &sl.elements.items[elementIndex(n, d)];
                    s.record(0);
                    ops.setLocked(sl, &.{e.id}, !e.locked);
                    s.changed();
                },
                .row => |d| {
                    const id = sl.elements.items[elementIndex(n, d)].id;
                    l.press = d;
                    l.press_y = y;
                    l.dragging = false;
                    if (s.editing != null) s.stopEditing();
                    s.bg_open = false;
                    if (shift) s.toggle(id) else s.selectOnly(id);
                },
            }
        },
        .drag => if (l.press != null) {
            if (!l.dragging and @abs(y - l.press_y) > drag_start) l.dragging = true;
            if (l.dragging) {
                l.drag_y = y;
                if (y < 12) l.scroll = @max(l.scroll - 6, 0);
                if (y > l.view_h - 12) l.scroll = @min(l.scroll + 6, maxScroll(l, n));
            }
        },
        .up => {
            if (l.press) |from| {
                if (l.dragging) {
                    const slot = dropSlot(n, y, l.scroll);
                    var to = slot;
                    if (to > from) to -= 1;
                    if (to != from) {
                        s.record(0);
                        _ = moveRow(sl.elements.items, from, slot);
                        s.changed();
                    }
                }
            }
            l.press = null;
            l.dragging = false;
            l.pressing = false;
        },
    }
    s.touch();
}

fn kindName(e: *const model.Element) []const u8 {
    return switch (e.body) {
        .text => "Texto",
        .shape => |k| insert.shapeName(k),
        .image => "Imagen",
        .svg => "Gráfico SVG",
        .table => "Tabla",
    };
}

/// The row's title: a text box's first line, otherwise what it is.
fn rowTitle(e: *const model.Element) []const u8 {
    switch (e.body) {
        .text => |*t| {
            const all = std.mem.trim(u8, t.text.items, " \t\r\n");
            const line = all[0 .. std.mem.indexOfScalar(u8, all, '\n') orelse all.len];
            const clean = std.mem.trim(u8, line, " \t\r");
            if (clean.len == 0) return "Texto vacío";
            if (!std.unicode.utf8ValidateSlice(clean)) return "Texto";
            return clean;
        },
        else => return kindName(e),
    }
}

/// A small picture of the element itself, fitted into the row's thumbnail.
fn thumb(g: *const gfx.G, s: *SlidesState, sl: *const model.Slide, e: *const model.Element, x: f32, y: f32, alpha: f32) void {
    const k = g.k;
    const px0 = g.X(x);
    const py0 = g.Y(y);
    const tw = thumb_w * k;
    const th = thumb_h * k;
    const pad = 3 * k;
    const ew = @max(e.w, 1);
    const eh = @max(e.h, 1);
    const zoom = @min((tw - 2 * pad) / ew, (th - 2 * pad) / eh);
    const clip = paint.Clip{
        .x0 = @max(g.clip.x0, px0),
        .y0 = @max(g.clip.y0, py0),
        .x1 = @min(g.clip.x1, px0 + tw),
        .y1 = @min(g.clip.y1, py0 + th),
    };
    if (clip.x1 <= clip.x0 or clip.y1 <= clip.y0) return;
    const f = paint.Frame{
        .rr = g.rr,
        .ts = g.ts,
        .s = s,
        .clip = clip,
        .k = k,
        .zoom = zoom,
        .ox = px0 + (tw - ew * zoom) / 2 - e.x * zoom,
        .oy = py0 + (th - eh * zoom) / 2 - e.y * zoom,
        .alpha = alpha,
    };
    element.paint(&f, sl, e);
}

fn paintList(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, w: f32, h: f32, k: f32, ctx: ?*anyopaque) void {
    const s: *SlidesState = @ptrCast(@alignCast(ctx.?));
    if (!s.inited or !(w > 0 and h > 0 and k > 0)) return;
    const l = &s.frame.layers;
    if (!l.open.get()) return;
    l.view_w = w / k;
    l.view_h = h / k;
    s.ts = ts;
    var cache = icons.Cache{ .a = s.painter.a, .pool = &s.painter.pool };
    l.hits.n = 0;
    var g = gfx.G{
        .rr = rr,
        .ts = ts,
        .cache = &cache,
        .hits = &l.hits,
        .x0 = x,
        .y0 = y,
        .k = k,
        .clip = .{ .x0 = x, .y0 = y, .x1 = x + w, .y1 = y + h },
        .now = w32.clockNow(),
        .mouse = l.hover orelse .{ -1, -1 },
    };
    const sl = s.slide() orelse return;
    const n = sl.elements.items.len;
    l.scroll = std.math.clamp(l.scroll, 0, maxScroll(l, n));
    if (n == 0) {
        g.text("Esta diapositiva aún no tiene elementos", 8, row_h / 2, 12, 400, theme.label);
        return;
    }
    const hit: Hit = if (l.hover) |p| hitAt(s, p[0], p[1]) else .none;
    const vw = l.view_w;
    for (0..n) |d| {
        const top = rowTop(l, d);
        if (top + row_h < 0 or top > l.view_h) continue;
        const e = &sl.elements.items[elementIndex(n, d)];
        const sel = s.isSelected(e.id);
        const lifted = l.dragging and l.press == d;
        const alpha: f32 = if (lifted) 0.45 else if (e.hidden) 0.35 else 1;
        const over = switch (hit) {
            .row, .eye, .lock => |j| j == d,
            .none => false,
        };
        if (sel) {
            g.rect(2, top + 2, vw - 4, row_h - 4, 9, row_sel_bg);
        } else if (over and !l.dragging) {
            g.rect(2, top + 2, vw - 4, row_h - 4, 9, row_hover_bg);
        }
        const ty = top + (row_h - thumb_h) / 2;
        g.frame(thumb_x, ty, thumb_w, thumb_h, 5, thumb_bg, if (sel) thumb_ring_sel else thumb_ring, if (sel) 1.5 else 1);
        thumb(&g, s, sl, e, thumb_x, ty, alpha);
        const text_w = vw - name_x - lock_w - eye_w - 8;
        const name_c: u32 = if (e.hidden) theme.dim else if (sel) theme.fg else theme.text;
        _ = g.textFit(rowTitle(e), name_x, top + row_h / 2 - 7, 12.5, if (sel) 700 else 400, name_c, text_w);
        _ = g.textFit(kindName(e), name_x, top + row_h / 2 + 9, 10.5, 400, theme.muted, text_w);
        const lx = vw - lock_w - 2;
        const ly = top + (row_h - 26) / 2;
        const ex = lx - eye_w;
        const on_eye = hit == .eye and hit.eye == d;
        if (on_eye) g.rect(ex + 2, ly, 26, 26, 13, lock_hover_bg);
        g.icon(if (e.hidden) .eye_off else .eye, ex + 6, ly + 4, 18, if (on_eye) theme.fg else if (e.hidden) theme.dim else theme.icon);
        const on_lock = hit == .lock and hit.lock == d;
        if (on_lock) g.rect(lx + 2, ly, 26, 26, 13, lock_hover_bg);
        if (e.locked) {
            g.icon(.lock, lx + 6, ly + 4, 18, if (on_lock) theme.fg else theme.icon);
        } else if (over) {
            g.icon(.lock_open, lx + 6, ly + 4, 18, if (on_lock) theme.fg else theme.dim);
        }
    }
    if (l.dragging) {
        const slot = dropSlot(n, l.drag_y, l.scroll);
        const ly = rowTop(l, slot);
        g.rect(thumb_x, ly - 1.5, vw - 2 * thumb_x, 3, 1.5, drop_line);
    }
}

fn testDeckSlide(a: std.mem.Allocator) !model.Slide {
    var sl: model.Slide = .{};
    errdefer sl.deinit(a);
    for (1..5) |i| try sl.elements.append(a, .{ .id = @intCast(i) });
    return sl;
}

fn ids(sl: *const model.Slide, out: []u32) []u32 {
    for (sl.elements.items, 0..) |e, i| out[i] = e.id;
    return out[0..sl.elements.items.len];
}

test "dragging a layer moves it in the stack, top row being the front" {
    const a = std.testing.allocator;
    var sl = try testDeckSlide(a);
    defer sl.deinit(a);
    var buf: [4]u32 = undefined;
    // Rows top to bottom: 4 3 2 1. The front row dropped under the last.
    try std.testing.expect(moveRow(sl.elements.items, 0, 4));
    try std.testing.expectEqualSlices(u32, &.{ 4, 1, 2, 3 }, ids(&sl, &buf));
    // Rows now 3 2 1 4: the bottom row (4) back to the top.
    try std.testing.expect(moveRow(sl.elements.items, 3, 0));
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3, 4 }, ids(&sl, &buf));
    // Dropping a row right where it is changes nothing.
    try std.testing.expect(!moveRow(sl.elements.items, 1, 1));
    try std.testing.expect(!moveRow(sl.elements.items, 1, 2));
}

test "the drop gap follows the pointer" {
    try std.testing.expectEqual(@as(usize, 0), dropSlot(4, 5, 0));
    try std.testing.expectEqual(@as(usize, 1), dropSlot(4, row_h, 0));
    try std.testing.expectEqual(@as(usize, 4), dropSlot(4, 10 * row_h, 0));
}
