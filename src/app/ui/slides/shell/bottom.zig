const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const kit = @import("../kit.zig");
const topbar = @import("../../topbar.zig");
const files = @import("files.zig");
const strip = @import("strip.zig");
const insert = @import("insert.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

const export_label = "Exportar PPTX";

pub const Bottom = struct {
    pages: ui.Store([]const u8) = undefined,
    pages_text: kit.Label = .{},
    inited: bool = false,

    pub fn init(self: *Bottom, a: std.mem.Allocator) void {
        self.* = .{ .inited = true };
        self.pages = ui.Store([]const u8).init(a, "");
    }

    pub fn deinit(self: *Bottom) void {
        if (!self.inited) return;
        self.pages.deinit();
        self.inited = false;
    }
};

fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

fn tipped(a: std.mem.Allocator, s: *SlidesState, b: *ui.Element, text: []const u8, f: *const fn (?*anyopaque) void) !*ui.Element {
    _ = kit.act(b, f, s);
    if (s.canvas) |c| _ = b.focusTo(c);
    return kit.tip(a, s, b, text, null);
}

fn exportButton(a: std.mem.Allocator) !*ui.Element {
    const ic = try ui.svg(a, kit.svg_download);
    _ = ic.w(ui.px(16)).h(ui.px(16)).relative();
    const t = try ui.textNode(a, export_label);
    _ = t.fontSize(12).fontWeight(700);
    const inner = try ui.div(a);
    _ = inner.minW(ui.px(118)).flex().itemsCenter().justifyCenter().gap(6).relative().children(&.{ ic, t });
    return kit.pillButton(a, inner, null, true);
}

pub fn build(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const b = &s.frame.bottom;
    const pages = try ui.textStore([]const u8, a, &b.pages, "", "");
    _ = pages.fontSize(12).fontWeight(900).colorHex(topbar.icon_color);
    const pages_box = try ui.div(a);
    _ = pages_box.w(ui.px(52)).flexShrink(0).flex().justifyCenter().children(&.{pages});
    const bar = try kit.pill(a);
    _ = bar.children(&.{
        try insert.group(a, s),
        try kit.pillSep(a),
        try tipped(a, s, try kit.pillIcon(a, kit.svg_prev, null), "Diapositiva anterior (Re Pág)", onPrev),
        pages_box,
        try tipped(a, s, try kit.pillIcon(a, kit.svg_next, null), "Diapositiva siguiente (Av Pág)", onNext),
        try tipped(a, s, try kit.pillIcon(a, kit.svg_plus, null), "Nueva diapositiva después de esta", onAddSlide),
        try kit.pillSep(a),
        try insert.history(a, s),
        try kit.pillSep(a),
        try tipped(a, s, try exportButton(a), "Elige dónde guardar el .pptx", onExport),
    });
    const wrap = try ui.div(a);
    _ = bar.flexShrink(0).h(ui.px(kit.pill_h));
    _ = wrap.wFull().flexShrink(0).p4(4, 0, 14, 0).flex().justifyCenter().passThrough().children(&.{bar});
    return wrap;
}

pub fn sync(s: *SlidesState) void {
    const b = &s.frame.bottom;
    b.pages_text.print(&b.pages, "{d} / {d}", .{ @min(s.current + 1, s.doc.slides.items.len), s.doc.slides.items.len });
}

fn onPrev(ctx: ?*anyopaque) void {
    const s = of(ctx);
    if (s.current > 0) s.goTo(s.current - 1);
    sync(s);
}

fn onNext(ctx: ?*anyopaque) void {
    const s = of(ctx);
    s.goTo(s.current + 1);
    sync(s);
}

fn onAddSlide(ctx: ?*anyopaque) void {
    const s = of(ctx);
    strip.addAfter(s, s.current);
}

fn onExport(ctx: ?*anyopaque) void {
    files.exportNow(of(ctx));
}
