const std = @import("std");
const deck = @import("../../deck.zig");
const check = @import("pptx_check.zig");

const model = deck.model;
const pptx = deck.pptx;

test "pptx contract compiles" {
    std.testing.refAllDecls(deck.pptx);
}

test "pptx font and raster contracts compile" {
    std.testing.refAllDecls(deck.pptx.font);
    std.testing.refAllDecls(deck.pptx.raster);
}

const png_b64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";

const Fixture = struct {
    png: []u8,
    ttf: ?[]u8,

    fn assetGet(ctx: ?*anyopaque, name: []const u8) ?[]const u8 {
        const self: *Fixture = @ptrCast(@alignCast(ctx.?));
        if (std.mem.eql(u8, name, "pic.png") or std.mem.eql(u8, name, "bg.png")) return self.png;
        return null;
    }

    fn fontGet(ctx: ?*anyopaque, family: []const u8, bold: bool, italic: bool) ?[]const u8 {
        _ = family;
        _ = bold;
        _ = italic;
        const self: *Fixture = @ptrCast(@alignCast(ctx.?));
        return self.ttf;
    }
};

fn makeText(a: std.mem.Allocator, content: []const u8, size: f32) !model.Text {
    var t: model.Text = .{};
    errdefer t.deinit(a);
    try t.text.appendSlice(a, content);
    t.base.size = size;
    return t;
}

fn run(a: std.mem.Allocator, t: *model.Text, start: u32, len: u32, style: model.RunStyle) !void {
    try t.runs.append(a, .{ .start = start, .len = len, .style = style });
}

fn push(a: std.mem.Allocator, s: *model.Slide, el: model.Element) !void {
    var e = el;
    e.id = s.newId();
    try s.elements.append(a, e);
}

fn box(x: f32, y: f32, w: f32, h: f32, body: model.Body) model.Element {
    return .{ .x = x, .y = y, .w = w, .h = h, .body = body };
}

fn shapesSlide(a: std.mem.Allocator, d: *model.Deck) !void {
    var s: model.Slide = .{ .id = d.newSlideId() };
    s.bg = .{ .gradient = model.Gradient.two(0xFF1E293B, 0xFF0F172A, 135) };
    errdefer s.deinit(a);
    inline for (@typeInfo(model.ShapeKind).@"enum".fields, 0..) |f, i| {
        const col: f32 = @floatFromInt(i % 5);
        const row: f32 = @floatFromInt(i / 5);
        var e = box(40 + col * 240, 30 + row * 160, 200, 120, .{ .shape = @enumFromInt(f.value) });
        e.fill = if (i % 2 == 0) .{ .solid = 0xFF2563EB } else .{ .gradient = model.Gradient.two(0xFFF59E0B, 0x80EF4444, 45) };
        try push(a, &s, e);
    }
    var radial = box(40, 520, 160, 160, .{ .shape = .ellipse });
    radial.fill = .{ .gradient = .{ .kind = .radial, .count = 3, .stops = .{
        .{ .pos = 0, .color = 0xFFFFFFFF },
        .{ .pos = 0.6, .color = 0xFF22C55E },
        .{ .pos = 1, .color = 0x00000000 },
        .{},
        .{},
        .{},
    } } };
    try push(a, &s, radial);
    var mixed = box(220, 520, 200, 140, .{ .shape = .rect });
    mixed.fill = .{ .solid = 0xFFE2E8F0 };
    mixed.radii = .{ .tl = 40, .tr = 4, .br = 24, .bl = 0 };
    try push(a, &s, mixed);
    var dashed = box(440, 520, 200, 140, .{ .shape = .rect });
    dashed.fill = .{ .solid = 0xFFFFFFFF };
    dashed.radii = model.Radii.all(12);
    dashed.borders.sides[0] = .{ .width = 3, .color = 0xFFDC2626, .dash = .dash };
    dashed.borders.sides[2] = .{ .width = 2, .color = 0xFF0EA5E9, .dash = .dot };
    dashed.borders.sides[3] = .{ .width = 5, .color = 0xFF16A34A };
    try push(a, &s, dashed);
    var shaded = box(660, 520, 200, 140, .{ .shape = .rect });
    shaded.fill = .{ .solid = 0xFFFFFFFF };
    shaded.radii = model.Radii.all(20);
    shaded.borders = model.Borders.all(.{ .width = 2, .color = 0xFF7C3AED, .dash = .dot });
    shaded.shadow = .{ .x = 6, .y = 8, .blur = 12, .color = 0x66000000 };
    shaded.rot = 30;
    shaded.opacity = 0.5;
    try push(a, &s, shaded);
    var nan = box(std.math.nan(f32), 0, 0, std.math.inf(f32), .{ .shape = .rect });
    nan.rot = std.math.nan(f32);
    try push(a, &s, nan);
    try d.slides.append(a, s);
}

