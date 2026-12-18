const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const w = motor.win32;
const model = motor.deck.model;
const ops = motor.deck.ops;
const fx = @import("../fx.zig");
const motion = @import("../../motion.zig");
const state = @import("state.zig");
const kit = @import("kit.zig");
const actions = @import("toolbar/actions.zig");
const menu_mod = @import("toolbar/menu.zig");
const SlidesState = state.SlidesState;

pub const Menu = actions.Menu;

const pad: f32 = 6;
const gap: f32 = 2;
const size_w: f32 = 38;
const fill_w: f32 = 3 * kit.button_h + kit.sep_w + 3 * gap;
const text_w: f32 = 11 * kit.button_h + size_w + kit.sep_w + 12 * gap;
const common_w: f32 = 4 * kit.button_h + 3 * gap;
const bar_h: f32 = kit.button_h + 2 * pad + 2;

pub const BarState = struct {
    a: std.mem.Allocator = undefined,
    inited: bool = false,
    shown: ui.Store(bool) = undefined,
    pos: ui.Store([2]f32) = undefined,
    fill_on: ui.Store(bool) = undefined,
    text_on: ui.Store(bool) = undefined,
    bold: ui.Store(bool) = undefined,
    italic: ui.Store(bool) = undefined,
    underline: ui.Store(bool) = undefined,
    aligns: [3]ui.Store(bool) = undefined,
    bullets: ui.Store(bool) = undefined,
    numbers: ui.Store(bool) = undefined,
    size_label: ui.Store([]const u8) = undefined,
    size_text: kit.Label = .{},
    menu: Menu = .none,
    menu_shown: ui.Store(bool) = undefined,
    menu_pos: ui.Store([2]f32) = undefined,
    menu_title: ui.Store([]const u8) = undefined,
    grad_shown: ui.Store(bool) = undefined,
    width_shown: ui.Store(bool) = undefined,
    tip_shown: ui.Store(bool) = undefined,
    tip_label: ui.Store([]const u8) = undefined,
    align_ctx: [3]actions.Pick = undefined,
    menu_ctx: [3]actions.Pick = undefined,
    x: motion.Spring = motion.Spring.init(0, motion.SpringConfig.of(0.32, 0.08)),
    y: motion.Spring = motion.Spring.init(0, motion.SpringConfig.of(0.32, 0.08)),
    clock: motion.Clock = .{},
    placed: bool = false,
    width: f32 = 0,

    pub fn init(self: *BarState, a: std.mem.Allocator) !void {
        self.* = .{ .a = a };
        self.shown = ui.stores(bool, a, false);
        self.pos = ui.stores([2]f32, a, .{ 0, 0 });
        self.fill_on = ui.stores(bool, a, true);
        self.text_on = ui.stores(bool, a, false);
        self.bold = ui.stores(bool, a, false);
        self.italic = ui.stores(bool, a, false);
        self.underline = ui.stores(bool, a, false);
        for (&self.aligns) |*st| st.* = ui.stores(bool, a, false);
        self.bullets = ui.stores(bool, a, false);
        self.numbers = ui.stores(bool, a, false);
        self.size_label = ui.stores([]const u8, a, "24");
        self.menu_shown = ui.stores(bool, a, false);
        self.menu_pos = ui.stores([2]f32, a, .{ 0, 0 });
        self.menu_title = ui.stores([]const u8, a, "");
        self.grad_shown = ui.stores(bool, a, false);
        self.width_shown = ui.stores(bool, a, false);
        self.tip_shown = ui.stores(bool, a, false);
        self.tip_label = ui.stores([]const u8, a, "");
        self.inited = true;
    }

    pub fn deinit(self: *BarState) void {
        if (!self.inited) return;
        self.shown.deinit();
        self.pos.deinit();
        self.fill_on.deinit();
        self.text_on.deinit();
        self.bold.deinit();
        self.italic.deinit();
        self.underline.deinit();
        for (&self.aligns) |*st| st.deinit();
        self.bullets.deinit();
        self.numbers.deinit();
        self.size_label.deinit();
        self.menu_shown.deinit();
        self.menu_pos.deinit();
        self.menu_title.deinit();
        self.grad_shown.deinit();
        self.width_shown.deinit();
        self.tip_shown.deinit();
        self.tip_label.deinit();
        self.inited = false;
    }
};

fn openMenu(s: *SlidesState, m: Menu) void {
    const b = &s.bar;
    if (b.menu == m and b.menu_shown.get()) {
        b.menu = .none;
        b.menu_shown.set(false);
        return;
    }
    b.menu = m;
    b.menu_title.set(switch (m) {
        .fill => "Relleno",
        .text => "Color del texto",
        .border => "Color del borde",
        .none => "",
    });
    b.grad_shown.set(m == .fill);
    b.width_shown.set(m == .border);
    b.menu_shown.set(true);
    placeMenu(s);
}

fn onMenu(ctx: ?*anyopaque) void {
    const p: *actions.Pick = @ptrCast(@alignCast(ctx.?));
    openMenu(p.s, @enumFromInt(p.i));
}

