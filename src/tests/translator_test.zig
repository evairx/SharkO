const std = @import("std");
const parser = @import("../translator/parser.zig");
const tw = @import("../translator/tailwind.zig");
const codegen = @import("../translator/codegen.zig");

test "parser extracts body from bare fragment and full html document" {
    const a = std.testing.allocator;

    const bare =
        \\<body>
        \\  <div class="w-full h-dvh bg-black">
        \\    <p class="text-white">Hola desde APP</p>
        \\  </div>
        \\</body>
    ;
    var doc1 = try parser.parse(a, bare);
    defer doc1.deinit();

    const body1 = doc1.nodes.items[doc1.body_id];
    try std.testing.expectEqualStrings("body", body1.tag);
    try std.testing.expectEqual(@as(usize, 1), body1.children.items.len);
    const div_id = body1.children.items[0];
    try std.testing.expectEqualStrings("div", doc1.nodes.items[div_id].tag);
    try std.testing.expectEqualStrings("w-full h-dvh bg-black", doc1.getAttr(div_id, "class").?);

    const p_id = doc1.nodes.items[div_id].children.items[0];
    try std.testing.expectEqualStrings("p", doc1.nodes.items[p_id].tag);
    const txt_id = doc1.nodes.items[p_id].children.items[0];
    try std.testing.expectEqualStrings("Hola desde APP", doc1.nodes.items[txt_id].text);

    // Full HTML document ignores head/script/style/comments and captures title.
    const full =
        \\<!DOCTYPE html>
        \\<html>
        \\  <head>
        \\    <title>Mi Ventana &amp; Demo</title>
        \\    <style>.x { color: red; }</style>
        \\  </head>
        \\  <!-- comentario fuera -->
        \\  <body data-width="1024" data-height="720">
        \\    <!-- comentario dentro -->
        \\    <script>console.log("ignorar");</script>
        \\    <div class="p-4"><p>Texto &lt;ok&gt;</p></div>
        \\  </body>
        \\</html>
    ;
    var doc2 = try parser.parse(a, full);
    defer doc2.deinit();
    try std.testing.expectEqualStrings("Mi Ventana & Demo", doc2.title.?);
    try std.testing.expectEqual(@as(?i32, 1024), doc2.width);
    try std.testing.expectEqual(@as(?i32, 720), doc2.height);
    const div2_id = doc2.nodes.items[doc2.body_id].children.items[0];
    const p2_id = doc2.nodes.items[div2_id].children.items[0];
    const t2_id = doc2.nodes.items[p2_id].children.items[0];
    try std.testing.expectEqualStrings("Texto <ok>", doc2.nodes.items[t2_id].text);
}

test "parser rejects missing body and mismatched tags without leaking" {
    const a = std.testing.allocator;
    try std.testing.expectError(parser.ParseError.MissingBodyTag, parser.parse(a, "<div>no body</div>"));
    try std.testing.expectError(parser.ParseError.UnexpectedClosingTag, parser.parse(a, "<body><div></p></body>"));
    try std.testing.expectError(parser.ParseError.UnexpectedClosingTag, parser.parse(a, "<body><div></body>"));
    try std.testing.expectError(parser.ParseError.UnclosedTag, parser.parse(a, "<body><div>"));
    try std.testing.expectError(parser.ParseError.UnclosedComment, parser.parse(a, "<body><!-- sin cerrar</body>"));
}

