const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const layout = @import("layout.zig");
const sysfonts = @import("sysfonts.zig");
const state_mod = @import("state.zig");
const fontlist = @import("fontlist.zig");
const app_view = @import("../view.zig");
const fx = @import("../fx.zig");
const motion = @import("../../motion.zig");
const ui = motor.ui;
const gpu = motor.renderer;
const DocState = state_mod.DocState;
const Attr = model.Attr;

pub const Row = fontlist.Row;

const button_h: f32 = 32;
const bar_text: u32 = 0xE8F4FA;
const active_bg: u32 = 0xFF1F5C8E;
const label_max_w: f32 = 94;
const label_size: f32 = 13;
const ellipsis = "…";
const tools_left: f32 = 192;

const chevron_svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" /><path d=\"M6 9l6 6l6 -6\" /></svg>";

const indicator_pop: fx.PresenceOpts = .{
    .from_scale = 0.6,
    .enter = motion.springs.bouncy,
    .exit = motion.SpringConfig.of(0.16, 0),
};

const tip_in: fx.PresenceOpts = .{
    .from_scale = 0.9,
    .enter = motion.SpringConfig.of(0.22, 0.2),
    .exit = motion.SpringConfig.of(0.12, 0),
};

const panel_in: fx.PresenceOpts = .{
    .from_scale = 0.96,
    .enter = motion.SpringConfig.of(0.3, 0.12),
    .exit = motion.SpringConfig.of(0.16, 0),
};

pub const Glyph = struct {
    region: gpu.AtlasRegion = .{},
    left: f32 = 0,
    top: f32 = 0,
    shift: f32 = 0,
    w: i32 = 0,
    advance: f32 = 0,
    bold_dx: f32 = 0,
};

pub const Fonts = struct {
    a: std.mem.Allocator = undefined,
    reg: sysfonts.Registry = .{},
    inited: bool = false,
    ts: ?*ui.Typesetter = null,
    faces: std.AutoHashMapUnmanaged(u32, ?sysfonts.FaceRef) = .{},
    label: ui.Store([]const u8) = undefined,
    open: ui.Store(bool) = undefined,
    tip_shown: ui.Store(bool) = undefined,
    label_buf: [2][96]u8 = undefined,
    label_flip: bool = false,
    current: Attr = .{},
    seen_ready: bool = false,
    search: ?*ui.Element = null,
    search_had_focus: bool = false,
    query: [64]u8 = undefined,
    query_len: usize = 0,
    rows: std.ArrayListUnmanaged(Row) = .{},
    matches: std.ArrayListUnmanaged(u16) = .{},
    scroll: f32 = 0,
    view_h: f32 = 0,
    hover_y: ?f32 = null,
    preview_loads: u32 = 0,

    pub fn init(self: *Fonts, a: std.mem.Allocator) void {
        self.* = .{ .a = a, .inited = true };
        self.label = ui.stores([]const u8, a, "Lato");
        self.open = ui.stores(bool, a, false);
        self.tip_shown = ui.stores(bool, a, false);
        self.reg.start(a);
    }

    pub fn deinit(self: *Fonts) void {
        if (!self.inited) return;
        self.reg.deinit();
        self.faces.deinit(self.a);
        self.rows.deinit(self.a);
        self.matches.deinit(self.a);
        self.label.deinit();
        self.open.deinit();
        self.tip_shown.deinit();
        self.inited = false;
    }

    pub fn ready(self: *Fonts) bool {
        return self.inited and self.reg.ready();
    }

    pub fn cached(self: *Fonts, id: u16, bold: bool, italic: bool) ?*const ?sysfonts.FaceRef {
        return self.faces.getPtr(faceKey(id, bold, italic));
    }

    pub fn face(self: *Fonts, id: u16, bold: bool, italic: bool) ?sysfonts.FaceRef {
        if (id == 0 or !self.ready()) return null;
        const key = faceKey(id, bold, italic);
        if (self.faces.get(key)) |hit| return hit;
        const r = self.reg.face(id, bold, italic);
        self.faces.put(self.a, key, r) catch {};
        return r;
    }

    pub fn queryText(self: *const Fonts) []const u8 {
        return self.query[0..self.query_len];
    }

    pub fn isOpen(self: *Fonts) bool {
        return self.inited and self.open.get();
    }

    pub fn close(self: *Fonts) void {
        if (!self.inited) return;
        self.open.set(false);
        self.hover_y = null;
        self.search_had_focus = false;
        if (self.search) |el| {
            if (el.input_state) |is| is.focused = false;
        }
    }

    pub fn escape(self: *Fonts) bool {
        if (!self.isOpen()) return false;
        self.close();
        return true;
    }

    pub fn show(self: *Fonts) void {
        if (!self.inited) return;
        self.query_len = 0;
        if (self.search) |el| _ = el.value("");
        self.hover_y = null;
        fontlist.rebuild(self);
        fontlist.scrollToCurrent(self);
        self.tip_shown.set(false);
        self.open.set(true);
    }

    pub fn sync(self: *Fonts, attr: Attr) void {
        syncLabel(self, attr);
    }

    pub fn displayName(self: *Fonts, font: u14) []const u8 {
        if (font == 0) return "Lato";
        if (!self.ready()) return "Cargando…";
        return self.reg.idName(font) orelse "Lato";
    }
};

