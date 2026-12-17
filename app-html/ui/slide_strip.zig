//! Slide overview: a panel docked to the window's left edge, like the chat
//! sidebar on the right, with one painted canvas that lists the slides as
//! thumbnails (click to edit, drag to reorder, buttons on each thumbnail to
//! duplicate or delete it) and a "Nueva diapositiva" tile at the end.

const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const slide = @import("slide.zig");
const slide_deck = @import("slide_deck.zig");
const slide_shapes = @import("slide_shapes.zig");
const slide_text = @import("slide_text.zig");
const view = @import("view.zig");
const topbar = @import("topbar.zig");
const ui = motor.ui;
const gpu = motor.renderer;
const svg = motor.svg;
const w = motor.win32;
const AppState = app_state.AppState;
const SlideState = slide.SlideState;
const Deck = slide_deck.Deck;
const PressKind = slide_deck.PressKind;
const StripIcon = slide_deck.StripIcon;

pub const strip_w: f32 = 208;
pub const head_h: f32 = 40;

// Canvas geometry, in logical pixels.
const left_pad: f32 = 8;
const num_w: f32 = 24;
const thumb_x: f32 = left_pad + num_w;
const right_pad: f32 = 16;
const row_gap: f32 = 18;
const top_pad: f32 = 10;
const bottom_pad: f32 = 16;
const add_h: f32 = 46;
const action_r: f32 = 11;
const action_inset: f32 = 5;
const action_gap: f32 = 4;
const icon_size: f32 = 13;
const wheel_step: f32 = 60;
const drag_start: f32 = 6;
const edge_scroll: f32 = 28;
const polygon_px: i32 = 72;

const head_text: u32 = 0xE8F4FA;
const num_color: u32 = 0xFF6F93AE;
const num_current: u32 = 0xFFF2FAFF;
const accent: u32 = 0xFF38BDF8;
const row_current_bg: u32 = 0x2238BDF8;
const row_hover_bg: u32 = 0x10FFFFFF;
const ring_hover: u32 = 0x995B8DB8;
const card_shadow: u32 = 0x66000610;
const action_bg: u32 = 0xC8061B2E;
const action_hover_bg: u32 = 0xF00E4A6B;
const add_bg: u32 = 0x08FFFFFF;
const add_hover_bg: u32 = 0x1A38BDF8;
const add_border: u32 = 0xFF1B4B72;
const add_text: u32 = 0xFFB5D3E8;
const tip_bg: u32 = 0xF2061B2E;
const insert_color: u32 = 0xFF38BDF8;
const empty_image: u32 = 0xFFE2E8F0;

const svg_head = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2.2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" />";

fn icon(comptime paths: []const u8) []const u8 {
    return svg_head ++ paths ++ "</svg>";
}

const copy_svg = icon("<path d=\"M7 9.667a2.667 2.667 0 0 1 2.667 -2.667h8.666a2.667 2.667 0 0 1 2.667 2.667v8.666a2.667 2.667 0 0 1 -2.667 2.667h-8.666a2.667 2.667 0 0 1 -2.667 -2.667l0 -8.666\" /><path d=\"M4.012 16.737a2.005 2.005 0 0 1 -1.012 -1.737v-10c0 -1.1 .9 -2 2 -2h10c.75 0 1.158 .385 1.5 1\" />");
const trash_svg = icon("<path d=\"M4 7l16 0\" /><path d=\"M10 11l0 6\" /><path d=\"M14 11l0 6\" /><path d=\"M5 7l1 12a2 2 0 0 0 2 2h8a2 2 0 0 0 2 -2l1 -12\" /><path d=\"M9 7v-3a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v3\" />");

fn slideOf(ctx: ?*anyopaque) *SlideState {
    const state: *AppState = @ptrCast(@alignCast(ctx.?));
    return &state.slide;
}

