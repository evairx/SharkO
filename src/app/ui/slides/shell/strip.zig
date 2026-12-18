const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const ops = motor.deck.ops;
const view = @import("../../view.zig");
const topbar = @import("../../topbar.zig");
const panel_anim = @import("../../panel_anim.zig");
const motion = @import("../../../motion.zig");
const kit = @import("../kit.zig");
const paint = @import("../paint.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

pub const strip_w: f32 = 208;
const head_h: f32 = 40;
const left_pad: f32 = 8;
const num_w: f32 = 24;
const thumb_x: f32 = left_pad + num_w;
const thumb_w: f32 = strip_w - thumb_x - 16;
const thumb_h: f32 = thumb_w * 9 / 16;
const row_gap: f32 = 18;
const pitch: f32 = thumb_h + row_gap;
const top_pad: f32 = 10;
const bottom_pad: f32 = 16;
const add_h: f32 = 46;
const btn_r: f32 = 11;
const wheel_step: f32 = 60;
const drag_start: f32 = 6;

const head_text: u32 = 0xE8F4FA;
const num_color: u32 = 0xFF6F93AE;
const num_current: u32 = 0xFFF2FAFF;
const accent: u32 = 0xFF38BDF8;
const row_current_bg: u32 = 0x2238BDF8;
const row_hover_bg: u32 = 0x10FFFFFF;
const card_shadow: u32 = 0x66000610;
const btn_bg: u32 = 0xC8061B2E;
const btn_hover_bg: u32 = 0xF00E4A6B;
const btn_text: u32 = 0xFFE8F4FA;
const add_bg: u32 = 0x08FFFFFF;
const add_hover_bg: u32 = 0x1A38BDF8;
const add_border: u32 = 0xFF1B4B72;
const add_text: u32 = 0xFFB5D3E8;
const empty_bg: u32 = 0xFFFFFFFF;

const Hit = union(enum) { none, card: usize, copy: usize, remove: usize, add };

pub const Strip = struct {
    a: std.mem.Allocator = undefined,
    panel: ?*panel_anim.Panel = null,
    count: ui.Store(u32) = undefined,
    scroll: f32 = 0,
    view_h: f32 = 0,
    hover: ?[2]f32 = null,
    press: ?usize = null,
    press_y: f32 = 0,
    dragging: bool = false,
    drag_y: f32 = 0,
    seen_current: usize = std.math.maxInt(usize),
    glow: std.ArrayListUnmanaged(f32) = .{},
    clock: motion.Clock = .{},
    inited: bool = false,

    pub fn init(self: *Strip, a: std.mem.Allocator) void {
        self.* = .{ .a = a, .inited = true };
        self.count = ui.Store(u32).init(a, 0);
    }

    pub fn deinit(self: *Strip) void {
        if (!self.inited) return;
        self.glow.deinit(self.a);
        self.count.deinit();
        self.inited = false;
    }
};

pub fn build(a: std.mem.Allocator, s: *SlidesState, panel: *panel_anim.Panel) !*ui.Element {
    const st = &s.frame.strip;
    st.panel = panel;
    const title = try ui.textNode(a, "Diapositivas");
    _ = title.fontSize(13).fontWeight(900).colorHex(head_text);
    const count = try ui.textStore(u32, a, &st.count, "", "");
    _ = count.fontSize(11).fontWeight(700).colorHex(view.chat_placeholder);
    const pill = try ui.div(a);
    _ = pill.flexShrink(0).px(8).py(2).rounded(999).bgColor(ui.rgba(view.chat_attach_bg)).children(&.{count});
    const head = try ui.div(a);
    _ = head.wFull().h(ui.px(head_h)).flexShrink(0).px(16).flex().itemsCenter()
        .with(.{ .justify = .space_between }).children(&.{ title, pill });
    const canvas = try ui.canvas(a);
    _ = canvas.wFull().flex1().minH(ui.px(0)).cursorPointer()
        .paintCanvasText(paintStrip, s, true)
        .on_pointer_move_fn(onMove, s)
        .on_hover_fn(onHover, s)
        .textSink(.{ .on_input = onInput, .on_pointer = onPointer, .on_wheel = onWheel, .on_focus = onFocus, .ctx = s });
    if (s.canvas) |c| _ = canvas.focusTo(c);
    const root = try ui.div(a);
    _ = root.w(ui.px(strip_w)).hFull().flexShrink(0).p4(topbar.height, 0, 0, 0).flexCol()
        .bgColor(ui.rgba(view.chat_sidebar_bg))
        .with(.{ .shadow = .{ .offset_x = 6, .offset_y = 0, .blur = 24, .spread = -4, .color = .{ .r = 0, .g = 0.02, .b = 0.05, .a = 0.3 } } })
        .children(&.{ head, canvas });
    return root;
}

pub fn sync(s: *SlidesState) void {
    s.frame.strip.count.set(@intCast(s.doc.slides.items.len));
}

fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

fn rowTop(st: *const Strip, i: usize) f32 {
    return top_pad + @as(f32, @floatFromInt(i)) * pitch - st.scroll;
}

fn contentH(n: usize) f32 {
    return top_pad + @as(f32, @floatFromInt(n)) * pitch + add_h + bottom_pad;
}

fn maxScroll(st: *const Strip, n: usize) f32 {
    return @max(contentH(n) - st.view_h, 0);
}

fn hitAt(s: *SlidesState, x: f32, y: f32) Hit {
    const st = &s.frame.strip;
    const n = s.doc.slides.items.len;
    const add_top = rowTop(st, n);
    if (y >= add_top and y <= add_top + add_h - 8 and x >= thumb_x and x <= thumb_x + thumb_w) return .add;
    const raw = (y + st.scroll - top_pad) / pitch;
    if (raw < 0) return .none;
    const i: usize = @intFromFloat(@floor(raw));
    if (i >= n) return .none;
    const top = rowTop(st, i);
    if (y > top + thumb_h + 4) return .none;
    const by = top + 5 + btn_r;
    const rx = thumb_x + thumb_w - 5 - btn_r;
    if (dist(x, y, rx, by) <= btn_r + 2 and n > 1) return .{ .remove = i };
    if (dist(x, y, rx - 2 * btn_r - 4, by) <= btn_r + 2) return .{ .copy = i };
    return .{ .card = i };
}

fn dist(x0: f32, y0: f32, x1: f32, y1: f32) f32 {
    return @sqrt((x0 - x1) * (x0 - x1) + (y0 - y1) * (y0 - y1));
}

fn dropAt(s: *SlidesState, y: f32) usize {
    const st = &s.frame.strip;
    const n = s.doc.slides.items.len;
    const raw = (y + st.scroll - top_pad + pitch / 2) / pitch;
    if (raw <= 0) return 0;
    return @min(@as(usize, @intFromFloat(@floor(raw))), n);
}

fn onMove(x: f32, y: f32, ctx: ?*anyopaque) bool {
    of(ctx).frame.strip.hover = .{ x, y };
    return true;
}

fn onHover(hovered: bool, ctx: ?*anyopaque) void {
    if (!hovered) of(ctx).frame.strip.hover = null;
}

fn onWheel(notches: f32, ctx: ?*anyopaque) void {
    const s = of(ctx);
    const st = &s.frame.strip;
    st.scroll = std.math.clamp(st.scroll - notches * wheel_step, 0, maxScroll(st, s.doc.slides.items.len));
}

fn onFocus(_: bool, _: ?*anyopaque) void {}

fn onInput(_: motor.window.InputEvent, _: ?*anyopaque) void {}

fn onPointer(kind: ui.TextPointerKind, x: f32, y: f32, _: bool, _: u8, ctx: ?*anyopaque) void {
    const s = of(ctx);
    const st = &s.frame.strip;
    st.hover = .{ x, y };
    switch (kind) {
        .down => switch (hitAt(s, x, y)) {
            .none => {},
            .add => addAfter(s, s.doc.slides.items.len -| 1),
            .copy => |i| duplicate(s, i),
            .remove => |i| remove(s, i),
            .card => |i| {
                st.press = i;
                st.press_y = y;
                st.dragging = false;
                s.goTo(i);
            },
        },
        .drag => if (st.press != null) {
            if (!st.dragging and @abs(y - st.press_y) > drag_start) st.dragging = true;
            if (st.dragging) {
                st.drag_y = y;
                if (y < 24) st.scroll = @max(st.scroll - 8, 0);
                if (y > st.view_h - 24) st.scroll = @min(st.scroll + 8, maxScroll(st, s.doc.slides.items.len));
            }
        },
        .up => {
            if (st.press) |from| {
                if (st.dragging) {
                    var to = dropAt(s, y);
                    if (to > from) to -= 1;
                    if (to != from) move(s, from, to);
                }
            }
            st.press = null;
            st.dragging = false;
        },
    }
    s.touch();
}

pub fn addAfter(s: *SlidesState, after: usize) void {
    s.record(0);
    const i = ops.addSlide(s.a, &s.doc, if (s.doc.slides.items.len == 0) null else after) catch return;
    s.current = i;
    s.sel.clearRetainingCapacity();
    s.editing = null;
    s.changed();
}

fn duplicate(s: *SlidesState, i: usize) void {
    s.record(0);
    const at = ops.duplicateSlide(s.a, &s.doc, i) catch return;
    s.current = at;
    s.sel.clearRetainingCapacity();
    s.editing = null;
    s.changed();
}

fn remove(s: *SlidesState, i: usize) void {
    if (s.doc.slides.items.len <= 1) return;
    s.record(0);
    ops.deleteSlide(s.a, &s.doc, i);
    if (s.current >= s.doc.slides.items.len) s.current = s.doc.slides.items.len - 1;
    if (s.current > i) s.current -= 1;
    s.sel.clearRetainingCapacity();
    s.editing = null;
    s.changed();
}

fn move(s: *SlidesState, from: usize, to: usize) void {
    s.record(0);
    ops.moveSlide(&s.doc, from, to);
    s.current = to;
    s.sel.clearRetainingCapacity();
    s.editing = null;
    s.changed();
}

fn col(hex: u32, alpha: f32) gpu.Color {
    const a = @as(f32, @floatFromInt((hex >> 24) & 0xFF)) / 255 * alpha;
    return .{
        .r = @as(f32, @floatFromInt((hex >> 16) & 0xFF)) / 255 * a,
        .g = @as(f32, @floatFromInt((hex >> 8) & 0xFF)) / 255 * a,
        .b = @as(f32, @floatFromInt(hex & 0xFF)) / 255 * a,
        .a = a,
    };
}

fn fill(rr: *gpu.Renderer, clip: paint.Clip, x: f32, y: f32, w: f32, h: f32, radius: f32, border: f32, c: gpu.Color, bc: gpu.Color) void {
    const y0 = @max(y, clip.y0);
    const y1 = @min(y + h, clip.y1);
    if (y1 <= y0 or w <= 0) return;
    const r = if (y0 == y and y1 == y + h) radius else 0;
    rr.rect(x, y0, w, y1 - y0, r, border, c, bc);
}

fn text(rr: *gpu.Renderer, ts: *ui.Typesetter, s: []const u8, x: f32, baseline: f32, size: f32, c: gpu.Color, clip: paint.Clip, center: bool) void {
    var width: f32 = 0;
    if (center) {
        var v0 = std.unicode.Utf8View.init(s) catch return;
        var it0 = v0.iterator();
        while (it0.nextCodepoint()) |cp| width += ts.font.advance(ts.glyphIndex(cp), size);
    }
    var pen = if (center) x - width / 2 else x;
    var v = std.unicode.Utf8View.init(s) catch return;
    var it = v.iterator();
    while (it.nextCodepoint()) |cp| {
        const g = ts.glyphIndex(cp);
        const cg = ts.cachedStyled(rr, g, size, false);
        if (cg.w > 0 and baseline > clip.y0 and baseline < clip.y1 + size)
            rr.glyphClipped(@round(pen - cg.shift) + cg.left, baseline + cg.top, cg.region, c, clip.x0, clip.y0, clip.x1, clip.y1);
        pen += ts.font.advance(g, size);
    }
}

fn paintStrip(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, w: f32, h: f32, k: f32, ctx: ?*anyopaque) void {
    const s: *SlidesState = @ptrCast(@alignCast(ctx.?));
    if (!s.inited or !(w > 0 and h > 0 and k > 0)) return;
    const st = &s.frame.strip;
    const n = s.doc.slides.items.len;
    st.view_h = h / k;
    const dt = st.clock.tick(motor.win32.clockNow());
    if (st.seen_current != s.current and n > 0) {
        st.seen_current = s.current;
        const top = rowTop(st, s.current);
        if (top < 0) st.scroll += top - top_pad;
        if (top + thumb_h > st.view_h) st.scroll += top + thumb_h - st.view_h + bottom_pad;
    }
    st.scroll = std.math.clamp(st.scroll, 0, maxScroll(st, n));
    const old_n = st.glow.items.len;
    st.glow.resize(s.a, n) catch return;
    if (n > old_n) @memset(st.glow.items[old_n..], 0);
    const alpha_all: f32 = if (st.panel) |p| p.contentAlpha() else 1;
    const clip = paint.Clip{ .x0 = x, .y0 = y, .x1 = x + w, .y1 = y + h };
    const hit: Hit = if (st.hover) |pos| hitAt(s, pos[0], pos[1]) else .none;
    const prev = ts.useWeight(700);
    defer ts.restoreFace(prev);
    var num_buf: [8]u8 = undefined;
    for (0..n) |i| {
        const item: panel_anim.Item = if (st.panel) |p| p.item(i, n + 1) else .{};
        const alpha = alpha_all * item.alpha;
        const top_l = rowTop(st, i);
        if (top_l + pitch < 0 or top_l > st.view_h) continue;
        const hovered = switch (hit) {
            .card, .copy, .remove => |j| j == i,
            else => false,
        };
        const want: f32 = if (hovered or i == s.current) 1 else 0;
        st.glow.items[i] = motion.damp(st.glow.items[i], want, 0.06, dt);
        const g = st.glow.items[i];
        const lift = -2 * g;
        const ry = y + (top_l - 6 + lift) * k;
        if (i == s.current) {
            fill(rr, clip, x + 4 * k, ry, w - 8 * k, (thumb_h + 12) * k, 10 * k, 0, col(row_current_bg, alpha), col(0, 0));
        } else if (g > 0.01) {
            fill(rr, clip, x + 4 * k, ry, w - 8 * k, (thumb_h + 12) * k, 10 * k, 0, col(row_hover_bg, alpha * g), col(0, 0));
        }
        const label = std.fmt.bufPrint(&num_buf, "{d}", .{i + 1}) catch "";
        const ncol: u32 = if (i == s.current) num_current else num_color;
        text(rr, ts, label, x + (left_pad + num_w / 2) * k, @round(y + (top_l + lift + 16) * k), 11 * k, col(ncol, alpha), clip, true);
        const cx = x + (thumb_x + item.shift) * k;
        const cy = y + (top_l + lift) * k;
        const cw = thumb_w * k;
        const ch = thumb_h * k;
        fill(rr, clip, cx, cy + 3 * k, cw, ch, 6 * k, 0, col(card_shadow, alpha * (0.6 + 0.4 * g)), col(0, 0));
        fill(rr, clip, cx, cy, cw, ch, 4 * k, 0, col(empty_bg, alpha), col(0, 0));
        paint.thumbnail(rr, ts, s, i, cx, cy, cw, ch, k, clip);
        const ring: u32 = if (i == s.current) accent else 0xFF5B8DB8;
        const ring_a = if (i == s.current) alpha else alpha * g * 0.7;
        if (ring_a > 0.01) fill(rr, clip, cx - 2 * k, cy - 2 * k, cw + 4 * k, ch + 4 * k, 6 * k, 2 * k, col(0, 0), col(ring, ring_a));
        if (hovered and !st.dragging) {
            const by = cy + (5 + btn_r) * k;
            const bx = cx + cw - (5 + btn_r) * k;
            button(rr, ts, clip, bx - (2 * btn_r + 4) * k, by, k, "+", hit == .copy and hit.copy == i, alpha);
            if (n > 1) button(rr, ts, clip, bx, by, k, "×", hit == .remove and hit.remove == i, alpha);
        }
    }
    if (st.dragging) {
        const to = dropAt(s, st.drag_y);
        const ly = y + (rowTop(st, to) - row_gap / 2) * k;
        fill(rr, clip, x + thumb_x * k, ly - 1.5 * k, thumb_w * k, 3 * k, 1.5 * k, 0, col(accent, 1), col(0, 0));
    }
    const at = rowTop(st, n);
    const add_item: panel_anim.Item = if (st.panel) |p| p.item(n, n + 1) else .{};
    const add_on = hit == .add;
    fill(rr, clip, x + (thumb_x + add_item.shift) * k, y + at * k, thumb_w * k, (add_h - 8) * k, 8 * k, 1 * k, col(if (add_on) add_hover_bg else add_bg, alpha_all * add_item.alpha), col(add_border, alpha_all * add_item.alpha));
    text(rr, ts, "+ Nueva diapositiva", x + (thumb_x + thumb_w / 2 + add_item.shift) * k, @round(y + (at + (add_h - 8) / 2 + 4.5) * k), 12 * k, col(add_text, alpha_all * add_item.alpha), clip, true);
}

fn button(rr: *gpu.Renderer, ts: *ui.Typesetter, clip: paint.Clip, cx: f32, cy: f32, k: f32, label: []const u8, on: bool, alpha: f32) void {
    const r = btn_r * k;
    fill(rr, clip, cx - r, cy - r, 2 * r, 2 * r, r, 0, col(if (on) btn_hover_bg else btn_bg, alpha), col(0, 0));
    text(rr, ts, label, cx, @round(cy + 5 * k), 15 * k, col(btn_text, alpha), clip, true);
}
