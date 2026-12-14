//! Shared tree helpers: inherited style resolution, layout rect sync,
//! visual bounds tracking, and full/clipped quad painting.
const std = @import("std");
const layout = @import("../layout.zig");
const gpu = @import("../renderer.zig");
const element = @import("element.zig");
const color = @import("color.zig");
const style = @import("style.zig");
const text = @import("text.zig");
const interact = @import("interact.zig");

pub const default_color = color.Rgba{ .r = 0, .g = 0, .b = 0, .a = 1 };
pub const default_font_size: f32 = 16;

pub const MeasureCtx = struct {
    ts: *text.Typesetter,
    elem: *element.Element,
};

fn measureThunk(ctx: ?*anyopaque, known_w: layout.Opt, known_h: layout.Opt, avail_w: layout.Space, avail_h: layout.Space) layout.Size {
    const mc: *MeasureCtx = @ptrCast(@alignCast(ctx.?));
    return switch (mc.elem.kind) {
        .text => mc.ts.measureElem(mc.elem, known_w, known_h, avail_w),
        .svg, .image => if (mc.elem.media_state) |ms| ms.measure(known_w, known_h, avail_w) else .{ .w = known_w.v, .h = known_h.v },
        .input_text => if (mc.elem.input_state) |is| is.measure(mc.ts, mc.elem, known_w, known_h, avail_w, avail_h) else .{ .w = known_w.v, .h = known_h.v },
        else => .{ .w = known_w.v, .h = known_h.v },
    };
}

fn freeMeasureCtx(ctx: ?*anyopaque, a: std.mem.Allocator) void {
    if (ctx) |p| {
        const mc: *MeasureCtx = @ptrCast(@alignCast(p));
        a.destroy(mc);
    }
}

pub const default_font_weight: u16 = 400;

pub fn resolve(ts: *text.Typesetter, e: *element.Element, c: color.Rgba, size: f32) void {
    const weight = if (e.parent) |p| p.used_weight else default_font_weight;
    resolveWeighted(ts, e, c, size, weight);
}

fn resolveWeighted(ts: *text.Typesetter, e: *element.Element, c: color.Rgba, size: f32, weight: u16) void {
    var col = c;
    if (e.user_color) |uc| col = uc;
    var sz = size;
    if (e.font_size_user > 0) sz = e.font_size_user;
    var wt = weight;
    if (e.font_weight_user > 0) wt = e.font_weight_user;
    const measured = e.used_size == sz and e.used_weight == wt;
    if (!color.eql(e.used_color, col) or e.used_size != sz or e.used_weight != wt) {
        e.used_color = col;
        e.used_size = sz;
        e.used_weight = wt;
        e.invalidatePaint();
    }
    if (e.kind == .text) {
        if (!measured) ts.prepare(e);
    }
    if (e.kind == .text or e.kind == .svg or e.kind == .image or e.kind == .input_text) {
        if (e.node.measure == null) {
            const mc = e.a.create(MeasureCtx) catch @panic("ui: oom");
            mc.* = .{ .ts = ts, .elem = e };
            e.node.measure = measureThunk;
            e.node.measure_ctx = mc;
            e.free_measure_ctx = freeMeasureCtx;
        }
    }
    for (e.kids.items) |ch| resolveWeighted(ts, ch, col, sz, wt);
}

pub fn resolveSubtree(ts: *text.Typesetter, e: *element.Element) void {
    var col = default_color;
    var sz = default_font_size;
    if (e.parent) |p| {
        col = p.used_color;
        sz = p.used_size;
    }
    resolve(ts, e, col, sz);
}

pub fn syncLayoutRects(e: *element.Element, changed: ?*std.ArrayListUnmanaged(*element.Element), a: std.mem.Allocator) void {
    const rc = e.node.getRect();
    if (!element.rectEql(rc, e.last_rect)) {
        e.last_rect = rc;
        e.invalidatePaint();
        if (changed) |list| list.append(a, e) catch {};
    }
    for (e.kids.items) |c| syncLayoutRects(c, changed, a);
}

pub fn scaleRadii(r: gpu.Radii, k: f32) gpu.Radii {
    return .{ .tl = r.tl * k, .tr = r.tr * k, .br = r.br * k, .bl = r.bl * k };
}

