const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const theme = @import("theme.zig");
const gfx = @import("gfx.zig");
const anim = @import("anim.zig");
const ids = @import("ids.zig");
const st = @import("state.zig");
const actions = @import("actions.zig");
const wd = @import("widgets.zig");
const bar = @import("bar.zig");
const state = @import("../state.zig");
const qr_menu = @import("../shell/qr.zig");

const G = gfx.G;
const Id = ids.Id;
const hid = ids.hid;
const BarState = st.BarState;
const SlidesState = state.SlidesState;

pub fn fontName(sum: *const motor.deck.ops.StyleSummary) []const u8 {
    if (sum.font) |*f| return f.slice();
    return "Lato";
}

pub fn fontWidth(g: *G, s: *SlidesState) f32 {
    const sum = actions.summary(s);
    const nw = @min(g.textW(fontName(&sum), 13, 700), theme.font_name_max);
    return 14 + theme.icon_size + 6 + nw + 6 + theme.icon_size;
}

pub fn layerWidth(g: *G, s: *SlidesState) f32 {
    var buf: [8]u8 = undefined;
    const t = wd.fmtInt(&buf, @floatFromInt(actions.layerNum(s)));
    return 14 + theme.icon_size + 5 + g.textW(t, 12.5, 700);
}

pub fn prevButton(g: *G, b: *BarState, x0: f32, y: f32, k: f32) void {
    const h = hid(.prev, 0);
    const hov = wd.hovered(b, h) and b.slide.t0 == 0;
    const x = x0 - theme.prev_w * (1 - k);
    const clip = g.clipTo(x0, b.y - 4, theme.prev_w * k, theme.bar_h + 8);
    defer g.unclip(clip);
    if (hov) g.rect(x, y, theme.prev_w, theme.btn, theme.btn_radius, theme.raised);
    var fx: anim.Fx = .{};
    if (b.slide.t0 != 0 and b.slide.to == 1) {
        const t = anim.back(b.now, b.slide.t0, 80, 280, 1.7);
        const o = anim.eased(.power2_out, b.now, b.slide.t0, 80, 160);
        fx = .{ .opacity = o, .scale = anim.lerp(0.78, 1, t), .dx = 6 * (1 - t) };
    } else if (b.slide.t0 != 0) {
        const t = anim.eased(.power2_in, b.now, b.slide.t0, 0, 160);
        fx = .{ .opacity = 1 - t, .scale = anim.lerp(1, 0.8, t), .dx = -4 * t };
    }
    const cx = x + theme.prev_w / 2;
    const cy = y + theme.btn / 2;
    const p = g.push(fx, cx, cy);
    g.icon(.chevron_left, cx - 9, cy - 9, theme.icon_size, if (hov) theme.fg else theme.muted);
    g.pop(p);
    if (k > 0.5) g.hit(h, x0, y, theme.prev_w * k, theme.btn);
}

fn group(id: Id) u1 {
    return switch (id) {
        .font, .size, .color, .bold => 0,
        else => 1,
    };
}

