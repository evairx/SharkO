const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const slide = @import("slide.zig");
const slide_deck = @import("slide_deck.zig");
const slide_shapes = @import("slide_shapes.zig");
const view = @import("view.zig");
const topbar = @import("topbar.zig");
const ui = motor.ui;
const gpu = motor.renderer;
const svg = motor.svg;
const w = motor.win32;
const AppState = app_state.AppState;
const SlideState = slide.SlideState;
const Deck = slide_deck.Deck;

pub const strip_w: f32 = 184;
const num_w: f32 = 22;
const row_gap: f32 = 14;
const top_pad: f32 = 6;
const side_pad: f32 = 6;
const button_h: f32 = 32;
const wheel_step: f32 = 60;
const drag_start: f32 = 6;
const edge_scroll: f32 = 28;
const polygon_px: i32 = 72;

const num_color: u32 = 0xFF7FA6C2;
const num_current: u32 = 0xFFF2FAFF;
const ring_current: u32 = 0xFF38BDF8;
const ring_hover: u32 = 0xFF5B8DB8;
const insert_color: u32 = 0xFF38BDF8;
const empty_image: u32 = 0xFFE2E8F0;
const bar_text: u32 = 0xE8F4FA;

const svg_head = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" />";

fn icon(comptime paths: []const u8) []const u8 {
    return svg_head ++ paths ++ "</svg>";
}

const plus_svg = icon("<path d=\"M12 5l0 14\" /><path d=\"M5 12l14 0\" />");
const copy_svg = icon("<path d=\"M7 9.667a2.667 2.667 0 0 1 2.667 -2.667h8.666a2.667 2.667 0 0 1 2.667 2.667v8.666a2.667 2.667 0 0 1 -2.667 2.667h-8.666a2.667 2.667 0 0 1 -2.667 -2.667l0 -8.666\" /><path d=\"M4.012 16.737a2.005 2.005 0 0 1 -1.012 -1.737v-10c0 -1.1 .9 -2 2 -2h10c.75 0 1.158 .385 1.5 1\" />");
const up_svg = icon("<path d=\"M12 5l0 14\" /><path d=\"M18 11l-6 -6\" /><path d=\"M6 11l6 -6\" />");
const down_svg = icon("<path d=\"M12 5l0 14\" /><path d=\"M18 13l-6 6\" /><path d=\"M6 13l6 6\" />");
const trash_svg = icon("<path d=\"M4 7l16 0\" /><path d=\"M10 11l0 6\" /><path d=\"M14 11l0 6\" /><path d=\"M5 7l1 12a2 2 0 0 0 2 2h8a2 2 0 0 0 2 -2l1 -12\" /><path d=\"M9 7v-3a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v3\" />");

pub const Tip = struct {
    deck: *Deck,
    text: []const u8,
};

fn slideOf(ctx: ?*anyopaque) *SlideState {
    const state: *AppState = @ptrCast(@alignCast(ctx.?));
    return &state.slide;
}

fn onNew(ctx: ?*anyopaque) void {
    slide_deck.addSlide(slideOf(ctx));
}

fn onDuplicate(ctx: ?*anyopaque) void {
    slide_deck.duplicateSlide(slideOf(ctx));
}

fn onDelete(ctx: ?*anyopaque) void {
    slide_deck.deleteSlide(slideOf(ctx));
}

fn onUp(ctx: ?*anyopaque) void {
    const s = slideOf(ctx);
    if (s.deck.current > 0) slide_deck.moveCurrent(s, s.deck.current - 1);
}

fn onDown(ctx: ?*anyopaque) void {
    const s = slideOf(ctx);
    slide_deck.moveCurrent(s, s.deck.current + 1);
}

fn onTipHover(hovered: bool, ctx: ?*anyopaque) void {
    const t: *Tip = @ptrCast(@alignCast(ctx.?));
    if (hovered) t.deck.tip_label.set(t.text);
    t.deck.tip_shown.set(hovered);
}

fn withTip(a: std.mem.Allocator, d: *Deck, el: *ui.Element, text: []const u8) !*ui.Element {
    const t = try a.create(Tip);
    t.* = .{ .deck = d, .text = text };
    return el.on_hover_fn(onTipHover, t);
}