fn expandRadii(r: gpu.Radii, pad: f32) gpu.Radii {
    return .{
        .tl = if (r.tl > 0) r.tl + pad else 0,
        .tr = if (r.tr > 0) r.tr + pad else 0,
        .br = if (r.br > 0) r.br + pad else 0,
        .bl = if (r.bl > 0) r.bl + pad else 0,
    };
}

pub fn drawnRect(e: *const element.Element, b: layout.Rect, xf: interact.Xform) layout.Rect {
    if (b.w <= 0 or b.h <= 0) return .{};
    const out_pad = if (e.outline_width > 0 and e.outline_color.a > 0) e.outline_width * xf.k else 0;
    var left_pad: f32 = 1 + out_pad;
    var right_pad: f32 = 1 + out_pad;
    var top_pad: f32 = 1 + out_pad;
    var bottom_pad: f32 = 1 + out_pad;
    if (e.shadow) |sh| {
        if (sh.color.a > 0) {
            const extent = @max(0, sh.blur + sh.spread) * xf.k;
            left_pad += @max(0, extent - sh.offset_x * xf.k);
            right_pad += @max(0, extent + sh.offset_x * xf.k);
            top_pad += @max(0, extent - sh.offset_y * xf.k);
            bottom_pad += @max(0, extent + sh.offset_y * xf.k);
        }
    }
    if (e.kind == .text and xf.k == 1 and out_pad == 0 and e.shadow == null) {
        top_pad = 0;
        bottom_pad = 0;
    }
    return .{
        .x = xf.k * b.x + xf.tx - left_pad,
        .y = xf.k * b.y + xf.ty - top_pad,
        .w = b.w * xf.k + left_pad + right_pad,
        .h = b.h * xf.k + top_pad + bottom_pad,
    };
}

fn srcOverPremul(src: gpu.Color, dst: gpu.Color) gpu.Color {
    const ia = 1.0 - src.a;
    return .{
        .r = src.r + dst.r * ia,
        .g = src.g + dst.g * ia,
        .b = src.b + dst.b * ia,
        .a = src.a + dst.a * ia,
    };
}