fn group(a: std.mem.Allocator, kids: []const *ui.Element) !*ui.Element {
    const g = try ui.div(a);
    _ = g.flex().itemsCenter().gap(gap).flexShrink(0).children(kids);
    return g;
}

fn swatchIcon(a: std.mem.Allocator, svg: []const u8) !*ui.Element {
    const ic = try ui.svg(a, svg);
    _ = ic.w(ui.px(18)).h(ui.px(18)).relative();
    return kit.barButton(a, ic, null, false);
}

const fill_svg = kit.icon("<path d=\"M5 16l7 -12l7 12z\" /><path d=\"M4 20h16\" />");
const color_svg = kit.icon("<path d=\"M9 15v-7a3 3 0 0 1 6 0v7\" /><path d=\"M9 11h6\" /><path d=\"M5 20h14\" />");

pub fn build(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const b = &s.bar;
    for (&b.align_ctx, 0..) |*c, i| c.* = .{ .s = s, .i = @intCast(i) };
    for (&b.menu_ctx, 0..) |*c, i| c.* = .{ .s = s, .i = @intCast(i + 1) };

    const fill = try kit.tip(a, s, (try swatchIcon(a, fill_svg)).on_click_fn(onMenu, &b.menu_ctx[0]), "Relleno: color o degradado");
    const border = try kit.tip(a, s, (try swatchIcon(a, kit.svg_border)).on_click_fn(onMenu, &b.menu_ctx[2]), "Borde: color y grosor");
    const fill_group = try group(a, &.{ fill, border, try kit.sep(a) });
    try ui.displayStore(a, fill_group, &b.fill_on, .flex, .none);

    const smaller = try kit.tip(a, s, (try kit.iconButton(a, kit.svg_minus, null)).on_click_fn(actions.onSmaller, s), "Texto más chico");
    const size_t = try ui.textStore([]const u8, a, &b.size_label, "", "");
    _ = size_t.fontSize(12).fontWeight(700).colorHex(kit.bar_text);
    const size_box = try ui.div(a);
    _ = size_box.w(ui.px(size_w)).h(ui.px(kit.button_h)).flexShrink(0).flex().itemsCenter().justifyCenter().children(&.{size_t});
    const bigger = try kit.tip(a, s, (try kit.iconButton(a, kit.svg_plus, null)).on_click_fn(actions.onBigger, s), "Texto más grande");
    const bold = try kit.tip(a, s, (try kit.textButton(a, "N", &b.bold)).on_click_fn(actions.onBold, s), "Negrita  ·  Ctrl+B");
    const italic = try kit.tip(a, s, (try kit.textButton(a, "K", &b.italic)).on_click_fn(actions.onItalic, s), "Cursiva  ·  Ctrl+I");
    const under = try kit.tip(a, s, (try kit.textButton(a, "S", &b.underline)).on_click_fn(actions.onUnderline, s), "Subrayado  ·  Ctrl+U");
    const left = try kit.tip(a, s, (try kit.iconButton(a, kit.svg_left, &b.aligns[0])).on_click_fn(actions.onAlign, &b.align_ctx[0]), "Alinear a la izquierda");
    const center = try kit.tip(a, s, (try kit.iconButton(a, kit.svg_center, &b.aligns[1])).on_click_fn(actions.onAlign, &b.align_ctx[1]), "Centrar");
    const right = try kit.tip(a, s, (try kit.iconButton(a, kit.svg_right, &b.aligns[2])).on_click_fn(actions.onAlign, &b.align_ctx[2]), "Alinear a la derecha");
    const bullets = try kit.tip(a, s, (try kit.iconButton(a, kit.svg_bullets, &b.bullets)).on_click_fn(actions.onBullets, s), "Viñetas");
    const numbers = try kit.tip(a, s, (try kit.iconButton(a, kit.svg_numbers, &b.numbers)).on_click_fn(actions.onNumbers, s), "Lista numerada");
    const color = try kit.tip(a, s, (try swatchIcon(a, color_svg)).on_click_fn(onMenu, &b.menu_ctx[1]), "Color del texto");
    const text_group = try group(a, &.{ smaller, size_box, bigger, bold, italic, under, left, center, right, bullets, numbers, color, try kit.sep(a) });
    try ui.displayStore(a, text_group, &b.text_on, .flex, .none);

    const front = try kit.tip(a, s, (try kit.iconButton(a, kit.svg_front, null)).on_click_fn(actions.onFront, s), "Traer al frente  ·  Ctrl+Mayús+]");
    const back = try kit.tip(a, s, (try kit.iconButton(a, kit.svg_back, null)).on_click_fn(actions.onBack, s), "Enviar al fondo  ·  Ctrl+Mayús+[");
    const dup = try kit.tip(a, s, (try kit.iconButton(a, kit.svg_clone, null)).on_click_fn(actions.onDuplicate, s), "Duplicar  ·  Ctrl+D");
    const del = try kit.tip(a, s, (try kit.iconButton(a, kit.svg_trash, null)).on_click_fn(actions.onDelete, s), "Eliminar  ·  Supr");
    const common = try group(a, &.{ front, back, dup, del });

    const bar = try kit.darkShell(a);
    _ = bar.absolute().left(0).top(0).h(ui.px(bar_h)).p(pad).flex().itemsCenter().gap(gap).z(8)
        .children(&.{ fill_group, text_group, common });
    try ui.positionStore(a, bar, &b.pos);
    _ = try fx.presence(a, bar, &b.shown, .flex, .{
        .from_scale = 0.9,
        .enter = motion.SpringConfig.of(0.32, 0.24),
        .exit = motion.SpringConfig.of(0.14, 0),
        .instant_first = false,
    });

    const menu = try menu_mod.build(a, s);
    const layer = try ui.div(a);
    _ = layer.absolute().left(0).top(0).wFull().hFull().passThrough().children(&.{ bar, menu });
    return layer;
}

