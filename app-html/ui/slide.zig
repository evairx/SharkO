const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const view = @import("view.zig");
const slide_image = @import("slide_image.zig");
const slide_place = @import("slide_place.zig");
const slide_shapes = @import("slide_shapes.zig");
const topbar = @import("topbar.zig");
const slide_deck = @import("slide_deck.zig");
const slide_strip = @import("slide_strip.zig");
const panel_anim = @import("panel_anim.zig");
const ui = motor.ui;
const AppState = app_state.AppState;
const Shape = slide_shapes.Shape;

pub const text_slots = 12;
pub const image_slots = 8;
pub const shape_slots = 12;
pub const shape_kinds = slide_shapes.all.len;
pub const colors_count = slide_shapes.colors.len;

pub const ratio: f32 = 16.0 / 9.0;
pub const editor_pad: f32 = 28;
pub const editor_side_pad: f32 = 32;
pub const toolbar_h: f32 = 36;
pub const toolbar_gap: f32 = 14;

pub const text_w: f32 = 300;
pub const text_h: f32 = 55;
pub const text_size: f32 = 24;

pub const slide_bg: u32 = 0xFFFFFF;
pub const text_color: u32 = 0x0F172A;
pub const text_placeholder: u32 = 0x94A3B8;
pub const grip_color: u32 = 0xCBD5E1;
pub const hover_outline: u32 = 0x93C5FD;
pub const active_outline: u32 = 0x3B82F6;
pub const toolbar_text: u32 = 0xE8F4FA;

pub const menu_w: f32 = 180;
pub const menu_bg: u32 = 0xFA0D2C4B;
pub const menu_border: u32 = 0xFF3C76AC;
pub const menu_hover: u32 = 0x1F5A8F;
pub const menu_icon: u32 = 0xDDF0FF;

const hover_styles = [_]ui.Style{.{ .outline = ui.outline(1, hover_outline) }};
const focus_styles = [_]ui.Style{.{ .outline = ui.outline(1.5, active_outline) }};
const drag_styles = [_]ui.Style{ .{ .z = 500 }, .{ .outline = ui.outline(2, active_outline) } };

pub const Item = struct {
    elem: *ui.Element = undefined,
    slide: *SlideState = undefined,
    shown: ui.Store(bool) = undefined,
    pos: ui.Store([2]f32) = undefined,
    z: i32 = 0,
    input: ?*ui.Element = null,
};

pub const ShapeChoice = struct {
    state: *AppState,
    shape: Shape,
};

pub const SlideState = struct {
    texts: [text_slots]Item = undefined,
    images: [image_slots]Item = undefined,
    shapes: [shape_kinds][shape_slots]Item = undefined,
    choices: [shape_kinds]ShapeChoice = undefined,
    menu_open: ui.Store(bool) = undefined,
    menu_clicked: bool = false,
    colors_used: u32 = 0,
    elem: ?*ui.Element = null,
    last_w: f32 = 0,
    last_h: f32 = 0,
    added: u32 = 0,
    top_z: i32 = 0,
    picked: ?ui.PreparedImage = null,
    deck: slide_deck.Deck = .{},

    pub fn groups(self: *SlideState) [shape_kinds + 2][]Item {
        var out: [shape_kinds + 2][]Item = undefined;
        out[0] = &self.images;
        for (&self.shapes, 1..) |*group, i| out[i] = group;
        out[shape_kinds + 1] = &self.texts;
        return out;
    }

    pub fn init(self: *SlideState, a: std.mem.Allocator) !void {
        try self.deck.init(a);
        self.menu_open = ui.stores(bool, a, false);
        for (self.groups()) |group| {
            for (group) |*item| {
                item.slide = self;
                item.shown = ui.stores(bool, a, false);
                item.pos = ui.stores([2]f32, a, .{ 0, 0 });
            }
        }
    }

    pub fn deinit(self: *SlideState) void {
        self.deck.deinit();
        self.menu_open.deinit();
        for (self.groups()) |group| {
            for (group) |*item| {
                item.shown.deinit();
                item.pos.deinit();
            }
        }
        if (self.picked) |*prepared| prepared.deinit();
        self.picked = null;
    }
};

