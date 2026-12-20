const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const model = motor.deck.model;
const ops = motor.deck.ops;
const fx = @import("../../fx.zig");
const kit = @import("../kit.zig");
const files = @import("files.zig");
const state = @import("../state.zig");
const text_layout = @import("../text_layout.zig");
const anchor = @import("anchor.zig");
const toolbar = @import("../toolbar.zig");
const picker = @import("../toolbar/picker.zig");
const bar_ids = @import("../toolbar/ids.zig");
const SlidesState = state.SlidesState;

const shape_fill: u32 = 0xFF1E88C8;

const Shape = struct { kind: model.ShapeKind, name: []const u8, svg: []const u8 };

const shapes = [_]Shape{
    .{ .kind = .rect, .name = "Rectángulo", .svg = kit.icon("<path d=\"M4 6h16v12h-16z\" />") },
    .{ .kind = .ellipse, .name = "Elipse", .svg = kit.icon("<path d=\"M12 12m-8 0a8 6 0 1 0 16 0a8 6 0 1 0 -16 0\" />") },
    .{ .kind = .triangle, .name = "Triángulo", .svg = kit.icon("<path d=\"M12 4l8 15h-16z\" />") },
    .{ .kind = .right_triangle, .name = "Triángulo recto", .svg = kit.icon("<path d=\"M5 4v15h15z\" />") },
    .{ .kind = .diamond, .name = "Rombo", .svg = kit.icon("<path d=\"M12 3l9 9l-9 9l-9 -9z\" />") },
    .{ .kind = .pentagon, .name = "Pentágono", .svg = kit.icon("<path d=\"M12 3l9 7l-3.5 10h-11l-3.5 -10z\" />") },
    .{ .kind = .hexagon, .name = "Hexágono", .svg = kit.icon("<path d=\"M7 4h10l5 8l-5 8h-10l-5 -8z\" />") },
    .{ .kind = .octagon, .name = "Octágono", .svg = kit.icon("<path d=\"M8 3h8l5 5v8l-5 5h-8l-5 -5v-8z\" />") },
    .{ .kind = .star, .name = "Estrella", .svg = kit.icon("<path d=\"M12 3l2.6 5.6l6.1 .7l-4.5 4.2l1.2 6l-5.4 -3l-5.4 3l1.2 -6l-4.5 -4.2l6.1 -.7z\" />") },
    .{ .kind = .arrow_right, .name = "Flecha", .svg = kit.icon("<path d=\"M3 9h11v-4l7 7l-7 7v-4h-11z\" />") },
    .{ .kind = .chevron, .name = "Galón", .svg = kit.icon("<path d=\"M4 5h10l6 7l-6 7h-10l6 -7z\" />") },
    .{ .kind = .heart, .name = "Corazón", .svg = kit.icon("<path d=\"M19.5 12.6l-7.5 7.4l-7.5 -7.4a5 5 0 1 1 7.5 -6.6a5 5 0 1 1 7.5 6.6\" />") },
    .{ .kind = .line, .name = "Línea", .svg = kit.icon("<path d=\"M4 20l16 -16\" />") },
};

const Pick = struct { s: *SlidesState, i: usize };

pub const Insert = struct {
    shapes_open: ui.Store(bool) = undefined,
    keep: bool = false,
    picks: [shapes.len]Pick = undefined,
    anchor: anchor.Anchor = .{},
    inited: bool = false,

    pub fn init(self: *Insert, a: std.mem.Allocator) void {
        self.* = .{ .inited = true };
        self.shapes_open = ui.Store(bool).init(a, false);
        self.anchor.init(a);
    }

    pub fn deinit(self: *Insert) void {
        if (!self.inited) return;
        self.anchor.deinit();
        self.shapes_open.deinit();
        self.inited = false;
    }
};

fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

fn button(a: std.mem.Allocator, s: *SlidesState, svg: []const u8, tip: []const u8, f: *const fn (?*anyopaque) void, on: ?*ui.Store(bool)) !*ui.Element {
    return buttonAt(a, s, svg, tip, f, on, null);
}

fn buttonAt(a: std.mem.Allocator, s: *SlidesState, svg: []const u8, tip: []const u8, f: *const fn (?*anyopaque) void, on: ?*ui.Store(bool), out: ?*?*ui.Element) !*ui.Element {
    const b = try kit.pillIcon(a, svg, on);
    _ = kit.act(b, f, s);
    if (s.canvas) |c| _ = b.focusTo(c);
    if (out) |o| o.* = b;
    return kit.tip(a, s, b, tip, on);
}

pub fn group(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const ins = &s.frame.insert;
    const row = try ui.div(a);
    _ = row.flex().itemsCenter().gap(2).children(&.{
        try button(a, s, kit.svg_text, "Cuadro de texto", onText, null),
        try buttonAt(a, s, kit.svg_shapes, "Formas", onShapes, &ins.shapes_open, &ins.anchor.button),
        try button(a, s, kit.svg_image, "Imagen desde tu PC", onImage, null),
        try button(a, s, kit.svg_table, "Tabla de 3 × 3", onTable, null),
        try button(a, s, kit.svg_background, "Fondo de la diapositiva", onBackground, null),
    });
    return row;
}