fn faceKey(id: u16, bold: bool, italic: bool) u32 {
    return @as(u32, id) * 4 + @intFromBool(bold) + @as(u32, @intFromBool(italic)) * 2;
}

fn owner(fonts: *Fonts) *DocState {
    return @fieldParentPtr("fonts", fonts);
}

const Pick = struct { ref: sysfonts.FaceRef, g: u16 };

fn pick(fonts: *Fonts, ts: *ui.Typesetter, cp: u21, attr: Attr) ?Pick {
    fonts.ts = ts;
    if (attr.font == 0) return null;
    const ref = fonts.face(attr.font, attr.weight != .regular, attr.italic) orelse return null;
    const g = ref.font.glyphIndex(cp);
    if (g == 0) return null;
    return .{ .ref = ref, .g = g };
}

pub fn advance(fonts: *Fonts, ts: *ui.Typesetter, cp: u21, attr: Attr) f32 {
    const size: f32 = @floatFromInt(attr.size);
    if (pick(fonts, ts, cp, attr)) |p| return p.ref.font.advance(p.g, size);
    const prev = ts.useWeight(attr.weightValue());
    defer ts.restoreFace(prev);
    return ts.charAdvance(cp, size);
}

pub fn metrics(fonts: *Fonts, ts: *ui.Typesetter, attr: Attr) layout.Metrics {
    fonts.ts = ts;
    const size: f32 = @floatFromInt(attr.size);
    if (attr.font != 0) {
        if (fonts.face(attr.font, attr.weight != .regular, attr.italic)) |ref| {
            const m = ref.font.metrics(size);
            return .{ .ascent = m.ascent, .descent = m.descent };
        }
    }
    const prev = ts.useWeight(attr.weightValue());
    defer ts.restoreFace(prev);
    const m = ts.font.metrics(size);
    return .{ .ascent = m.ascent, .descent = m.descent };
}

pub fn glyph(fonts: *Fonts, ts: *ui.Typesetter, rr: *gpu.Renderer, cp: u21, attr: Attr, size_px: f32) Glyph {
    if (pick(fonts, ts, cp, attr)) |p| {
        const cg = ts.cachedFont(rr, p.ref.font, p.ref.font_id, p.g, size_px, p.ref.synthetic_italic);
        return .{
            .region = cg.region,
            .left = cg.left,
            .top = cg.top,
            .shift = cg.shift,
            .w = cg.w,
            .advance = p.ref.font.advance(p.g, size_px),
            .bold_dx = if (p.ref.synthetic_bold) @max(1, @round(size_px / 28)) else 0,
        };
    }
    const prev = ts.useWeight(attr.weightValue());
    defer ts.restoreFace(prev);
    const g = ts.glyphIndex(cp);
    const cg = ts.cachedStyled(rr, g, size_px, attr.italic);
    return .{
        .region = cg.region,
        .left = cg.left,
        .top = cg.top,
        .shift = cg.shift,
        .w = cg.w,
        .advance = ts.font.advance(g, size_px),
    };
}

pub fn sync(fonts: *Fonts, attr: Attr) void {
    syncLabel(fonts, attr);
}

fn syncLabel(fonts: *Fonts, attr: Attr) void {
    if (!fonts.inited) return;
    fonts.current = attr;
    const name = fonts.displayName(attr.font);
    const buf = &fonts.label_buf[@intFromBool(fonts.label_flip)];
    fonts.label_flip = !fonts.label_flip;
    fonts.label.set(fit(fonts, name, buf));
}

