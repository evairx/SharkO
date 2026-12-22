const std = @import("std");
const deck = @import("../../deck.zig");
const model = deck.model;
const json = deck.json;

const eq = std.testing.expectEqual;
const eqs = std.testing.expectEqualStrings;
const a = std.testing.allocator;

fn expectStyle(x: model.RunStyle, y: model.RunStyle) !void {
    try eqs(x.font.slice(), y.font.slice());
    try eq(x.size, y.size);
    try eq(x.bold, y.bold);
    try eq(x.italic, y.italic);
    try eq(x.underline, y.underline);
    try eq(x.strike, y.strike);
    try eq(x.color, y.color);
    try eq(x.spacing, y.spacing);
}

fn expectText(x: *const model.Text, y: *const model.Text) !void {
    try eqs(x.str(), y.str());
    try eq(x.runs.items.len, y.runs.items.len);
    for (x.runs.items, y.runs.items) |p, q| {
        try eq(p.start, q.start);
        try eq(p.len, q.len);
        try expectStyle(p.style, q.style);
    }
    try eq(x.links.items.len, y.links.items.len);
    for (x.links.items, y.links.items) |p, q| {
        try eq(p.start, q.start);
        try eq(p.len, q.len);
        try eqs(p.url.items, q.url.items);
    }
    try eq(x.@"align", y.@"align");
    try eq(x.anchor, y.anchor);
    try eq(x.line_height, y.line_height);
    try eq(x.list, y.list);
    try eq(x.auto_height, y.auto_height);
    try eq(x.auto_width, y.auto_width);
    try expectStyle(x.base, y.base);
}

fn expectElement(x: *const model.Element, y: *const model.Element) !void {
    try eq(x.id, y.id);
    try eq(x.kind(), y.kind());
    try eq(x.x, y.x);
    try eq(x.y, y.y);
    try eq(x.w, y.w);
    try eq(x.h, y.h);
    try eq(x.rot, y.rot);
    try eq(x.opacity, y.opacity);
    try eq(x.locked, y.locked);
    try eq(x.hidden, y.hidden);
    try eq(x.fill, y.fill);
    try eq(x.borders, y.borders);
    try eq(x.radii, y.radii);
    try eq(x.shadow, y.shadow);
    switch (x.body) {
        .text => |*t| try expectText(t, &y.body.text),
        .shape => |k| try eq(k, y.body.shape),
        .image => |im| {
            const o = y.body.image;
            try eqs(im.asset.slice(), o.asset.slice());
            try eq(im.natural_w, o.natural_w);
            try eq(im.natural_h, o.natural_h);
            try eq(im.fit, o.fit);
            try eq(im.focus_x, o.focus_x);
            try eq(im.focus_y, o.focus_y);
        },
        .svg => |*s| {
            try eqs(s.source.items, y.body.svg.source.items);
            try eq(s.color, y.body.svg.color);
        },
        .table => |*t| {
            const o = &y.body.table;
            try eq(t.rows, o.rows);
            try eq(t.cols, o.cols);
            try std.testing.expectEqualSlices(f32, t.col_w.items, o.col_w.items);
            try std.testing.expectEqualSlices(f32, t.row_h.items, o.row_h.items);
            try eq(t.grid, o.grid);
            try eq(t.cells.items.len, o.cells.items.len);
            for (t.cells.items, o.cells.items) |*p, *q| {
                try expectText(&p.text, &q.text);
                try eq(p.fill, q.fill);
                try eq(p.pad, q.pad);
                try eq(p.valign, q.valign);
                try eq(p.col_span, q.col_span);
                try eq(p.row_span, q.row_span);
                try eq(p.merged, q.merged);
            }
        },
    }
}

fn expectBackground(x: model.Background, y: model.Background) !void {
    try eq(std.meta.activeTag(x), std.meta.activeTag(y));
    switch (x) {
        .theme => {},
        .solid => |c| try eq(c, y.solid),
        .gradient => |g| try eq(g, y.gradient),
        .image => |n| try eqs(n.slice(), y.image.slice()),
    }
}

fn expectSlide(x: *const model.Slide, y: *const model.Slide) !void {
    try eqs(x.id.slice(), y.id.slice());
    try expectBackground(x.bg, y.bg);
    try eq(x.next_id, y.next_id);
    try eq(x.elements.items.len, y.elements.items.len);
    for (x.elements.items, y.elements.items) |*p, *q| try expectElement(p, q);
}

