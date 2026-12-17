const std = @import("std");
const ui = @import("../../ui/ui.zig");
const interact = @import("../../ui/interact.zig");
const layout = @import("../../layout.zig");
const font_mod = @import("../../font.zig");
const text = @import("../../ui/text.zig");
const rt = @import("../../ui/render_tree.zig");
const hud_mod = @import("../../ui/hud.zig");
const profiler = @import("../../ui/profiler.zig");
const win32 = @import("../../win32.zig");
const gpu = @import("../../renderer.zig");
const raster_mod = @import("../../raster.zig");
const cpubackend = @import("../../cpubackend.zig");
const run_mod = @import("../../ui/run.zig");

test "inputText supports focus, UTF-8 typing, selection, backspace, multiline enter and paint" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const inp = try ui.inputText(a);
    _ = inp.w(ui.px(260)).h(ui.px(80)).p(8).bg(0x1D1D1D).colorHex(0xFFFFFF)
        .placeholder("Escribe...");

    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(400)).h(ui.px(200)).children(&.{inp});

    var dummy_font = font_mod.Font{};
    var ts = text.Typesetter.init(a, &dummy_font);
    defer ts.deinit();
    rt.resolve(&ts, root, rt.default_color, rt.default_font_size);
    layout.compute(root.node, 400, 200);

    var in = interact.Interaction.init(a);
    defer in.deinit();

    _ = in.update(root, .{ .x = 50, .y = 30, .inside = true, .down = false }, 1, &.{});
    try std.testing.expectEqual(@as(@TypeOf(in.cursor), .ibeam), in.cursor);

    _ = in.update(root, .{ .x = 50, .y = 30, .inside = true, .down = true }, 1, &.{});
    try std.testing.expectEqual(inp, in.focused.?);
    try std.testing.expect(inp.input_state.?.focused);

    const is = inp.input_state.?;
    try std.testing.expect(is.handleEvent(.{ .char = 'H' }, &ts, inp).paint);
    try std.testing.expect(is.handleEvent(.{ .char = 'o' }, &ts, inp).paint);
    try std.testing.expect(is.handleEvent(.{ .char = 0x00F1 }, &ts, inp).paint);
    try std.testing.expect(is.handleEvent(.{ .key = .{ .vk = win32.VK_RETURN, .shift = true } }, &ts, inp).paint);
    try std.testing.expect(is.handleEvent(.{ .char = 'A' }, &ts, inp).paint);
    try std.testing.expectEqualStrings("Ho\xc3\xb1\nA", inp.getValue());

    try std.testing.expect(is.handleEvent(.{ .key = .{ .vk = win32.VK_BACK } }, &ts, inp).paint);
    try std.testing.expect(is.handleEvent(.{ .key = .{ .vk = win32.VK_BACK } }, &ts, inp).paint);
    try std.testing.expect(is.handleEvent(.{ .key = .{ .vk = win32.VK_BACK } }, &ts, inp).paint);
    try std.testing.expectEqualStrings("Ho", inp.getValue());

    try std.testing.expect(is.handleEvent(.{ .key = .{ .vk = 'A', .ctrl = true } }, &ts, inp).paint);
    try std.testing.expect(is.hasSelection());
    try std.testing.expect(is.handleEvent(.{ .char = 'Z' }, &ts, inp).paint);
    try std.testing.expectEqualStrings("Z", inp.getValue());

    var rr = gpu.Renderer.init(a);
    defer rr.deinit();
    rr.begin(400, 200, 1);
    rt.paint(&rr, &ts, root, 1);
    try std.testing.expect(rr.quads() >= 2);
}

