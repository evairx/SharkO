const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const state = @import("state.zig");
const paint = @import("paint.zig");
const input = @import("input.zig");
const kit = @import("kit.zig");
const fx = @import("../fx.zig");
const topbar = @import("../topbar.zig");
const panel_anim = @import("../panel_anim.zig");
const app_state = @import("../app_state.zig");
const files = @import("shell/files.zig");
const strip = @import("shell/strip.zig");
const insert = @import("shell/insert.zig");
const bottom = @import("shell/bottom.zig");
const SlidesState = state.SlidesState;
const AppState = app_state.AppState;

pub const ShellState = struct {
    a: std.mem.Allocator = undefined,
    files: files.Files = .{},
    strip: strip.Strip = .{},
    insert: insert.Insert = .{},
    bottom: bottom.Bottom = .{},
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
        self.bottom.init(a);
    }

    pub fn deinit(self: *ShellState) void {
        if (!self.inited) return;
        const s: *SlidesState = @alignCast(@fieldParentPtr("frame", self));
        if (self.files.started) files.flush(s);
        self.files.deinit();
        self.bottom.deinit();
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
    _ = canvas.absolute().inset(0).paintCanvasText(paint.paint, s, true).textSink(input.sink(s));
    s.canvas = canvas;
    s.bar.assistant = .{ .f = openChat, .ctx = &app.top_bar };
    const tip_text = try ui.textStore([]const u8, a, &s.bar.tip_label, "", "");
    _ = tip_text.fontSize(12).fontWeight(700).colorHex(0xFFFFFF);
    const tip_box = try ui.div(a);
    _ = tip_box.px(12).py(7).rounded(9).bgColor(ui.rgba(0xF0061B2E)).border(1, kit.shell_border)
        .with(.{ .pointer = false }).children(&.{tip_text});
    _ = try fx.presence(a, tip_box, &s.bar.tip_shown, .flex, kit.tip_in);
    const tip = try ui.div(a);
    _ = tip.absolute().left(0).right(0).top(topbar.height + 8).z(40).flex().justifyCenter().passThrough().children(&.{tip_box});
    const area = try ui.div(a);
    _ = area.relative().wFull().flex1().minH(ui.px(0)).children(&.{
        canvas,
        try insert.buildShapes(a, s),
        tip,
    });
    const stage = try ui.div(a);
    _ = stage.relative().flex1().hFull().minW(ui.px(0)).flexCol().children(&.{
        area,
        try bottom.build(a, s),
    });
    const side = try strip.build(a, s, &app.top_bar.strip_panel);
    const slot = try panel_anim.slot(a, &app.top_bar.strip_panel, side, strip.strip_w, true, app.top_bar.strip_shown.get(), .{ .f = topbar.TopBar.closeStrip, .ctx = &app.top_bar });
    const root = try ui.div(a);
    _ = root.relative().flex1().hFull().minW(ui.px(0)).flex().children(&.{ slot, stage });
    return root;
}

fn openChat(ctx: ?*anyopaque) void {
    const tb: *topbar.TopBar = @ptrCast(@alignCast(ctx.?));
    tb.showChat(true);
}

pub fn onChange(s: *SlidesState) void {
    if (!s.frame.inited) return;
    bottom.sync(s);
    strip.sync(s);
}

pub fn closeMenus(s: *SlidesState) bool {
    if (!s.frame.inited) return false;
    var any = false;
    if (s.frame.insert.shapes_open.get()) {
        s.frame.insert.shapes_open.set(false);
        any = true;
    }
    return any;
}

pub fn tick(app: *AppState, now_ns: i64) void {
    const s = &app.slides;
    if (!s.inited or !s.frame.inited) return;
    const sh = &s.frame;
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
        bottom.sync(s);
        strip.sync(s);
    }
    bottom.tick(s, now_ns);
}