fn textSlide(a: std.mem.Allocator, d: *model.Deck) !void {
    var s: model.Slide = .{ .id = d.newSlideId(), .bg = .{ .solid = 0xFFF8FAFC } };
    errdefer s.deinit(a);
    var t = try makeText(a, "Hola mundo con enlace & <tags>\nSegunda línea\n\nTexto \x01final", 28);
    errdefer t.deinit(a);
    t.base.font = model.FontName.of("Lato");
    try run(a, &t, 0, 4, .{ .size = 40, .bold = true, .color = 0xFFDC2626 });
    try run(a, &t, 5, 5, .{ .size = 28, .italic = true, .underline = true, .spacing = 2 });
    try run(a, &t, 11, 22, .{ .size = 28, .strike = true, .font = model.FontName.of("Zzz Fuente") });
    var link: model.Link = .{ .start = 15, .len = 6 };
    try link.url.appendSlice(a, "https://example.com/?a=1&b=2");
    try t.links.append(a, link);
    t.line_height = 1.0;
    try push(a, &s, box(40, 40, 600, 200, .{ .text = t }));
    const lists = [_]model.ListKind{ .bullet, .number, .square, .letter, .check };
    for (lists, 0..) |kind, i| {
        var l = try makeText(a, "Uno\nDos\n\nTres", 20);
        errdefer l.deinit(a);
        l.list = kind;
        l.@"align" = if (i == 0) .justify else .right;
        l.anchor = if (i == 1) .bottom else .middle;
        var e = box(660, 30 + @as(f32, @floatFromInt(i)) * 130, 560, 120, .{ .text = l });
        if (i == 2) e.fill = .{ .solid = 0xFFFEF3C7 };
        if (i == 3) e.borders = model.Borders.all(.{ .width = 2, .color = 0xFF000000 });
        try push(a, &s, e);
    }
    try d.slides.append(a, s);
}

