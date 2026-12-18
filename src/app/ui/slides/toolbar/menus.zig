const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const theme = @import("theme.zig");
const gfx = @import("gfx.zig");
const anim = @import("anim.zig");
const ids = @import("ids.zig");
const st = @import("state.zig");
const fit = @import("fit.zig");
const actions = @import("actions.zig");
const wd = @import("widgets.zig");
const icons = @import("icons.zig");
const items = @import("bar_items.zig");
const fontface = @import("../fontface.zig");
const state = @import("../state.zig");

const G = gfx.G;
const Id = ids.Id;
const hid = ids.hid;
const Icon = icons.Icon;
const BarState = st.BarState;
const SlidesState = state.SlidesState;

pub const Entry = struct { icon: Icon, label: []const u8 };

pub const lists = [_]Entry{
    .{ .icon = .cancel, .label = "Ninguno" },
    .{ .icon = .list, .label = "Viñetas" },
    .{ .icon = .list_numbers, .label = "Números" },
    .{ .icon = .list_details, .label = "Cuadros" },
    .{ .icon = .list_letters, .label = "Letras" },
    .{ .icon = .list_check, .label = "Checks" },
};
pub const list_kinds = [_]model.ListKind{ .none, .bullet, .number, .square, .letter, .check };

pub const aligns = [_]Entry{
    .{ .icon = .align_left, .label = "Izquierda" },
    .{ .icon = .align_center, .label = "Centro" },
    .{ .icon = .align_right, .label = "Derecha" },
    .{ .icon = .align_justify, .label = "Justificado" },
};

pub const layers = [_]Entry{
    .{ .icon = .layer_front, .label = "Mover al frente" },
    .{ .icon = .layer_up, .label = "Mover hacia arriba" },
    .{ .icon = .layer_down, .label = "Mover hacia abajo" },
    .{ .icon = .layer_back, .label = "Mover al fondo" },
};

const opt_h: f32 = 33.5;
const font_opt_h: f32 = 31.5;
const font_list_max: f32 = 184;

pub const XAlign = enum { left, center, right };

fn frame(g: *G, b: *BarState, m: st.Menu, anchor: gfx.Hit, w: f32, h: f32, xa: XAlign, dx: f32) ?[2]f32 {
    const p = b.pop(m);
    if (!p.visible(b.now)) return null;
    const want = switch (xa) {
        .left => anchor.x0 + dx,
        .center => (anchor.x0 + anchor.x1) / 2 - w / 2,
        .right => anchor.x1 - w,
    };
    const at = fit.popup(b.area, b.window, want, w, h, 8, b.y, anchor.y1);
    const x = at.x;
    const y = at.y;
    p.up = at.flipped;
    b.menu_box[@intFromEnum(m)] = .{ x, y, w, h };
    const ox = switch (xa) {
        .left => x,
        .center => x + w / 2,
        .right => x + w,
    };
    _ = g.push(p.fx(b.now), ox, if (at.flipped) y + h else y);
    wd.menuShell(g, x, y, w, h, 12, theme.shadow_pop);
    g.hit(hid(.menu, @intFromEnum(m)), x, y, w, h);
    return .{ x, y };
}

fn option(g: *G, b: *BarState, p: *const anim.Pop, i: usize, h: u32, e: Entry, x: f32, y: f32, w: f32, active: bool, icon_gap: f32, icon_size: f32) void {
    const fx = p.item(b.now, i);
    const prev = g.push(fx, x + w / 2, y + opt_h / 2);
    defer g.pop(prev);
    const hov = wd.hovered(b, h);
    if (hov or active) g.rect(x, y, w, opt_h, 6, theme.raised);
    const on = hov or active;
    g.icon(e.icon, x + 9, y + (opt_h - icon_size) / 2, icon_size, if (on) theme.fg else theme.muted);
    g.text(e.label, x + 9 + icon_size + icon_gap, y + opt_h / 2, 13, 400, if (on) theme.fg else theme.text);
    g.hit(h, x, y, w, opt_h);
}