pub fn build(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const d = &state.slide.deck;

    const title = try ui.textNode(a, "Diapositivas");
    _ = title.fontSize(13).fontWeight(900).colorHex(head_text);
    const count = try ui.textStore(u32, a, &d.count_store, "", "");
    _ = count.fontSize(11).fontWeight(700).colorHex(view.chat_placeholder);
    const pill = try ui.div(a);
    _ = pill.flexShrink(0).px(8).py(2).rounded(999).bgColor(ui.rgba(view.chat_attach_bg)).children(&.{count});
    const head = try ui.div(a);
    _ = head.wFull().h(ui.px(head_h)).flexShrink(0).px(16).flex().itemsCenter()
        .with(.{ .justify = .space_between }).children(&.{ title, pill });

    const canvas = try ui.canvas(a);
    _ = canvas.wFull().flex1().minH(ui.px(0))
        .paintCanvasText(paint, state, true)
        .textSink(.{ .on_input = onInput, .on_pointer = onPointer, .on_wheel = onWheel, .on_focus = onFocus, .ctx = state });

    const panel = try ui.div(a);
    _ = panel.w(ui.px(strip_w)).hFull().flexShrink(0).p4(topbar.height, 0, 0, 0).flexCol()
        .bgColor(ui.rgba(view.chat_sidebar_bg))
        .with(.{ .shadow = .{ .offset_x = 6, .offset_y = 0, .blur = 24, .spread = -4, .color = .{ .r = 0, .g = 0.02, .b = 0.05, .a = 0.3 } } })
        .children(&.{ head, canvas });
    d.syncStores();
    return panel;
}

// Geometry, in the canvas's own logical pixels.

const Row = struct { x: f32, y: f32, w: f32, h: f32 };

fn thumbW(d: *const Deck) f32 {
    return @max(40, d.view_w - thumb_x - right_pad);
}

fn thumbH(d: *const Deck) f32 {
    return thumbW(d) / slide.ratio;
}

fn rowStep(d: *const Deck) f32 {
    return thumbH(d) + row_gap;
}

fn contentH(d: *const Deck) f32 {
    return top_pad + @as(f32, @floatFromInt(d.count)) * rowStep(d) + add_h + bottom_pad;
}

fn rowAt(d: *const Deck, pos: usize) Row {
    return .{ .x = thumb_x, .y = top_pad + @as(f32, @floatFromInt(pos)) * rowStep(d) - d.scroll, .w = thumbW(d), .h = thumbH(d) };
}

fn addTile(d: *const Deck) Row {
    return .{ .x = thumb_x, .y = top_pad + @as(f32, @floatFromInt(d.count)) * rowStep(d) - d.scroll, .w = thumbW(d), .h = add_h };
}

fn inside(r: Row, x: f32, y: f32) bool {
    return x >= r.x and x <= r.x + r.w and y >= r.y and y <= r.y + r.h;
}

fn hitRow(d: *const Deck, y: f32) ?usize {
    const fy = y + d.scroll - top_pad + row_gap / 2;
    if (fy < 0) return null;
    const i: usize = @intFromFloat(fy / rowStep(d));
    if (i >= d.count) return null;
    return i;
}

fn gapAt(d: *const Deck, y: f32) usize {
    const fy = y + d.scroll - top_pad + row_gap / 2;
    if (fy <= 0) return 0;
    const g: usize = @intFromFloat(@round(fy / rowStep(d)));
    return @min(g, d.count);
}

fn clampScroll(d: *Deck) void {
    const max = @max(0, contentH(d) - d.view_h);
    d.scroll = std.math.clamp(d.scroll, 0, max);
}

/// Centre of a thumbnail's button, or null when that button isn't shown
/// (delete is hidden while only one slide is left).
fn actionCenter(d: *const Deck, pos: usize, which: StripIcon) ?[2]f32 {
    const r = rowAt(d, pos);
    const cy = r.y + action_inset + action_r;
    const right = r.x + r.w - action_inset - action_r;
    return switch (which) {
        .delete => if (d.count > 1) .{ right, cy } else null,
        .duplicate => .{ if (d.count > 1) right - 2 * action_r - action_gap else right, cy },
    };
}

fn actionAt(d: *const Deck, pos: usize, x: f32, y: f32) ?StripIcon {
    for ([_]StripIcon{ .duplicate, .delete }) |which| {
        const c = actionCenter(d, pos, which) orelse continue;
        const dx = x - c[0];
        const dy = y - c[1];
        if (dx * dx + dy * dy <= (action_r + 1) * (action_r + 1)) return which;
    }
    return null;
}