fn expectMeta(x: *const model.Deck, y: *const model.Deck) !void {
    try eqs(x.id.slice(), y.id.slice());
    try eqs(x.title.items, y.title.items);
    try eq(x.version, y.version);
    try eq(x.canvas_w, y.canvas_w);
    try eq(x.canvas_h, y.canvas_h);
    try eq(x.theme.bg, y.theme.bg);
    try eq(x.theme.ink, y.theme.ink);
    try eqs(x.theme.font.slice(), y.theme.font.slice());
    try eq(x.next_slide, y.next_slide);
    try eq(x.slides.items.len, y.slides.items.len);
    for (x.slides.items, y.slides.items) |*p, *q| try eqs(p.id.slice(), q.id.slice());
}

fn lastText(s: *model.Slide) *model.Text {
    return &s.elements.items[s.elements.items.len - 1].body.text;
}

fn styled(size: f32, bold: bool, color: u32) model.RunStyle {
    return .{ .font = model.FontName.of("Segoe UI"), .size = size, .bold = bold, .italic = !bold, .underline = bold, .strike = !bold, .color = color, .spacing = 0.35 };
}

fn buildSlide(bg: model.Background) !model.Slide {
    var s: model.Slide = .{ .id = model.SlideId.of("s9"), .bg = bg, .next_id = 12 };
    errdefer s.deinit(a);
    var grad: model.Gradient = .{ .kind = .radial, .angle = 33.25, .count = 3 };
    grad.stops[0] = .{ .pos = 0, .color = 0xFFFF0000 };
    grad.stops[1] = .{ .pos = 0.3333333, .color = 0x8000FF00 };
    grad.stops[2] = .{ .pos = 1, .color = 0x400000FF };
    try s.elements.append(a, .{
        .id = 1,
        .x = 0.1,
        .y = 1.0 / 3.0,
        .w = 123456.79,
        .h = 1e-7,
        .rot = 33.5,
        .opacity = 0.6,
        .locked = true,
        .hidden = true,
        .fill = .{ .gradient = grad },
        .borders = .{ .sides = .{
            .{ .width = 2, .color = 0xFF112233, .dash = .dash },
            .{ .width = 3.5, .color = 0x80445566, .dash = .dot },
            .{ .width = 0, .color = 0xFF000000, .dash = .solid },
            .{ .width = 1, .color = 0xFFABCDEF, .dash = .solid },
        } },
        .radii = .{ .tl = 1, .tr = 2.5, .br = 0, .bl = 8 },
        .shadow = .{ .x = 2, .y = -3, .blur = 7.5, .color = 0x66000000 },
        .body = .{ .shape = .octagon },
    });
    try s.elements.append(a, .{ .id = 2, .x = 50, .y = 60, .w = 400, .h = 90, .rot = -12, .opacity = 0.9, .locked = true, .fill = .{ .solid = 0xCC336699 }, .borders = model.Borders.all(.{ .width = 1.5, .color = 0xFF00FF00, .dash = .dot }), .radii = model.Radii.all(6), .shadow = .{ .x = 1, .y = 1, .blur = 2, .color = 0x33000000 }, .body = .{ .text = .{
        .@"align" = .justify,
        .anchor = .bottom,
        .line_height = 1.5,
        .list = .check,
        .auto_height = false,
        .auto_width = true,
        .base = styled(30, true, 0xFF123456),
    } } });
    const t = lastText(&s);
    try t.text.appendSlice(a, "Hola ñandú \"cita\" 🌍\n\tfin");
    try t.runs.append(a, .{ .start = 0, .len = 5, .style = styled(18, false, 0xFFAA0000) });
    try t.runs.append(a, .{ .start = 5, .len = 9, .style = styled(40, true, 0xFF00AA00) });
    var link: model.Link = .{ .start = 0, .len = 4 };
    try link.url.appendSlice(a, "https://ejemplo.com/a?b=1&c=\"2\"");
    t.links.append(a, link) catch |err| {
        link.url.deinit(a);
        return err;
    };
    try s.elements.append(a, .{ .id = 3, .x = 10, .y = 20, .w = 300, .h = 200, .body = .{ .image = .{
        .asset = model.AssetName.of("img-9f3a"),
        .natural_w = 1920,
        .natural_h = 1080,
        .fit = .contain,
        .focus_x = 0.25,
        .focus_y = 0.75,
    } } });
    try s.elements.append(a, .{ .id = 4, .x = 1, .y = 2, .w = 3, .h = 4, .body = .{ .svg = .{ .color = 0xFFFF00FF } } });
    try s.elements.items[3].body.svg.source.appendSlice(a, "<svg viewBox=\"0 0 1 1\">\n<path d=\"M0 0\\\" fill='x'/>\r\n\t🌍</svg>");
    try s.elements.append(a, .{ .id = 5, .x = 100, .y = 300, .w = 600, .h = 300, .body = .{ .table = .{ .rows = 3, .cols = 3, .grid = .{ .width = 2, .color = 0xFF778899, .dash = .dash } } } });
    const tb = &s.elements.items[4].body.table;
    for (0..3) |i| {
        try tb.col_w.append(a, 100 + @as(f32, @floatFromInt(i)) * 50.5);
        try tb.row_h.append(a, 40 + @as(f32, @floatFromInt(i)));
    }
    for (0..9) |i| {
        var cell: model.Cell = .{ .fill = if (i % 2 == 0) 0xFFEEEEEE else 0, .pad = 4 + @as(f32, @floatFromInt(i)) };
        errdefer cell.deinit(a);
        try cell.text.text.writer(a).print("celda {d} ñ", .{i});
        try cell.text.runs.append(a, .{ .start = 0, .len = 5, .style = styled(14, i % 2 == 0, 0xFF010203) });
        cell.valign = @enumFromInt(i % 3);
        if (i == 0) cell.col_span = 2;
        if (i == 1) cell.merged = true;
        if (i == 3) cell.row_span = 2;
        if (i == 6) cell.merged = true;
        try tb.cells.append(a, cell);
    }
    try s.elements.append(a, .{ .id = 6, .x = 5, .y = 5, .w = 50, .h = 20, .body = .{ .text = .{ .list = .number, .@"align" = .right } } });
    try lastText(&s).text.appendSlice(a, "Último");
    try s.elements.append(a, .{ .id = 11, .body = .{ .shape = .line } });
    return s;
}

