const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const kit = @import("../kit.zig");
const files = @import("files.zig");
const strip = @import("strip.zig");
const insert = @import("insert.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

const job_show_ns: i64 = 6 * std.time.ns_per_s;
const export_idle = "Exportar PPTX";

pub const Bottom = struct {
    pages: ui.Store([]const u8) = undefined,
    pages_text: kit.Label = .{},
    export_label: ui.Store([]const u8) = undefined,
    export_text: kit.Label = .{},
    shown_job: u8 = 255,
    job_at: i64 = 0,
    inited: bool = false,

    pub fn init(self: *Bottom, a: std.mem.Allocator) void {
        self.* = .{ .inited = true };
        self.pages = ui.Store([]const u8).init(a, "");
        self.export_label = ui.Store([]const u8).init(a, export_idle);
    }

    pub fn deinit(self: *Bottom) void {
        if (!self.inited) return;
        self.pages.deinit();
        self.export_label.deinit();
        self.inited = false;
    }
};

fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

fn tipped(a: std.mem.Allocator, s: *SlidesState, b: *ui.Element, text: []const u8, f: *const fn (?*anyopaque) void) !*ui.Element {
    _ = kit.act(b, f, s);
    if (s.canvas) |c| _ = b.focusTo(c);
    return kit.tip(a, s, b, text);
}

fn exportButton(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const ic = try ui.svg(a, kit.svg_download);
    _ = ic.w(ui.px(16)).h(ui.px(16)).relative();
    const t = try ui.textStore([]const u8, a, &s.frame.bottom.export_label, "", "");
    _ = t.fontSize(12).fontWeight(700).colorHex(kit.bar_text);
    const inner = try ui.div(a);
    _ = inner.minW(ui.px(118)).flex().itemsCenter().justifyCenter().gap(6).relative().children(&.{ ic, t });
    return kit.barButton(a, inner, null, true);
}

pub fn build(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const b = &s.frame.bottom;
    const pages = try ui.textStore([]const u8, a, &b.pages, "", "");
    _ = pages.fontSize(12).fontWeight(900).colorHex(kit.bar_text);
    const pages_box = try ui.div(a);
    _ = pages_box.w(ui.px(52)).flexShrink(0).flex().justifyCenter().children(&.{pages});
    const row = try ui.div(a);
    _ = row.flex().itemsCenter().gap(4).children(&.{
        try insert.group(a, s),
        try kit.sep(a),
        try tipped(a, s, try kit.iconButton(a, kit.svg_prev, null), "Diapositiva anterior (Re Pág)", onPrev),
        pages_box,
        try tipped(a, s, try kit.iconButton(a, kit.svg_next, null), "Diapositiva siguiente (Av Pág)", onNext),
        try tipped(a, s, try kit.iconButton(a, kit.svg_plus, null), "Nueva diapositiva después de esta", onAddSlide),
        try kit.sep(a),
        try insert.history(a, s),
        try kit.sep(a),
        try tipped(a, s, try exportButton(a, s), "Guarda un .pptx en la carpeta exports de la app", onExport),
    });
    const bar = try kit.shell(a);
    _ = bar.p(6).children(&.{row});
    const wrap = try ui.div(a);
    _ = wrap.absolute().left(0).right(0).bottom(12).z(20).flex().justifyCenter().passThrough().children(&.{bar});
    return wrap;
}

pub fn sync(s: *SlidesState) void {
    const b = &s.frame.bottom;
    b.pages_text.print(&b.pages, "{d} / {d}", .{ @min(s.current + 1, s.doc.slides.items.len), s.doc.slides.items.len });
}

pub fn tick(s: *SlidesState, now: i64) void {
    const b = &s.frame.bottom;
    var job = s.frame.files.jobState();
    if (job == .done or job == .failed) {
        if (b.job_at == 0) b.job_at = now;
        if (now - b.job_at > job_show_ns) {
            s.frame.files.job.store(@intFromEnum(files.Job.idle), .release);
            b.job_at = 0;
            job = .idle;
        }
    } else b.job_at = 0;
    if (@intFromEnum(job) == b.shown_job) return;
    b.shown_job = @intFromEnum(job);
    b.export_text.copy(&b.export_label, switch (job) {
        .running => "Exportando…",
        .done => "PPTX listo",
        .failed => "No se pudo",
        .idle => export_idle,
    });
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