fn iconButton(a: std.mem.Allocator, svg_src: []const u8) !*ui.Element {
    const ic = try ui.svg(a, svg_src);
    _ = ic.w(ui.px(18)).h(ui.px(18));
    const button = try ui.button(a, "");
    _ = button.flex1().h(ui.px(button_h)).rounded(8).colorHex(bar_text)
        .hover_of(&.{.{ .bg = ui.rgba(view.chat_attach_hover_bg) }})
        .children(&.{ic});
    return button;
}

pub fn build(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const s = &state.slide;
    const d = &s.deck;

    const title = try ui.textNode(a, "Diapositivas");
    _ = title.fontSize(13).fontWeight(900).colorHex(bar_text);
    const head = try ui.div(a);
    _ = head.wFull().flexShrink(0).px(6).py(2).children(&.{title});

    const canvas = try ui.canvas(a);
    _ = canvas.wFull().flex1().minH(ui.px(0))
        .paintCanvasText(paint, state, true)
        .textSink(.{ .on_input = onInput, .on_pointer = onPointer, .on_wheel = onWheel, .on_focus = onFocus, .ctx = state });

    const plus = try ui.svg(a, plus_svg);
    _ = plus.w(ui.px(18)).h(ui.px(18));
    const new_text = try ui.textNode(a, "Nueva");
    _ = new_text.fontSize(13).fontWeight(700);
    const new_button = try ui.button(a, "");
    _ = new_button.wFull().h(ui.px(button_h + 2)).gap(6).rounded(9).colorHex(0xFFFFFF)
        .bgColor(ui.rgba(view.chat_send_bg))
        .hover_of(&.{.{ .bg = ui.rgba(view.chat_send_hover_bg) }})
        .children(&.{ plus, new_text })
        .on_click_fn(onNew, state);
    _ = try withTip(a, d, new_button, "Nueva diapositiva  ·  Ctrl+M");

    const duplicate = try withTip(a, d, try iconButton(a, copy_svg), "Duplicar  ·  Ctrl+D");
    _ = duplicate.on_click_fn(onDuplicate, state);
    const up = try withTip(a, d, try iconButton(a, up_svg), "Subir  ·  Ctrl+↑");
    _ = up.on_click_fn(onUp, state);
    const down = try withTip(a, d, try iconButton(a, down_svg), "Bajar  ·  Ctrl+↓");
    _ = down.on_click_fn(onDown, state);
    const delete = try withTip(a, d, try iconButton(a, trash_svg), "Eliminar  ·  Supr");
    _ = delete.on_click_fn(onDelete, state);
    try ui.displayStore(a, delete, &d.can_delete, .flex, .none);
    const delete_off = try ui.div(a);
    {
        const ic = try ui.svg(a, trash_svg);
        _ = ic.w(ui.px(18)).h(ui.px(18));
        _ = delete_off.flex1().h(ui.px(button_h)).flex().itemsCenter().justifyCenter()
            .opacityBy(0.35).colorHex(bar_text).children(&.{ic});
    }
    _ = try withTip(a, d, delete_off, "Eliminar: queda una sola diapositiva");
    try ui.displayStore(a, delete_off, &d.can_delete, .none, .flex);

    const tools = try ui.div(a);
    _ = tools.wFull().flex().itemsCenter().gap(2).children(&.{ duplicate, up, down, delete, delete_off });

    const footer = try ui.div(a);
    _ = footer.wFull().flexShrink(0).flexCol().gap(6).p4(6, 0, 0, 0).children(&.{ tools, new_button });

    const tip_text = try ui.textStore([]const u8, a, &d.tip_label, "", "");
    _ = tip_text.fontSize(12).fontWeight(700).colorHex(0xFFFFFF);
    const tip_box = try ui.div(a);
    _ = tip_box.absolute().left(8).right(8).bottom(button_h * 2 + 26).px(10).py(7).rounded(9).z(6)
        .bgColor(ui.rgba(0xF0061B2E)).flex().justifyCenter()
        .with(.{ .pointer = false }).children(&.{tip_text});
    try ui.displayStore(a, tip_box, &d.tip_shown, .flex, .none);

    const panel = try ui.div(a);
    _ = panel.relative().w(ui.px(strip_w)).hFull().p(8).flexCol().gap(6).rounded(14)
        .bgColor(ui.rgba(view.chat_attach_bg)).border(1, view.chat_attach_border)
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 10, .blur = 26, .spread = -6, .color = ui.rgba(0x8C010810) } })
        .children(&.{ head, canvas, footer, tip_box });

    const side = try ui.div(a);
    _ = side.flexShrink(0).hFull().p4(topbar.height + 6, 0, 40, 14).children(&.{panel});
    d.syncStores();
    return side;
}