/// What sits under (x, y): a thumbnail, one of its buttons or the add tile.
const Hit = struct { kind: PressKind, pos: usize };

fn hitAt(d: *const Deck, x: f32, y: f32) ?Hit {
    if (inside(addTile(d), x, y)) return .{ .kind = .add, .pos = d.count };
    const pos = hitRow(d, y) orelse return null;
    const r = rowAt(d, pos);
    if (x < left_pad or x > r.x + r.w + right_pad / 2) return null;
    if (inside(r, x, y)) {
        if (actionAt(d, pos, x, y)) |which| {
            return .{ .kind = switch (which) {
                .duplicate => .duplicate,
                .delete => .delete,
            }, .pos = pos };
        }
    }
    return .{ .kind = .row, .pos = pos };
}

// Input.

fn stateOf(ctx: ?*anyopaque) *SlideState {
    return slideOf(ctx);
}

fn onFocus(_: bool, _: ?*anyopaque) void {}

fn onWheel(notches: f32, ctx: ?*anyopaque) void {
    const d = &stateOf(ctx).deck;
    d.scroll -= notches * wheel_step;
    clampScroll(d);
}

fn onPointer(kind: ui.TextPointerKind, x: f32, y: f32, _: bool, _: u8, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    const d = &s.deck;
    d.mouse = .{ x, y };
    switch (kind) {
        .down => {
            d.dragging = false;
            d.press_y = y;
            d.drag_y = y;
            const hit = hitAt(d, x, y) orelse {
                d.press = null;
                return;
            };
            d.press = hit.pos;
            d.press_kind = hit.kind;
        },
        .drag => {
            if (d.press == null or d.press_kind != .row) return;
            d.drag_y = y;
            if (!d.dragging and @abs(y - d.press_y) > drag_start and d.count > 1) d.dragging = true;
        },
        .up => {
            const pressed = d.press orelse return;
            d.press = null;
            if (d.dragging) {
                d.dragging = false;
                slide_deck.moveToGap(s, pressed, gapAt(d, y));
                return;
            }
            const hit = hitAt(d, x, y) orelse return;
            if (hit.kind != d.press_kind or hit.pos != pressed) return;
            switch (hit.kind) {
                .row => slide_deck.select(s, pressed),
                .duplicate => slide_deck.duplicateSlideAt(s, pressed),
                .delete => slide_deck.deleteSlideAt(s, pressed),
                .add => slide_deck.addSlideAt(s, d.count),
            }
        },
    }
}

fn onInput(ev: motor.window.InputEvent, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    const d = &s.deck;
    const k = switch (ev) {
        .key => |key| key,
        else => return,
    };
    if (k.ctrl) {
        switch (k.vk) {
            w.VK_UP => if (d.current > 0) slide_deck.moveCurrent(s, d.current - 1),
            w.VK_DOWN => slide_deck.moveCurrent(s, d.current + 1),
            'D' => if (!k.repeat) slide_deck.duplicateSlide(s),
            'M' => if (!k.repeat) slide_deck.addSlide(s),
            else => {},
        }
        return;
    }
    switch (k.vk) {
        w.VK_UP => if (d.current > 0) slide_deck.select(s, d.current - 1),
        w.VK_DOWN => slide_deck.select(s, d.current + 1),
        w.VK_HOME => slide_deck.select(s, 0),
        w.VK_END => slide_deck.select(s, d.count - 1),
        w.VK_RETURN => if (!k.repeat) slide_deck.addSlide(s),
        w.VK_DELETE, w.VK_BACK => if (!k.repeat) slide_deck.deleteSlide(s),
        else => {},
    }
}

// Painting.

const Clip = struct { x0: f32, y0: f32, x1: f32, y1: f32 };

const Frame = struct {
    rr: *gpu.Renderer,
    ts: *ui.Typesetter,
    clip: Clip,
    k: f32,
    ox: f32,
    oy: f32,
};

