const std = @import("std");
const chat_refs = @import("../chat_refs.zig");
const motor = @import("motor");
const ui = motor.ui;
const state = @import("state.zig");
const paint = @import("paint.zig");
const input = @import("input.zig");
const overlay = @import("overlay.zig");
const kit = @import("kit.zig");
const topbar = @import("../topbar.zig");
const panel_anim = @import("../panel_anim.zig");
const app_state = @import("../app_state.zig");
const files = @import("shell/files.zig");
const strip = @import("shell/strip.zig");
const insert = @import("shell/insert.zig");
const bottom = @import("shell/bottom.zig");
const group = @import("shell/group.zig");
const tip_mod = @import("shell/tip.zig");
const export_menu = @import("shell/export_menu.zig");
const layers = @import("shell/layers.zig");
const present = @import("shell/present.zig");
const top = @import("shell/top.zig");
const background = @import("shell/background.zig");
const qr = @import("shell/qr.zig");
const qr_color = @import("shell/qr_color.zig");
const SlidesState = state.SlidesState;
const AppState = app_state.AppState;

pub const ShellState = struct {
    a: std.mem.Allocator = undefined,
    files: files.Files = .{},
    strip: strip.Strip = .{},
    insert: insert.Insert = .{},
    group: group.Group = .{},
    tips: tip_mod.Tips = .{},
    export_menu: export_menu.ExportMenu = .{},
    layers: layers.Layers = .{},
    background: background.Background = .{},
    qr: qr.Qr = .{},
    qr_color: qr_color.QrColor = .{},
    present: present.Present = .{},
    seen_current: usize = std.math.maxInt(usize),
    seen_len: usize = std.math.maxInt(usize),
    seen_id: [64]u8 = undefined,
    seen_id_len: usize = 0,
    inited: bool = false,

    pub fn init(self: *ShellState, a: std.mem.Allocator) !void {
        self.* = .{ .a = a, .inited = true };
        self.files.init(a);
        self.strip.init(a);
        self.insert.init(a);
        self.group.init(a);
        self.tips.init(a);
        self.export_menu.init(a);
        self.layers.init(a);
        self.background.init(a);
        self.qr.init(a);
        self.qr_color.init(a);
        self.present.init(a);
    }

    pub fn deinit(self: *ShellState) void {
        if (!self.inited) return;
        const s: *SlidesState = @alignCast(@fieldParentPtr("frame", self));
        if (self.files.started) files.flush(s);
        self.files.deinit();
        self.present.deinit();
        self.qr_color.deinit();
        self.qr.deinit(self.a);
        self.background.deinit();
        self.layers.deinit();
        self.export_menu.deinit();
        self.tips.deinit();
        self.group.deinit();
        self.insert.deinit();
        self.strip.deinit();
        self.inited = false;
    }
};

pub fn setFonts(s: *SlidesState, regular: ?[]const u8, bold: ?[]const u8, black: ?[]const u8) void {
    s.frame.files.lato = .{ regular, bold, black };
}

pub fn build(a: std.mem.Allocator, app: *AppState) !*ui.Element {
    const s = &app.slides;
    const canvas = try ui.canvas(a);
    _ = canvas.absolute().inset(0).paintCanvasText(paint.paint, s, true).textSink(input.sink(s)).cursorAt(overlay.cursorAt, s);
    s.canvas = canvas;
    s.bar.assistant = .{ .f = chat_refs.onAssistant, .ctx = app };
    const area = try ui.div(a);
    _ = area.relative().wFull().flexGrow(0).flexShrink(1).minH(ui.px(0)).children(&.{
        canvas,
        try insert.buildShapes(a, s),
        try qr.buildMenu(a, s),
        try qr_color.build(a, s),
    });
    try ui.heightStore(a, area, &s.frame.group.height);
    s.frame.insert.anchor.area = area;
    s.frame.qr.anchor.area = area;
    const stage = try ui.div(a);
    _ = stage.relative().flex1().hFull().minW(ui.px(0)).flexCol().justifyCenter().children(&.{
        area,
        try bottom.build(a, s),
    });
    s.frame.group.stage = stage;
    const side = try strip.build(a, s, &app.top_bar.strip_panel);
    const slot = try panel_anim.slot(a, &app.top_bar.strip_panel, side, strip.strip_w, true, app.top_bar.strip_shown.get(), .{ .f = topbar.TopBar.closeStrip, .ctx = &app.top_bar });
    const root = try ui.div(a);
    _ = root.relative().flex1().hFull().minW(ui.px(0)).flex().children(&.{ slot, stage, try tip_mod.build(a, s) });
    s.frame.tips.root = root;
    return root;
}