fn drawBox(rr: *gpu.Renderer, e: *element.Element, b: layout.Rect, xf: interact.Xform, s: f32) void {
    const has_bg = e.bg_color.a > 0;
    const has_border = e.border_width > 0 and e.border_color.a > 0;
    const has_left_border = e.border_left_width > 0 and e.border_left_color.a > 0;
    const has_out = e.outline_width > 0 and e.outline_color.a > 0;
    const has_shadow = if (e.shadow) |sh| sh.color.a > 0 else false;
    const has_glass = e.glass != null;
    if (has_bg or has_border or has_left_border or has_out or has_shadow or has_glass or e.has_painted) {
        e.recordDraw(b, e.bg_color, e.radius, e.scale, e.border_width, e.border_color, e.border_left_width, e.border_left_color, e.outline_width, e.outline_color);
        const k = xf.k * s;
        if (e.shadow) |sh| drawShadow(rr, b, e.radius, xf, s, sh);
        if (e.glass) |gl| {
            const bx = (xf.k * b.x + xf.tx) * s;
            const by = (xf.k * b.y + xf.ty) * s;
            const bw_px = b.w * k;
            const bh_px = b.h * k;
            const fill = e.bg_color.premul();
            const bord = if (has_border) e.border_color.premul() else gpu.Color{};
            rr.glassCard(bx, by, bw_px, bh_px, scaleRadii(e.radius, k), if (has_border) e.border_width * k else 0, fill, bord, gl.blur * k, gl.specular);
            if (has_out) {
                const ow = e.outline_width;
                const ox = (xf.k * b.x + xf.tx - ow * xf.k) * s;
                const oy = (xf.k * b.y + xf.ty - ow * xf.k) * s;
                const ow_px = (b.w + 2 * ow) * k;
                const oh_px = (b.h + 2 * ow) * k;
                rr.rectRounded(ox, oy, ow_px, oh_px, scaleRadii(expandRadii(e.radius, ow), k), ow * k, .{}, e.outline_color.premul());
            }
        } else if (has_border) {
            // CSS border-box: border sits strictly inside `b`, composited over `bg`
            // (`background-clip: border-box`).
            const bx = (xf.k * b.x + xf.tx) * s;
            const by = (xf.k * b.y + xf.ty) * s;
            const bw_px = b.w * k;
            const bh_px = b.h * k;
            const fill = e.bg_color.premul();
            const bord = srcOverPremul(e.border_color.premul(), fill);
            rr.rectRounded(bx, by, bw_px, bh_px, scaleRadii(e.radius, k), e.border_width * k, fill, bord);
            if (has_out) {
                const ow = e.outline_width;
                const ox = (xf.k * b.x + xf.tx - ow * xf.k) * s;
                const oy = (xf.k * b.y + xf.ty - ow * xf.k) * s;
                const ow_px = (b.w + 2 * ow) * k;
                const oh_px = (b.h + 2 * ow) * k;
                rr.rectRounded(ox, oy, ow_px, oh_px, scaleRadii(expandRadii(e.radius, ow), k), ow * k, .{}, e.outline_color.premul());
            }
        } else if (has_bg or has_out) {
            const ow = if (has_out) e.outline_width else 0;
            const bx = (xf.k * b.x + xf.tx - ow * xf.k) * s;
            const by = (xf.k * b.y + xf.ty - ow * xf.k) * s;
            const bw_px = (b.w + 2 * ow) * k;
            const bh_px = (b.h + 2 * ow) * k;
            const rad = if (has_out) expandRadii(e.radius, ow) else e.radius;
            rr.rectRounded(bx, by, bw_px, bh_px, scaleRadii(rad, k), ow * k, e.bg_color.premul(), if (has_out) e.outline_color.premul() else .{});
        }
        if (has_left_border) {
            const bx = (xf.k * b.x + xf.tx) * s;
            const by = (xf.k * b.y + xf.ty) * s;
            rr.rect(bx, by, e.border_left_width * k, b.h * k, 0, 0, e.border_left_color.premul(), .{});
        }
    }
    const glow = e.native_glow;
    if (glow.hover_strength > 0) {
        const x = (xf.k * b.x + xf.tx) * s;
        const y = (xf.k * b.y + xf.ty) * s;
        const w = b.w * xf.k * s;
        const h = b.h * xf.k * s;
        const k = xf.k * s;
        const radii = scaleRadii(e.radius, k);
        const center_x = glow.x * k;
        const center_y = glow.y * k;
        rr.radialGlow(x, y, w, h, radii, center_x, center_y, 260 * k, 0.28 * glow.hover_strength, true);
        rr.radialGlow(x, y, w, h, radii, center_x, center_y, 340 * k, 0.045 * glow.hover_strength, false);
    }
    if (glow.typing_strength > 0) {
        const x = (xf.k * b.x + xf.tx) * s;
        const y = (xf.k * b.y + xf.ty) * s;
        const w = b.w * xf.k * s;
        const h = b.h * xf.k * s;
        const k = xf.k * s;
        const radii = scaleRadii(e.radius, k);
        rr.edgeGlow(x, y, w, h, radii, glow.angle, 14 * k, 0.22 * glow.typing_strength);
        rr.edgeGlow(x, y, w, h, radii, glow.angle, 2.5 * k, glow.typing_strength);
    }
}

fn drawShadow(rr: *gpu.Renderer, b: layout.Rect, radius: gpu.Radii, xf: interact.Xform, s: f32, shadow: style.Shadow) void {
    const w = b.w + 2 * shadow.spread;
    const h = b.h + 2 * shadow.spread;
    if (!(w > 0 and h > 0)) return;
    const k = xf.k * s;
    const x = (xf.k * (b.x + shadow.offset_x - shadow.spread) + xf.tx) * s;
    const y = (xf.k * (b.y + shadow.offset_y - shadow.spread) + xf.ty) * s;
    const r = gpu.Radii{
        .tl = @max(0, radius.tl + shadow.spread),
        .tr = @max(0, radius.tr + shadow.spread),
        .br = @max(0, radius.br + shadow.spread),
        .bl = @max(0, radius.bl + shadow.spread),
    };
    rr.boxShadow(x, y, w * k, h * k, scaleRadii(r, k), shadow.blur * k, shadow.color.premul());
}