fn mediaSlide(a: std.mem.Allocator, d: *model.Deck) !void {
    var s: model.Slide = .{ .id = d.newSlideId(), .bg = .{ .image = model.AssetName.of("bg.png") } };
    errdefer s.deinit(a);
    const fits = [_]model.Fit{ .cover, .contain, .stretch };
    for (fits, 0..) |fit, i| {
        var e = box(40 + @as(f32, @floatFromInt(i)) * 300, 40, 280, 160, .{ .image = .{
            .asset = model.AssetName.of("pic.png"),
            .natural_w = 400,
            .natural_h = 400,
            .fit = fit,
            .focus_x = 0.2,
        } });
        e.radii = model.Radii.all(16);
        e.opacity = if (i == 0) 0.5 else 1;
        if (i == 1) e.borders.sides[0] = .{ .width = 4, .color = 0xFF111111 };
        try push(a, &s, e);
    }
    try push(a, &s, box(40, 220, 100, 100, .{ .image = .{ .asset = model.AssetName.of("missing.png") } }));
    var vector: model.Svg = .{ .color = 0xFFDC2626 };
    errdefer vector.deinit(a);
    try vector.source.appendSlice(a, "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\"><circle cx=\"12\" cy=\"12\" r=\"10\" fill=\"currentColor\"/></svg>");
    try push(a, &s, box(200, 220, 100, 100, .{ .svg = vector }));
    var tb: model.Table = .{ .rows = 3, .cols = 3 };
    errdefer tb.deinit(a);
    for (0..3) |_| try tb.col_w.append(a, 100);
    for (0..3) |_| try tb.row_h.append(a, 50);
    for (0..9) |i| {
        var c: model.Cell = .{ .fill = if (i == 4) 0xFFFEF3C7 else 0 };
        var buf: [16]u8 = undefined;
        c.text = try makeText(a, std.fmt.bufPrint(&buf, "c{d}", .{i}) catch unreachable, 16);
        try tb.cells.append(a, c);
    }
    tb.cell(0, 0).col_span = 2;
    tb.cell(0, 1).merged = true;
    tb.cell(1, 0).row_span = 2;
    tb.cell(2, 0).merged = true;
    tb.cell(1, 1).col_span = 2;
    tb.cell(1, 1).row_span = 2;
    tb.cell(1, 2).merged = true;
    tb.cell(2, 1).merged = true;
    tb.cell(2, 2).merged = true;
    try push(a, &s, box(40, 340, 300, 150, .{ .table = tb }));
    try d.slides.append(a, s);
}

fn lineSlide(a: std.mem.Allocator, d: *model.Deck) !void {
    var s: model.Slide = .{ .id = d.newSlideId() };
    errdefer s.deinit(a);
    var e = box(100, 300, 400, 20, .{ .shape = .line });
    e.borders.sides[0] = .{ .width = 4, .color = 0xFF0F172A, .dash = .dash };
    e.rot = 15;
    try push(a, &s, e);
    try d.slides.append(a, s);
}

fn sampleDeck(a: std.mem.Allocator) !model.Deck {
    var d = model.Deck.init(a);
    errdefer d.deinit();
    try d.setTitle("Prueba & <PPTX> \x01 ñ");
    try shapesSlide(a, &d);
    try textSlide(a, &d);
    try mediaSlide(a, &d);
    try lineSlide(a, &d);
    return d;
}

fn contains(entries: []const check.Entry, name: []const u8, needle: []const u8) bool {
    const e = check.find(entries, name) orelse return false;
    return std.mem.indexOf(u8, e.data, needle) != null;
}

fn expectIn(entries: []const check.Entry, name: []const u8, needle: []const u8) !void {
    if (!contains(entries, name, needle)) {
        std.debug.print("missing {s} in {s}\n", .{ needle, name });
        return error.MissingContent;
    }
}

fn newFixture(a: std.mem.Allocator) !Fixture {
    const n = try std.base64.standard.Decoder.calcSizeForSlice(png_b64);
    const png = try a.alloc(u8, n);
    try std.base64.standard.Decoder.decode(png, png_b64);
    const ttf = std.fs.cwd().readFileAlloc(a, "C:/Windows/Fonts/segoeui.ttf", 32 << 20) catch null;
    return .{ .png = png, .ttf = ttf };
}

fn freeFixture(a: std.mem.Allocator, f: *Fixture) void {
    a.free(f.png);
    if (f.ttf) |t| a.free(t);
}