test "tailwind parser covers layout, sizing, colors, opacity, arbitrary, and states" {
    const a = std.testing.allocator;
    var ps = try tw.parseClasses(
        a,
        "fixed top-0 left-0 right-0 h-[48px] w-1/2 z-[999] flex flex-col items-center justify-between gap-2.5 p-4 px-6 rounded-lg bg-[#1E1E2E]/80 text-white text-sm/6 border-2 border-blue-500 hover:bg-blue-600 hover:scale-105 active:bg-blue-700 cursor-pointer unknown-cls",
    );
    defer ps.deinit();

    try std.testing.expectEqual(tw.PositionKind.fixed, ps.position.?);
    try std.testing.expectEqual(@as(f32, 0), ps.top.?);
    try std.testing.expectEqual(@as(f32, 0), ps.left.?);
    try std.testing.expectEqual(@as(f32, 0), ps.right.?);
    try std.testing.expectEqual(@as(f32, 48), ps.height.?.px);
    try std.testing.expectApproxEqAbs(@as(f32, 50), ps.width.?.pct, 0.001);
    try std.testing.expectEqual(@as(?i32, 999), ps.z);
    try std.testing.expectEqual(tw.DisplayKind.flex, ps.display.?);
    try std.testing.expectEqual(tw.DirectionKind.column, ps.direction.?);
    try std.testing.expectEqual(tw.AlignKind.center, ps.align_items.?);
    try std.testing.expectEqual(tw.AlignKind.space_between, ps.justify.?);
    try std.testing.expectApproxEqAbs(@as(f32, 10), ps.gap.?, 0.001);
    try std.testing.expectEqual(@as(f32, 16), ps.padding.top);
    try std.testing.expectEqual(@as(f32, 24), ps.padding.left);
    try std.testing.expectEqual(@as(f32, 8), ps.radius.tl);
    try std.testing.expectEqual(@as(u24, 0x1E1E2E), ps.bg.?.toHex24());
    try std.testing.expectEqual(@as(u8, 204), ps.bg.?.a);
    try std.testing.expectEqual(@as(u24, 0xFFFFFF), ps.color.?.toHex24());
    try std.testing.expectEqual(@as(f32, 14), ps.font_size.?);
    try std.testing.expectEqual(@as(f32, 2), ps.border_width.?);
    try std.testing.expectEqual(@as(u24, 0x3B82F6), ps.border_color.?.toHex24());
    try std.testing.expectEqual(tw.CursorKind.pointer, ps.cursor.?);
    try std.testing.expectEqual(@as(usize, 2), ps.hover.items.len);
    try std.testing.expectEqual(@as(usize, 1), ps.active.items.len);
    try std.testing.expectEqual(@as(usize, 1), ps.ignored.items.len);
    try std.testing.expectEqualStrings("unknown-cls", ps.ignored.items[0]);
}

test "codegen translates user body example cleanly to golayout ui API" {
    const a = std.testing.allocator;
    const html =
        \\<body>
        \\  <div class="w-full h-dvh bg-black">
        \\    <p class="text-white">Hola desde APP</p>
        \\  </div>
        \\</body>
    ;

    var doc = try parser.parse(a, html);
    defer doc.deinit();

    const zig_src = try codegen.generate(a, &doc, .{
        .mode = .app,
        .source_name = "index.html",
    });
    defer a.free(zig_src);

    try std.testing.expect(std.mem.indexOf(u8, zig_src, "const motor = @import(\"motor\");") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "try ui.textNode(a, \"Hola desde APP\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".colorHex(0xFFFFFF)") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "const root = try ui.div(a);") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".wFull().hScreen().bg(0x000000)") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".children(&.{p_1})") != null);
}

test "codegen supports module mode, buttons, hover states, and body classes" {
    const a = std.testing.allocator;
    const html =
        \\<body class="bg-slate-900 flex flex-col items-center justify-center gap-4">
        \\  <h1 class="text-2xl text-white">Panel</h1>
        \\  <button class="px-4 py-2 rounded-md bg-blue-500 hover:bg-blue-600 text-white">Guardar</button>
        \\</body>
    ;

    var doc = try parser.parse(a, html);
    defer doc.deinit();

    const zig_src = try codegen.generate(a, &doc, .{
        .mode = .module,
        .source_name = "panel.html",
    });
    defer a.free(zig_src);

    try std.testing.expect(std.mem.indexOf(u8, zig_src, "pub fn main()") == null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "pub fn buildUi(") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "try ui.textNode(a, \"Panel\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".fontSize(24)") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "try ui.button(a, \"Guardar\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".hover_of(&.{ .{ .bg = ui.rgb(0x2563EB) } })") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".wFull().hScreen().flexCol().justifyCenter().itemsCenter().gap(16).bg(0x0F172A)") != null);
}

test "codegen preserves sanitized HTML id attributes as unique Zig variable names" {
    const a = std.testing.allocator;
    const html =
        \\<body>
        \\  <div class="w-full h-dvh bg-black">
        \\    <div id="tarjeta-principal" class="w-40 h-32 bg-blue-500">
        \\      <p id="titulo_card" class="text-white">Hola</p>
        \\    </div>
        \\    <button id="tarjeta-principal" class="px-4 py-2 bg-emerald-600 text-white">Ok</button>
        \\    <div id="var" class="w-10 h-10 bg-red-500"></div>
        \\  </div>
        \\</body>
    ;

    var doc = try parser.parse(a, html);
    defer doc.deinit();

    const zig_src = try codegen.generate(a, &doc, .{
        .mode = .module,
        .source_name = "ids.html",
    });
    defer a.free(zig_src);

    try std.testing.expect(std.mem.indexOf(u8, zig_src, "const titulo_card = try ui.textNode(a, \"Hola\");") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "const tarjeta_principal = try ui.div(a);") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "const tarjeta_principal_2 = try ui.button(a, \"Ok\");") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "const var_el = try ui.div(a);") != null);
}