pub fn unionRect(a: layout.Rect, b: layout.Rect) layout.Rect {
    if (a.w <= 0 or a.h <= 0) return b;
    if (b.w <= 0 or b.h <= 0) return a;
    const x0 = @min(a.x, b.x);
    const y0 = @min(a.y, b.y);
    const x1 = @max(a.x + a.w, b.x + b.w);
    const y1 = @max(a.y + a.h, b.y + b.h);
    return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
}

pub fn expandRect(r: layout.Rect, pad: f32) layout.Rect {
    if (r.w <= 0 or r.h <= 0) return r;
    return .{ .x = r.x - pad, .y = r.y - pad, .w = r.w + 2 * pad, .h = r.h + 2 * pad };
}

pub fn rectsIntersect(a: layout.Rect, b: layout.Rect) bool {
    return a.w > 0 and a.h > 0 and b.w > 0 and b.h > 0 and
        a.x < b.x + b.w and b.x < a.x + a.w and
        a.y < b.y + b.h and b.y < a.y + a.h;
}

pub fn intersectsAny(r: layout.Rect, clips: []const layout.Rect) bool {
    for (clips) |c| if (rectsIntersect(r, c)) return true;
    return false;
}

pub fn rectCoveredBy(r: layout.Rect, clips: []const layout.Rect) bool {
    for (clips) |c| {
        if (c.x <= r.x and c.y <= r.y and c.x + c.w >= r.x + r.w and c.y + c.h >= r.y + r.h) return true;
    }
    return false;
}

pub fn syncVisualBounds(e: *element.Element, xf_in: interact.Xform) layout.Rect {
    e.prev_vis_bounds = e.vis_bounds;
    if (e.hidden) {
        e.vis_bounds = .{};
        for (e.kids.items) |c| clearVisualBounds(c);
        return .{};
    }
    const b = e.node.getRect();
    var xf = xf_in;
    if (e.scale != 1) xf = xf.scaled(e.scale, b);
    var u = drawnRect(e, b, xf);
    for (e.kids.items) |c| u = unionRect(u, syncVisualBounds(c, xf));
    e.vis_bounds = u;
    return u;
}

fn clearVisualBounds(e: *element.Element) void {
    e.prev_vis_bounds = e.vis_bounds;
    e.vis_bounds = .{};
    for (e.kids.items) |c| clearVisualBounds(c);
}

pub fn ancestorXform(e: *const element.Element) interact.Xform {
    const p = e.parent orelse return interact.identity;
    var xf = ancestorXform(p);
    if (p.scale != 1) xf = xf.scaled(p.scale, p.node.getRect());
    return xf;
}

pub fn elemFlashBox(e: *const element.Element) struct { rect: layout.Rect, rad: gpu.Radii, k: f32 } {
    const b = e.node.getRect();
    var xf = ancestorXform(e);
    if (e.scale != 1) xf = xf.scaled(e.scale, b);
    return .{
        .rect = .{
            .x = xf.k * b.x + xf.tx,
            .y = xf.k * b.y + xf.ty,
            .w = b.w * xf.k,
            .h = b.h * xf.k,
        },
        .rad = e.radius,
        .k = xf.k,
    };
}

