const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const ops = motor.deck.ops;
const topbar = @import("../../topbar.zig");
const theme = @import("theme.zig");
const gfx = @import("gfx.zig");
const anim = @import("anim.zig");
const ids = @import("ids.zig");
const st = @import("state.zig");
const actions = @import("actions.zig");
const wd = @import("widgets.zig");
const items = @import("bar_items.zig");
const fit = @import("fit.zig");
const qr_menu = @import("../shell/qr.zig");
const state = @import("../state.zig");

const G = gfx.G;
const Id = ids.Id;
const hid = ids.hid;
const BarState = st.BarState;
const SlidesState = state.SlidesState;

pub const max_items = 14;
pub const Item = struct { id: Id, w: f32, x: f32 = 0, page: u2 = 0 };

pub const Row = struct {
    list: [max_items]Item = undefined,
    n: usize = 0,

    fn add(r: *Row, id: Id, w: f32, page: u2) void {
        if (r.n >= max_items) return;
        r.list[r.n] = .{ .id = id, .w = w, .page = page };
        r.n += 1;
    }

    fn place(r: *Row) f32 {
        var x: f32 = 0;
        for (r.list[0..r.n], 0..) |*it, i| {
            if (i > 0) x += theme.gap;
            it.x = x;
            x += it.w;
        }
        return x;
    }

    pub fn find(r: *const Row, id: Id) ?Item {
        for (r.list[0..r.n]) |it| if (it.id == id) return it;
        return null;
    }
};

pub const Layout = struct {
    row: Row = .{},
    tail: Row = .{},
    text: bool = false,
    shift: f32 = 0,
    page0_w: f32 = 0,
    page1_w: f32 = 0,
    vw: f32 = 0,
    tx: f32 = 0,
    prev: bool = false,
    prev_k: f32 = 0,
    w: f32 = 0,
};

pub fn kindOf(s: *SlidesState) st.Kind {
    if (s.sel.items.len != 1) return .none;
    const e = actions.single(s) orelse return .none;
    if (s.editing) |f| if (f.cell != null and e.body == .table) return .text;
    return switch (e.body) {
        .text => .text,
        .svg => |*v| if (qr_menu.isQr(v.source.items)) .qr else .svg,
        .shape => .shape,
        .table => .table,
        .image => .other,
    };
}