const backgrounds = [_]model.Background{
    .theme,
    .{ .solid = 0xFF204060 },
    .{ .solid = 0x80204060 },
    .{ .gradient = model.Gradient.two(0xFF000000, 0xFFFFFFFF, 45) },
    .{ .image = model.AssetName.of("fondo-1") },
};

test "slide round trip keeps every field for every background" {
    for (backgrounds) |bg| {
        var s = try buildSlide(bg);
        defer s.deinit(a);
        var parts = try json.encodeSlide(a, &s);
        defer parts.deinit(a);
        var out: model.Slide = .{ .id = model.SlideId.of("s9") };
        defer out.deinit(a);
        try json.decodeSlide(a, parts.texts, parts.skeleton, &out);
        try expectSlide(&s, &out);
        var again = try json.encodeSlide(a, &out);
        defer again.deinit(a);
        try eqs(parts.texts, again.texts);
        try eqs(parts.skeleton, again.skeleton);
    }
}

test "text elements keep their z position through placeholders" {
    var s = try buildSlide(.theme);
    defer s.deinit(a);
    var parts = try json.encodeSlide(a, &s);
    defer parts.deinit(a);
    try std.testing.expect(std.mem.indexOf(u8, parts.skeleton, "{\"slot\":2}") != null);
    try std.testing.expect(std.mem.indexOf(u8, parts.skeleton, "{\"slot\":6}") != null);
    try std.testing.expect(std.mem.indexOf(u8, parts.skeleton, "Hola") == null);
    try std.testing.expect(std.mem.indexOf(u8, parts.texts, "\"kind\"") == null);
    try std.testing.expect(std.mem.indexOf(u8, parts.texts, "\"order\":1") != null);
    var out: model.Slide = .{};
    defer out.deinit(a);
    try json.decodeSlide(a, parts.texts, parts.skeleton, &out);
    const want = [_]u32{ 1, 2, 3, 4, 5, 6, 11 };
    for (want, out.elements.items) |id, e| try eq(id, e.id);
    try eq(model.Kind.text, out.elements.items[1].kind());
}