fn drawMedia(rr: *gpu.Renderer, e: *element.Element, b: layout.Rect, xf: interact.Xform, s: f32) void {
    const ms = e.media_state orelse return;
    const st = &e.node.style;
    const pad_l = st.padding.left + st.border.left;
    const pad_t = st.padding.top + st.border.top;
    const cw = b.w - pad_l - st.padding.right - st.border.right;
    const ch = b.h - pad_t - st.padding.bottom - st.border.bottom;
    if (!(cw > 0 and ch > 0)) return;

    var image_x = b.x + pad_l;
    var image_y = b.y + pad_t;
    var image_w = cw;
    var image_h = ch;
    if (ms.nat_w > 0 and ms.nat_h > 0 and std.math.isFinite(ms.nat_w) and std.math.isFinite(ms.nat_h)) {
        const fit = @min(cw / ms.nat_w, ch / ms.nat_h);
        image_w = ms.nat_w * fit;
        image_h = ms.nat_h * fit;
        image_x += (cw - image_w) * 0.5;
        image_y += (ch - image_h) * 0.5;
    }

    const k = xf.k * s;
    const dx = (xf.k * image_x + xf.tx) * s;
    const dy = (xf.k * image_y + xf.ty) * s;
    const dw = image_w * k;
    const dh = image_h * k;
    const pw: i32 = @max(1, @as(i32, @intFromFloat(@round(dw))));
    const ph: i32 = @max(1, @as(i32, @intFromFloat(@round(dh))));
    const img = ms.ensureImage(pw, ph, e.used_color) orelse return;
    // Pixel-snap vector SVGs to exact 1:1 texel alignment so small icons stay crisp under scale.
    if (e.kind == .svg) {
        rr.drawImageRounded(@round(dx), @round(dy), @floatFromInt(pw), @floatFromInt(ph), img, scaleRadii(e.radius, k));
    } else {
        rr.drawImageRounded(dx, dy, dw, dh, img, scaleRadii(e.radius, k));
    }
}

fn drawCanvas(rr: *gpu.Renderer, e: *element.Element, b: layout.Rect, xf: interact.Xform, s: f32) void {
    const paint_fn = e.paint_canvas orelse return;
    const k = xf.k * s;
    const x = (xf.k * b.x + xf.tx) * s;
    const y = (xf.k * b.y + xf.ty) * s;
    paint_fn(rr, x, y, b.w * k, b.h * k, k, e.canvas_ctx);
}

fn drawLeafContent(rr: *gpu.Renderer, ts: *text.Typesetter, e: *element.Element, b: layout.Rect, xf: interact.Xform, s: f32) bool {
    switch (e.kind) {
        .text => {
            ts.draw(rr, e, s, xf);
            return true;
        },
        .svg, .image => {
            drawMedia(rr, e, b, xf, s);
            return true;
        },
        .input_text => {
            if (e.input_state) |is| is.draw(rr, ts, e, s, xf);
            return true;
        },
        .canvas => {
            drawCanvas(rr, e, b, xf, s);
            return true;
        },
        else => return false,
    }
}

pub fn paint(rr: *gpu.Renderer, ts: *text.Typesetter, e: *element.Element, s: f32) void {
    paintIn(rr, ts, e, s, interact.identity);
}

fn isLeafKind(e: *const element.Element) bool {
    return e.kind == .text or e.kind == .svg or e.kind == .image or e.kind == .input_text or e.kind == .canvas;
}

pub fn paintIn(rr: *gpu.Renderer, ts: *text.Typesetter, e: *element.Element, s: f32, xf_in: interact.Xform) void {
    if (e.hidden) return;
    if (e.opacity != 1) {
        // The element and its subtree are recorded with their colors faded.
        if (e.opacity <= 0) return;
        const prev_alpha = rr.alpha_mul;
        rr.alpha_mul = prev_alpha * e.opacity;
        defer rr.alpha_mul = prev_alpha;
        paintInOpaque(rr, ts, e, s, xf_in);
        return;
    }
    paintInOpaque(rr, ts, e, s, xf_in);
}

fn paintInOpaque(rr: *gpu.Renderer, ts: *text.Typesetter, e: *element.Element, s: f32, xf_in: interact.Xform) void {
    if (isLeafKind(e)) {
        const b = e.node.getRect();
        var xf = xf_in;
        if (e.scale != 1) xf = xf.scaled(e.scale, b);
        drawBox(rr, e, b, xf, s);
        _ = drawLeafContent(rr, ts, e, b, xf, s);
        return;
    }
    const cacheable = e.kids.items.len > 0 and !e.has_image_subtree and (!e.has_z_subtree or e.isStackingContext());
    var key: element.PaintKey = undefined;
    var m: usize = 0;
    if (cacheable) {
        key = .{ .scale = s, .xf_k = xf_in.k, .xf_tx = xf_in.tx, .xf_ty = xf_in.ty, .atlas = rr.atlasGeneration(), .alpha = rr.alpha_mul };
        if (e.paint_cache.hit(key)) {
            rr.replay(e.paint_cache.quads.items);
            return;
        }
        m = rr.mark();
    }
    const b = e.node.getRect();
    var xf = xf_in;
    if (e.scale != 1) xf = xf.scaled(e.scale, b);
    drawBox(rr, e, b, xf, s);
    if (e.has_z_subtree) {
        e.syncZLayers();
        for (e.z_neg.items) |d| paintIn(rr, ts, d, s, xf);
        for (e.kids.items) |c| paintFlow(rr, ts, c, s, xf);
        for (e.z_pos.items) |d| paintIn(rr, ts, d, s, xf);
    } else {
        for (e.kids.items) |c| paintIn(rr, ts, c, s, xf);
    }
    if (cacheable) {
        if (rr.atlasGeneration() == key.atlas) {
            rr.since(m, &e.paint_cache.quads);
            e.paint_cache.key = key;
            e.paint_cache.ok = true;
        } else {
            e.paint_cache.ok = false;
        }
    }
}

