const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const store = motor.deck.store;
const fx = @import("../../fx.zig");
const kit = @import("../kit.zig");
const files = @import("files.zig");
const strip = @import("strip.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

const max_rows = 12;
const list_w: f32 = 300;
const field_bg: u32 = 0xFF0B2A44;
const field_border: u32 = 0xFF1B4B72;
const row_bg: u32 = 0xFF0E3554;
const danger: u32 = 0xFFE5484D;
const arm_ns: i64 = 3 * std.time.ns_per_s;
const job_show_ns: i64 = 6 * std.time.ns_per_s;

const Row = struct {
    s: *SlidesState,
    i: usize,
    shown: ui.Store(bool) = undefined,
    current: ui.Store(bool) = undefined,
    armed: ui.Store(bool) = undefined,
    title: ui.Store([]const u8) = undefined,
    meta: ui.Store([]const u8) = undefined,
    title_text: kit.Label = .{},
    meta_text: kit.Label = .{},
    id: [64]u8 = undefined,
    id_len: usize = 0,
};

pub const Decks = struct {
    a: std.mem.Allocator = undefined,
    list_open: ui.Store(bool) = undefined,
    empty: ui.Store(bool) = undefined,
    title: ui.Store([]const u8) = undefined,
    status: ui.Store([]const u8) = undefined,
    pages: ui.Store([]const u8) = undefined,
    status_text: kit.Label = .{},
    pages_text: kit.Label = .{},
    title_buf: [2][160]u8 = undefined,
    title_flip: u1 = 0,
    rows: [max_rows]Row = undefined,
    armed_at: i64 = 0,
    shown_phase: u8 = 255,
    shown_job: u8 = 0,
    job_at: i64 = 0,
    inited: bool = false,

    pub fn init(self: *Decks, a: std.mem.Allocator, s: *SlidesState) void {
        self.* = .{ .a = a, .inited = true };
        self.list_open = ui.Store(bool).init(a, false);
        self.empty = ui.Store(bool).init(a, false);
        self.title = ui.Store([]const u8).init(a, "");
        self.status = ui.Store([]const u8).init(a, "");
        self.pages = ui.Store([]const u8).init(a, "");
        for (&self.rows, 0..) |*r, i| {
            r.* = .{ .s = s, .i = i };
            r.shown = ui.Store(bool).init(a, false);
            r.current = ui.Store(bool).init(a, false);
            r.armed = ui.Store(bool).init(a, false);
            r.title = ui.Store([]const u8).init(a, "");
            r.meta = ui.Store([]const u8).init(a, "");
        }
    }

    pub fn deinit(self: *Decks) void {
        if (!self.inited) return;
        for (&self.rows) |*r| {
            r.shown.deinit();
            r.current.deinit();
            r.armed.deinit();
            r.title.deinit();
            r.meta.deinit();
        }
        self.list_open.deinit();
        self.empty.deinit();
        self.title.deinit();
        self.status.deinit();
        self.pages.deinit();
        self.inited = false;
    }
};

fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

fn tipped(a: std.mem.Allocator, s: *SlidesState, b: *ui.Element, text: []const u8, f: *const fn (?*anyopaque) void) !*ui.Element {
    _ = kit.act(b, f, s);
    return kit.tip(a, s, b, text);
}

pub fn buildBar(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const d = &s.frame.decks;
    const list_btn = try kit.iconButton(a, kit.svg_decks, &d.list_open);
    const field = try ui.inputText(a);
    _ = field.multiline(false).rows(1).w(ui.px(190)).h(ui.px(26)).px(8).rounded(7)
        .bgColor(ui.rgba(field_bg)).border(1, field_border).colorHex(kit.bar_text).fontSize(12)
        .placeholder(files.untitled).placeholderColorHex(0x799BB8)
        .on_change_fn(onTitle, s).on_submit_fn(onTitle, s);
    try ui.inputValueStore(a, field, &d.title);
    const status = try ui.textStore([]const u8, a, &d.status, "", "");
    _ = status.fontSize(11).fontWeight(700).colorHex(kit.label).w(ui.px(132)).flexShrink(0);
    const pages = try ui.textStore([]const u8, a, &d.pages, "", "");
    _ = pages.fontSize(12).fontWeight(900).colorHex(kit.bar_text);
    const pages_box = try ui.div(a);
    _ = pages_box.w(ui.px(52)).flexShrink(0).flex().justifyCenter().children(&.{pages});
    const export_btn = try kit.wideButton(a, kit.svg_download, "Exportar PPTX");
    const row = try ui.div(a);
    _ = row.flex().itemsCenter().gap(4).children(&.{
        try tipped(a, s, list_btn, "Tus presentaciones", onList),
        try kit.tip(a, s, field, "Nombre de la presentación"),
        status,
        try kit.sep(a),
        try tipped(a, s, try kit.iconButton(a, kit.svg_prev, null), "Diapositiva anterior (Re Pág)", onPrev),
        pages_box,
        try tipped(a, s, try kit.iconButton(a, kit.svg_next, null), "Diapositiva siguiente (Av Pág)", onNext),
        try tipped(a, s, try kit.iconButton(a, kit.svg_plus, null), "Nueva diapositiva después de esta", onAddSlide),
        try kit.sep(a),
        try tipped(a, s, export_btn, "Guarda un .pptx en la carpeta exports de la app", onExport),
    });
    const bar = try kit.shell(a);
    _ = bar.p(6).children(&.{row});
    const wrap = try ui.div(a);
    _ = wrap.absolute().left(0).right(0).bottom(12).z(20).flex().justifyCenter().passThrough().children(&.{bar});
    return wrap;
}

pub fn buildList(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const d = &s.frame.decks;
    const head_text = try kit.caption(a, "Tus presentaciones");
    const new_btn = try kit.wideButton(a, kit.svg_new, "Nueva");
    const head = try ui.div(a);
    _ = head.wFull().flex().itemsCenter().with(.{ .justify = .space_between }).children(&.{ head_text, try tipped(a, s, new_btn, "Crear una presentación en blanco", onNew) });
    var items: [max_rows + 1]*ui.Element = undefined;
    for (&d.rows, 0..) |*r, i| items[i] = try buildRow(a, r);
    const empty = try ui.textNode(a, "Aún no hay presentaciones guardadas.");
    _ = empty.fontSize(12).colorHex(kit.label);
    try ui.displayStore(a, empty, &d.empty, .block, .none);
    items[max_rows] = empty;
    const list = try ui.div(a);
    _ = list.wFull().flex().flexCol().gap(4).children(&items);
    const pop = try kit.darkShell(a);
    _ = pop.w(ui.px(list_w)).p(10).flex().flexCol().gap(8).children(&.{ head, list });
    const wrap = try ui.div(a);
    _ = wrap.absolute().left(0).right(0).bottom(66).z(30).flex().justifyCenter().passThrough().children(&.{pop});
    _ = try fx.presence(a, pop, &d.list_open, .flex, kit.panel_in);
    return wrap;
}

fn buildRow(a: std.mem.Allocator, r: *Row) !*ui.Element {
    const title = try ui.textStore([]const u8, a, &r.title, "", "");
    _ = title.fontSize(13).fontWeight(700).colorHex(kit.bar_text);
    const meta = try ui.textStore([]const u8, a, &r.meta, "", "");
    _ = meta.fontSize(11).colorHex(kit.label);
    const text = try ui.div(a);
    _ = text.flex1().minW(ui.px(0)).flex().flexCol().gap(2).children(&.{ title, meta });
    const open = try ui.button(a, "");
    _ = open.flex1().minW(ui.px(0)).px(10).py(7).rounded(8).keepFocus().with(.{ .justify = .start }).children(&.{text}).on_click_fn(onOpen, r);
    _ = try fx.hover(a, open, kit.buttonStyle(&r.current));
    const warn = try ui.textNode(a, "¿Borrar?");
    _ = warn.fontSize(11).fontWeight(900).colorHex(0xFFFFFF);
    const warn_box = try ui.div(a);
    _ = warn_box.absolute().inset(0).rounded(8).bgColor(ui.rgba(danger)).flex().itemsCenter().justifyCenter().with(.{ .pointer = false }).children(&.{warn});
    _ = try fx.presence(a, warn_box, &r.armed, .flex, kit.indicator_pop);
    const trash_icon = try ui.svg(a, kit.svg_trash);
    _ = trash_icon.w(ui.px(16)).h(ui.px(16)).relative();
    const trash = try ui.button(a, "");
    _ = trash.relative().w(ui.px(64)).h(ui.px(32)).flexShrink(0).rounded(8).colorHex(kit.bar_text).keepFocus()
        .children(&.{ trash_icon, warn_box }).on_click_fn(onDelete, r);
    _ = try fx.hover(a, trash, kit.buttonStyle(null));
    const row = try ui.div(a);
    _ = row.wFull().flex().itemsCenter().gap(4).rounded(8).bgColor(ui.rgba(row_bg & 0x40FFFFFF)).children(&.{ open, trash });
    try ui.displayStore(a, row, &r.shown, .flex, .none);
    return row;
}

pub fn closeList(s: *SlidesState) bool {
    const d = &s.frame.decks;
    if (!d.list_open.get()) return false;
    d.list_open.set(false);
    disarm(d);
    return true;
}

fn disarm(d: *Decks) void {
    for (&d.rows) |*r| r.armed.set(false);
    d.armed_at = 0;
}

fn refresh(s: *SlidesState) void {
    const d = &s.frame.decks;
    disarm(d);
    const list = store.listDecks(s.a) catch &.{};
    defer if (list.len > 0) s.a.free(list);
    std.mem.sort(store.DeckInfo, @constCast(list), {}, newer);
    d.empty.set(list.len == 0);
    for (&d.rows, 0..) |*r, i| {
        if (i >= list.len) {
            r.shown.set(false);
            continue;
        }
        const info = list[i];
        const id = info.id.slice();
        @memcpy(r.id[0..id.len], id);
        r.id_len = id.len;
        const t = info.title.slice();
        r.title_text.copy(&r.title, if (t.len == 0) files.untitled else t);
        r.meta_text.print(&r.meta, "{d} {s}", .{ info.slides, if (info.slides == 1) "diapositiva" else "diapositivas" });
        r.current.set(std.mem.eql(u8, id, s.doc.id.slice()));
        r.shown.set(true);
    }
}

fn newer(_: void, x: store.DeckInfo, y: store.DeckInfo) bool {
    return x.updated_at > y.updated_at;
}

pub fn syncTitle(s: *SlidesState) void {
    const d = &s.frame.decks;
    d.title_flip +%= 1;
    const src = s.doc.title.items;
    const n = @min(src.len, d.title_buf[0].len);
    @memcpy(d.title_buf[d.title_flip][0..n], src[0..n]);
    d.title.set(d.title_buf[d.title_flip][0..n]);
}

pub fn sync(s: *SlidesState) void {
    const d = &s.frame.decks;
    d.pages_text.print(&d.pages, "{d} / {d}", .{ @min(s.current + 1, s.doc.slides.items.len), s.doc.slides.items.len });
}

pub fn tick(s: *SlidesState, now: i64) void {
    const d = &s.frame.decks;
    if (d.armed_at != 0 and now - d.armed_at > arm_ns) disarm(d);
    var job = s.frame.files.jobState();
    if (job == .done or job == .failed) {
        if (d.job_at == 0) d.job_at = now;
        if (now - d.job_at > job_show_ns) {
            s.frame.files.job.store(@intFromEnum(files.Job.idle), .release);
            d.job_at = 0;
            job = .idle;
        }
    } else d.job_at = 0;
    const ph: u8 = @intFromEnum(s.phase) | (@as(u8, @intFromBool(s.dirty)) << 4);
    if (ph == d.shown_phase and @intFromEnum(job) == d.shown_job) return;
    d.shown_phase = ph;
    d.shown_job = @intFromEnum(job);
    switch (job) {
        .running => return d.status_text.copy(&d.status, "Exportando…"),
        .done => return d.status_text.copy(&d.status, "PPTX listo en exports"),
        .failed => return d.status_text.copy(&d.status, "No se pudo exportar"),
        .idle => {},
    }
    const text = switch (s.phase) {
        .offline => "Sin guardado local",
        .failed => "No se pudo guardar",
        .saving => "Guardando…",
        .saved => if (s.dirty) "Cambios sin guardar" else "Guardado",
        .idle => if (s.dirty) "Guardando…" else "",
    };
    d.status_text.copy(&d.status, text);
}

fn onTitle(text: []const u8, ctx: ?*anyopaque) void {
    files.rename(of(ctx), text);
}

fn onList(ctx: ?*anyopaque) void {
    const s = of(ctx);
    const d = &s.frame.decks;
    if (d.list_open.get()) {
        _ = closeList(s);
        return;
    }
    files.flush(s);
    refresh(s);
    d.list_open.set(true);
}

fn onNew(ctx: ?*anyopaque) void {
    const s = of(ctx);
    files.flush(s);
    if (files.fresh(s)) after(s);
}

fn onOpen(ctx: ?*anyopaque) void {
    const r: *Row = @ptrCast(@alignCast(ctx.?));
    const s = r.s;
    if (std.mem.eql(u8, r.id[0..r.id_len], s.doc.id.slice())) {
        _ = closeList(s);
        return;
    }
    if (files.open(s, r.id[0..r.id_len])) after(s);
}

fn onDelete(ctx: ?*anyopaque) void {
    const r: *Row = @ptrCast(@alignCast(ctx.?));
    const s = r.s;
    const d = &s.frame.decks;
    if (!r.armed.get()) {
        disarm(d);
        r.armed.set(true);
        d.armed_at = motor.win32.clockNow();
        return;
    }
    files.remove(s, r.id[0..r.id_len]);
    after(s);
    refresh(s);
    d.list_open.set(true);
}

fn after(s: *SlidesState) void {
    _ = closeList(s);
    syncTitle(s);
    sync(s);
    strip.sync(s);
    s.frame.decks.shown_phase = 255;
    s.selectionChanged();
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
    of(ctx).frame.decks.shown_phase = 255;
}