test "CSS border-box, flex-1 textarea, and focus-within match browser geometry and border compositing" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const inp = try ui.inputText(a);
    _ = inp.placeholder("Escribe un mensaje...").wFull().flex1()
        .bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 })
        .colorHex(0xFFFFFF).placeholderColorHex(0x525252).fontSize(16.32);

    const icon = try ui.svg(a, "<svg width=\"20\" height=\"20\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><path d=\"M12 2v20\"/></svg>");
    const btn = try ui.button(a, "");
    _ = btn.p(6).rounded(8).colorHex(0xA3A3A3).children(&.{icon});

    const row = try ui.div(a);
    _ = row.flex().with(.{ .justify = .end }).children(&.{btn});

    const card = try ui.div(a);
    _ = card.w(ui.px(400)).h(ui.rem(6)).flexCol().with(.{ .justify = .space_between })
        .p(12).rounded(12).bg(0x1D1D1D).border(1, 0x1AFFFFFF)
        .focus_within_of(&.{.{ .border = ui.border(1, 0x40FFFFFF) }})
        .children(&.{ inp, row });

    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(500)).h(ui.px(200)).flex().justifyCenter().itemsCenter().bg(0x191919).children(&.{card});

    var dummy_font = font_mod.Font{};
    var ts = text.Typesetter.init(a, &dummy_font);
    defer ts.deinit();
    rt.resolve(&ts, root, rt.default_color, rt.default_font_size);
    layout.compute(root.node, 500, 200);

    const cr = card.node.getRect();
    try std.testing.expectEqual(@as(f32, 400), cr.w);
    try std.testing.expectEqual(@as(f32, 96), cr.h);

    const ir = inp.node.getRect();
    const br = btn.node.getRect();
    const sr = icon.node.getRect();
    try std.testing.expectEqual(cr.x + 13, ir.x);
    try std.testing.expectEqual(cr.y + 13, ir.y);
    try std.testing.expectEqual(@as(f32, 374), ir.w);
    try std.testing.expectEqual(@as(f32, 38), ir.h);
    try std.testing.expectEqual(@as(f32, 32), br.w);
    try std.testing.expectEqual(@as(f32, 32), br.h);
    try std.testing.expectEqual(cr.x + 400 - 13 - 32, br.x);
    try std.testing.expectEqual(cr.y + 96 - 13 - 32, br.y);
    try std.testing.expectEqual(br.y + 6, sr.y);

    var rr = gpu.Renderer.init(a);
    defer rr.deinit();
    rr.begin(500, 200, 1);
    rt.paint(&rr, &ts, root, 1);
    rr.flush();

    var rs = raster_mod.Raster.init(a);
    defer rs.deinit();
    const px_buf = try a.alloc(u32, 500 * 200);
    defer a.free(px_buf);
    rs.setTarget(px_buf, 500, 200, 500);
    const full_clip = [_]raster_mod.irect{.{ .x0 = 0, .y0 = 0, .x1 = 500, .y1 = 200 }};
    rs.frame(.{ .a = 1 }, rr.verts.items, rr.ops.items, rr.stage.items, &full_clip);

    const cx: usize = @intFromFloat(cr.x + 200);
    const cy: usize = @intFromFloat(cr.y);
    try std.testing.expectEqual(@as(u32, 0x191919), px_buf[(cy - 1) * 500 + cx]);
    const top_r = (px_buf[cy * 500 + cx] >> 16) & 0xFF;
    try std.testing.expect(top_r >= 51 and top_r <= 53);
    try std.testing.expectEqual(@as(u32, 0x1D1D1D), px_buf[(cy + 1) * 500 + cx]);

    var in = interact.Interaction.init(a);
    defer in.deinit();
    _ = in.update(root, .{ .x = ir.x + 10, .y = ir.y + 10, .inside = true, .down = true }, 1, &.{});
    try std.testing.expect(card.has_focus_within);
    try std.testing.expect(card.border_color.a > 0.24);

    _ = in.update(root, .{ .x = 5, .y = 5, .inside = true, .down = false }, 1, &.{});
    _ = in.update(root, .{ .x = 5, .y = 5, .inside = true, .down = true }, 1, &.{});
    try std.testing.expect(!card.has_focus_within);
    try std.testing.expect(card.border_color.a < 0.12);
}