// Geometry, in the canvas's own logical pixels.

const Row = struct { x: f32, y: f32, w: f32, h: f32 };

fn thumbW(d: *const Deck) f32 {
    return @max(40, d.view_w - num_w - side_pad);
}

fn thumbH(d: *const Deck) f32 {
    return thumbW(d) / slide.ratio;
}

fn rowStep(d: *const Deck) f32 {
    return thumbH(d) + row_gap;
}

fn contentH(d: *const Deck) f32 {
    return top_pad * 2 + @as(f32, @floatFromInt(d.count)) * rowStep(d) - row_gap;
}

fn rowAt(d: *const Deck, pos: usize) Row {
    return .{ .x = num_w, .y = top_pad + @as(f32, @floatFromInt(pos)) * rowStep(d) - d.scroll, .w = thumbW(d), .h = thumbH(d) };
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
            d.press = hitRow(d, y);
            d.press_y = y;
            d.dragging = false;
            d.drag_y = y;
        },
        .drag => {
            if (d.press == null) return;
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
            if (hitRow(d, y) == pressed) slide_deck.select(s, pressed);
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

fn glyphs(f: *const Frame, text: []const u8, x: f32, baseline: f32, size: f32, col: gpu.Color) void {
    const ts = f.ts;
    var pen = x;
    var it = (std.unicode.Utf8View.init(text) catch return).iterator();
    while (it.nextCodepoint()) |cp| {
        const g = ts.glyphIndex(cp);
        const cg = ts.cachedStyled(f.rr, g, size, false);
        if (cg.w > 0) f.rr.glyphClipped(@round(pen - cg.shift) + cg.left, baseline + cg.top, cg.region, col, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
        pen += ts.font.advance(g, size);
    }
}

/// Draws `text` wrapped to `max_w` (device px) from the top-left (x, y).
fn wrapped(f: *const Frame, text: []const u8, x: f32, y: f32, max_w: f32, size: f32, line_h: f32, col: gpu.Color) void {
    const ts = f.ts;
    const ascent = ts.font.metrics(size).ascent;
    var baseline = y + ascent;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var rest = line;
        while (true) {
            if (baseline - ascent > f.clip.y1) return;
            var cut = rest.len;
            if (ts.width(rest, size) > max_w) {
                var good: usize = 0;
                var last_space: ?usize = null;
                var i: usize = 0;
                while (i < rest.len) {
                    const n = std.unicode.utf8ByteSequenceLength(rest[i]) catch 1;
                    const next = @min(rest.len, i + n);
                    if (ts.width(rest[0..next], size) > max_w) break;
                    if (rest[i] == ' ') last_space = i;
                    good = next;
                    i = next;
                }
                cut = if (last_space) |sp| (if (sp > 0) sp else good) else good;
                if (cut == 0) cut = @min(rest.len, std.unicode.utf8ByteSequenceLength(rest[0]) catch 1);
            }
            glyphs(f, rest[0..cut], x, @round(baseline), size, col);
            baseline += line_h;
            rest = std.mem.trimLeft(u8, rest[cut..], " ");
            if (rest.len == 0) break;
        }
    }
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
                wrapped(f, dr.text, ix + 10 * sc, iy + 14 * sc, @max(4, iw - 20 * sc), size, size * 1.3, color(solid(slide.text_color), 1));
            },
        }
    }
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
    d.mouse_in = m.x >= x and m.y >= y and m.x <= x + cw and m.y <= y + ch;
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
    const hover: ?usize = if (d.mouse_in and d.press == null) hitRow(d, d.mouse[1]) else null;
    if (hover != null) rr.setCursorPointer(true);

    for (0..d.count) |pos| {
        const r = rowAt(d, pos);
        if (r.y + r.h < -4 or r.y > d.view_h + 4) continue;
        const rx = x + r.x * k;
        const ry = y + r.y * k;
        const tw = r.w * k;
        const th = r.h * k;
        const current = pos == d.current;
        const lifted = d.dragging and d.press == pos;

        f.clip = whole;
        const prev_face = ts.useWeight(if (current) 900 else 700);
        const num_size = @round(12 * k);
        var num_buf: [8]u8 = undefined;
        const label = std.fmt.bufPrint(&num_buf, "{d}", .{pos + 1}) catch "";
        const lw = ts.width(label, num_size);
        glyphs(&f, label, @round(x + (num_w - 6) * k - lw), @round(ry + ts.font.metrics(num_size).ascent + 2 * k), num_size, color(if (current) num_current else num_color, 1));
        ts.restoreFace(prev_face);

        const alpha: f32 = if (lifted) 0.4 else 1;
        rr.alpha_mul = alpha;
        if (current) {
            box(&f, rx - 3 * k, ry - 3 * k, tw + 6 * k, th + 6 * k, 8 * k, 2.5 * k, .{}, color(ring_current, 1));
        } else if (hover == pos) {
            box(&f, rx - 3 * k, ry - 3 * k, tw + 6 * k, th + 6 * k, 8 * k, 1.5 * k, .{}, color(ring_hover, 1));
        }
        box(&f, rx, ry, tw, th, 5 * k, 0, color(solid(slide.slide_bg), 1), .{});
        f.clip = .{ .x0 = @max(rx, whole.x0), .y0 = @max(ry, whole.y0), .x1 = @min(rx + tw, whole.x1), .y1 = @min(ry + th, whole.y1) };
        if (f.clip.x1 > f.clip.x0 and f.clip.y1 > f.clip.y0) drawSlide(&f, s, pos, rx, ry, tw, th);
        rr.alpha_mul = 1;
    }

    f.clip = whole;
    if (d.dragging) {
        const g = gapAt(d, d.drag_y);
        const gy = top_pad + @as(f32, @floatFromInt(g)) * rowStep(d) - row_gap / 2 - d.scroll;
        box(&f, x + (num_w - 4) * k, y + (gy - 1.5) * k, (thumbW(d) + 8) * k, 3 * k, 1.5 * k, 0, color(insert_color, 1), .{});
        const r = rowAt(d, 0);
        const lift_y = d.drag_y - thumbH(d) / 2;
        const lx = x + (r.x + 10) * k;
        const ly = y + lift_y * k;
        const lw = (r.w - 20) * k;
        const lh = lw / slide.ratio;
        if (d.press) |pressed| {
            box(&f, lx, ly, lw, lh, 5 * k, 2 * k, color(solid(slide.slide_bg), 1), color(ring_current, 1));
            f.clip = .{ .x0 = @max(lx, whole.x0), .y0 = @max(ly, whole.y0), .x1 = @min(lx + lw, whole.x1), .y1 = @min(ly + lh, whole.y1) };
            if (f.clip.x1 > f.clip.x0 and f.clip.y1 > f.clip.y0) drawSlide(&f, s, pressed, lx, ly, lw, lh);
        }
    }
}

test "the strip maps a pointer height to a slide and to the gap between slides" {
    var d = Deck{};
    d.count = 3;
    d.view_w = num_w + side_pad + 160;
    d.view_h = 400;
    const step = rowStep(&d);
    try std.testing.expectEqual(@as(?usize, 0), hitRow(&d, top_pad + 10));
    try std.testing.expectEqual(@as(?usize, 1), hitRow(&d, top_pad + step + 10));
    try std.testing.expectEqual(@as(?usize, null), hitRow(&d, top_pad + 3 * step + 10));
    try std.testing.expectEqual(@as(usize, 0), gapAt(&d, 0));
    try std.testing.expectEqual(@as(usize, 1), gapAt(&d, top_pad + step - row_gap / 2));
    try std.testing.expectEqual(@as(usize, 3), gapAt(&d, 2000));
}