pub fn layout(g: *G, s: *SlidesState, b: *BarState) Layout {
    var l: Layout = .{};
    const lw = items.layerWidth(g, s);
    // A locked element shows only its lock (to unlock it) and the assistant.
    if (b.kind != .none and b.kind != .slide and actions.lockedNow(s)) {
        l.tail.add(.lock, theme.btn, 0);
        l.tail.add(.none, theme.sep_w, 0);
        l.tail.add(.ipc, theme.btn, 0);
        l.w = 2 * theme.pad_x + l.tail.place();
        return l;
    }
    switch (b.kind) {
        .none => return l,
        .slide => {
            l.row.add(.slide_bg, 21 + 3 + theme.swatch_w, 0);
            l.row.add(.slide_image, theme.btn, 0);
            l.row.add(.slide_all, theme.btn, 0);
            l.w = 2 * theme.pad_x + l.row.place();
            return l;
        },
        .text => if (b.link_mode) {
            l.row.add(.link, 20, 0);
            l.row.add(.link_input, 220, 0);
            l.row.add(.link_close, theme.btn, 0);
            l.w = 2 * theme.pad_x + l.row.place();
            return l;
        } else {
            l.text = true;
            l.row.add(.font, items.fontWidth(g, s), 1);
            l.row.add(.size, theme.field_icon_w + 2 * theme.step_w + theme.num_w, 1);
            l.row.add(.color, theme.swatch_w, 1);
            l.row.add(.bold, theme.btn, 1);
            l.row.add(.italic, theme.btn, 0);
            l.row.add(.underline, theme.btn, 2);
            if (!b.cell) {
                l.row.add(.link, theme.btn, 2);
                l.row.add(.list, theme.btn, 2);
            }
            l.row.add(.align_, theme.btn, 2);
            l.row.add(.layer, lw, 2);
            _ = l.row.place();
            const it = l.row.find(.italic).?;
            const last = l.row.list[l.row.n - 1];
            l.shift = it.x;
            l.page0_w = it.x + it.w;
            l.page1_w = last.x + last.w - it.x;
        },
        .svg => {
            l.row.add(.svg_size, theme.field_icon_w + 2 * theme.step_w + theme.num_w, 0);
            l.row.add(.svg_fill, theme.swatch_w, 0);
            l.row.add(.svg_bg, 21 + 3 + theme.swatch_w, 0);
            l.row.add(.svg_border, theme.btn, 0);
            _ = l.row.place();
        },
        .qr => {
            l.row.add(.svg_size, theme.field_icon_w + 2 * theme.step_w + theme.num_w, 0);
            l.row.add(.qr_edit, theme.btn, 0);
            l.row.add(.qr_body, theme.swatch_w, 0);
            l.row.add(.qr_bg, 21 + 3 + theme.swatch_w, 0);
            _ = l.row.place();
        },
        .shape => {
            l.row.add(.shape_bg, 21 + 3 + theme.swatch_w, 0);
            l.row.add(.shape_border, theme.btn, 0);
            l.row.add(.shape_radius, theme.btn, 0);
            _ = l.row.place();
        },
        .table => {
            l.row.add(.table_add, theme.btn + 2 + 2 * theme.step_w + theme.num_w, 0);
            l.row.add(.table_bg, theme.swatch_w, 0);
            _ = l.row.place();
        },
        .other => {},
    }
    if (!l.text) l.tail.add(.layer, lw, 0);
    l.tail.add(.lock, theme.btn, 0);
    l.tail.add(.none, theme.sep_w, 0);
    l.tail.add(.ipc, theme.btn, 0);
    l.tail.add(.remove, theme.btn, 0);
    const tail_w = l.tail.place();
    var main_w: f32 = 0;
    if (l.text) {
        const sl = slideState(b, &l);
        l.vw = sl[0];
        l.tx = sl[1];
        b.track_vw = l.vw;
        b.track_x = l.tx;
        l.prev_k = prevProgress(b);
        b.track_p = l.prev_k;
        l.prev = l.prev_k > 0.001;
        main_w = l.vw + (theme.prev_w + theme.gap) * l.prev_k;
    } else if (l.row.n > 0) {
        const last = l.row.list[l.row.n - 1];
        main_w = last.x + last.w;
    }
    l.w = 2 * theme.pad_x + main_w + (if (main_w > 0) theme.gap else 0) + tail_w;
    return l;
}

fn prevProgress(b: *const BarState) f32 {
    if (b.slide.t0 == 0) return if (b.page == 1) 1 else 0;
    const k = anim.eased(.expo_out, b.now, b.slide.t0, 0, 360);
    const to: f32 = if (b.slide.to == 1) 1 else 0;
    return anim.lerp(b.slide.from_p, to, k);
}

fn slideState(b: *BarState, l: *const Layout) [2]f32 {
    if (b.slide.t0 == 0) {
        return if (b.page == 1) .{ l.page1_w, -l.shift } else .{ l.page0_w, 0 };
    }
    const sl = &b.slide;
    sl.to_w = if (sl.to == 1) l.page1_w else l.page0_w;
    sl.to_x = if (sl.to == 1) -l.shift else 0;
    if (sl.from_w == 0) {
        sl.from_w = if (sl.to == 1) l.page0_w else l.page1_w;
        sl.from_x = if (sl.to == 1) 0 else -l.shift;
    }
    if (anim.elapsed(b.now, sl.t0) >= 360) {
        b.page = sl.to;
        sl.* = .{};
        return slideState(b, l);
    }
    const k = anim.eased(.expo_out, b.now, sl.t0, 0, 360);
    return .{ anim.lerp(sl.from_w, sl.to_w, k), anim.lerp(sl.from_x, sl.to_x, k) };
}

