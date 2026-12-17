const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const frame = motor.window.frame;

pub const height: f32 = 40;

pub const icon_color: u32 = 0xB9DCF3;
pub const icon_hover_color: u32 = 0xF2FAFF;
pub const button_bg: u32 = 0xC4061B2E;
pub const button_border: u32 = 0x5A2C6E9C;
pub const button_hover_bg: u32 = 0xF0124266;
pub const close_hover_bg: u32 = 0xFFC2414B;
pub const chat_on_bg: u32 = 0xFF134A72;
pub const divider_color: u32 = 0x803A7AA8;

pub const button_shadow: ui.Shadow = .{ .offset_x = 0, .offset_y = 2, .blur = 8, .spread = -2, .color = .{ .r = 0, .g = 0.02, .b = 0.05, .a = 0.35 } };

pub const close_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-x"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M18 6l-12 12" /><path d="M6 6l12 12" /></svg>
;

pub const fullscreen_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-crop-16-9"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M4 10a2 2 0 0 1 2 -2h12a2 2 0 0 1 2 2v4a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2l0 -4" /></svg>
;

pub const minimize_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-minus"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M5 12l14 0" /></svg>
;

pub const chat_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-message-circle"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M3 20l1.3 -3.9c-2.324 -3.437 -1.426 -7.872 2.1 -10.374c3.526 -2.501 8.59 -2.296 11.845 .48c3.255 2.777 3.695 7.266 1.029 10.501c-2.666 3.235 -7.615 4.215 -11.574 2.293l-4.7 1" /></svg>
;

pub const TopBar = struct {
    ready: bool = false,
    chat_shown: ui.Store(bool) = undefined,

    pub fn init(self: *TopBar, a: std.mem.Allocator) void {
        if (self.ready) return;
        self.chat_shown = ui.stores(bool, a, true);
        self.ready = true;
    }

    pub fn deinit(self: *TopBar) void {
        if (!self.ready) return;
        self.chat_shown.deinit();
        self.ready = false;
    }

    pub fn enterWorkspace(_: *TopBar) void {
        frame.request(.own_title_bar);
    }

    fn onClose(_: ?*anyopaque) void {
        frame.request(.close);
    }

    fn onFullscreen(_: ?*anyopaque) void {
        frame.request(.toggle_fullscreen);
    }

    fn onMinimize(_: ?*anyopaque) void {
        frame.request(.minimize);
    }

    fn onChat(ctx: ?*anyopaque) void {
        const self: *TopBar = @ptrCast(@alignCast(ctx.?));
        self.chat_shown.set(!self.chat_shown.get());
    }
};

fn iconButton(a: std.mem.Allocator, svg_src: []const u8, hover_bg: u32, f: *const fn (?*anyopaque) void, ctx: ?*anyopaque) !*ui.Element {
    const icon = try ui.svg(a, svg_src);
    _ = icon.w(ui.px(17)).h(ui.px(17));
    const button = try ui.button(a, "");
    _ = button.relative().w(ui.px(32)).h(ui.px(32)).flexShrink(0).rounded(999).colorHex(icon_color)
        .bgColor(ui.rgba(button_bg)).borderColor(1, ui.rgba(button_border)).with(.{ .shadow = button_shadow })
        .hover_of(&.{ .{ .bg = ui.rgba(hover_bg) }, .{ .color = ui.rgb(icon_hover_color) } })
        .children(&.{icon})
        .on_click_fn(f, ctx);
    return button;
}

pub fn buildTopBar(a: std.mem.Allocator, bar_state: *TopBar) !*ui.Element {
    bar_state.init(a);

    const close_btn = try iconButton(a, close_svg, close_hover_bg, TopBar.onClose, null);
    const fullscreen_btn = try iconButton(a, fullscreen_svg, button_hover_bg, TopBar.onFullscreen, null);
    const minimize_btn = try iconButton(a, minimize_svg, button_hover_bg, TopBar.onMinimize, null);

    const divider = try ui.div(a);
    _ = divider.w(ui.px(1)).h(ui.px(18)).flexShrink(0).margin(.{ .left = 2, .right = 2 }).bgColor(ui.rgba(divider_color));

    const chat_on = try ui.div(a);
    _ = chat_on.absolute().inset(0).rounded(999).bgColor(ui.rgba(chat_on_bg)).with(.{ .pointer = false });
    try ui.displayStore(a, chat_on, &bar_state.chat_shown, .block, .none);
    const chat_icon = try ui.svg(a, chat_svg);
    _ = chat_icon.w(ui.px(17)).h(ui.px(17));
    const chat_btn = try ui.button(a, "");
    _ = chat_btn.relative().w(ui.px(32)).h(ui.px(32)).flexShrink(0).rounded(999).colorHex(icon_color)
        .bgColor(ui.rgba(button_bg)).borderColor(1, ui.rgba(button_border)).with(.{ .shadow = button_shadow })
        .hover_of(&.{ .{ .bg = ui.rgba(button_hover_bg) }, .{ .color = ui.rgb(icon_hover_color) } })
        .children(&.{ chat_on, chat_icon })
        .on_click_fn(TopBar.onChat, bar_state);

    const spacer = try ui.div(a);
    _ = spacer.flex1().h(ui.px(1));

    const bar = try ui.div(a);
    _ = bar.relative().z(90).wFull().h(ui.px(height)).flexShrink(0).flex().itemsCenter().px(10).gap(8)
        .children(&.{ spacer, chat_btn, divider, minimize_btn, fullscreen_btn, close_btn });
    return bar;
}