pub fn raise(item: *Item) void {
    const s = item.slide;
    if (item.z > 0 and item.z == s.top_z) return;
    s.top_z += 1;
    item.z = s.top_z;
    _ = item.elem.setBaseStyle(.{ .z = item.z }) catch {};
}

fn onItemDrag(x: f32, y: f32, colliding: bool, ctx: ?*anyopaque) void {
    _ = colliding;
    const item: *Item = @ptrCast(@alignCast(ctx.?));
    item.pos.set(.{ x, y });
    raise(item);
}

fn movable(a: std.mem.Allocator, e: *ui.Element, item: *Item, display: ui.Display) !*ui.Element {
    _ = e.absolute().left(0).top(0).z(0)
        .hover_of(&hover_styles)
        .draggable(.{ .collide = false, .active = &drag_styles, .on_drag = onItemDrag, .ctx = item });
    try ui.displayStore(a, e, &item.shown, display, .none);
    try ui.positionStore(a, e, &item.pos);
    return e;
}

fn textItem(a: std.mem.Allocator, item: *Item) !*ui.Element {
    const grip = try ui.div(a);
    _ = grip.w(ui.px(30)).h(ui.px(4)).flexShrink(0).rounded(999).bg(grip_color);
    const input = try ui.inputText(a);
    _ = input.rows(1).placeholder("Escribe un texto").wFull()
        .bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 }).colorHex(text_color)
        .placeholderColorHex(text_placeholder).fontSize(text_size).lineHeightMul(1.3)
        .scrollbarColorHex(grip_color).submitOnEnter(false);
    item.input = input;
    const frame = try ui.div(a);
    _ = frame.w(ui.px(text_w)).p4(6, 10, 10, 10).flexCol().itemsCenter().gap(4).rounded(6)
        .focus_within_of(&focus_styles)
        .children(&.{ grip, input });
    return movable(a, frame, item, .flex);
}

fn shapeItem(a: std.mem.Allocator, item: *Item, shape: Shape, color: u32) !*ui.Element {
    const side = slide_shapes.side;
    if (slide_shapes.polygon(shape)) |source| {
        const figure = try ui.svg(a, source);
        _ = figure.w(ui.px(side)).h(ui.px(side)).colorHex(color);
        return movable(a, figure, item, .block);
    }
    const figure = try ui.div(a);
    _ = figure.w(ui.px(side)).h(ui.px(side)).rounded(if (shape == .circle) side / 2 else 8).bg(color);
    return movable(a, figure, item, .block);
}

fn imageItem(a: std.mem.Allocator, item: *Item) !*ui.Element {
    const picture = try ui.image(a, "");
    _ = picture.w(ui.px(slide_place.image_w)).rounded(6);
    return movable(a, picture, item, .block);
}

fn toolButton(a: std.mem.Allocator, icon_svg: []const u8, label: []const u8, opens_menu: bool) !*ui.Element {
    const icon = try ui.svg(a, icon_svg);
    _ = icon.w(ui.px(slide_shapes.icon_px)).h(ui.px(slide_shapes.icon_px));
    const text = try ui.textNode(a, label);
    _ = text.fontSize(14).fontWeight(700);
    const button = try ui.button(a, "");
    _ = button.h(ui.px(toolbar_h)).px(14).gap(8).rounded(999)
        .bgColor(ui.rgba(view.chat_attach_bg)).border(1, view.chat_attach_border).colorHex(toolbar_text)
        .hover_of(&.{.{ .bg = ui.rgba(view.chat_attach_hover_bg) }});
    if (opens_menu) {
        const arrow = try ui.svg(a, slide_shapes.chevron_up_svg);
        _ = arrow.w(ui.px(slide_shapes.chevron_px)).h(ui.px(slide_shapes.chevron_px));
        _ = button.children(&.{ icon, text, arrow });
    } else {
        _ = button.children(&.{ icon, text });
    }
    return button;
}