pub fn history(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const row = try ui.div(a);
    _ = row.flex().itemsCenter().gap(2).children(&.{
        try button(a, s, kit.svg_undo, "Deshacer (Ctrl+Z)", onUndo, null),
        try button(a, s, kit.svg_redo, "Rehacer (Ctrl+Y)", onRedo, null),
    });
    return row;
}

pub fn buildShapes(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const ins = &s.frame.insert;
    var cells: [shapes.len]*ui.Element = undefined;
    for (shapes, 0..) |sh, i| {
        ins.picks[i] = .{ .s = s, .i = i };
        const b = try kit.iconButton(a, sh.svg, null);
        _ = b.on_click_fn(onShape, &ins.picks[i]);
        if (s.canvas) |c| _ = b.focusTo(c);
        cells[i] = try kit.tip(a, s, b, sh.name, null);
    }
    const grid = try ui.div(a);
    _ = grid.w(ui.px(7 * kit.button_h + 6 * 4)).flex().gap(4).with(.{ .wrap = true }).children(&cells);
    const head = try kit.caption(a, "Formas");
    const pop = try kit.darkShell(a);
    _ = pop.p(10).flex().flexCol().gap(8).children(&.{ head, grid });
    _ = try fx.presence(a, pop, &ins.shapes_open, .flex, kit.panel_in);
    const wrap = try ui.div(a);
    _ = wrap.absolute().left(0).bottom(8).z(30).flex().passThrough().children(&.{pop});
    try ins.anchor.bindMenu(a, wrap);
    return wrap;
}

fn center(s: *SlidesState, w: f32, h: f32) [2]f32 {
    return .{ (s.doc.canvas_w - w) / 2, (s.doc.canvas_h - h) / 2 };
}

fn onText(ctx: ?*anyopaque) void {
    const s = of(ctx);
    s.frame.insert.shapes_open.set(false);
    const sl = s.slide() orelse return;
    s.record(0);
    const p = center(s, 640, 60);
    const msg = "Escribe aquí";
    const id = ops.addText(s.a, sl, p[0], p[1], 640, msg, .{ .size = 36 }) catch return;
    // As in Canva: the box hugs "Escribe aquí", stays centered on the slide
    // and grows as the user types.
    if (sl.find(id)) |e| {
        e.body.text.auto_width = true;
        text_layout.fit(s, e);
        e.x = (s.doc.canvas_w - e.w) / 2;
    }
    s.changed();
    s.startEditing(id, null, msg.len);
    if (s.editing) |*f| f.anchor = 0;
    s.touch();
}

fn onShapes(ctx: ?*anyopaque) void {
    const s = of(ctx);
    const open = &s.frame.insert.shapes_open;
    s.frame.insert.keep = true;
    s.frame.export_menu.open.set(false);
    open.set(!open.get());
}

fn onShape(ctx: ?*anyopaque) void {
    const p: *Pick = @ptrCast(@alignCast(ctx.?));
    const s = p.s;
    s.frame.insert.shapes_open.set(false);
    const sl = s.slide() orelse return;
    const kind = shapes[p.i].kind;
    const wide: f32 = if (kind == .arrow_right or kind == .chevron or kind == .line) 320 else 240;
    const tall: f32 = if (kind == .line) 120 else 240;
    const c = center(s, wide, tall);
    s.record(0);
    const id = ops.addShape(s.a, sl, kind, c[0], c[1], wide, tall, .{ .solid = shape_fill }) catch return;
    s.selectOnly(id);
    s.changed();
}

fn onImage(ctx: ?*anyopaque) void {
    const s = of(ctx);
    s.frame.insert.shapes_open.set(false);
    files.pickImage(s);
}

fn onTable(ctx: ?*anyopaque) void {
    const s = of(ctx);
    s.frame.insert.shapes_open.set(false);
    const sl = s.slide() orelse return;
    const c = center(s, 780, 300);
    s.record(0);
    const id = ops.addTable(s.a, sl, 3, 3, c[0], c[1], 780, 300) catch return;
    s.selectOnly(id);
    s.changed();
}

/// Opens the slide's background controls (color, gradient, picture) with
/// the color picker already open, as a click on the empty slide does.
fn onBackground(ctx: ?*anyopaque) void {
    const s = of(ctx);
    s.frame.insert.shapes_open.set(false);
    if (s.slide() == null) return;
    s.clearSelection();
    s.bg_open = true;
    toolbar.sync(s);
    if (s.bar.inited) picker.open(s, &s.bar, bar_ids.hid(.slide_bg, 0));
    s.touch();
}

fn onUndo(ctx: ?*anyopaque) void {
    of(ctx).undo();
}

fn onRedo(ctx: ?*anyopaque) void {
    of(ctx).redo();
}