pub fn track(g: *G, s: *SlidesState, b: *BarState, l: *const bar.Layout, x: f32, y: f32, order: *usize) void {
    const clip = g.clipTo(x, b.y - 4, l.vw, theme.bar_h + 8);
    defer g.unclip(clip);
    const sliding = b.slide.t0 != 0;
    var j_in: usize = 0;
    for (l.row.list[0..l.row.n]) |it| {
        var fx: anim.Fx = .{};
        if (!sliding) {
            if (b.page == 0 and it.page == 2) continue;
            if (b.page == 1 and it.page == 1) continue;
            if (b.page == 0 and it.id == .italic) {
                order.* += 1;
                continue;
            }
        } else {
            const incoming = group(it.id) == b.slide.to;
            if (incoming) {
                const dir: f32 = if (b.slide.to == 1) 10 else -10;
                fx = anim.stagger(b.now, b.slide.t0 + 50 * std.time.ns_per_ms, j_in, 20, 260, 1.4, 0.9, dir, 0);
                j_in += 1;
            } else {
                const t = anim.eased(.power2_in, b.now, b.slide.t0, 0, 140);
                fx = .{ .opacity = 1 - t, .scale = anim.lerp(1, 0.92, t) };
            }
        }
        const ix = x + l.tx + it.x;
        const p = g.push(fx, ix + it.w / 2, y + theme.btn / 2);
        item(g, s, b, it, ix, y, order.*);
        g.pop(p);
        order.* += 1;
    }
    var ov: f32 = 0;
    if (!sliding) {
        ov = if (b.page == 0) 1 else 0;
    } else if (b.slide.to == 1) {
        ov = 1 - anim.eased(.power2_out, b.now, b.slide.t0, 0, 160);
    } else ov = anim.eased(.power2_out, b.now, b.slide.t0, 80, 220);
    if (ov <= 0.01) return;
    const ox = x + l.vw - theme.more_w;
    const p = g.push(.{ .opacity = ov }, 0, 0);
    defer g.pop(p);
    const w0 = theme.more_w * 0.38;
    const w1 = theme.more_w * 0.24;
    g.linear(ox, y, w0, theme.btn, .{ 0, 0, 0, 0 }, theme.surface & 0x00FFFFFF, theme.withAlpha(theme.surface, 0.92), 90);
    g.linear(ox + w0, y, w1, theme.btn, .{ 0, 0, 0, 0 }, theme.withAlpha(theme.surface, 0.92), theme.surface, 90);
    g.rect(ox + w0 + w1, y, theme.more_w - w0 - w1, theme.btn, 0, theme.surface);
    const h = hid(.next, 0);
    const hov = wd.hovered(b, h);
    var nfx: anim.Fx = .{};
    if (sliding and b.slide.to == 1) {
        const t = anim.eased(.power3_in, b.now, b.slide.t0, 0, 140);
        nfx = .{ .opacity = 1 - t, .scale = anim.lerp(1, 0.84, t), .dx = 7 * t };
    } else if (sliding) {
        const t = anim.back(b.now, b.slide.t0, 100, 300, 1.8);
        const o = anim.eased(.power2_out, b.now, b.slide.t0, 100, 180);
        nfx = .{ .opacity = o, .scale = anim.lerp(0.78, 1, t), .dx = -6 * (1 - t) };
    } else if (b.enter_t0 != 0) {
        const t = anim.back(b.now, b.enter_t0, 0, 300, 1.8);
        nfx = .{ .scale = anim.lerp(0.8, 1, t), .dx = -5 * (1 - t) };
    }
    const bx = x + l.vw - theme.btn;
    const cx = bx + theme.btn / 2;
    const cy = y + theme.btn / 2;
    const np = g.push(nfx, cx, cy);
    g.icon(.chevron_right, cx - 9, cy - 9, theme.icon_size, if (hov) theme.fg else theme.text_dim);
    g.pop(np);
    g.hit(h, ox, y, theme.more_w, theme.btn);
}

pub fn item(g: *G, s: *SlidesState, b: *BarState, it: bar.Item, x: f32, y: f32, order: usize) void {
    var fx = anim.entranceItem(b.now, b.enter_t0, order);
    if (b.bounce != 0 and ids.idOf(b.bounce) == it.id) fx.scale *= anim.bounce(b.now, b.bounce_t0);
    const p = g.push(fx, x + it.w / 2, y + theme.btn / 2);
    defer g.pop(p);
    draw(g, s, b, it, x, y);
}

fn btn(g: *G, b: *BarState, id: Id, ic: @import("icons.zig").Icon, x: f32, y: f32, active: bool) void {
    wd.iconBtn(g, b, hid(id, 0), ic, x, y, theme.btn, theme.btn, active, theme.icon_size);
}

fn bgGroup(g: *G, b: *BarState, id: Id, x: f32, y: f32, fill: model.Fill) void {
    g.icon(.background, x + 2, y + (theme.btn - theme.icon_size) / 2, theme.icon_size, theme.muted);
    wd.swatch(g, b, hid(id, 0), x + 21 + 3 + 4, y + theme.btn / 2, theme.swatch, fill);
}