test "pptx compiles a deck that uses every feature into a valid package" {
    const a = std.testing.allocator;
    var d = try sampleDeck(a);
    defer d.deinit();
    var fx = try newFixture(a);
    defer freeFixture(a, &fx);
    const opts: pptx.Options = .{
        .assets = .{ .ctx = &fx, .get = Fixture.assetGet },
        .fonts = .{ .ctx = &fx, .get = Fixture.fontGet },
        .now_unix_s = 1_760_000_000,
    };
    const bytes = try pptx.compile(a, &d, opts);
    defer a.free(bytes);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ar = arena.allocator();
    const entries = try check.readZip(ar, bytes);
    try check.checkPackage(ar, entries);

    for ([_][]const u8{ "ppt/presentation.xml", "ppt/theme/theme1.xml", "ppt/slideMasters/slideMaster1.xml", "ppt/slideLayouts/slideLayout1.xml", "ppt/slides/slide1.xml", "ppt/slides/slide4.xml", "ppt/slides/_rels/slide4.xml.rels", "docProps/core.xml", "docProps/app.xml", "ppt/presProps.xml", "ppt/viewProps.xml", "ppt/tableStyles.xml" }) |n| {
        try std.testing.expect(check.find(entries, n) != null);
    }
    try std.testing.expect(check.find(entries, "ppt/slides/slide5.xml") == null);

    try expectIn(entries, "ppt/slides/slide1.xml", "<a:gradFill");
    try expectIn(entries, "ppt/slides/slide1.xml", "<a:lin ang=\"2700000\"");
    try expectIn(entries, "ppt/slides/slide1.xml", "path=\"circle\"");
    try expectIn(entries, "ppt/slides/slide1.xml", "prst=\"roundRect\"");
    try expectIn(entries, "ppt/slides/slide1.xml", "prst=\"ellipse\"");
    try expectIn(entries, "ppt/slides/slide1.xml", "<a:custGeom>");
    try expectIn(entries, "ppt/slides/slide1.xml", "name=\"Border ");
    try expectIn(entries, "ppt/slides/slide1.xml", "<a:prstDash val=\"sysDot\"/>");
    try expectIn(entries, "ppt/slides/slide1.xml", "<a:outerShdw");
    try expectIn(entries, "ppt/slides/slide1.xml", " rot=\"1800000\"");
    try expectIn(entries, "ppt/slides/slide1.xml", "<a:alpha val=\"50000\"/>");
    try expectIn(entries, "ppt/slides/slide1.xml", "<a:ext cx=\"1905000\" cy=\"1143000\"/>");
    try expectIn(entries, "ppt/slides/slide2.xml", "txBox=\"1\"");
    try expectIn(entries, "ppt/slides/slide2.xml", "algn=\"just\"");
    try expectIn(entries, "ppt/slides/slide2.xml", "strike=\"sngStrike\"");
    try expectIn(entries, "ppt/slides/slide2.xml", "u=\"sng\"");
    try expectIn(entries, "ppt/slides/slide2.xml", "spc=\"150\"");
    try expectIn(entries, "ppt/slides/slide2.xml", "sz=\"3000\"");
    try expectIn(entries, "ppt/slides/slide2.xml", "<a:buChar char=\"•\"/>");
    try expectIn(entries, "ppt/slides/slide2.xml", "<a:buAutoNum type=\"arabicPeriod\"/>");
    try expectIn(entries, "ppt/slides/slide2.xml", "<a:buAutoNum type=\"alphaUcPeriod\"/>");
    try expectIn(entries, "ppt/slides/slide2.xml", "<a:endParaRPr");
    try expectIn(entries, "ppt/slides/slide2.xml", "<a:spcPct val=\"83333\"/>");
    try expectIn(entries, "ppt/slides/slide2.xml", " &amp; &lt;tags&gt;");
    try expectIn(entries, "ppt/slides/slide2.xml", "<a:hlinkClick r:id=\"rIdLink1\"/>");
    try expectIn(entries, "ppt/slides/_rels/slide2.xml.rels", "TargetMode=\"External\"");
    try expectIn(entries, "ppt/slides/_rels/slide2.xml.rels", "?a=1&amp;b=2");
    try expectIn(entries, "ppt/slides/slide3.xml", "gridSpan=\"2\"");
    try expectIn(entries, "ppt/slides/slide3.xml", "rowSpan=\"2\"");
    try expectIn(entries, "ppt/slides/slide3.xml", "hMerge=\"1\"");
    try expectIn(entries, "ppt/slides/slide3.xml", "vMerge=\"1\"");
    try expectIn(entries, "ppt/slides/slide3.xml", "<a:tblGrid>");
    try expectIn(entries, "ppt/slides/slide4.xml", "<p:cxnSp>");
    try expectIn(entries, "ppt/slides/slide4.xml", " rot=\"900000\"");
    try expectIn(entries, "docProps/core.xml", "Prueba &amp; &lt;PPTX&gt;");
    try expectIn(entries, "docProps/core.xml", "2025-10-09T08:53:20Z");
    try expectIn(entries, "ppt/theme/theme1.xml", "<a:latin typeface=\"Lato\"/>");
    try std.testing.expect(!contains(entries, "docProps/core.xml", "\x01"));
    try std.testing.expect(!contains(entries, "ppt/slides/slide2.xml", "\x01"));

    const mime = pptx.raster.mimeOf(Fixture.assetGet(&fx, "pic.png").?);
    if (mime != .unknown) {
        try expectIn(entries, "ppt/slides/slide3.xml", "<p:pic>");
        try expectIn(entries, "ppt/slides/slide3.xml", "<a:blipFill>");
        try expectIn(entries, "ppt/slides/slide3.xml", "<a:alphaModFix amt=\"50000\"/>");
        try expectIn(entries, "ppt/slides/slide3.xml", "<a:srcRect");
        var media: usize = 0;
        for (entries) |e| {
            if (std.mem.startsWith(u8, e.name, "ppt/media/")) media += 1;
        }
        try std.testing.expect(media >= 1 and media <= 2);
        try std.testing.expect(check.find(entries, "ppt/media/image1.png") != null or mime != .png);
    }
}