fn dragging(s: *SlidesState) bool {
    const d = &s.pointer.drag;
    return d.mode != .none and d.mode != .text and d.started;
}

pub fn sync(s: *SlidesState) void {
    if (!s.bar.inited) return;
    const b = &s.bar;
    const sl = s.slide() orelse return hide(s);
    if (s.sel.items.len == 0) return hide(s);
    var texty = false;
    for (s.sel.items) |id| {
        const e = sl.find(id) orelse continue;
        if (e.body == .text or e.body == .table) texty = true;
    }
    b.text_on.set(texty);
    b.width = 2 * pad + fill_w + gap + common_w + (if (texty) text_w + gap else 0);
    if (texty) {
        const sum = actions.summary(s);
        b.bold.set(sum.bold orelse false);
        b.italic.set(sum.italic orelse false);
        b.underline.set(sum.underline orelse false);
        if (sum.size) |v| {
            b.size_text.print(&b.size_label, "{d}", .{@round(v)});
        } else b.size_label.set("–");
        const al = actions.alignNow(s);
        for (&b.aligns, 0..) |*st, i| st.set(@intFromEnum(al) == i);
        const li = actions.listNow(s);
        b.bullets.set(li == .bullet);
        b.numbers.set(li == .number);
    }
    b.shown.set(!dragging(s));
    if (b.menu_shown.get()) placeMenu(s);
}

fn hide(s: *SlidesState) void {
    s.bar.shown.set(false);
    s.bar.menu_shown.set(false);
    s.bar.menu = .none;
    s.bar.placed = false;
}

fn target(s: *SlidesState) ?[2]f32 {
    const sl = s.slide() orelse return null;
    const box = ops.bounds(sl, s.sel.items) orelse return null;
    const v = &s.view;
    const tl = v.toLocal(box.x0, box.y0);
    const br = v.toLocal(box.x1, box.y1);
    const bw = s.bar.width;
    var x = (tl[0] + br[0]) / 2 - bw / 2;
    x = std.math.clamp(x, 8, @max(8, v.w - bw - 8));
    var y = tl[1] - bar_h - 34;
    if (y < 8) y = br[1] + 18;
    y = std.math.clamp(y, 8, @max(8, v.h - bar_h - 8));
    return .{ @round(x), @round(y) };
}

fn placeMenu(s: *SlidesState) void {
    const b = &s.bar;
    const p = b.pos.get();
    var x = p[0];
    x = std.math.clamp(x, 8, @max(8, s.view.w - menu_mod.width - 8));
    var y = p[1] + bar_h + 8;
    if (y + 240 > s.view.h) y = @max(8, p[1] - 248);
    b.menu_pos.set(.{ @round(x), @round(y) });
}

pub fn place(s: *SlidesState) void {
    if (!s.bar.inited) return;
    const b = &s.bar;
    const want = s.sel.items.len > 0 and !dragging(s);
    if (b.shown.get() != want) {
        if (want) sync(s) else b.shown.set(false);
    }
    if (!want) {
        b.placed = false;
        if (b.menu_shown.get() and dragging(s)) b.menu_shown.set(false);
        return;
    }
    const t = target(s) orelse return;
    const dt = b.clock.tick(w.clockNow());
    if (!b.placed) {
        b.x.snap(t[0]);
        b.y.snap(t[1]);
        b.placed = true;
    } else {
        b.x.to(t[0]);
        b.y.to(t[1]);
    }
    const moving_x = b.x.step(dt);
    const moving_y = b.y.step(dt);
    b.pos.set(.{ @round(b.x.value()), @round(b.y.value()) });
    if (b.menu_shown.get()) placeMenu(s);
    if (moving_x or moving_y) s.touch();
}

pub fn closeMenus(s: *SlidesState) bool {
    if (!s.bar.inited) return false;
    if (!s.bar.menu_shown.get()) return false;
    s.bar.menu_shown.set(false);
    s.bar.menu = .none;
    return true;
}