fn fit(fonts: *Fonts, name: []const u8, buf: *[96]u8) []const u8 {
    const view = std.unicode.Utf8View.init(name) catch return "Lato";
    const ts = fonts.ts orelse return cutChars(view, buf, 14);
    const prev = ts.useWeight(700);
    defer ts.restoreFace(prev);
    if (ts.width(name, label_size) <= label_max_w and name.len <= buf.len) return copyInto(buf, name);
    const room = label_max_w - ts.width(ellipsis, label_size);
    var it = view.iterator();
    var w: f32 = 0;
    var end: usize = 0;
    while (it.nextCodepointSlice()) |cs| {
        const cp = std.unicode.utf8Decode(cs) catch break;
        const cw = ts.charAdvance(cp, label_size);
        if (w + cw > room or end + cs.len + ellipsis.len > buf.len) break;
        w += cw;
        end += cs.len;
    }
    return withEllipsis(buf, std.mem.trimRight(u8, name[0..end], " "));
}

fn cutChars(view: std.unicode.Utf8View, buf: *[96]u8, max: usize) []const u8 {
    var it = view.iterator();
    var n: usize = 0;
    var end: usize = 0;
    while (it.nextCodepointSlice()) |cs| : (n += 1) {
        if (n >= max or end + cs.len + ellipsis.len > buf.len) return withEllipsis(buf, view.bytes[0..end]);
        end += cs.len;
    }
    return copyInto(buf, view.bytes);
}

fn copyInto(buf: *[96]u8, s: []const u8) []const u8 {
    const n = @min(s.len, buf.len);
    @memcpy(buf[0..n], s[0..n]);
    return buf[0..n];
}

fn withEllipsis(buf: *[96]u8, s: []const u8) []const u8 {
    const n = @min(s.len, buf.len - ellipsis.len);
    @memcpy(buf[0..n], s[0..n]);
    @memcpy(buf[n .. n + ellipsis.len], ellipsis);
    return buf[0 .. n + ellipsis.len];
}

pub fn apply(fonts: *Fonts, font: u14) void {
    const s = owner(fonts);
    fonts.close();
    s.setInline(.{ .font = font });
}

fn onToggle(ctx: ?*anyopaque) void {
    const fonts: *Fonts = @ptrCast(@alignCast(ctx.?));
    if (fonts.open.get()) fonts.close() else fonts.show();
}

fn onTipHover(hovered: bool, ctx: ?*anyopaque) void {
    const fonts: *Fonts = @ptrCast(@alignCast(ctx.?));
    fonts.tip_shown.set(hovered and !fonts.open.get());
}

fn onSearch(text: []const u8, ctx: ?*anyopaque) void {
    const fonts: *Fonts = @ptrCast(@alignCast(ctx.?));
    var n = @min(text.len, fonts.query.len);
    while (n > 0 and n < text.len and (text[n] & 0xC0) == 0x80) n -= 1;
    @memcpy(fonts.query[0..n], text[0..n]);
    fonts.query_len = n;
    fonts.scroll = 0;
    fontlist.rebuild(fonts);
}

fn onSubmit(_: []const u8, ctx: ?*anyopaque) void {
    const fonts: *Fonts = @ptrCast(@alignCast(ctx.?));
    if (fontlist.firstChoice(fonts)) |font| apply(fonts, font);
}

fn step(ctx: *anyopaque, _: f32, _: i64) bool {
    const fonts: *Fonts = @ptrCast(@alignCast(ctx));
    if (!fonts.inited) return false;
    if (!fonts.seen_ready and fonts.reg.ready()) {
        fonts.seen_ready = true;
        owner(fonts).lay.version = 0;
        sync(fonts, fonts.current);
        if (fonts.open.get()) fontlist.rebuild(fonts);
    }
    if (!fonts.open.get()) {
        fonts.search_had_focus = false;
        return false;
    }
    const el = fonts.search orelse return false;
    const focused = if (el.input_state) |is| is.focused else false;
    if (fonts.search_had_focus and !focused) fonts.close() else fonts.search_had_focus = focused;
    return false;
}