test "codegen translates svg verbatim, img, textarea, input, and icon buttons" {
    const a = std.testing.allocator;
    const html =
        \\<body>
        \\  <div class="w-full h-dvh bg-[#191919] flex flex-col gap-3 p-4">
        \\    <textarea id="prompt" placeholder="Escribe algo..." class="w-full h-24 bg-[#1D1D1D] text-white p-2 rounded-lg">Hola</textarea>
        \\    <input id="buscador" placeholder="Buscar" value="zig" class="w-64 p-2 bg-slate-800 text-white" />
        \\    <img id="logo" src="https://example.com/logo.png" width="32" height="32" class="rounded-md" />
        \\    <button id="btn_mic" class="text-neutral-400 hover:text-white p-1.5 rounded-md">
        \\      <svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5">
        \\        <path d="M5 10a7 7 0 0 0 14 0" />
        \\      </svg>
        \\    </button>
        \\  </div>
        \\</body>
    ;

    var doc = try parser.parse(a, html);
    defer doc.deinit();

    const zig_src = try codegen.generate(a, &doc, .{
        .mode = .module,
        .source_name = "widgets.html",
    });
    defer a.free(zig_src);

    try std.testing.expect(std.mem.indexOf(u8, zig_src, "const prompt = try ui.inputText(a);") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".placeholder(\"Escribe algo...\").value(\"Hola\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "const buscador = try ui.inputText(a);") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".multiline(false).placeholder(\"Buscar\").value(\"zig\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "const logo = try ui.image(a, \"https://example.com/logo.png\");") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "const svg_1 = try ui.svg(a, \"<svg xmlns=\\\"http://www.w3.org/2000/svg\\\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "<path d=\\\"M5 10a7 7 0 0 0 14 0\\\" /></svg>\");") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "const btn_mic = try ui.button(a, \"\");") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".children(&.{svg_1})") != null);
}