test "pptx output is deterministic and rejects an empty deck" {
    const a = std.testing.allocator;
    var d = try sampleDeck(a);
    defer d.deinit();
    const x = try pptx.compile(a, &d, .{ .now_unix_s = 1_700_000_000 });
    defer a.free(x);
    const y = try pptx.compile(a, &d, .{ .now_unix_s = 1_700_000_000 });
    defer a.free(y);
    try std.testing.expectEqualSlices(u8, x, y);
    var empty = model.Deck.init(a);
    defer empty.deinit();
    try std.testing.expectError(error.Empty, pptx.compile(a, &empty, .{}));
}

test "pptx compiles without leaking when allocations fail" {
    var d = try sampleDeck(std.testing.allocator);
    defer d.deinit();
    var fx = try newFixture(std.testing.allocator);
    defer freeFixture(std.testing.allocator, &fx);
    var fail_at: usize = 0;
    while (fail_at < 40) : (fail_at += 7) {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = fail_at });
        const result = pptx.compile(failing.allocator(), &d, .{ .assets = .{ .ctx = &fx, .get = Fixture.assetGet } });
        if (result) |bytes| failing.allocator().free(bytes) else |err| try std.testing.expect(err == error.OutOfMemory);
    }
}

test "pptx writeFile replaces the target atomically and leaves no part file" {
    const a = std.testing.allocator;
    var d = try sampleDeck(a);
    defer d.deinit();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realpathAlloc(a, ".");
    defer a.free(dir);
    const path = try std.fmt.allocPrint(a, "{s}/ñ salida.pptx", .{dir});
    defer a.free(path);
    try pptx.writeFile(a, &d, .{ .now_unix_s = 1_700_000_000 }, path);
    try pptx.writeFile(a, &d, .{ .now_unix_s = 1_700_000_000 }, path);
    const written = try tmp.dir.readFileAlloc(a, "ñ salida.pptx", 64 << 20);
    defer a.free(written);
    const direct = try pptx.compile(a, &d, .{ .now_unix_s = 1_700_000_000 });
    defer a.free(direct);
    try std.testing.expectEqualSlices(u8, direct, written);
    try std.testing.expectError(error.FileNotFound, tmp.dir.access("ñ salida.pptx.part", .{}));
}