fn shapeOption(a: std.mem.Allocator, choice: *ShapeChoice) !*ui.Element {
    const icon = try ui.svg(a, slide_shapes.menuIcon(choice.shape));
    _ = icon.w(ui.px(slide_shapes.icon_px)).h(ui.px(slide_shapes.icon_px)).colorHex(menu_icon);
    const text = try ui.textNode(a, slide_shapes.label(choice.shape));
    _ = text.fontSize(13).fontWeight(700).colorHex(0xFFFFFF);
    const option = try ui.button(a, "");
    _ = option.wFull().h(ui.px(36)).px(10).rounded(8).gap(9).with(.{ .justify = .start })
        .hover_of(&.{.{ .bg = ui.rgb(menu_hover) }})
        .children(&.{ icon, text })
        .on_click_fn(onPickShape, choice);
    return option;
}

fn shapesMenu(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const s = &state.slide;
    var options: [shape_kinds]*ui.Element = undefined;
    for (slide_shapes.all, 0..) |shape, i| {
        s.choices[i] = .{ .state = state, .shape = shape };
        options[i] = try shapeOption(a, &s.choices[i]);
    }
    const menu = try ui.div(a);
    _ = menu.absolute().left(0).bottom(toolbar_h + 8).z(30).w(ui.px(menu_w)).p(5).rounded(13)
        .bgColor(ui.rgba(menu_bg)).border(1, menu_border)
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 12, .blur = 30, .spread = -2, .color = ui.rgba(0xA0010810) } })
        .flexCol().gap(2).children(&options);
    try ui.displayStore(a, menu, &s.menu_open, .flex, .none);

    const trigger = try toolButton(a, slide_shapes.shapes_icon_svg, "Figuras", true);
    _ = trigger.on_click_fn(onToggleShapes, state);
    const holder = try ui.div(a);
    _ = holder.relative().flex().itemsCenter().children(&.{ trigger, menu })
        .on_click_fn(onShapesAreaClick, state);
    return holder;
}

pub fn buildSlideEditor(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const s = &state.slide;
    const add_text = try toolButton(a, slide_shapes.text_icon_svg, "Texto", false);
    _ = add_text.on_click_fn(onAddText, state);
    const add_image = try toolButton(a, slide_shapes.image_icon_svg, "Imagen", false);
    _ = add_image.on_click_fn(onAddImage, state);
    const shapes = try shapesMenu(a, state);
    const toolbar = try ui.div(a);
    _ = toolbar.flexShrink(0).flex().itemsCenter().gap(8).children(&.{ add_text, add_image, shapes });

    var kids: [image_slots + shape_kinds * shape_slots + text_slots]*ui.Element = undefined;
    var k: usize = 0;
    for (&s.images) |*item| {
        item.elem = try imageItem(a, item);
        kids[k] = item.elem;
        k += 1;
    }
    for (&s.shapes, slide_shapes.all) |*group, shape| {
        for (group, 0..) |*item, j| {
            item.elem = try shapeItem(a, item, shape, slide_shapes.colors[j % slide_shapes.colors.len]);
            kids[k] = item.elem;
            k += 1;
        }
    }
    for (&s.texts) |*item| {
        item.elem = try textItem(a, item);
        kids[k] = item.elem;
        k += 1;
    }

    const reserved_h = 2 * editor_pad + toolbar_h + toolbar_gap + topbar.height + 16;
    const slide = try ui.div(a);
    _ = slide.relative().z(0).flexShrink(0).w(ui.pct(100))
        .maxW(ui.vh(100 * ratio).offsetPx(-reserved_h * ratio))
        .aspectRatio(ratio).bg(slide_bg).rounded(6)
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 18, .blur = 48, .spread = -8, .color = ui.rgba(0x8C010810) } })
        .children(&kids);
    s.elem = slide;

    const editor = try ui.div(a);
    _ = editor.flex1().hFull().minW(ui.px(0)).flexCol().itemsCenter().justifyCenter()
        .gap(toolbar_gap).p4(editor_pad + topbar.height, editor_side_pad, editor_pad, editor_side_pad).children(&.{ slide, toolbar });
    const strip = try slide_strip.build(a, state);
    const strip_slot = try panel_anim.slot(a, &state.top_bar.strip_panel, strip, slide_strip.strip_w, true, state.top_bar.strip_shown.get(), .{ .f = topbar.TopBar.closeStrip, .ctx = &state.top_bar });
    const row = try ui.div(a);
    _ = row.relative().flex1().hFull().minW(ui.px(0)).flex().children(&.{ strip_slot, editor });
    return row;
}