fn color(argb: u32, mul: f32) gpu.Color {
    const a = @as(f32, @floatFromInt((argb >> 24) & 0xFF)) / 255 * mul;
    return .{
        .r = @as(f32, @floatFromInt((argb >> 16) & 0xFF)) / 255 * a,
        .g = @as(f32, @floatFromInt((argb >> 8) & 0xFF)) / 255 * a,
        .b = @as(f32, @floatFromInt(argb & 0xFF)) / 255 * a,
        .a = a,
    };
}

fn solid(rgb: u32) u32 {
    return 0xFF000000 | (rgb & 0xFFFFFF);
}

fn cq(f: *const Frame, x0: f32, y0: f32, x1: f32, y1: f32, lx0: f32, ly0: f32, lx1: f32, ly1: f32, size: [4]f32, radii: [4]f32, fill: gpu.Color, border: gpu.Color, extra: [4]f32) void {
    if (!(x1 > x0 and y1 > y0)) return;
    const cx0 = @max(x0, f.clip.x0);
    const cy0 = @max(y0, f.clip.y0);
    const cx1 = @min(x1, f.clip.x1);
    const cy1 = @min(y1, f.clip.y1);
    if (cx1 <= cx0 or cy1 <= cy0) return;
    const kx = (lx1 - lx0) / (x1 - x0);
    const ky = (ly1 - ly0) / (y1 - y0);
    f.rr.quadEx(cx0, cy0, cx1, cy1, lx0 + (cx0 - x0) * kx, ly0 + (cy0 - y0) * ky, lx0 + (cx1 - x0) * kx, ly0 + (cy1 - y0) * ky, size, radii, fill, border, .{ 1, 0, 0, 0 }, extra);
}

/// Rounded box in device pixels, cropped to the frame's clip.
fn box(f: *const Frame, x: f32, y: f32, bw: f32, bh: f32, radius: f32, ring: f32, fill: gpu.Color, border: gpu.Color) void {
    if (!(bw > 0 and bh > 0)) return;
    const hw = bw / 2;
    const hh = bh / 2;
    const r = @min(radius, @min(hw, hh));
    const b = @min(ring, @min(hw, hh));
    const pad: f32 = 1;
    cq(f, x - pad, y - pad, x + bw + pad, y + bh + pad, -hw - pad, -hh - pad, hw + pad, hh + pad, .{ hw, hh, b, gpu.mode_rect }, .{ r, r, r, r }, fill, border, .{ 0, 0, 0, 0 });
}

fn ellipse(f: *const Frame, x: f32, y: f32, ew: f32, eh: f32, fill: gpu.Color) void {
    const rx = ew / 2;
    const ry = eh / 2;
    if (!(rx > 0 and ry > 0)) return;
    const cx = x + rx;
    const cy = y + ry;
    const pad: f32 = 1.5;
    cq(f, cx - rx - pad, cy - ry - pad, cx + rx + pad, cy + ry + pad, -rx - pad, -ry - pad, rx + pad, ry + pad, .{ rx, ry, 0, gpu.mode_ellipse }, .{ 0, 0, 0, 0 }, fill, .{}, .{ 0, 0, rx, ry });
}

const Kind = enum { image, shape, text };

const Draw = struct {
    kind: Kind,
    order: u16,
    z: i32,
    fx: f32,
    fy: f32,
    fw: f32,
    fh: f32,
    shape: slide_shapes.Shape = .square,
    color: usize = 0,
    text: []const u8 = "",
    img: ?*gpu.Image = null,
};

fn lessByZ(_: void, a: Draw, b: Draw) bool {
    if (a.z != b.z) return a.z < b.z;
    return a.order < b.order;
}

fn polygonImage(d: *Deck, shape: slide_shapes.Shape, color_index: usize) ?*gpu.Image {
    const si = @intFromEnum(shape);
    const img = &d.polygons[si][color_index];
    if (img.w > 0) return img;
    const source = slide_shapes.polygon(shape) orelse return null;
    var doc = svg.parse(d.a, source) catch return null;
    defer doc.deinit();
    const n: usize = @intCast(polygon_px * polygon_px * 4);
    const buf = d.a.alloc(u8, n) catch return null;
    svg.rasterizeInto(&doc, buf, polygon_px, polygon_px, ui.rgb(slide_shapes.colors[color_index]), 1);
    d.polygon_px[si][color_index] = buf;
    img.* = .{ .id = ui.newImageId(), .w = polygon_px, .h = polygon_px, .bgra = buf };
    return img;
}