/// The presentation's pill for the top bar (layers, background, play, undo,
/// export). Build after `build`.
pub fn buildTopPill(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    return top.build(a, s);
}

/// The menus that drop down from the top bar pill (export, layers), in a
/// layer over the whole window, above every screen. Build after `build`.
pub fn buildTopMenus(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const layer = try ui.div(a);
    _ = layer.absolute().inset(0).passThrough().children(&.{
        try export_menu.build(a, s),
        try layers.build(a, s),
        try background.build(a, s),
    });
    const editor = s.frame.tips.root;
    s.frame.export_menu.anchor.area = editor;
    s.frame.export_menu.anchor.below_in = layer;
    s.frame.layers.anchor.area = editor;
    s.frame.layers.anchor.below_in = layer;
    s.frame.background.anchor.area = editor;
    s.frame.background.anchor.below_in = layer;
    return layer;
}

/// Full-window presenting (Play), above the top bar.
pub fn buildPresenter(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    return present.build(a, s);
}

pub fn onChange(s: *SlidesState) void {
    if (!s.frame.inited) return;
    strip.sync(s);
}

pub fn closeMenus(s: *SlidesState) bool {
    if (!s.frame.inited) return false;
    var any = false;
    if (s.frame.insert.keep) {
        s.frame.insert.keep = false;
    } else if (s.frame.insert.shapes_open.get()) {
        s.frame.insert.shapes_open.set(false);
        any = true;
    }
    if (s.frame.export_menu.close()) any = true;
    if (s.frame.layers.close()) any = true;
    if (background.close(s)) any = true;
    if (s.frame.qr.close()) any = true;
    if (qr_color.close(s)) any = true;
    return any;
}

pub fn tick(app: *AppState, now_ns: i64) void {
    const s = &app.slides;
    if (!s.inited or !s.frame.inited) return;
    const sh = &s.frame;
    tip_mod.tick(s, now_ns);
    sh.group.tick(s);
    sh.insert.anchor.tick();
    sh.qr.anchor.tick();
    qr.tick(s);
    qr_color.tick(s);
    sh.export_menu.anchor.tick();
    layers.tick(s);
    background.tick(s);
    if (!sh.files.started) files.start(s);
    if (files.takePicked(s)) s.touch();
    _ = files.autosave(s, now_ns);
    const id = s.doc.id.slice();
    const same_id = std.mem.eql(u8, id, sh.seen_id[0..sh.seen_id_len]);
    if (s.current != sh.seen_current or s.doc.slides.items.len != sh.seen_len or !same_id) {
        if (!same_id) {
            const n = @min(id.len, sh.seen_id.len);
            @memcpy(sh.seen_id[0..n], id[0..n]);
            sh.seen_id_len = n;
        }
        sh.seen_current = s.current;
        sh.seen_len = s.doc.slides.items.len;
        strip.sync(s);
    }
}

test {
    _ = @import("shell/group.zig");
    _ = @import("shell/layers.zig");
    _ = @import("shell/present.zig");
    _ = @import("shell/background.zig");
    _ = @import("shell/anchor.zig");
    _ = @import("shell/qr.zig");
    _ = @import("shell/snapshot.zig");
}