test "tailwind supports flex-1, placeholder color, focus-within border, and arbitrary font-size cascade" {
    const a = std.testing.allocator;
    const html =
        \\<body>
        \\  <div class="bg-[#1D1D1D] w-[400px] h-[6rem] rounded-xl p-3 flex flex-col justify-between border border-white/10 focus-within:border-white/25">
        \\    <textarea placeholder="Escribe un mensaje..." class="w-full flex-1 text-[1.02rem] bg-transparent text-sm text-white placeholder:text-neutral-600 resize-none outline-none"></textarea>
        \\  </div>
        \\</body>
    ;

    var doc = try parser.parse(a, html);
    defer doc.deinit();

    const zig_src = try codegen.generate(a, &doc, .{
        .mode = .module,
        .source_name = "prompt.html",
    });
    defer a.free(zig_src);

    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".flex1()") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".fontSize(16.32)") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".placeholderColorHex(0x525252)") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".border(1, 0x1AFFFFFF)") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".focus_within_of(&.{ .{ .border = ui.border(1, 0x40FFFFFF) } })") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".outline(0") == null);
}

test "tailwind translates chat textarea rows, leading-relaxed, max-h-40, overflow-y-auto, and scrollbar color" {
    const a = std.testing.allocator;
    const html =
        \\<body>
        \\  <div class="bg-[#1D1D1D] w-[400px] min-h-[6rem] rounded-xl p-3 flex flex-col justify-between gap-2 border border-white/10">
        \\    <textarea id="chat-input" rows="1" placeholder="Escribe un mensaje..." class="w-full bg-transparent text-[1.02rem] leading-relaxed text-white placeholder:text-neutral-600 resize-none outline-none max-h-40 overflow-y-auto [scrollbar-width:thin] [scrollbar-color:#3a3a3a_transparent]"></textarea>
        \\  </div>
        \\</body>
    ;

    var doc = try parser.parse(a, html);
    defer doc.deinit();

    const zig_src = try codegen.generate(a, &doc, .{
        .mode = .module,
        .source_name = "chat.html",
    });
    defer a.free(zig_src);

    try std.testing.expect(std.mem.indexOf(u8, zig_src, "const chat_input = try ui.inputText(a);") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".rows(1)") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".maxH(ui.px(160))") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".lineHeightMul(1.625)") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".scrollbarColorHex(0x3A3A3A)") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "unsupported classes:") == null);
}

test "translator keeps video aspect ratio, viewport calc max-height, and left-only border" {
    const a = std.testing.allocator;
    const html =
        \\<body>
        \\  <div class="w-full aspect-video max-h-[calc(100dvh-4.5rem)] border-l border-white/10 overflow-hidden shadow-2xl">
        \\    <div class="overflow-y-auto"></div>
        \\  </div>
        \\</body>
    ;

    var doc = try parser.parse(a, html);
    defer doc.deinit();

    const zig_src = try codegen.generate(a, &doc, .{
        .mode = .module,
        .source_name = "video.html",
    });
    defer a.free(zig_src);

    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".maxH(ui.vh(100).offsetPx(-72))") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".aspectRatio(") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".borderLeft(1, 0x1AFFFFFF)") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".border(1, 0x1AFFFFFF)") == null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, ".shadow = .{ .offset_x = 0, .offset_y = 25, .blur = 50, .spread = -12") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "unsupported classes: shadow-2xl") == null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "unsupported classes: overflow-hidden") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "unsupported classes: overflow-y-auto") != null);

    var ps = try tw.parseClasses(a, "aspect-video");
    defer ps.deinit();
    try std.testing.expectApproxEqAbs(@as(f32, 16.0 / 9.0), ps.aspect_ratio.?, 0.00001);
}

test "pre-wrap is reported until text whitespace preservation is implemented" {
    const a = std.testing.allocator;
    const html =
        \\<body>
        \\  <p class="whitespace-pre-wrap">Una sola línea</p>
        \\  <p class="whitespace-pre-wrap">Dos  espacios</p>
        \\</body>
    ;

    var doc = try parser.parse(a, html);
    defer doc.deinit();

    const zig_src = try codegen.generate(a, &doc, .{
        .mode = .module,
        .source_name = "text.html",
    });
    defer a.free(zig_src);

    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, zig_src, "unsupported classes: whitespace-pre-wrap"));
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "const p_1 = try ui.textNode(a, \"Una sola línea\")") != null);
}