pub fn firstHidden(group: []Item) ?*Item {
    for (group) |*item| {
        if (!item.shown.get()) return item;
    }
    return null;
}

pub fn place(state: *AppState, item: *Item, iw: f32, ih: f32) void {
    const s = &state.slide;
    const el = s.elem orelse return;
    const r = el.node.getRect();
    const step = s.added;
    s.added +%= 1;
    item.pos.set(.{ slide_place.cascadeAt(r.w - iw, step), slide_place.cascadeAt(r.h - ih, step) });
    raise(item);
    item.shown.set(true);
}

pub fn onAddText(ctx: ?*anyopaque) void {
    const state: *AppState = @ptrCast(@alignCast(ctx.?));
    const item = firstHidden(&state.slide.texts) orelse return;
    place(state, item, text_w, text_h);
}

pub fn onToggleShapes(ctx: ?*anyopaque) void {
    const state: *AppState = @ptrCast(@alignCast(ctx.?));
    state.slide.menu_open.set(!state.slide.menu_open.get());
}

pub fn onShapesAreaClick(ctx: ?*anyopaque) void {
    const state: *AppState = @ptrCast(@alignCast(ctx.?));
    state.slide.menu_clicked = true;
}

pub fn closeMenuOnOutsideClick(s: *SlideState) void {
    const inside = s.menu_clicked;
    s.menu_clicked = false;
    if (!inside and s.menu_open.get()) s.menu_open.set(false);
}

pub fn onPickShape(ctx: ?*anyopaque) void {
    const choice: *ShapeChoice = @ptrCast(@alignCast(ctx.?));
    const state = choice.state;
    const s = &state.slide;
    s.menu_open.set(false);
    const group = &s.shapes[@intFromEnum(choice.shape)];
    var shown: [shape_slots]bool = undefined;
    for (group, &shown) |*item, *taken| taken.* = item.shown.get();
    const color_count = slide_shapes.colors.len;
    const slot = slide_place.pickSlot(&shown, s.colors_used % color_count, color_count) orelse return;
    s.colors_used +%= 1;
    place(state, &group[slot], slide_shapes.side, slide_shapes.side);
}

pub fn onAddImage(ctx: ?*anyopaque) void {
    const state: *AppState = @ptrCast(@alignCast(ctx.?));
    if (firstHidden(&state.slide.images) == null) return;
    slide_image.startImagePicker(state);
}

pub fn fitSlide(state: *AppState) void {
    const s = &state.slide;
    const el = s.elem orelse return;
    const r = el.node.getRect();
    if (!(r.w > 0 and r.h > 0)) return;
    if (s.last_w > 0 and (r.w != s.last_w or r.h != s.last_h)) {
        for (s.groups()) |group| {
            for (group) |*item| {
                if (!item.shown.get()) continue;
                const ir = item.elem.node.getRect();
                const x = slide_place.keepInside(ir.x - r.x, s.last_w - ir.w, r.w - ir.w);
                const y = slide_place.keepInside(ir.y - r.y, s.last_h - ir.h, r.h - ir.h);
                item.pos.set(.{ x, y });
            }
        }
    }
    s.last_w = r.w;
    s.last_h = r.h;
}