fn simple(g: *G, b: *BarState, m: st.Menu, trigger: Id, id: Id, entries: []const Entry, w: f32, xa: XAlign, active: ?usize, icon_gap: f32, icon_size: f32) void {
    const anchor = b.hits.find(hid(trigger, 0)) orelse return;
    const n: f32 = @floatFromInt(entries.len);
    const h = 12 + n * opt_h + (n - 1) * 2;
    const saved = g.xf;
    defer g.xf = saved;
    const at = frame(g, b, m, anchor, w, h, xa, 0) orelse return;
    const p = b.pop(m);
    for (entries, 0..) |e, i| {
        const fi: f32 = @floatFromInt(i);
        option(g, b, p, i, hid(id, i), e, at[0] + 6, at[1] + 6 + fi * (opt_h + 2), w - 12, active != null and active.? == i, icon_gap, icon_size);
    }
}

pub fn paint(g: *G, s: *SlidesState, b: *BarState) void {
    simple(g, b, .list, .list, .list_item, &lists, 170, .center, @intFromEnum(actions.listNow(s)), 9, 18);
    simple(g, b, .align_, .align_, .align_item, &aligns, 170, .center, @intFromEnum(actions.alignNow(s)), 9, 18);
    simple(g, b, .layer, .layer, .layer_item, &layers, 176, .right, null, 8, 16);
    fontMenu(g, s, b);
}

pub fn matches(b: *const BarState, name: []const u8) bool {
    const q = query(b);
    return q.len == 0 or std.ascii.indexOfIgnoreCase(name, q) != null;
}

fn query(b: *const BarState) []const u8 {
    if (!b.field.is(hid(.font_search, 0))) return "";
    return std.mem.trim(u8, b.field.text(), " ");
}

fn refresh(s: *SlidesState, b: *const BarState) void {
    if (s.fonts.ready()) {
        s.fonts.reg.filter(query(b), &s.fonts.matches);
    } else s.fonts.matches.clearRetainingCapacity();
}

pub fn fontAt(s: *SlidesState, b: *const BarState, index: usize) ?[]const u8 {
    refresh(s, b);
    var n: usize = 0;
    var it = FontIter.init(s);
    while (it.next()) |name| {
        if (!matches(b, name)) continue;
        if (n == index) return name;
        n += 1;
    }
    return null;
}

const FontIter = struct {
    s: *SlidesState,
    cur: [64]u8 = undefined,
    cur_len: usize = 0,
    stage: u2 = 0,
    i: usize = 0,

    fn init(s: *SlidesState) FontIter {
        var it: FontIter = .{ .s = s };
        const sum = actions.summary(s);
        const name = items.fontName(&sum);
        it.cur_len = @min(name.len, it.cur.len);
        @memcpy(it.cur[0..it.cur_len], name[0..it.cur_len]);
        const installed = s.fonts.ready() and s.fonts.reg.find(name) != null;
        if (std.ascii.eqlIgnoreCase(name, "Lato") or installed) it.stage = 1;
        return it;
    }

    fn current(it: *const FontIter) []const u8 {
        return it.cur[0..it.cur_len];
    }

    fn next(it: *FontIter) ?[]const u8 {
        switch (it.stage) {
            0 => {
                it.stage = 1;
                return it.current();
            },
            1 => {
                it.stage = 2;
                return "Lato";
            },
            else => {
                const list = it.s.fonts.matches.items;
                while (it.i < list.len) {
                    const id = list[it.i];
                    it.i += 1;
                    const n = it.s.fonts.reg.idName(id) orelse continue;
                    if (std.ascii.eqlIgnoreCase(n, "Lato")) continue;
                    return n;
                }
                return null;
            },
        }
    }
};

fn faceText(g: *G, s: *SlidesState, name: []const u8, x: f32, cy: f32, size: f32, c: u32, max_w: f32) void {
    var rs: model.RunStyle = .{ .font = model.FontName.of(name) };
    rs.size = size;
    const face = fontface.resolve(s, &rs);
    if (face.sys == null) {
        _ = g.textFit(name, x, cy, size, 400, c, max_w);
        return;
    }
    const px = size * g.k * g.xf.s;
    const m = fontface.metrics(g.ts, face, px);
    const baseline = @round(g.Y(cy) - (m.ascent + m.descent) / 2 + m.ascent);
    var pen = g.X(x);
    const limit = g.X(x + max_w);
    const tint = g.col(c);
    var view = std.unicode.Utf8View.init(name) catch return;
    var iter = view.iterator();
    while (iter.nextCodepoint()) |cp| {
        const gl = fontface.glyph(g.ts, g.rr, face, cp, px);
        if (pen + gl.advance > limit) break;
        if (gl.w > 0) g.rr.glyphClipped(@round(pen - gl.shift) + gl.left, baseline + gl.top, gl.region, tint, g.clip.x0, g.clip.y0, @min(g.clip.x1, limit), g.clip.y1);
        pen += gl.advance;
    }
}