test "skeleton and texts of a slide without text are empty containers" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    var parts = try json.encodeSlide(a, &s);
    defer parts.deinit(a);
    try eqs("[]", parts.texts);
    var out = try buildSlide(.theme);
    defer out.deinit(a);
    try json.decodeSlide(a, parts.texts, parts.skeleton, &out);
    try eq(@as(usize, 0), out.elements.items.len);
    try eq(@as(u32, 1), out.next_id);
}

test "clipboard elements round trip and append" {
    var s = try buildSlide(.theme);
    defer s.deinit(a);
    const bytes = try json.encodeElements(a, s.elements.items);
    defer a.free(bytes);
    var out: std.ArrayListUnmanaged(model.Element) = .{};
    defer {
        for (out.items) |*e| e.deinit(a);
        out.deinit(a);
    }
    try out.append(a, .{ .id = 99 });
    try json.decodeElements(a, bytes, &out);
    try eq(s.elements.items.len + 1, out.items.len);
    try eq(@as(u32, 99), out.items[0].id);
    for (s.elements.items, out.items[1..]) |*p, *q| try expectElement(p, q);
    const failed = json.decodeElements(a, "[{\"kind\":\"shape\"},{\"kind\":\"nope\"}]", &out);
    try std.testing.expectError(error.BadJson, failed);
    try eq(s.elements.items.len + 1, out.items.len);
}

test "manifest round trip replaces slides" {
    var d = model.Deck.init(a);
    defer d.deinit();
    d.id = model.DeckId.of("informe-2026");
    try d.setTitle("Presentación \"ñ\" 🎉");
    d.version = 7;
    d.canvas_w = 1920;
    d.canvas_h = 1080.5;
    d.theme = .{ .bg = 0xFFFAFAFA, .ink = 0x80102030, .font = model.FontName.of("Calibri") };
    d.next_slide = 4;
    for ([_][]const u8{ "s1", "s2", "s3" }) |id| try d.slides.append(a, .{ .id = model.SlideId.of(id) });
    const bytes = try json.encodeManifest(a, &d);
    defer a.free(bytes);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"schema\":1") != null);
    var out = model.Deck.init(a);
    defer out.deinit();
    var old = try buildSlide(.theme);
    try out.slides.append(a, old);
    old = .{};
    try out.setTitle("viejo");
    try json.decodeManifest(a, bytes, &out);
    try expectMeta(&d, &out);
    for (out.slides.items) |s| {
        try eq(@as(usize, 0), s.elements.items.len);
        try eq(@as(u32, 1), s.next_id);
        try expectBackground(.theme, s.bg);
    }
}

test "manifest keeps the presentation's recent colors" {
    var d = model.Deck.init(a);
    defer d.deinit();
    _ = d.recent_colors.remember(0xFF112233);
    _ = d.recent_colors.remember(0x80445566);
    const bytes = try json.encodeManifest(a, &d);
    defer a.free(bytes);
    var out = model.Deck.init(a);
    defer out.deinit();
    try json.decodeManifest(a, bytes, &out);
    try eq(@as(usize, 2), out.recent_colors.slice().len);
    try eq(@as(u32, 0xFF445566), out.recent_colors.slice()[0]);
    try eq(@as(u32, 0xFF112233), out.recent_colors.slice()[1]);
    var old = model.Deck.init(a);
    defer old.deinit();
    try json.decodeManifest(a, "{\"recent_colors\":[\"#ABCDEF\",5,\"nope\"]}", &old);
    try eq(@as(usize, 1), old.recent_colors.slice().len);
    try eq(@as(u32, 0xFFABCDEF), old.recent_colors.slice()[0]);
    var none = model.Deck.init(a);
    defer none.deinit();
    try json.decodeManifest(a, "{}", &none);
    try eq(@as(usize, 0), none.recent_colors.slice().len);
}

