const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const view = @import("view.zig");
const slide_image = @import("slide_image.zig");
const slide_place = @import("slide_place.zig");
const ui = motor.ui;
const AppState = app_state.AppState;

pub const text_slots = 12;
pub const image_slots = 8;
pub const square_slots = 12;

pub const ratio: f32 = 16.0 / 9.0;
pub const editor_pad: f32 = 28;
pub const toolbar_h: f32 = 36;
pub const toolbar_gap: f32 = 14;

pub const text_w: f32 = 300;
pub const text_h: f32 = 55;
pub const text_size: f32 = 24;
pub const square_side: f32 = 140;

pub const slide_bg: u32 = 0xFFFFFF;
pub const text_color: u32 = 0x0F172A;
pub const text_placeholder: u32 = 0x94A3B8;
pub const grip_color: u32 = 0xCBD5E1;
pub const hover_outline: u32 = 0x93C5FD;
pub const active_outline: u32 = 0x3B82F6;
pub const toolbar_text: u32 = 0xE8F4FA;

pub const square_colors = [_]u32{ 0x3B82F6, 0x10B981, 0xF59E0B, 0xEF4444, 0x8B5CF6, 0x14B8A6 };

const hover_styles = [_]ui.Style{.{ .outline = ui.outline(1, hover_outline) }};
const focus_styles = [_]ui.Style{.{ .outline = ui.outline(1.5, active_outline) }};
const drag_styles = [_]ui.Style{ .{ .z = 500 }, .{ .outline = ui.outline(2, active_outline) } };

pub const text_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 7V4h16v3"/><path d="M9 20h6"/><path d="M12 4v16"/></svg>
;

pub const image_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="3" width="18" height="18" rx="2"/><circle cx="9" cy="9" r="2"/><path d="M21 15l-5-5L5 21"/></svg>
;

pub const square_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="4" width="16" height="16" rx="2"/></svg>
;

pub const Item = struct {
    elem: *ui.Element = undefined,
    slide: *SlideState = undefined,
    shown: ui.Store(bool) = undefined,
    pos: ui.Store([2]f32) = undefined,
    z: i32 = 0,
};

pub const SlideState = struct {
    texts: [text_slots]Item = undefined,
    images: [image_slots]Item = undefined,
    squares: [square_slots]Item = undefined,
    elem: ?*ui.Element = null,
    last_w: f32 = 0,
    last_h: f32 = 0,
    added: u32 = 0,
    top_z: i32 = 0,
    picked: ?ui.PreparedImage = null,

    pub fn groups(self: *SlideState) [3][]Item {
        return .{ &self.images, &self.squares, &self.texts };
    }

    pub fn init(self: *SlideState, a: std.mem.Allocator) void {
        for (self.groups()) |group| {
            for (group) |*item| {
                item.slide = self;
                item.shown = ui.stores(bool, a, false);
                item.pos = ui.stores([2]f32, a, .{ 0, 0 });
            }
        }
    }

    pub fn deinit(self: *SlideState) void {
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
    const frame = try ui.div(a);
    _ = frame.w(ui.px(text_w)).p4(6, 10, 10, 10).flexCol().itemsCenter().gap(4).rounded(6)
        .focus_within_of(&focus_styles)
        .children(&.{ grip, input });
    return movable(a, frame, item, .flex);
}

fn squareItem(a: std.mem.Allocator, item: *Item, color: u32) !*ui.Element {
    const square = try ui.div(a);
    _ = square.w(ui.px(square_side)).h(ui.px(square_side)).rounded(8).bg(color);
    return movable(a, square, item, .block);
}

fn imageItem(a: std.mem.Allocator, item: *Item) !*ui.Element {
    const picture = try ui.image(a, "");
    _ = picture.w(ui.px(slide_place.image_w)).rounded(6);
    return movable(a, picture, item, .block);
}

fn toolButton(a: std.mem.Allocator, icon_svg: []const u8, label: []const u8) !*ui.Element {
    const icon = try ui.svg(a, icon_svg);
    _ = icon.w(ui.px(16)).h(ui.px(16));
    const text = try ui.textNode(a, label);
    _ = text.fontSize(14);
    const button = try ui.button(a, "");
    _ = button.h(ui.px(toolbar_h)).px(14).gap(8).rounded(999)
        .bgColor(ui.rgba(view.chat_attach_bg)).border(1, view.chat_attach_border).colorHex(toolbar_text)
        .hover_of(&.{.{ .bg = ui.rgba(view.chat_attach_hover_bg) }})
        .children(&.{ icon, text });
    return button;
}

pub fn buildSlideEditor(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const s = &state.slide;
    const add_text = try toolButton(a, text_icon_svg, "Texto");
    _ = add_text.on_click_fn(onAddText, state);
    const add_image = try toolButton(a, image_icon_svg, "Imagen");
    _ = add_image.on_click_fn(onAddImage, state);
    const add_square = try toolButton(a, square_icon_svg, "Cuadrado");
    _ = add_square.on_click_fn(onAddSquare, state);
    const toolbar = try ui.div(a);
    _ = toolbar.flexShrink(0).flex().itemsCenter().gap(8).children(&.{ add_text, add_image, add_square });

    var kids: [image_slots + square_slots + text_slots]*ui.Element = undefined;
    var k: usize = 0;
    for (&s.images) |*item| {
        item.elem = try imageItem(a, item);
        kids[k] = item.elem;
        k += 1;
    }
    for (&s.squares, 0..) |*item, i| {
        item.elem = try squareItem(a, item, square_colors[i % square_colors.len]);
        kids[k] = item.elem;
        k += 1;
    }
    for (&s.texts) |*item| {
        item.elem = try textItem(a, item);
        kids[k] = item.elem;
        k += 1;
    }

    const reserved_h = 2 * editor_pad + toolbar_h + toolbar_gap;
    const slide = try ui.div(a);
    _ = slide.relative().z(0).flexShrink(0).w(ui.pct(100))
        .maxW(ui.vh(100 * ratio).offsetPx(-reserved_h * ratio))
        .aspectRatio(ratio).bg(slide_bg).rounded(6)
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 18, .blur = 48, .spread = -8, .color = ui.rgba(0x8C010810) } })
        .children(&kids);
    s.elem = slide;

    const editor = try ui.div(a);
    _ = editor.flex1().hFull().minW(ui.px(0)).flexCol().itemsCenter().justifyCenter()
        .gap(toolbar_gap).p(editor_pad).children(&.{ toolbar, slide });
    return editor;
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

pub fn onAddSquare(ctx: ?*anyopaque) void {
    const state: *AppState = @ptrCast(@alignCast(ctx.?));
    const item = firstHidden(&state.slide.squares) orelse return;
    place(state, item, square_side, square_side);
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