pub fn startSlide(b: *BarState, to: u1) void {
    if (b.slide.t0 == 0 and b.page == to) return;
    const mid = b.slide.t0 != 0;
    b.slide = .{ .t0 = b.now, .to = to, .from_p = if (mid) b.track_p else if (to == 1) 0 else 1 };
    if (mid) {
        b.slide.from_w = b.track_vw;
        b.slide.from_x = b.track_x;
    }
    b.closeAll(b.now, null);
    b.tip.shown = false;
    b.tip.target = 0;
}

pub fn areas(s: *SlidesState, b: *BarState) void {
    const v = &s.view;
    b.window = .{ .x0 = theme.edge, .y0 = topbar.height, .x1 = v.w - theme.edge, .y1 = v.h - 10 };
    const tl = v.toLocal(0, 0);
    const br = v.toLocal(s.doc.canvas_w, s.doc.canvas_h);
    b.area = fit.slideArea(.{ .x0 = tl[0], .y0 = tl[1], .x1 = br[0], .y1 = br[1] }, b.window);
}

pub fn place(s: *SlidesState, b: *BarState, w: f32) void {
    const sl = s.slide() orelse return;
    const whole = ops.Box{ .x0 = 0, .y0 = 0, .x1 = s.doc.canvas_w, .y1 = s.doc.canvas_h };
    const box = if (b.kind == .slide) whole else ops.bounds(sl, s.sel.items) orelse return;
    const v = &s.view;
    areas(s, b);
    const tl = v.toLocal(box.x0, box.y0);
    const br = v.toLocal(box.x1, box.y1);
    const at = fit.bar(b.area, w, theme.bar_h, 10, (tl[0] + br[0]) / 2, tl[1], br[1]);
    b.x = @round(at.x);
    b.y = @round(at.y);
    b.w = w;
    b.below = at.flipped;
}

pub fn paint(g: *G, s: *SlidesState, b: *BarState) Layout {
    const l = layout(g, s, b);
    place(s, b, l.w);
    const fx = anim.entrance(b.now, b.enter_t0, b.below);
    const ox = b.x + l.w / 2;
    const oy = if (b.below) b.y else b.y + theme.bar_h;
    const prev = g.push(fx, ox, oy);
    defer g.pop(prev);
    g.shadow(b.x, b.y, l.w, theme.bar_h, theme.bar_radius, theme.shadow_bar);
    g.rect(b.x, b.y, l.w, theme.bar_h, theme.bar_radius, theme.surface);
    g.hit(hid(.bar, 0), b.x, b.y, l.w, theme.bar_h);
    const y = b.y + theme.pad_y;
    var x = b.x + theme.pad_x;
    var order: usize = 0;
    if (l.text) {
        if (l.prev) {
            items.prevButton(g, b, x, y, l.prev_k);
            x += (theme.prev_w + theme.gap) * l.prev_k;
        }
        items.track(g, s, b, &l, x, y, &order);
        x += l.vw + theme.gap;
    } else if (l.row.n > 0) {
        for (l.row.list[0..l.row.n]) |it| {
            items.item(g, s, b, it, b.x + theme.pad_x + it.x, y, order);
            order += 1;
        }
        const last = l.row.list[l.row.n - 1];
        x = b.x + theme.pad_x + last.x + last.w + theme.gap;
    }
    for (l.tail.list[0..l.tail.n]) |it| {
        items.item(g, s, b, it, x + it.x, y, order);
        order += 1;
    }
    return l;
}

test "row places items with the toolbar gap" {
    var r: Row = .{};
    r.add(.bold, 28, 0);
    r.add(.italic, 28, 0);
    try std.testing.expectEqual(@as(f32, 62), r.place());
    try std.testing.expectEqual(@as(f32, 34), r.list[1].x);
}
