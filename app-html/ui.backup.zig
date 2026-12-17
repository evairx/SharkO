const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const motor = @import("motor");
const w = motor.win32;
const ui = motor.ui;

const AppState = struct {
    has_text: ui.Store(bool),

    fn onInputChange(value: []const u8, ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.has_text.set(value.len > 0);
    }
};

pub const panic = if (builtin.mode == .ReleaseSmall)
    std.debug.no_panic
else
    std.debug.FullPanic(std.debug.defaultPanic);

pub fn main() void {
    runMain() catch |err| {
        if (build_options.gui) {
            _ = w.MessageBoxW(null, w.utf16z("Error fatal al iniciar la aplicacion."), w.utf16z("app-html"), w.MB_OK | w.MB_ICONERROR);
            w.ExitProcess(1);
        } else {
            std.debug.panic("error: {s}", .{@errorName(err)});
        }
    };
}

pub fn buildUi(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const p_1 = try ui.textNode(a, "Diapositiva 1");
    _ = p_1.margin(.{ .top = 0, .right = 0, .bottom = 0, .left = 0 }).colorHex(0x737373).fontSize(12);

    const slide_canvas = try ui.div(a);
    _ = slide_canvas.wFull().maxH(ui.vh(100).offsetPx(-72)).aspectRatio(1.7778).with(.{ .shadow = .{ .offset_x = 0, .offset_y = 25, .blur = 50, .spread = -12, .color = ui.rgba(0x40000000) } }).roundedMd().bg(0xFFFFFF);

    const div_2 = try ui.div(a);
    _ = div_2.wFull().maxW(ui.px(1000)).flexCol().gap(8)
        .children(&.{ p_1, slide_canvas });

    const div_3 = try ui.div(a);
    _ = div_3.hFull().minW(ui.px(0)).flex1().flexCol().justifyCenter().itemsCenter().p(16).bg(0x141414)
        .children(&.{div_2});

    const p_4 = try ui.textNode(a, "Hola, ¿cómo va todo?");
    _ = p_4.margin(.{ .top = 0, .right = 0, .bottom = 0, .left = 0 }).colorHex(0xFFFFFF).fontSize(14).lineHeightMul(1.625);

    const div_5 = try ui.div(a);
    _ = div_5.maxW(ui.pct(88)).py(8).px(14).with(.{ .radius = .{ .tl = 16, .tr = 16, .br = 2, .bl = 16 } }).bg(0x262626)
        .children(&.{p_4});

    const div_6 = try ui.div(a);
    _ = div_6.flex().with(.{ .justify = .end })
        .children(&.{div_5});

    const p_7 = try ui.textNode(a, "Todo bien por acá. Escribe algo abajo o usa Shift + Enter para agregar saltos de línea.");
    _ = p_7.margin(.{ .top = 0, .right = 0, .bottom = 0, .left = 0 }).colorHex(0xD4D4D4).fontSize(14).lineHeightMul(1.625);

    const div_8 = try ui.div(a);
    _ = div_8.maxW(ui.pct(95))
        .children(&.{p_7});

    const div_9 = try ui.div(a);
    _ = div_9.flex().with(.{ .justify = .start })
        .children(&.{div_8});

    const messages_list = try ui.div(a);
    _ = messages_list.flexCol().gap(16)
        .children(&.{ div_6, div_9 });

    const messages = try ui.div(a);
    _ = messages.flex1().p4(16, 12, 12, 12).scrollbarColorHex(0x3A3A3A)
        .children(&.{messages_list});

    const chat_input = try ui.inputText(a);
    _ = chat_input.rows(1).placeholder("Escribe un mensaje...").wFull().maxH(ui.px(144)).bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 }).colorHex(0xFFFFFF).placeholderColorHex(0x525252).fontSize(14).lineHeightMul(1.625).scrollbarColorHex(0x3A3A3A);

    const svg_10 = try ui.svg(a, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"18\" height=\"18\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" /><path d=\"M9 5a3 3 0 0 1 3 -3a3 3 0 0 1 3 3v5a3 3 0 0 1 -3 3a3 3 0 0 1 -3 -3l0 -5\" /><path d=\"M5 10a7 7 0 0 0 14 0\" /><path d=\"M8 21l8 0\" /><path d=\"M12 17l0 4\" /></svg>");

    const div_11 = try ui.button(a, "");
    _ = div_11.p(6).rounded(8).colorHex(0xA3A3A3).hover_of(&.{ .{ .color = ui.rgb(0xFFFFFF) }, .{ .bg = ui.rgba(0x1AFFFFFF) } })
        .children(&.{svg_10});

    const svg_send = try ui.svg(a, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"18\" height=\"18\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" /><path d=\"M10 14l11 -11\" /><path d=\"M21 3l-6.5 18a.55 .55 0 0 1 -1 0l-3.5 -7l-7 -3.5a.55 .55 0 0 1 0 -1l18 -6.5\" /></svg>");

    const send_button = try ui.button(a, "");
    _ = send_button.w(ui.px(30)).h(ui.px(30)).flexShrink(0).p(6).rounded(15).bg(0xFFFFFF).colorHex(0x000000)
        .children(&.{svg_send});

    const model_button = try ui.button(a, "Text Gemini 4 Hydrogen");
    _ = model_button.flexShrink(0).px(10).py(6).rounded(999).colorHex(0xA3A3A3).fontSize(12)
        .hover_of(&.{.{ .bg = ui.rgba(0x1AFFFFFF) }});

    const div_12 = try ui.div(a);
    _ = div_12.wFull().flex().itemsCenter().gap(8).with(.{ .justify = .end })
        .children(&.{ div_11, model_button, send_button });
    try ui.displayStore(a, div_11, &state.has_text, .none, .flex);
    try ui.displayStore(a, send_button, &state.has_text, .flex, .none);
    try ui.displayStore(a, model_button, &state.has_text, .flex, .none);

    const div_13 = try ui.div(a);
    _ = div_13.minH(ui.rem(5.5)).flexCol().with(.{ .justify = .space_between }).gap(8).p(10).rounded(12).bg(0x1D1D1D).border(1, 0x1AFFFFFF).focus_within_of(&.{.{ .border = ui.border(1, 0x40FFFFFF) }})
        .children(&.{ chat_input, div_12 });
    _ = chat_input.on_change_fn(AppState.onInputChange, state);

    const div_14 = try ui.div(a);
    _ = div_14.flexShrink(0).p4(8, 12, 12, 12)
        .children(&.{div_13});

    const div_15 = try ui.div(a);
    _ = div_15.w(ui.px(350)).hFull().flexShrink(0).flexCol().bg(0x191919).borderLeft(1, 0x1AFFFFFF)
        .children(&.{ messages, div_14 });

    const div_16 = try ui.div(a);
    _ = div_16.wFull().hScreen().flex().bg(0x191919).colorHex(0xE5E5E5)
        .children(&.{ div_3, div_15 });

    const root = try ui.div(a);
    _ = root.wFull().hScreen().margin(.{ .top = 0, .right = 0, .bottom = 0, .left = 0 })
        .children(&.{div_16});

    return root;
}

fn runMain() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer if (builtin.mode == .Debug) {
        if (gpa.deinit() == .leak) @panic("memory leak detected");
    };
    const a = if (builtin.mode == .Debug) gpa.allocator() else w.heap_allocator;

    var state = AppState{ .has_text = ui.stores(bool, a, false) };
    defer state.has_text.deinit();
    const root = try buildUi(a, &state);
    defer {
        root.deinit();
        a.destroy(root);
    }

    var win = ui.window("app-html");
    _ = win.size(800, 600);
    try win.run(a, root);
}