/// Collects what one slide shows, as fractions of the slide.
fn collect(s: *SlideState, pos: usize, out: []Draw) []Draw {
    const d = &s.deck;
    var n: usize = 0;
    var order: u16 = 0;
    if (pos == d.current) {
        const el = s.elem orelse return out[0..0];
        const r = el.node.getRect();
        if (!(r.w > 1 and r.h > 1)) return out[0..0];
        for (s.groups(), 0..) |group, gi| {
            for (group, 0..) |*item, j| {
                order += 1;
                if (!item.shown.get()) continue;
                const ir = item.elem.node.getRect();
                var dr = Draw{ .kind = .shape, .order = order, .z = item.z, .fx = (ir.x - r.x) / r.w, .fy = (ir.y - r.y) / r.h, .fw = ir.w / r.w, .fh = ir.h / r.h };
                fillDraw(s, &dr, gi, j, item, null);
                out[n] = dr;
                n += 1;
            }
        }
        return out[0..n];
    }
    const p = d.pageAt(pos);
    var idx: usize = 0;
    for (s.groups(), 0..) |group, gi| {
        for (group, 0..) |*item, j| {
            const sv = p.items[idx];
            idx += 1;
            order += 1;
            if (!sv.shown) continue;
            var dr = Draw{ .kind = .shape, .order = order, .z = sv.z, .fx = sv.fx, .fy = sv.fy, .fw = sv.fw, .fh = sv.fh };
            fillDraw(s, &dr, gi, j, item, p);
            out[n] = dr;
            n += 1;
        }
    }
    return out[0..n];
}

fn fillDraw(s: *SlideState, dr: *Draw, gi: usize, j: usize, item: *slide.Item, page: ?*slide_deck.Page) void {
    if (gi == 0) {
        dr.kind = .image;
        const holder = if (page) |p| p.stash[j] else item.elem;
        if (holder) |e| {
            if (e.media_state) |ms| {
                if (ms.img.w > 0) dr.img = &ms.img;
            }
        }
        return;
    }
    if (gi == slide.shape_kinds + 1) {
        dr.kind = .text;
        dr.text = if (page) |p| p.texts[j].items else if (item.input) |inp| inp.getValue() else "";
        return;
    }
    _ = s;
    dr.kind = .shape;
    dr.shape = slide_shapes.all[gi - 1];
    dr.color = j % slide_shapes.colors.len;
}