test "inputText native chat behavior: Enter submits, Shift+Enter auto-grows to maxH and scrolls, mouse drag/dblclick selects" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const windir = std.process.getEnvVarOwned(a, "WINDIR") catch try a.dupe(u8, "C:\\Windows");
    defer a.free(windir);
    const path = try std.fmt.allocPrint(a, "{s}\\Fonts\\segoeui.ttf", .{windir});
    defer a.free(path);
    const font_data = try std.fs.cwd().readFileAlloc(a, path, 64 << 20);
    defer a.free(font_data);
    var fnt = try font_mod.Font.parse(font_data);
    var ts = text.Typesetter.init(a, &fnt);
    defer ts.deinit();

    const SubmitCtx = struct {
        count: usize = 0,
        last_len: usize = 0,
        fn onSubmit(val: []const u8, ctx: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.count += 1;
            self.last_len = val.len;
        }
    };
    var sctx = SubmitCtx{};

    const inp = try ui.inputText(a);
    _ = inp.rows(1).placeholder("Escribe un mensaje...")
        .wFull().maxH(ui.px(100))
        .bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 })
        .colorHex(0xFFFFFF).placeholderColorHex(0x525252)
        .fontSize(16.32).lineHeightMul(1.625).scrollbarColorHex(0x3A3A3A)
        .on_submit_fn(SubmitCtx.onSubmit, &sctx);

    const btn = try ui.button(a, "");
    _ = btn.w(ui.px(32)).h(ui.px(32));
    const row = try ui.div(a);
    _ = row.flex().with(.{ .justify = .end }).children(&.{btn});

    const card = try ui.div(a);
    _ = card.w(ui.px(400)).minH(ui.rem(6)).flexCol().with(.{ .justify = .space_between }).gap(8)
        .p(12).rounded(12).bg(0x1D1D1D).border(1, 0x1AFFFFFF)
        .children(&.{ inp, row });

    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(500)).h(ui.px(400)).flex().justifyCenter().itemsCenter().bg(0x191919).children(&.{card});

    rt.resolve(&ts, root, rt.default_color, rt.default_font_size);
    layout.compute(root.node, 500, 400);

    const h_initial_inp = inp.node.getRect().h;
    const h_initial_card = card.node.getRect().h;
    try std.testing.expectEqual(@as(f32, 96), h_initial_card);
    try std.testing.expect(h_initial_inp >= 25 and h_initial_inp <= 28);

    var in = interact.Interaction.init(a);
    defer in.deinit();
    const ir0 = inp.node.getRect();
    _ = in.update(root, .{ .x = ir0.x + 5, .y = ir0.y + 5, .inside = true, .down = true }, 1, &.{});
    _ = in.update(root, .{ .x = ir0.x + 5, .y = ir0.y + 5, .inside = true, .down = false }, 1, &.{});

    const is = inp.input_state.?;
    for ("Hola mundo") |ch| {
        const c = is.handleEvent(.{ .char = ch }, &ts, inp);
        try std.testing.expect(c.paint);
        try std.testing.expect(!c.layout);
    }
    try std.testing.expectEqualStrings("Hola mundo", inp.getValue());

    const enter_ch = is.handleEvent(.{ .key = .{ .vk = win32.VK_RETURN } }, &ts, inp);
    try std.testing.expect(!enter_ch.layout);
    try std.testing.expectEqual(@as(usize, 1), sctx.count);
    try std.testing.expectEqual(@as(usize, 10), sctx.last_len);
    try std.testing.expectEqualStrings("Hola mundo", inp.getValue());

    const w_hola = ts.width("Hola", 16.32);
    _ = is.handlePointerDown(ir0.x + 1, ir0.y + 10, false, 1, &ts, inp);
    try std.testing.expectEqual(@as(usize, 0), is.caret);
    try std.testing.expect(!is.hasSelection());
    try std.testing.expect(is.handlePointerDrag(ir0.x + w_hola + 1, ir0.y + 10, &ts, inp));
    try std.testing.expect(is.hasSelection());
    try std.testing.expectEqualStrings("Hola", inp.getValue()[is.selStart()..is.selEnd()]);
    is.handlePointerUp();

    const w_before_mundo = ts.width("Hola mu", 16.32);
    _ = is.handlePointerDown(ir0.x + w_before_mundo, ir0.y + 10, false, 2, &ts, inp);
    try std.testing.expectEqualStrings("mundo", inp.getValue()[is.selStart()..is.selEnd()]);

    _ = is.handlePointerDown(ir0.x + w_before_mundo, ir0.y + 10, false, 3, &ts, inp);
    try std.testing.expectEqualStrings("Hola mundo", inp.getValue()[is.selStart()..is.selEnd()]);

    _ = is.handleEvent(.{ .key = .{ .vk = win32.VK_END } }, &ts, inp);
    var line_n: usize = 0;
    while (line_n < 5) : (line_n += 1) {
        const sh_ch = is.handleEvent(.{ .key = .{ .vk = win32.VK_RETURN, .shift = true } }, &ts, inp);
        if (line_n < 3) {
            try std.testing.expect(sh_ch.layout);
        } else {
            try std.testing.expect(!sh_ch.layout);
        }
        _ = is.handleEvent(.{ .char = @intCast('2' + line_n) }, &ts, inp);
        layout.computeIncremental(root.node, 500, 400);
        is.ensureCaretVisible(&ts, inp);
    }

    try std.testing.expectEqual(@as(f32, 100), inp.node.getRect().h);
    try std.testing.expectEqual(@as(f32, 166), card.node.getRect().h);
    try std.testing.expect(is.scroll_y > 0);

    var extra: usize = 0;
    while (extra < 15) : (extra += 1) {
        _ = is.handleEvent(.{ .key = .{ .vk = win32.VK_RETURN, .shift = true } }, &ts, inp);
        _ = is.handleEvent(.{ .char = 'x' }, &ts, inp);
    }
    layout.computeIncremental(root.node, 500, 400);
    is.ensureCaretVisible(&ts, inp);
    try std.testing.expectEqual(@as(f32, 100), inp.node.getRect().h);
    try std.testing.expectEqual(@as(f32, 166), card.node.getRect().h);

    const scrolled_before = is.scroll_y;
    try std.testing.expect(is.handleWheel(1.0, &ts, inp));
    try std.testing.expect(is.scroll_y < scrolled_before);

    var rr = gpu.Renderer.init(a);
    defer rr.deinit();
    rr.begin(500, 400, 1);
    rt.paint(&rr, &ts, root, 1);
    try std.testing.expect(rr.quads() > 5);
}