fn paintFlow(rr: *gpu.Renderer, ts: *text.Typesetter, e: *element.Element, s: f32, xf: interact.Xform) void {
    if (e.hidden or e.has_z) return;
    if (e.scale != 1 or e.opacity != 1) {
        paintIn(rr, ts, e, s, xf);
        return;
    }
    const b = e.node.getRect();
    drawBox(rr, e, b, xf, s);
    if (drawLeafContent(rr, ts, e, b, xf, s)) return;
    for (e.kids.items) |c| paintFlow(rr, ts, c, s, xf);
}

pub fn paintClipped(rr: *gpu.Renderer, ts: *text.Typesetter, e: *element.Element, s: f32, xf_in: interact.Xform, clips: []const layout.Rect) void {
    if (e.hidden or !intersectsAny(e.vis_bounds, clips)) return;
    if (e.opacity != 1) {
        if (e.opacity <= 0) return;
        const prev_alpha = rr.alpha_mul;
        rr.alpha_mul = prev_alpha * e.opacity;
        defer rr.alpha_mul = prev_alpha;
        paintClippedOpaque(rr, ts, e, s, xf_in, clips);
        return;
    }
    paintClippedOpaque(rr, ts, e, s, xf_in, clips);
}

fn paintClippedOpaque(rr: *gpu.Renderer, ts: *text.Typesetter, e: *element.Element, s: f32, xf_in: interact.Xform, clips: []const layout.Rect) void {
    const b = e.node.getRect();
    var xf = xf_in;
    if (e.scale != 1) xf = xf.scaled(e.scale, b);
    if (isLeafKind(e)) {
        if (intersectsAny(drawnRect(e, b, xf), clips)) {
            drawBox(rr, e, b, xf, s);
            _ = drawLeafContent(rr, ts, e, b, xf, s);
        }
        return;
    }
    if (intersectsAny(drawnRect(e, b, xf), clips)) {
        drawBox(rr, e, b, xf, s);
    }
    if (e.has_z_subtree) {
        e.syncZLayers();
        for (e.z_neg.items) |d| paintClipped(rr, ts, d, s, xf, clips);
        for (e.kids.items) |c| paintFlowClipped(rr, ts, c, s, xf, clips);
        for (e.z_pos.items) |d| paintClipped(rr, ts, d, s, xf, clips);
    } else {
        for (e.kids.items) |c| paintClipped(rr, ts, c, s, xf, clips);
    }
}

fn paintFlowClipped(rr: *gpu.Renderer, ts: *text.Typesetter, e: *element.Element, s: f32, xf: interact.Xform, clips: []const layout.Rect) void {
    if (e.hidden or e.has_z or !intersectsAny(e.vis_bounds, clips)) return;
    if (e.scale != 1 or e.opacity != 1) {
        paintClipped(rr, ts, e, s, xf, clips);
        return;
    }
    const b = e.node.getRect();
    if (intersectsAny(drawnRect(e, b, xf), clips)) {
        drawBox(rr, e, b, xf, s);
    }
    if (isLeafKind(e)) {
        if (intersectsAny(drawnRect(e, b, xf), clips)) {
            _ = drawLeafContent(rr, ts, e, b, xf, s);
        }
        return;
    }
    for (e.kids.items) |c| paintFlowClipped(rr, ts, c, s, xf, clips);
}