fn draw(g: *G, s: *SlidesState, b: *BarState, it: bar.Item, x: f32, y: f32) void {
    var buf: [16]u8 = undefined;
    switch (it.id) {
        .none => wd.sep(g, x, y),
        .font => fontButton(g, s, b, x, y, it.w),
        .size => {
            wd.fieldIcon(g, .text_size, x, y);
            _ = wd.numField(g, b, hid(.size_minus, 0), hid(.size, 0), hid(.size_plus, 0), wd.fmtInt(&buf, actions.sizeNow(s)), x + theme.field_icon_w, y);
        },
        .color => wd.swatch(g, b, hid(.color, 0), x + 4, y + theme.btn / 2, theme.swatch, .{ .solid = actions.textColor(s) }),
        .bold => btn(g, b, .bold, .bold, x, y, actions.summary(s).bold orelse false),
        .italic => btn(g, b, .italic, .italic, x, y, actions.summary(s).italic orelse false),
        .underline => btn(g, b, .underline, .underline, x, y, actions.summary(s).underline orelse false),
        .link => if (b.link_mode) {
            g.icon(.link, x + 2, y + (theme.btn - theme.icon_size) / 2, theme.icon_size, theme.muted);
        } else btn(g, b, .link, .link, x, y, actions.linkNow(s) != null),
        .list => btn(g, b, .list, .list, x, y, actions.listNow(s) != .none or b.isOpen(.list)),
        .align_ => btn(g, b, .align_, switch (actions.alignNow(s)) {
            .left => .align_left,
            .center => .align_center,
            .right => .align_right,
            .justify => .align_justify,
        }, x, y, b.isOpen(.align_)),
        .layer => layerButton(g, s, b, x, y, it.w),
        .ipc => btn(g, b, .ipc, .spark, x, y, false),
        .remove => btn(g, b, .remove, .trash, x, y, false),
        .link_input => linkInput(g, s, b, x, y, it.w),
        .link_close => btn(g, b, .link_close, .x, x, y, false),
        .svg_size => {
            wd.fieldIcon(g, .text_size, x, y);
            _ = wd.numField(g, b, hid(.svg_size_minus, 0), hid(.svg_size, 0), hid(.svg_size_plus, 0), wd.fmtInt(&buf, actions.elemW(s)), x + theme.field_icon_w, y);
        },
        .svg_fill => wd.swatch(g, b, hid(.svg_fill, 0), x + 4, y + theme.btn / 2, theme.swatch, .{ .solid = actions.svgColor(s) }),
        .svg_bg => bgGroup(g, b, .svg_bg, x, y, actions.fillNow(s)),
        .svg_border => btn(g, b, .svg_border, .border_weight, x, y, b.isOpen(.border) or actions.lineNow(s, null).visible()),
        .shape_bg => bgGroup(g, b, .shape_bg, x, y, actions.fillNow(s)),
        .shape_border => btn(g, b, .shape_border, .border_weight, x, y, b.isOpen(.border)),
        .shape_radius => btn(g, b, .shape_radius, .border_corner, x, y, b.isOpen(.radius)),
        .table_add => {
            btn(g, b, .table_add, .row_insert, x, y, false);
            _ = wd.numField(g, b, hid(.table_minus, 0), hid(.table_count, 0), hid(.table_plus, 0), wd.fmtInt(&buf, @floatFromInt(b.table_count)), x + theme.btn + 2, y);
        },
        .table_bg => wd.swatch(g, b, hid(.table_bg, 0), x + 4, y + theme.btn / 2, theme.swatch, .{ .solid = actions.cellFill(s) }),
        .slide_bg => bgGroup(g, b, .slide_bg, x, y, actions.slideFill(s)),
        .qr_edit => btn(g, b, .qr_edit, .qrcode, x, y, s.frame.qr.open.get()),
        .qr_body => wd.swatch(g, b, hid(.qr_body, 0), x + 4, y + theme.btn / 2, theme.swatch, qr_menu.selectedFill(s, .qr_body)),
        .qr_bg => bgGroup(g, b, .qr_bg, x, y, qr_menu.selectedFill(s, .qr_bg)),
        .slide_image => btn(g, b, .slide_image, .photo, x, y, actions.slideImage(s)),
        .slide_all => btn(g, b, .slide_all, .stack, x, y, false),
        .lock => btn(g, b, .lock, if (actions.lockedNow(s)) .lock else .lock_open, x, y, actions.lockedNow(s)),
        else => {},
    }
}

fn fontButton(g: *G, s: *SlidesState, b: *BarState, x: f32, y: f32, w: f32) void {
    const h = hid(.font, 0);
    if (wd.hovered(b, h)) g.rect(x, y, w, theme.btn, theme.btn_radius, theme.raised);
    const iy = y + (theme.btn - theme.icon_size) / 2;
    g.icon(.typography, x + 7, iy, theme.icon_size, theme.muted);
    const sum = actions.summary(s);
    const nx = x + 7 + theme.icon_size + 6;
    const nw = g.textFit(fontName(&sum), nx, y + theme.btn / 2, 13, 700, theme.fg, theme.font_name_max);
    g.iconTurned(.caret_down, nx + nw + 6, iy, theme.icon_size, theme.muted, b.pop(.font).caret(b.now));
    g.hit(h, x, y, w, theme.btn);
}

fn layerButton(g: *G, s: *SlidesState, b: *BarState, x: f32, y: f32, w: f32) void {
    const h = hid(.layer, 0);
    const on = wd.hovered(b, h) or b.isOpen(.layer);
    if (on) g.rect(x, y, w, theme.btn, theme.btn_radius, theme.raised);
    g.icon(.stack_middle, x + 7, y + (theme.btn - theme.icon_size) / 2, theme.icon_size, if (on) theme.fg else theme.muted);
    var buf: [8]u8 = undefined;
    g.text(wd.fmtInt(&buf, @floatFromInt(actions.layerNum(s))), x + 7 + theme.icon_size + 5, y + theme.btn / 2, 12.5, 700, theme.fg);
    g.hit(h, x, y, w, theme.btn);
}

fn linkInput(g: *G, s: *SlidesState, b: *BarState, x: f32, y: f32, w: f32) void {
    _ = s;
    const h = hid(.link_input, 0);
    g.rect(x, y, w, theme.btn, 6, theme.raised);
    const clip = g.clipTo(x + 9, y, w - 18, theme.btn);
    wd.fieldText(g, b, h, "", x + 9, w - 18, y + theme.btn / 2, 12.5, 400, theme.fg, .left, "https://ejemplo.com");
    g.unclip(clip);
    g.hit(h, x, y, w, theme.btn);
}
