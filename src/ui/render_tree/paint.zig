const layout = @import("../../layout.zig");
const gpu = @import("../../renderer.zig");
const element = @import("../element.zig");
const text = @import("../text.zig");
const interact = @import("../interact.zig");
const render_tree = @import("../render_tree.zig");
const drawnRect = render_tree.drawnRect;
const drawBox = render_tree.drawBox;
const intersectsAny = render_tree.intersectsAny;
const drawLeafContent = render_tree.drawLeafContent;

pub fn paint(rr: *gpu.Renderer, ts: *text.Typesetter, e: *element.Element, s: f32) void {
    paintIn(rr, ts, e, s, interact.identity);
}

pub fn isLeafKind(e: *const element.Element) bool {
    return e.kind == .text or e.kind == .svg or e.kind == .image or e.kind == .input_text or e.kind == .canvas;
}

pub fn paintIn(rr: *gpu.Renderer, ts: *text.Typesetter, e: *element.Element, s: f32, xf_in: interact.Xform) void {
    if (e.hidden) return;
    if (e.opacity != 1) {
        if (e.opacity <= 0) return;
        const prev_alpha = rr.alpha_mul;
        rr.alpha_mul = prev_alpha * e.opacity;
        defer rr.alpha_mul = prev_alpha;
        paintInOpaque(rr, ts, e, s, xf_in);
        return;
    }
    paintInOpaque(rr, ts, e, s, xf_in);
}

pub fn paintInOpaque(rr: *gpu.Renderer, ts: *text.Typesetter, e: *element.Element, s: f32, xf_in: interact.Xform) void {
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

pub fn paintFlow(rr: *gpu.Renderer, ts: *text.Typesetter, e: *element.Element, s: f32, xf: interact.Xform) void {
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

pub fn paintClippedOpaque(rr: *gpu.Renderer, ts: *text.Typesetter, e: *element.Element, s: f32, xf_in: interact.Xform, clips: []const layout.Rect) void {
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

pub fn paintFlowClipped(rr: *gpu.Renderer, ts: *text.Typesetter, e: *element.Element, s: f32, xf: interact.Xform, clips: []const layout.Rect) void {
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