test "decode is tolerant with minimal hand written json" {
    const texts = "[{\"id\":3,\"text\":\"Hi\",\"geo\":{\"left\":10,\"top\":20.5,\"width\":100,\"height\":30},\"unknown\":[1,{\"x\":null}]}," ++
        "{\"id\":8,\"text\":\"huérfano\"}]";
    const skeleton = "{\"elements\":[{\"id\":1,\"kind\":\"shape\",\"shape\":\"star\",\"extra\":true},{\"slot\":3},{\"slot\":77}," ++
        "{\"id\":2,\"kind\":\"shape\",\"fill\":{\"gradient\":{\"stops\":[{\"pos\":0},{},{},{},{},{},{},{}]}},\"borders\":{\"w\":2}}]," ++
        "\"bg\":\"#fff\"}";
    var s: model.Slide = .{};
    defer s.deinit(a);
    try json.decodeSlide(a, texts, skeleton, &s);
    try eq(@as(usize, 4), s.elements.items.len);
    try eq(model.ShapeKind.star, s.elements.items[0].body.shape);
    const t = &s.elements.items[1];
    try eqs("Hi", t.body.text.str());
    try eq(@as(f32, 20.5), t.y);
    try eq(@as(f32, 1), t.opacity);
    try eq(model.ListKind.none, t.body.text.list);
    try eq(@as(usize, 0), t.body.text.runs.items.len);
    try eq(@as(u8, model.max_stops), s.elements.items[2].fill.gradient.count);
    try eq(@as(f32, 2), s.elements.items[2].borders.sides[3].width);
    try eqs("huérfano", s.elements.items[3].body.text.str());
    try eq(@as(u32, 9), s.next_id);
    try expectBackground(.{ .solid = 0xFFFFFFFF }, s.bg);
}

test "table counts are clamped and cells padded" {
    const bytes = "[{\"kind\":\"table\",\"table\":{\"rows\":500,\"cols\":2,\"cells\":[{\"text\":\"a\",\"colSpan\":0}]}}]";
    var out: std.ArrayListUnmanaged(model.Element) = .{};
    defer {
        for (out.items) |*e| e.deinit(a);
        out.deinit(a);
    }
    try json.decodeElements(a, bytes, &out);
    const t = &out.items[0].body.table;
    try eq(@as(u16, 64), t.rows);
    try eq(@as(usize, 128), t.cells.items.len);
    try eq(@as(usize, 64), t.row_h.items.len);
    try eq(@as(u8, 1), t.cells.items[0].col_span);
}

test "non finite numbers are written as zero" {
    var s: model.Slide = .{};
    defer s.deinit(a);
    try s.elements.append(a, .{ .id = 1, .x = std.math.nan(f32), .y = std.math.inf(f32), .w = -0.0, .h = 5 });
    var parts = try json.encodeSlide(a, &s);
    defer parts.deinit(a);
    var out: model.Slide = .{};
    defer out.deinit(a);
    try json.decodeSlide(a, parts.texts, parts.skeleton, &out);
    const e = out.elements.items[0];
    try eq(@as(f32, 0), e.x);
    try eq(@as(f32, 0), e.y);
    try eq(@as(f32, 0), e.w);
    try eq(@as(f32, 5), e.h);
    try std.testing.expect(std.mem.indexOf(u8, parts.skeleton, "nan") == null);
    try std.testing.expect(std.mem.indexOf(u8, parts.skeleton, "inf") == null);
    try std.testing.expect(std.mem.indexOf(u8, parts.skeleton, "-0") == null);
}

test "garbage is BadJson and leaves the target untouched" {
    var s = try buildSlide(.theme);
    defer s.deinit(a);
    const n = s.elements.items.len;
    const E = error.BadJson;
    try std.testing.expectError(E, json.decodeSlide(a, "[]", "not json", &s));
    try std.testing.expectError(E, json.decodeSlide(a, "{}", "{}", &s));
    try std.testing.expectError(E, json.decodeSlide(a, "[1]", "{}", &s));
    try std.testing.expectError(E, json.decodeSlide(a, "[]", "{\"elements\":[{\"kind\":\"shape\",\"fill\":5}]}", &s));
    try std.testing.expectError(E, json.decodeSlide(a, "[]", "{\"elements\":[{\"kind\":\"text\",\"text\":5}]}", &s));
    try std.testing.expectError(E, json.decodeSlide(a, "[]", "{\"elements\":[{\"kind\":\"image\"}]}", &s));
    try std.testing.expectError(E, json.decodeSlide(a, "[]", "{\"elements\":[{\"kind\":\"shape\",\"geo\":{\"left\":\"x\"}}]}", &s));
    try std.testing.expectError(E, json.decodeSlide(a, "[]", "{\"bg\":\"#12\"}", &s));
    try eq(n, s.elements.items.len);
    var d = model.Deck.init(a);
    defer d.deinit();
    try std.testing.expectError(E, json.decodeManifest(a, "[]", &d));
    try std.testing.expectError(E, json.decodeManifest(a, "{\"schema\":2}", &d));
    try std.testing.expectError(E, json.decodeManifest(a, "{\"slides\":[5]}", &d));
    try std.testing.expectError(E, json.decodeManifest(a, "\x00\xff{", &d));
    var out: std.ArrayListUnmanaged(model.Element) = .{};
    defer out.deinit(a);
    try std.testing.expectError(E, json.decodeElements(a, "{}", &out));
    try std.testing.expectError(E, json.decodeElements(a, "[{}]", &out));
}

