const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const motor = @import("motor");
const w = motor.win32;
const ui = motor.ui;

pub const panic = if (builtin.mode == .ReleaseSmall)
    std.debug.no_panic
else
    std.debug.FullPanic(std.debug.defaultPanic);

pub fn main() void {
    runMain() catch |err| {
        if (build_options.gui) {
            _ = w.MessageBoxW(null, w.utf16z("Error fatal al iniciar golayout."), w.utf16z("golayout"), w.MB_OK | w.MB_ICONERROR);
            w.ExitProcess(1);
        } else {
            std.debug.panic("error: {s}", .{@errorName(err)});
        }
    };
}

fn runMain() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer if (builtin.mode == .Debug) {
        if (gpa.deinit() == .leak) @panic("memory leak detected");
    };
    const a = if (builtin.mode == .Debug) gpa.allocator() else w.heap_allocator;

    // 1. Fixed top bar: pinned to viewport top, stretches left(0)..right(0), always on top (z(999)).
    const top_title = try ui.textNode(a, "golayout · z(1..999) + fixed() / absolute() / relative() / sticky() / static()");
    _ = top_title.colorHex(0xFFFFFF);
    const top_bar = try ui.div(a);
    _ = top_bar.fixed().top(0).left(0).right(0).h(ui.px(48)).z(999)
        .flex().itemsCenter().px(16).bg(0x1E1E2E)
        .children(&.{top_title});

    // 2. Fixed floating badge pinned to bottom-right of viewport (stays anchored on resize).
    const badge_txt = try ui.textNode(a, "fixed() · bottom(16) right(16) · z(999)");
    _ = badge_txt.colorHex(0xFFFFFF).fontSize(13);
    const fixed_badge = try ui.div(a);
    _ = fixed_badge.fixed().bottom(16).right(16).z(999)
        .py(8).px(14).rounded(8).bg(0x1E1E2E)
        .children(&.{badge_txt});

    // 3. Left sidebar showcasing sticky(), static(), relative() + nested absolute() badge.
    const sticky_hdr = try ui.div(a);
    _ = sticky_hdr.sticky().top(0).z(50).p(10).rounded(6).bg(0x313244)
        .children(&.{(try ui.textNode(a, "sticky() · top(0) · z(50)")).colorHex(0xA6E3A1).fontSize(13)});

    const static_item = try ui.div(a);
    _ = static_item.static().top(999).p(10).rounded(6).bg(0x2B2D3E)
        .children(&.{(try ui.textNode(a, "static() · flujo normal")).colorHex(0xCDD6F4).fontSize(13)});

    const abs_tag = try ui.div(a);
    _ = abs_tag.absolute().top(6).right(6).z(5).py(2).px(6).rounded(4).bg(0xE67E22)
        .children(&.{(try ui.textNode(a, "abs")).colorHex(0xFFFFFF).fontSize(11)});

    const rel_card = try ui.div(a);
    _ = rel_card.relative().top(8).left(6).h(ui.px(74)).p(10).rounded(6).bg(0x3B4261)
        .children(&.{
        (try ui.textNode(a, "relative() + top(8) left(6)")).colorHex(0xFFFFFF).fontSize(13),
        abs_tag,
    });

    const sidebar = try ui.div(a);
    _ = sidebar.fixed().top(48).left(0).bottom(0).w(ui.px(260)).z(100)
        .flexCol().gap(10).p(14).bg(0x181825)
        .children(&.{ sticky_hdr, static_item, rel_card });

    // 4. Right canvas (absolute full remaining workspace): overlapping cards declared
    //    in REVERSE z order so z(20) > z(10) > z(1) is proven visually, plus solid walls at z(15).
    const wall_v = try ui.div(a);
    _ = wall_v.absolute().left(480).top(90).w(ui.px(28)).h(ui.px(320)).bg(0x2C3E50).z(15).solid();

    const wall_h = try ui.div(a);
    _ = wall_h.absolute().left(160).top(400).w(ui.px(348)).h(ui.px(28)).bg(0x2C3E50).z(15).solid();

    const card_z20 = try ui.div(a);
    _ = card_z20.w(ui.px(165)).h(ui.px(120)).z(20).rounded(8)
        .flex().itemsCenter().justifyCenter()
        .bg(0x9B59B6).colorHex(0xFFFFFF)
        .children(&.{try ui.textNode(a, "z(20) · Encima")})
        .draggable(.{
        .pos = ui.pos(210, 195),
        .active = &.{ .{ .z = 500 }, .{ .outline = ui.outline(2, 0x2C3E50) } },
        .on_collide = &.{.{ .bg = ui.rgb(0xE74C3C) }},
    });

    const card_z10 = try ui.div(a);
    _ = card_z10.w(ui.px(165)).h(ui.px(120)).z(10).rounded(8)
        .flex().itemsCenter().justifyCenter()
        .bg(0x3498DB).colorHex(0xFFFFFF)
        .children(&.{try ui.textNode(a, "z(10) · Arrástrame")})
        .draggable(.{
        .pos = ui.pos(130, 140),
        .active = &.{ .{ .z = 500 }, .{ .outline = ui.outline(2, 0x2C3E50) } },
        .on_collide = &.{.{ .bg = ui.rgb(0xE74C3C) }},
    });

    const card_z1 = try ui.div(a);
    _ = card_z1.w(ui.px(165)).h(ui.px(120)).z(1).rounded(8)
        .flex().itemsCenter().justifyCenter()
        .bg(0xE67E22).colorHex(0xFFFFFF)
        .children(&.{try ui.textNode(a, "z(1) · Fondo")})
        .draggable(.{
        .pos = ui.pos(50, 85),
        .active = &.{ .{ .z = 500 }, .{ .outline = ui.outline(2, 0x2C3E50) } },
        .on_collide = &.{.{ .bg = ui.rgb(0xE74C3C) }},
    });

    const canvas = try ui.div(a);
    _ = canvas.absolute().top(48).left(260).right(0).bottom(0).bg(0xF0F0F0)
        .children(&.{ wall_v, wall_h, card_z20, card_z10, card_z1 });

    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.wFull().hScreen().bg(0xF0F0F0)
        .children(&.{ top_bar, fixed_badge, sidebar, canvas });

    var win = ui.window("golayout · z-index + positions");
    _ = win.size(1100, 680);
    try win.run(a, root);
}