test "pptx writes the inspection sample when GOLAYOUT_PPTX_SAMPLE is set" {
    const a = std.testing.allocator;
    const path = std.process.getEnvVarOwned(a, "GOLAYOUT_PPTX_SAMPLE") catch return;
    defer a.free(path);
    var d = try sampleDeck(a);
    defer d.deinit();
    var fx = try newFixture(a);
    defer freeFixture(a, &fx);
    try pptx.writeFile(a, &d, .{
        .assets = .{ .ctx = &fx, .get = Fixture.assetGet },
        .fonts = .{ .ctx = &fx, .get = Fixture.fontGet },
        .now_unix_s = 1_760_000_000,
    }, path);
}

fn count(entries: []const check.Entry, name: []const u8, needle: []const u8) usize {
    const e = check.find(entries, name) orelse return 0;
    return std.mem.count(u8, e.data, needle);
}

test "pptx crops what hangs off the slide and drops what is fully outside" {
    const a = std.testing.allocator;
    var d = model.Deck.init(a);
    defer d.deinit();
    var s: model.Slide = .{ .id = d.newSlideId() };
    errdefer s.deinit(a);
    try push(a, &s, box(-100, 100, 400, 200, .{ .image = .{ .asset = model.AssetName.of("pic.png"), .natural_w = 400, .natural_h = 200, .fit = .stretch } }));
    var turned = box(1180, 300, 200, 100, .{ .shape = .rect });
    turned.fill = .{ .solid = 0xFF2563EB };
    turned.borders = model.Borders.all(.{ .width = 2, .color = 0xFF000000 });
    turned.rot = 30;
    try push(a, &s, turned);
    var gone = box(1400, 100, 100, 100, .{ .shape = .ellipse });
    gone.fill = .{ .solid = 0xFFFF0000 };
    try push(a, &s, gone);
    try d.slides.append(a, s);
    var fx = try newFixture(a);
    defer freeFixture(a, &fx);
    const bytes = try pptx.compile(a, &d, .{ .assets = .{ .ctx = &fx, .get = Fixture.assetGet }, .now_unix_s = 1_700_000_000 });
    defer a.free(bytes);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const entries = try check.readZip(arena.allocator(), bytes);
    try check.checkPackage(arena.allocator(), entries);
    const name = "ppt/slides/slide1.xml";
    try expectIn(entries, name, "<a:srcRect l=\"25000\" t=\"0\" r=\"0\" b=\"0\"/>");
    try expectIn(entries, name, "<a:off x=\"0\" y=\"952500\"/><a:ext cx=\"2857500\" cy=\"1905000\"/>");
    try expectIn(entries, name, " stroke=\"0\">");
    try expectIn(entries, name, " fill=\"none\">");
    try std.testing.expectEqual(@as(usize, 1), count(entries, name, "<p:pic>"));
    try std.testing.expectEqual(@as(usize, 1), count(entries, name, "<p:sp>"));
    try std.testing.expect(!contains(entries, name, "prst=\"ellipse\""));
}

test "pptx keeps a hidden layer with its eye closed" {
    const a = std.testing.allocator;
    var d = model.Deck.init(a);
    defer d.deinit();
    var s: model.Slide = .{ .id = d.newSlideId() };
    errdefer s.deinit(a);
    var off = box(100, 100, 100, 100, .{ .shape = .ellipse });
    off.fill = .{ .solid = 0xFFFF0000 };
    off.hidden = true;
    try push(a, &s, off);
    var on = box(300, 100, 100, 100, .{ .shape = .ellipse });
    on.fill = .{ .solid = 0xFF00FF00 };
    try push(a, &s, on);
    try d.slides.append(a, s);
    const bytes = try pptx.compile(a, &d, .{ .now_unix_s = 1_700_000_000 });
    defer a.free(bytes);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const entries = try check.readZip(arena.allocator(), bytes);
    try check.checkPackage(arena.allocator(), entries);
    const name = "ppt/slides/slide1.xml";
    try std.testing.expectEqual(@as(usize, 2), count(entries, name, "<p:sp>"));
    try std.testing.expectEqual(@as(usize, 1), count(entries, name, " hidden=\"1\"/>"));
}