test "inputText smooth typing: hanging trailing spaces, paint-only scroll past maxH, caret affinity, and partial repaint parity" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();

    const Helpers = struct {
        fn canPartial(_: ?*anyopaque) bool {
            return true;
        }
        fn step(alloc: std.mem.Allocator, app: *run_mod.App, rr: *gpu.Renderer, rs: *raster_mod.Raster, w_px: i32, h_px: i32, m: gpu.Mouse) !void {
            rr.begin(w_px, h_px, 1.0);
            rr.mouse = m;
            rr.clearColor(.{ .r = 1, .g = 1, .b = 1, .a = 1 });
            run_mod.frameImpl(app, rr);
            rr.flush();
            const verts = rr.verts.items[0 .. rr.verts.items.len / gpu.floats_per_quad * gpu.floats_per_quad];
            if (rr.partial) {
                var dmg = std.ArrayListUnmanaged(raster_mod.irect){};
                defer dmg.deinit(alloc);
                var clips = std.ArrayListUnmanaged(raster_mod.irect){};
                defer clips.deinit(alloc);
                for (rr.partial_clips.items) |c| try dmg.append(alloc, .{ .x0 = c.x0, .y0 = c.y0, .x1 = c.x1, .y1 = c.y1 });
                clips = cpubackend.resolvePartialClips(alloc, &clips, &dmg, w_px, h_px);
                if (clips.items.len > 0) {
                    rs.imgs = rr.imgs.items;
                    rs.frame(rr.clear, verts, rr.ops.items, rr.stage.items, clips.items);
                    rs.imgs = &.{};
                }
            } else {
                const full = [_]raster_mod.irect{.{ .x0 = 0, .y0 = 0, .x1 = w_px, .y1 = h_px }};
                rs.imgs = rr.imgs.items;
                rs.frame(rr.clear, verts, rr.ops.items, rr.stage.items, &full);
                rs.imgs = &.{};
            }
        }
    };

    const inp = try ui.inputText(a);
    _ = inp.rows(1).placeholder("Escribe un mensaje...")
        .wFull().maxH(ui.px(80))
        .bgColor(.{ .r = 0, .g = 0, .b = 0, .a = 0 })
        .colorHex(0xFFFFFF).placeholderColorHex(0x525252)
        .fontSize(16.32).lineHeightMul(1.625).scrollbarColorHex(0x3A3A3A);

    const btn = try ui.button(a, "");
    _ = btn.w(ui.px(32)).h(ui.px(32));
    const row = try ui.div(a);
    _ = row.flex().with(.{ .justify = .end }).children(&.{btn});
    const card = try ui.div(a);
    _ = card.w(ui.px(400)).minH(ui.rem(6)).flexCol().with(.{ .justify = .space_between }).gap(8)
        .p(12).rounded(12).bg(0x1D1D1D).border(1, 0x1AFFFFFF)
        .children(&.{ inp, row });
    const wrap = try ui.div(a);
    _ = wrap.wFull().hScreen().flex().justifyCenter().itemsCenter().bg(0x191919).children(&.{card});
    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.wFull().hScreen().children(&.{wrap});

    var app = try run_mod.App.init(a, root, "smooth-typing", 500, 300);
    defer app.deinit();
    app.in = interact.Interaction.init(a);
    defer app.in.deinit();
    rt.resolve(&app.ts, app.root, rt.default_color, rt.default_font_size);
    app.hud = try hud_mod.Hud.init(a, &app.ts);
    defer app.hud.deinit();
    app.prof = try profiler.Profiler.init(a, &app.ts, app.root);
    defer app.prof.deinit();

    const W: i32 = 500;
    const H: i32 = 300;
    var rr = gpu.Renderer.init(a);
    defer rr.deinit();
    rr.can_partial_fn = Helpers.canPartial;

    var rs = raster_mod.Raster.init(a);
    defer rs.deinit();
    const px_partial = try a.alloc(u32, @intCast(W * H));
    defer a.free(px_partial);
    @memset(px_partial, 0);
    rs.setTarget(px_partial, W, H, W);

    try Helpers.step(a, &app, &rr, &rs, W, H, .{});
    const ir0 = inp.node.getRect();
    const m_dn = gpu.Mouse{ .x = ir0.x + 8, .y = ir0.y + 8, .inside = true, .down = true };
    const m_up = gpu.Mouse{ .x = ir0.x + 8, .y = ir0.y + 8, .inside = true, .down = false };
    try Helpers.step(a, &app, &rr, &rs, W, H, m_dn);
    try Helpers.step(a, &app, &rr, &rs, W, H, m_up);

    const is = inp.input_state.?;

    const near_edge = "Hola mundo esto es una prueba de escritura larga";
    for (near_edge) |ch| {
        try app.pending_inputs.append(a, .{ .char = ch });
        try Helpers.step(a, &app, &rr, &rs, W, H, m_up);
    }
    try std.testing.expectEqual(@as(usize, 1), is.lines.items.len);
    try std.testing.expectEqual(@as(f32, 96), card.node.getRect().h);

    for (0..3) |_| {
        try app.pending_inputs.append(a, .{ .char = ' ' });
        try Helpers.step(a, &app, &rr, &rs, W, H, m_up);
        try std.testing.expectEqual(@as(usize, 1), is.lines.items.len);
        try std.testing.expectEqual(@as(f32, 96), card.node.getRect().h);
        try std.testing.expectEqual(@as(f32, 0), is.scroll_y);
    }

    try app.pending_inputs.append(a, .{ .char = 'p' });
    try Helpers.step(a, &app, &rr, &rs, W, H, m_up);
    try std.testing.expectEqual(@as(usize, 2), is.lines.items.len);
    try std.testing.expectEqualStrings("Hola mundo esto es una prueba de escritura larga   ", is.buf.items[is.lines.items[0].start..is.lines.items[0].end]);
    try std.testing.expectEqualStrings("p", is.buf.items[is.lines.items[1].start..is.lines.items[1].end]);
    try std.testing.expectEqual(@as(f32, 0), is.scroll_y);

    const rest = "ara ver exactamente que al escribir muchas palabras y espacios seguidos todo fluye parejo sin saltos ni parpadeos incluso pasando el limite vertical del textarea";
    for (rest) |ch| {
        try app.pending_inputs.append(a, .{ .char = ch });
        try Helpers.step(a, &app, &rr, &rs, W, H, m_up);
    }
    try std.testing.expect(is.lines.items.len >= 5);
    try std.testing.expectEqual(@as(f32, 80), inp.node.getRect().h);
    try std.testing.expect(is.scroll_y > 20);

    try app.pending_inputs.append(a, .{ .key = .{ .vk = win32.VK_RETURN, .shift = true } });
    try Helpers.step(a, &app, &rr, &rs, W, H, m_up);
    try std.testing.expectEqual(@as(usize, 0), app.geom_changed.items.len);
    try std.testing.expect(rr.partial);
    try std.testing.expectEqual(@as(usize, 1), rr.partial_clips.items.len);

    var ts_ref = text.Typesetter.init(a, app.fnt);
    defer ts_ref.deinit();
    var rr_ref = gpu.Renderer.init(a);
    defer rr_ref.deinit();
    rr_ref.begin(W, H, 1.0);
    rr_ref.clearColor(.{ .r = 1, .g = 1, .b = 1, .a = 1 });
    rt.paint(&rr_ref, &ts_ref, app.root, 1.0);
    rr_ref.flush();
    const ref_verts = rr_ref.verts.items[0 .. rr_ref.verts.items.len / gpu.floats_per_quad * gpu.floats_per_quad];
    var rs_ref = raster_mod.Raster.init(a);
    defer rs_ref.deinit();
    const px_full = try a.alloc(u32, @intCast(W * H));
    defer a.free(px_full);
    @memset(px_full, 0);
    rs_ref.setTarget(px_full, W, H, W);
    const full = [_]raster_mod.irect{.{ .x0 = 0, .y0 = 0, .x1 = W, .y1 = H }};
    rs_ref.imgs = rr_ref.imgs.items;
    rs_ref.frame(rr_ref.clear, ref_verts, rr_ref.ops.items, rr_ref.stage.items, &full);
    rs_ref.imgs = &.{};
    try std.testing.expectEqualSlices(u32, px_full, px_partial);

    _ = is.handleEvent(.{ .key = .{ .vk = 'A', .ctrl = true } }, &app.ts, inp);
    for (0..45) |_| {
        try app.pending_inputs.append(a, .{ .char = 'a' });
        try Helpers.step(a, &app, &rr, &rs, W, H, m_up);
    }
    try std.testing.expectEqual(@as(usize, 2), is.lines.items.len);
    const wrap_idx = is.lines.items[1].start;
    try std.testing.expectEqual(wrap_idx + 1, is.caret);
    try app.pending_inputs.append(a, .{ .key = .{ .vk = win32.VK_LEFT } });
    try Helpers.step(a, &app, &rr, &rs, W, H, m_up);
    try std.testing.expectEqual(wrap_idx, is.caret);
    try std.testing.expect(!is.caret_eol);
    try std.testing.expectEqual(@as(usize, 1), is.caretToLine(is.caret).line);
}