fn drawSlide(f: *const Frame, s: *SlideState, pos: usize, x: f32, y: f32, tw: f32, th: f32) void {
    var buf: [slide_deck.item_count]Draw = undefined;
    const list = collect(s, pos, &buf);
    std.sort.insertion(Draw, list, {}, lessByZ);
    const d = &s.deck;
    const sc = tw / @max(1, d.slide_w);
    for (list) |dr| {
        const ix = x + dr.fx * tw;
        const iy = y + dr.fy * th;
        const iw = dr.fw * tw;
        const ih = dr.fh * th;
        switch (dr.kind) {
            .image => {
                if (dr.img) |img| {
                    f.rr.drawImageClipped(ix, iy, iw, ih, img, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
                } else {
                    box(f, ix, iy, iw, ih, 6 * sc, 0, color(empty_image, 1), .{});
                }
            },
            .shape => switch (dr.shape) {
                .circle => ellipse(f, ix, iy, iw, ih, color(solid(slide_shapes.colors[dr.color]), 1)),
                .square => box(f, ix, iy, iw, ih, 8 * sc, 0, color(solid(slide_shapes.colors[dr.color]), 1), .{}),
                else => if (polygonImage(d, dr.shape, dr.color)) |img| {
                    f.rr.drawImageClipped(ix, iy, iw, ih, img, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
                },
            },
            .text => {
                if (dr.text.len == 0) continue;
                const size = @max(1.5, @round(slide.text_size * sc * 2) / 2);
                slide_text.wrapped(f.rr, f.ts, dr.text, ix + 10 * sc, iy + 14 * sc, @max(4, iw - 20 * sc), size, size * 1.3, color(solid(slide.text_color), 1), .{ f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1 });
            },
        }
    }
}

/// The white icon for a thumbnail button, rasterized for the current scale.
fn iconImage(d: *Deck, which: StripIcon, k: f32) ?*gpu.Image {
    const i = @intFromEnum(which);
    const px: i32 = @intFromFloat(std.math.clamp(@round(icon_size * k), 8, 64));
    const img = &d.icons[i];
    if (img.w == px and d.icon_px[i].len > 0) return img;
    var doc = svg.parse(d.a, if (which == .duplicate) copy_svg else trash_svg) catch return null;
    defer doc.deinit();
    const n: usize = @intCast(px * px * 4);
    const buf = d.a.alloc(u8, n) catch return null;
    @memset(buf, 0);
    svg.rasterizeInto(&doc, buf, px, px, ui.rgb(0xFFFFFF), 1);
    if (d.icon_px[i].len > 0) d.a.free(d.icon_px[i]);
    d.icon_px[i] = buf;
    img.* = .{ .id = ui.newImageId(), .w = px, .h = px, .bgra = buf };
    return img;
}

fn clipOf(c: Clip) [4]f32 {
    return .{ c.x0, c.y0, c.x1, c.y1 };
}

fn drawAction(f: *const Frame, d: *Deck, pos: usize, which: StripIcon, hovered: bool) void {
    const c = actionCenter(d, pos, which) orelse return;
    const k = f.k;
    const cx = f.ox + c[0] * k;
    const cy = f.oy + c[1] * k;
    const r = action_r * k;
    ellipse(f, cx - r, cy - r, 2 * r, 2 * r, color(if (hovered) action_hover_bg else action_bg, 1));
    if (iconImage(d, which, k)) |img| {
        const s: f32 = @floatFromInt(img.w);
        f.rr.drawImageClipped(@round(cx - s / 2), @round(cy - s / 2), s, s, img, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
    }
}

fn drawTip(f: *const Frame, d: *Deck, pos: usize, which: StripIcon) void {
    const c = actionCenter(d, pos, which) orelse return;
    const k = f.k;
    const ts = f.ts;
    const text = if (which == .duplicate) "Duplicar  ·  Ctrl+D" else "Eliminar  ·  Supr";
    const prev = ts.useWeight(700);
    defer ts.restoreFace(prev);
    const size = @round(12 * k);
    const tw = ts.width(text, size);
    const bw = tw + 18 * k;
    const bh = 26 * k;
    const right = @min(f.ox + (c[0] + action_r) * k, f.clip.x1 - 4 * k);
    const bx = @max(f.clip.x0 + 4 * k, right - bw);
    const by = f.oy + (c[1] + action_r + 6) * k;
    box(f, bx, by, bw, bh, 7 * k, 0, color(tip_bg, 1), .{});
    slide_text.run(f.rr, ts, text, @round(bx + 9 * k), @round(by + bh / 2 + size * 0.36), size, color(0xFFFFFFFF, 1), clipOf(f.clip));
}

fn drawAddTile(f: *const Frame, d: *Deck, hovered: bool) void {
    const r = addTile(d);
    const k = f.k;
    const x = f.ox + r.x * k;
    const y = f.oy + r.y * k;
    const tw = r.w * k;
    const th = r.h * k;
    box(f, x, y, tw, th, 10 * k, 1 * k, color(if (hovered) add_hover_bg else add_bg, 1), color(if (hovered) accent else add_border, 1));
    const ts = f.ts;
    const prev = ts.useWeight(700);
    defer ts.restoreFace(prev);
    const size = @round(12.5 * k);
    const label = "Nueva diapositiva";
    const lw = ts.width(label, size);
    const plus = 11 * k;
    const gap = 7 * k;
    const total = plus + gap + lw;
    const sx = @round(x + (tw - total) / 2);
    const cy = y + th / 2;
    const col = color(if (hovered) 0xFFFFFFFF else add_text, 1);
    const bar = @max(1.5, @round(2 * k));
    box(f, sx, @round(cy - bar / 2), plus, bar, bar / 2, 0, col, .{});
    box(f, @round(sx + plus / 2 - bar / 2), @round(cy - plus / 2), bar, plus, bar / 2, 0, col, .{});
    slide_text.run(f.rr, ts, label, sx + plus + gap, @round(cy + size * 0.36), size, col, clipOf(f.clip));
}

fn drawCard(f: *const Frame, s: *SlideState, pos: usize, rx: f32, ry: f32, tw: f32, th: f32, whole: Clip) void {
    const k = f.k;
    var g = f.*;
    g.clip = whole;
    box(&g, rx - 1 * k, ry + 1 * k, tw + 2 * k, th + 2 * k, 7 * k, 0, color(card_shadow, 1), .{});
    box(&g, rx, ry, tw, th, 6 * k, 0, color(solid(slide.slide_bg), 1), .{});
    g.clip = .{ .x0 = @max(rx, whole.x0), .y0 = @max(ry, whole.y0), .x1 = @min(rx + tw, whole.x1), .y1 = @min(ry + th, whole.y1) };
    if (g.clip.x1 > g.clip.x0 and g.clip.y1 > g.clip.y0) drawSlide(&g, s, pos, rx, ry, tw, th);
}

pub fn paint(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, cw: f32, ch: f32, k: f32, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    const d = &s.deck;
    if (d.pages.len == 0 or !(cw > 0 and ch > 0 and k > 0)) return;
    d.view_w = cw / k;
    d.view_h = ch / k;
    const size = slide_deck.slideSize(s);
    d.slide_w = size[0];
    d.slide_h = size[1];
    const m = rr.getMouse();
    d.mouse_in = m.inside and m.x >= x and m.y >= y and m.x <= x + cw and m.y <= y + ch;
    if (d.mouse_in) d.mouse = .{ (m.x - x) / k, (m.y - y) / k };

    if (d.dragging) {
        if (d.drag_y < edge_scroll) d.scroll -= (edge_scroll - d.drag_y) * 0.35;
        if (d.drag_y > d.view_h - edge_scroll) d.scroll += (d.drag_y - (d.view_h - edge_scroll)) * 0.35;
    }
    if (d.reveal) {
        d.reveal = false;
        const r = rowAt(d, d.current);
        if (r.y < top_pad) d.scroll += r.y - top_pad;
        if (r.y + r.h > d.view_h - top_pad) d.scroll += r.y + r.h - (d.view_h - top_pad);
    }
    clampScroll(d);

    const whole = Clip{ .x0 = x, .y0 = y, .x1 = x + cw, .y1 = y + ch };
    var f = Frame{ .rr = rr, .ts = ts, .clip = whole, .k = k, .ox = x, .oy = y };
    const hover: ?Hit = if (d.mouse_in and !d.dragging) hitAt(d, d.mouse[0], d.mouse[1]) else null;
    if (hover != null) rr.setCursorPointer(true);
    const hover_row: ?usize = if (hover) |h| (if (h.kind != .add) h.pos else null) else null;

    for (0..d.count) |pos| {
        const r = rowAt(d, pos);
        if (r.y + r.h < -12 or r.y > d.view_h + 12) continue;
        const rx = x + r.x * k;
        const ry = y + r.y * k;
        const tw = r.w * k;
        const th = r.h * k;
        const current = pos == d.current;
        const hovered = hover_row == pos;
        const lifted = d.dragging and d.press == pos;
        f.clip = whole;

        rr.alpha_mul = if (lifted) 0.35 else 1;
        if (current or hovered) {
            const bg: u32 = if (current) row_current_bg else row_hover_bg;
            box(&f, x + 6 * k, ry - 8 * k, cw - 12 * k, th + 16 * k, 10 * k, 0, color(bg, 1), .{});
        }

        const prev_face = ts.useWeight(if (current) 900 else 700);
        const num_size = @round(12 * k);
        var num_buf: [8]u8 = undefined;
        const label = std.fmt.bufPrint(&num_buf, "{d}", .{pos + 1}) catch "";
        const lw = ts.width(label, num_size);
        slide_text.run(rr, ts, label, @round(x + (thumb_x - 7) * k - lw), @round(ry + th / 2 + num_size * 0.36), num_size, color(if (current) num_current else num_color, 1), clipOf(whole));
        ts.restoreFace(prev_face);

        if (current) {
            box(&f, rx - 4 * k, ry - 4 * k, tw + 8 * k, th + 8 * k, 9 * k, 2 * k, .{}, color(accent, 1));
        } else if (hovered) {
            box(&f, rx - 4 * k, ry - 4 * k, tw + 8 * k, th + 8 * k, 9 * k, 1.5 * k, .{}, color(ring_hover, 1));
        }
        drawCard(&f, s, pos, rx, ry, tw, th, whole);
        f.clip = whole;
        if ((current or hovered) and !d.dragging) {
            const over: ?StripIcon = if (hover) |h| (if (h.pos == pos) switch (h.kind) {
                .duplicate => StripIcon.duplicate,
                .delete => StripIcon.delete,
                else => null,
            } else null) else null;
            drawAction(&f, d, pos, .duplicate, over == .duplicate);
            drawAction(&f, d, pos, .delete, over == .delete);
        }
        rr.alpha_mul = 1;
    }

    f.clip = whole;
    drawAddTile(&f, d, if (hover) |h| h.kind == .add else false);

    if (hover) |h| {
        switch (h.kind) {
            .duplicate => drawTip(&f, d, h.pos, .duplicate),
            .delete => drawTip(&f, d, h.pos, .delete),
            else => {},
        }
    }

    if (d.dragging) {
        const g = gapAt(d, d.drag_y);
        const gy = top_pad + @as(f32, @floatFromInt(g)) * rowStep(d) - row_gap / 2 - d.scroll;
        box(&f, x + (thumb_x - 6) * k, y + (gy - 1.5) * k, (thumbW(d) + 12) * k, 3 * k, 1.5 * k, 0, color(insert_color, 1), .{});
        const r = rowAt(d, 0);
        const lift_y = d.drag_y - thumbH(d) / 2;
        const lx = x + (r.x + 10) * k;
        const ly = y + lift_y * k;
        const lw = (r.w - 20) * k;
        const lh = lw / slide.ratio;
        if (d.press) |pressed| {
            box(&f, lx - 2 * k, ly - 2 * k, lw + 4 * k, lh + 4 * k, 8 * k, 2 * k, .{}, color(accent, 1));
            drawCard(&f, s, pressed, lx, ly, lw, lh, whole);
        }
    }
}

test "the strip maps a pointer to a slide, its buttons, the gaps and the add tile" {
    var d = Deck{};
    d.count = 3;
    d.view_w = strip_w;
    d.view_h = 400;
    const step = rowStep(&d);
    try std.testing.expectEqual(@as(?usize, 0), hitRow(&d, top_pad + 10));
    try std.testing.expectEqual(@as(?usize, 1), hitRow(&d, top_pad + step + 10));
    try std.testing.expectEqual(@as(?usize, null), hitRow(&d, top_pad + 3 * step + 10));
    try std.testing.expectEqual(@as(usize, 0), gapAt(&d, 0));
    try std.testing.expectEqual(@as(usize, 1), gapAt(&d, top_pad + step - row_gap / 2));
    try std.testing.expectEqual(@as(usize, 3), gapAt(&d, 2000));
    const del = actionCenter(&d, 0, .delete).?;
    try std.testing.expectEqual(PressKind.delete, hitAt(&d, del[0], del[1]).?.kind);
    const dup = actionCenter(&d, 1, .duplicate).?;
    const h = hitAt(&d, dup[0], dup[1]).?;
    try std.testing.expectEqual(PressKind.duplicate, h.kind);
    try std.testing.expectEqual(@as(usize, 1), h.pos);
    const t = addTile(&d);
    try std.testing.expectEqual(PressKind.add, hitAt(&d, t.x + 20, t.y + 10).?.kind);
    try std.testing.expectEqual(PressKind.row, hitAt(&d, thumb_x + 20, top_pad + 60).?.kind);
    d.count = 1;
    try std.testing.expectEqual(@as(?[2]f32, null), actionCenter(&d, 0, .delete));
}