fn fontMenu(g: *G, s: *SlidesState, b: *BarState) void {
    const anchor = b.hits.find(hid(.font, 0)) orelse return;
    if (!b.pop(.font).visible(b.now)) return;
    refresh(s, b);
    var count: usize = 0;
    var it = FontIter.init(s);
    while (it.next()) |name| {
        if (matches(b, name)) count += 1;
    }
    const n: f32 = @floatFromInt(count);
    const content = if (count == 0) 34 else n * font_opt_h + (n - 1) * 2;
    const list_h = @min(content, font_list_max);
    b.font_max = @max(content - list_h, 0);
    b.font_scroll = std.math.clamp(b.font_scroll, 0, b.font_max);
    const w: f32 = 224;
    const h = 20 + 27 + 8 + list_h;
    const saved = g.xf;
    defer g.xf = saved;
    const at = frame(g, b, .font, anchor, w, h, .left, -8) orelse return;
    const p = b.pop(.font);
    const x = at[0] + 10;
    var y = at[1] + 10;
    const iw = w - 20;
    {
        const sp = g.push(p.item(b.now, 0), x + iw / 2, y + 13.5);
        defer g.pop(sp);
        const sh = hid(.font_search, 0);
        g.rect(x, y, iw, 27, 6, theme.raised);
        g.icon(.search, x + 9, y + 6.5, 14, theme.muted);
        wd.fieldText(g, b, sh, "", x + 9 + 14 + 7, iw - 39, y + 13.5, 12.5, 400, theme.fg, .left, "Buscar fuentes");
        g.hit(sh, x, y, iw, 27);
    }
    y += 27 + 8;
    const clip = g.clipTo(x, y, iw, list_h);
    defer g.unclip(clip);
    g.hit(hid(.menu, @intFromEnum(st.Menu.font)), x, y, iw, list_h);
    if (count == 0) {
        g.text(if (s.fonts.ready()) "No se encontraron fuentes" else "Cargando fuentes…", x + 8, y + 17, 12, 400, theme.muted);
        return;
    }
    var i: usize = 0;
    var it2 = FontIter.init(s);
    const cur = it2.current();
    while (it2.next()) |name| {
        if (!matches(b, name)) continue;
        const fi: f32 = @floatFromInt(i);
        const oy = y + fi * (font_opt_h + 2) - b.font_scroll;
        if (oy + font_opt_h >= y and oy <= y + list_h) {
            const ip = g.push(p.item(b.now, @min(i + 1, 11)), x + iw / 2, oy + font_opt_h / 2);
            const fh = hid(.font_item, i);
            const hov = wd.hovered(b, fh);
            const active = std.ascii.eqlIgnoreCase(name, cur);
            if (hov) g.rect(x, oy, iw, font_opt_h, 5, theme.raised);
            faceText(g, s, name, x + 8, oy + font_opt_h / 2, 13, if (hov or active) theme.fg else theme.text, iw - 16 - @as(f32, if (active) 22 else 0));
            if (active) g.icon(.check, x + iw - 8 - 14, oy + (font_opt_h - 14) / 2, 14, theme.fg);
            g.hit(fh, x, oy, iw, font_opt_h);
            g.pop(ip);
        }
        i += 1;
    }
}

pub fn scroll(b: *BarState, notches: f32) bool {
    if (!b.isOpen(.font)) return false;
    const box = b.menu_box[@intFromEnum(st.Menu.font)];
    const m = b.mouse;
    if (m[0] < box[0] or m[0] > box[0] + box[2] or m[1] < box[1] or m[1] > box[1] + box[3]) return false;
    b.font_scroll = std.math.clamp(b.font_scroll - notches * 40, 0, b.font_max);
    return true;
}

test "font filter ignores case" {
    var b: BarState = .{};
    b.field.focus(hid(.font_search, 0), "", 64, 0);
    _ = b.field.insert('m');
    _ = b.field.insert('O');
    try std.testing.expect(matches(&b, "Montserrat"));
    try std.testing.expect(!matches(&b, "Lato"));
}