test "mutated documents never crash or leak" {
    var s = try buildSlide(.{ .gradient = model.Gradient.two(1, 2, 3) });
    defer s.deinit(a);
    var parts = try json.encodeSlide(a, &s);
    defer parts.deinit(a);
    const sk = try a.dupe(u8, parts.skeleton);
    defer a.free(sk);
    const tx = try a.dupe(u8, parts.texts);
    defer a.free(tx);
    var prng = std.Random.DefaultPrng.init(0xC0DEC);
    const rnd = prng.random();
    for (0..400) |_| {
        const target = if (rnd.boolean()) sk else tx;
        const keep = a.dupe(u8, target) catch unreachable;
        defer {
            @memcpy(target, keep);
            a.free(keep);
        }
        for (0..1 + rnd.uintLessThan(usize, 4)) |_| target[rnd.uintLessThan(usize, target.len)] = rnd.int(u8);
        var out: model.Slide = .{};
        defer out.deinit(a);
        json.decodeSlide(a, tx, sk, &out) catch |err| switch (err) {
            error.BadJson => {},
            error.OutOfMemory => return err,
        };
    }
}

fn decodeSlideOnce(al: std.mem.Allocator, texts: []const u8, skeleton: []const u8) !void {
    var s: model.Slide = .{};
    try s.elements.append(al, .{ .id = 77 });
    defer s.deinit(al);
    try json.decodeSlide(al, texts, skeleton, &s);
}

fn decodeManifestOnce(al: std.mem.Allocator, bytes: []const u8) !void {
    var d = model.Deck.init(al);
    defer d.deinit();
    try d.setTitle("x");
    try d.slides.append(al, .{ .id = model.SlideId.of("old") });
    try json.decodeManifest(al, bytes, &d);
}

fn decodeElementsOnce(al: std.mem.Allocator, bytes: []const u8) !void {
    var out: std.ArrayListUnmanaged(model.Element) = .{};
    defer {
        for (out.items) |*e| e.deinit(al);
        out.deinit(al);
    }
    try json.decodeElements(al, bytes, &out);
}

fn encodeSlideOnce(al: std.mem.Allocator, s: *const model.Slide) !void {
    var parts = try json.encodeSlide(al, s);
    parts.deinit(al);
    const bytes = try json.encodeElements(al, s.elements.items);
    al.free(bytes);
}

test "allocation failures free everything" {
    var s = try buildSlide(.{ .image = model.AssetName.of("bg") });
    defer s.deinit(a);
    var parts = try json.encodeSlide(a, &s);
    defer parts.deinit(a);
    try std.testing.checkAllAllocationFailures(a, decodeSlideOnce, .{ parts.texts, parts.skeleton });
    try std.testing.checkAllAllocationFailures(a, encodeSlideOnce, .{&s});
    const elems = try json.encodeElements(a, s.elements.items);
    defer a.free(elems);
    try std.testing.checkAllAllocationFailures(a, decodeElementsOnce, .{elems});
    var d = model.Deck.init(a);
    defer d.deinit();
    try d.setTitle("Título");
    try d.slides.append(a, .{ .id = model.SlideId.of("s1") });
    try d.slides.append(a, .{ .id = model.SlideId.of("s2") });
    const mf = try json.encodeManifest(a, &d);
    defer a.free(mf);
    try std.testing.checkAllAllocationFailures(a, decodeManifestOnce, .{mf});
}