pub fn buildButton(a: std.mem.Allocator, s: *DocState) !*ui.Element {
    const fonts = &s.fonts;
    const label = try ui.textStore([]const u8, a, &fonts.label, "", "");
    _ = label.fontSize(label_size).fontWeight(700).flexShrink(0);
    const gap = try ui.div(a);
    _ = gap.flex1().minW(ui.px(0));
    const chev = try ui.svg(a, chevron_svg);
    _ = chev.w(ui.px(14)).h(ui.px(14)).flexShrink(0);
    const content = try ui.div(a);
    _ = content.wFull().flex().itemsCenter().gap(6).relative().children(&.{ label, gap, chev });

    const button = try ui.button(a, "");
    _ = button.relative().wFull().h(ui.px(button_h)).px(10).rounded(8).colorHex(bar_text).keepFocus()
        .with(.{ .justify = .start });
    _ = try fx.hover(a, button, .{
        .hover_bg = 0xFF000000 | app_view.chat_attach_hover_bg,
        .press_bg = 0xFF163F62,
        .fg = 0xFF000000 | bar_text,
        .hover_fg = 0xFFFFFFFF,
        .on_fg = 0xFFFFFFFF,
        .hover_scale = 1.025,
        .press_scale = 0.96,
        .on = &fonts.open,
    });
    const on = try ui.div(a);
    _ = on.absolute().inset(0).rounded(8).bgColor(ui.rgba(active_bg)).with(.{ .pointer = false });
    _ = try fx.presence(a, on, &fonts.open, .block, indicator_pop);
    _ = button.children(&.{ on, content });
    _ = button.on_click_fn(onToggle, fonts).on_hover_fn(onTipHover, fonts);

    const tip_text = try ui.textNode(a, "Fuente del texto");
    _ = tip_text.fontSize(12).fontWeight(700).colorHex(0xFFFFFF);
    const tip = try ui.div(a);
    _ = tip.absolute().left(154).top(2).w(ui.px(124)).h(ui.px(28)).flex().itemsCenter().justifyCenter()
        .rounded(9).z(30).bgColor(ui.rgba(0xF0061B2E)).with(.{ .pointer = false }).children(&.{tip_text});
    _ = try fx.presence(a, tip, &fonts.tip_shown, .flex, tip_in);

    const wrap = try ui.div(a);
    _ = wrap.relative().wFull().flexShrink(0).children(&.{ button, tip });
    try fx.custom(a, fonts, step);
    sync(fonts, fonts.current);
    return wrap;
}

pub fn buildPopover(a: std.mem.Allocator, s: *DocState) !*ui.Element {
    const fonts = &s.fonts;
    const search = try ui.inputText(a);
    _ = search.rows(1).multiline(false).submitOnEnter(true).placeholder("Buscar fuente").wFull()
        .px(10).py(7).rounded(8).bgColor(ui.rgba(app_view.chat_box_bg)).colorHex(0xF0F9FF)
        .placeholderColorHex(0x799BB8).fontSize(13).scrollbarColorHex(0x1E5685)
        .on_change_fn(onSearch, fonts).on_submit_fn(onSubmit, fonts);
    fonts.search = search;

    const list = try ui.canvas(a);
    _ = list.wFull().h(ui.px(fontlist.list_h)).flexShrink(0).cursorPointer().keepFocus()
        .paintCanvasText(fontlist.paint, fonts, true)
        .on_pointer_move_fn(fontlist.onMove, fonts)
        .on_hover_fn(fontlist.onHover, fonts)
        .on_wheel_fn(fontlist.onWheel, fonts)
        .on_click_fn(fontlist.onClick, fonts);

    const panel = try ui.div(a);
    _ = panel.absolute().left(tools_left).top(70).w(ui.px(280)).p(8).flex().flexCol().gap(6).rounded(12).z(25)
        .bgColor(ui.rgba(app_view.chat_attach_bg)).border(1, app_view.chat_attach_border).keepFocus()
        .with(.{ .shadow = .{ .offset_x = 0, .offset_y = 10, .blur = 26, .spread = -6, .color = ui.rgba(0x8C010810) } })
        .children(&.{ search, list });
    _ = try fx.presence(a, panel, &fonts.open, .flex, panel_in);
    return panel;
}

test "face keys keep the four styles of one family apart" {
    try std.testing.expect(faceKey(3, false, false) != faceKey(3, true, false));
    try std.testing.expect(faceKey(3, true, true) != faceKey(4, false, false));
    try std.testing.expectEqual(@as(u32, 16000 * 4 + 3), faceKey(16000, true, true));
}

test "label fallback cut keeps whole characters" {
    var buf: [96]u8 = undefined;
    const v = try std.unicode.Utf8View.init("Árbol Ñandú Grande Ejemplo");
    const out = cutChars(v, &buf, 5);
    try std.testing.expectEqualStrings("Árbol…", out);
    try std.testing.expect(std.unicode.utf8ValidateSlice(out));
}
