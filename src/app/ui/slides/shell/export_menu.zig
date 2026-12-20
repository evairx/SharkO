const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const fx = @import("../../fx.zig");
const kit = @import("../kit.zig");
const files = @import("files.zig");
const anchor = @import("anchor.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

pub const menu_w: f32 = 236;

const svg_down = kit.icon("<path d=\"M6 9l6 6l6 -6\" />");
const svg_pptx = kit.icon("<path d=\"M14 3v4a1 1 0 0 0 1 1h4\" /><path d=\"M17 21h-10a2 2 0 0 1 -2 -2v-14a2 2 0 0 1 2 -2h7l5 5v11a2 2 0 0 1 -2 2z\" /><path d=\"M10 17v-6h2a2 2 0 0 1 0 4h-2\" />");
const svg_pdf = kit.icon("<path d=\"M14 3v4a1 1 0 0 0 1 1h4\" /><path d=\"M17 21h-10a2 2 0 0 1 -2 -2v-14a2 2 0 0 1 2 -2h7l5 5v11a2 2 0 0 1 -2 2z\" /><path d=\"M9 17h6\" /><path d=\"M9 13h6\" />");

pub const ExportMenu = struct {
    open: ui.Store(bool) = undefined,
    compressed: ui.Store(bool) = undefined,
    plain: ui.Store(bool) = undefined,
    keep: bool = false,
    anchor: anchor.Anchor = .{},
    inited: bool = false,

    pub fn init(self: *ExportMenu, a: std.mem.Allocator) void {
        self.* = .{ .inited = true };
        self.open = ui.Store(bool).init(a, false);
        self.compressed = ui.Store(bool).init(a, true);
        self.plain = ui.Store(bool).init(a, false);
        self.anchor.init(a);
    }

    pub fn deinit(self: *ExportMenu) void {
        if (!self.inited) return;
        self.anchor.deinit();
        self.plain.deinit();
        self.compressed.deinit();
        self.open.deinit();
        self.inited = false;
    }

    pub fn close(self: *ExportMenu) bool {
        if (!self.inited) return false;
        if (self.keep) {
            self.keep = false;
            return false;
        }
        if (!self.open.get()) return false;
        self.open.set(false);
        return true;
    }
};

fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

pub fn button(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const m = &s.frame.export_menu;
    const ic = try ui.svg(a, kit.svg_download);
    _ = ic.w(ui.px(16)).h(ui.px(16)).relative();
    const t = try ui.textNode(a, "Exportar");
    _ = t.fontSize(12).fontWeight(700);
    const chev = try ui.svg(a, svg_down);
    _ = chev.w(ui.px(14)).h(ui.px(14)).relative();
    const inner = try ui.div(a);
    _ = inner.flex().itemsCenter().justifyCenter().gap(6).relative().children(&.{ ic, t, chev });
    const b = try kit.pillButton(a, inner, &m.open, true);
    _ = kit.act(b, onToggle, s);
    if (s.canvas) |c| _ = b.focusTo(c);
    m.anchor.button = b;
    return kit.tipBelow(a, s, b, "Elige el formato y dónde guardar", &m.open);
}

fn option(a: std.mem.Allocator, s: *SlidesState, text: []const u8, on: *ui.Store(bool), f: *const fn (?*anyopaque) void) !*ui.Element {
    const t = try ui.textNode(a, text);
    _ = t.fontSize(12).fontWeight(700).relative();
    const b = try kit.barButton(a, t, on, true);
    _ = b.flex1().justifyCenter();
    _ = kit.act(b, f, s);
    return b;
}

fn format(a: std.mem.Allocator, s: *SlidesState, svg: []const u8, title: []const u8, note: []const u8, f: *const fn (?*anyopaque) void) !*ui.Element {
    const ic = try ui.svg(a, svg);
    _ = ic.w(ui.px(18)).h(ui.px(18)).flexShrink(0).relative();
    const t = try ui.textNode(a, title);
    _ = t.fontSize(12.5).fontWeight(700).colorHex(kit.bar_text);
    const n = try ui.textNode(a, note);
    _ = n.fontSize(11).colorHex(kit.label);
    const words = try ui.div(a);
    _ = words.flexCol().gap(1).relative().children(&.{ t, n });
    const inner = try ui.div(a);
    _ = inner.flex().itemsCenter().gap(10).relative().children(&.{ ic, words });
    const b = try kit.barButton(a, inner, null, true);
    _ = b.wFull().h(ui.px(44)).flex().itemsCenter();
    _ = kit.act(b, f, s);
    return b;
}

pub fn build(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const m = &s.frame.export_menu;
    const sizes = try ui.div(a);
    _ = sizes.wFull().flex().gap(4).p(3).rounded(10).bgColor(ui.rgba(0xFF111B2C)).children(&.{
        try option(a, s, "Comprimido", &m.compressed, onCompressed),
        try option(a, s, "Sin comprimir", &m.plain, onPlain),
    });
    const pop = try kit.darkShell(a);
    _ = pop.w(ui.px(menu_w)).p(10).flex().flexCol().gap(8).children(&.{
        try kit.caption(a, "Tamaño del archivo"),
        sizes,
        try kit.caption(a, "Exportar como"),
        try format(a, s, svg_pptx, "PowerPoint (.pptx)", "Editable en PowerPoint", onPptx),
        try format(a, s, svg_pdf, "PDF (.pdf)", "Para compartir o imprimir", onPdf),
    });
    _ = try fx.presence(a, pop, &m.open, .flex, kit.panel_in);
    const wrap = try ui.div(a);
    // Drops down under the button in the top bar (see `Anchor.below_in`).
    _ = wrap.absolute().left(0).top(0).z(30).flex().passThrough().children(&.{pop});
    try m.anchor.bindMenu(a, wrap);
    return wrap;
}

fn onToggle(ctx: ?*anyopaque) void {
    const s = of(ctx);
    const m = &s.frame.export_menu;
    m.keep = true;
    s.frame.insert.shapes_open.set(false);
    s.frame.layers.open.set(false);
    s.frame.qr.open.set(false);
    m.open.set(!m.open.get());
}

fn setCompressed(s: *SlidesState, on: bool) void {
    const m = &s.frame.export_menu;
    m.keep = true;
    m.compressed.set(on);
    m.plain.set(!on);
}

fn onCompressed(ctx: ?*anyopaque) void {
    setCompressed(of(ctx), true);
}

fn onPlain(ctx: ?*anyopaque) void {
    setCompressed(of(ctx), false);
}

fn start(s: *SlidesState, fmt: files.Format) void {
    const m = &s.frame.export_menu;
    m.open.set(false);
    files.exportNow(s, fmt, m.compressed.get());
}

fn onPptx(ctx: ?*anyopaque) void {
    start(of(ctx), .pptx);
}

fn onPdf(ctx: ?*anyopaque) void {
    start(of(ctx), .pdf);
}
