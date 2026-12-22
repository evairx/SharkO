const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const ops = motor.deck.ops;
const exec = @import("codex_deck_exec.zig");
const read = @import("codex_deck_read.zig");
const args_mod = @import("codex_deck_args.zig");

const Exec = exec.Exec;
const Args = exec.Args;
const Fail = exec.Fail;
const Color = args_mod.Color;

const default_fill: u32 = 0xFF1E88C8;
/// How wide a new text box may grow by itself (as the slide editor's own).
const auto_max_w: f32 = model.canvas_w - 160;
const max_svg_bytes = 100_000;
const max_image_bytes = 8 * 1024 * 1024;

fn solid(c: ?Color) ?u32 {
    const v = c orelse return null;
    return switch (v) {
        .argb => |argb| argb,
        .none => null,
    };
}

fn fillOf(c: Color) model.Fill {
    return switch (c) {
        .argb => |v| .{ .solid = v },
        .none => .none,
    };
}

fn report(ex: *Exec, e: *const model.Element) Fail!void {
    try ex.out.writer(ex.a).print(",\"slide\":{d},\"id\":{d},\"x\":{d},\"y\":{d},\"w\":{d},\"h\":{d}", .{
        ex.current.* + 1,
        e.id,
        read.rounded(e.x),
        read.rounded(e.y),
        read.rounded(e.w),
        read.rounded(e.h),
    });
}

/// The opacity and lock a new element is created with.
fn settle(e: *model.Element, opacity: ?f32, locked: bool) void {
    if (opacity) |v| e.opacity = std.math.clamp(v, 0, 1);
    e.locked = locked;
}

fn applyStroke(e: *model.Element, color: ?Color, width: ?f32) void {
    if (color == null and width == null) return;
    var line = e.borders.uniform() orelse model.Line{};
    if (color) |c| switch (c) {
        .argb => |v| line.color = v,
        .none => line.width = 0,
    };
    if (width) |wd| {
        line.width = @max(wd, 0);
    } else if (solid(color) != null and line.width == 0) line.width = 2;
    e.borders = model.Borders.all(line);
}

fn checkSvg(ex: *Exec, source: []const u8) Fail!void {
    if (source.len == 0 or source.len > max_svg_bytes) return ex.fail("svg must be between 1 and {d} bytes", .{max_svg_bytes});
    var doc = motor.svg.parse(ex.a, source) catch return ex.fail("the SVG markup could not be parsed; send a complete <svg> with a viewBox", .{});
    doc.deinit();
}

pub fn addText(ex: *Exec, args: *Args) Fail!void {
    const text = (try args.str("text")) orelse return ex.fail("text is required", .{});
    var style = model.RunStyle{ .color = ex.deck.theme.ink };
    style.size = std.math.clamp((try args.num("size")) orelse 32, 1, 500);
    if (try args.flag("bold")) |v| style.bold = v;
    if (try args.flag("italic")) |v| style.italic = v;
    if (try args.flag("underline")) |v| style.underline = v;
    if (try args.str("font")) |v| style.font = model.FontName.of(v);
    if (solid(try args.color("color"))) |v| style.color = v;
    const alignment = try args.choice(model.Align, "align");
    const anchor = try args.choice(model.Anchor, "anchor");
    const fill = try args.color("fill");
    const line_height = try args.num("line_height");
    const locked = (try args.flag("locked")) orelse false;
    // The box hugs its text (auto width, as in Canva): `w` is only how wide
    // it may grow before it wraps.
    const w = @max((try args.num("w")) orelse auto_max_w, 20);
    const x = (try args.num("x")) orelse (ex.deck.canvas_w - w) / 2;
    const y = (try args.num("y")) orelse 80;
    const sl = try ex.slideAt(args);
    ex.touch();
    const id = ops.addText(ex.a, sl, x, y, w, text, style) catch return error.OutOfMemory;
    const e = sl.find(id).?;
    const t = &e.body.text;
    if (alignment) |v| t.@"align" = v;
    if (anchor) |v| t.anchor = v;
    if (line_height) |v| t.line_height = std.math.clamp(v, 0.5, 4);
    t.auto_width = true;
    if (fill) |f| e.fill = fillOf(f);
    // A text longer than `w` keeps that width and wraps in it (a fixed box);
    // a shorter one stays auto width, so editing it later hugs it again.
    if (ex.hooks.fit_within(ex.hooks.ctx, e, w)) t.auto_width = false;
    e.locked = locked;
    ex.hooks.select(ex.hooks.ctx, id);
    ex.hooks.appeared(ex.hooks.ctx, id);
    try report(ex, e);
}

pub fn addShape(ex: *Exec, args: *Args) Fail!void {
    const kind = (try args.choice(model.ShapeKind, "kind")) orelse return ex.fail("kind is required", .{});
    const w = @max((try args.num("w")) orelse 240, 1);
    const h = @max((try args.num("h")) orelse (if (kind == .line) @as(f32, 120) else 240), 1);
    const x = (try args.num("x")) orelse (ex.deck.canvas_w - w) / 2;
    const y = (try args.num("y")) orelse (ex.deck.canvas_h - h) / 2;
    const fill: model.Fill = if (try args.color("fill")) |c| fillOf(c) else .{ .solid = default_fill };
    const stroke_color = try args.color("stroke_color");
    const stroke_width = try args.num("stroke_width");
    const radius = try args.num("radius");
    const locked = (try args.flag("locked")) orelse false;
    const opacity = try args.num("opacity");
    const sl = try ex.slideAt(args);
    ex.touch();
    const id = ops.addShape(ex.a, sl, kind, x, y, w, h, fill) catch return error.OutOfMemory;
    const e = sl.find(id).?;
    applyStroke(e, stroke_color, stroke_width);
    if (radius) |r| e.radii = model.Radii.all(@max(r, 0));
    settle(e, opacity, locked);
    ex.hooks.select(ex.hooks.ctx, id);
    ex.hooks.appeared(ex.hooks.ctx, id);
    try report(ex, e);
}

pub fn addSvg(ex: *Exec, args: *Args) Fail!void {
    const source = (try args.str("svg")) orelse return ex.fail("svg is required", .{});
    try checkSvg(ex, source);
    const w = @max((try args.num("w")) orelse 240, 1);
    const h = @max((try args.num("h")) orelse 240, 1);
    const x = (try args.num("x")) orelse (ex.deck.canvas_w - w) / 2;
    const y = (try args.num("y")) orelse (ex.deck.canvas_h - h) / 2;
    const color = solid(try args.color("color")) orelse ex.deck.theme.ink;
    const svg_stroke = try args.num("svg_stroke_width");
    const locked = (try args.flag("locked")) orelse false;
    const opacity = try args.num("opacity");
    const sl = try ex.slideAt(args);
    ex.touch();
    const id = ops.addSvg(ex.a, sl, source, color, x, y, w, h) catch return error.OutOfMemory;
    settle(sl.find(id).?, opacity, locked);
    if (svg_stroke) |v| ops.setSvgStrokeWidth(sl, &[_]u32{id}, v);
    ex.hooks.select(ex.hooks.ctx, id);
    ex.hooks.appeared(ex.hooks.ctx, id);
    try report(ex, sl.find(id).?);
}

pub fn decodeDataUrl(a: std.mem.Allocator, text: []const u8) ?[]u8 {
    const marker = "base64,";
    const at = std.mem.indexOf(u8, text, marker) orelse return null;
    const payload = std.mem.trim(u8, text[at + marker.len ..], " \t\r\n");
    const decoder = std.base64.standard.Decoder;
    const size = decoder.calcSizeForSlice(payload) catch return null;
    if (size == 0 or size > max_image_bytes) return null;
    const buf = a.alloc(u8, size) catch return null;
    decoder.decode(buf, payload) catch {
        a.free(buf);
        return null;
    };
    return buf;
}

pub fn addImage(ex: *Exec, args: *Args) Fail!void {
    const path = try args.str("path");
    const data_url = try args.str("data_url");
    const want_w = try args.num("w");
    const want_h = try args.num("h");
    const want_x = try args.num("x");
    const want_y = try args.num("y");
    const layer = try layerOf(ex, try args.str("layer"));
    const locked = (try args.flag("locked")) orelse (layer == .effect);
    const opacity = try args.num("opacity");
    const bytes = blk: {
        if (path) |p| {
            if (!ex.isAttached(p)) return ex.fail("only pictures the user attached or your image tool made in this chat can be used, not {s}", .{p});
            break :blk ex.hooks.read_file(ex.hooks.ctx, ex.a, p) orelse return ex.fail("the file could not be read: {s}", .{p});
        }
        if (data_url) |d| break :blk decodeDataUrl(ex.a, d) orelse return ex.fail("data_url must look like data:image/png;base64,...", .{});
        return ex.fail("path or data_url is required", .{});
    };
    defer ex.a.free(bytes);
    const generated = if (path) |p| ex.isGenerated(p) and !ex.isUserAttached(p) else false;
    const cut = if (!generated) null else switch (layer) {
        .subject => ex.hooks.cut_out(ex.hooks.ctx, ex.a, bytes, .subject),
        .effect => ex.hooks.cut_out(ex.hooks.ctx, ex.a, bytes, .effect),
        .whole => null,
    };
    defer if (cut) |c| ex.a.free(c);
    const asset = ex.hooks.put_image(ex.hooks.ctx, cut orelse bytes) orelse return ex.fail("the image was not added: use a PNG, JPEG, GIF or BMP file", .{});
    const sl = try ex.slideAt(args);
    ex.touch();
    const id = ops.addImage(ex.a, sl, asset.name.slice(), asset.w, asset.h, ex.deck.canvas_w, ex.deck.canvas_h) catch return error.OutOfMemory;
    const e = sl.find(id).?;
    const ratio = if (e.w > 0) e.h / e.w else 1;
    if (want_w) |v| {
        e.w = @max(v, 1);
        e.h = if (want_h) |hv| @max(hv, 1) else e.w * ratio;
    } else if (want_h) |hv| {
        e.h = @max(hv, 1);
        e.w = if (ratio > 0) e.h / ratio else e.h;
    }
    if (layer == .effect and want_w == null and want_h == null) {
        e.w = ex.deck.canvas_w;
        e.h = ex.deck.canvas_h;
    }
    e.x = want_x orelse (ex.deck.canvas_w - e.w) / 2;
    e.y = want_y orelse (ex.deck.canvas_h - e.h) / 2;
    settle(e, opacity, locked);
    ex.hooks.select(ex.hooks.ctx, id);
    ex.hooks.appeared(ex.hooks.ctx, id);
    try report(ex, e);
    if (e.locked) try ex.out.appendSlice(ex.a, ",\"locked\":true");
    if (generated) try ex.out.writer(ex.a).print(",\"layer\":\"{s}\",\"background_removed\":{}", .{ @tagName(layer), cut != null });
}

const Layer = enum { subject, effect, whole };

fn layerOf(ex: *Exec, text: ?[]const u8) Fail!Layer {
    const t = text orelse return .subject;
    inline for (@typeInfo(Layer).@"enum".fields) |f| {
        if (std.ascii.eqlIgnoreCase(t, f.name)) return @enumFromInt(f.value);
    }
    return ex.fail("layer must be \"subject\", \"effect\" or \"whole\", not {s}", .{t});
}

pub fn updateElement(ex: *Exec, args: *Args) Fail!void {
    const new_text = try args.str("text");
    const x = try args.num("x");
    const y = try args.num("y");
    const w = try args.num("w");
    const h = try args.num("h");
    const rot = try args.num("rot");
    const opacity = try args.num("opacity");
    const fill = try args.color("fill");
    const color = try args.color("color");
    const stroke_color = try args.color("stroke_color");
    const stroke_width = try args.num("stroke_width");
    const radius = try args.num("radius");
    const size = try args.num("size");
    const bold = try args.flag("bold");
    const italic = try args.flag("italic");
    const underline = try args.flag("underline");
    const font = try args.str("font");
    const alignment = try args.choice(model.Align, "align");
    const anchor = try args.choice(model.Anchor, "anchor");
    const line_height = try args.num("line_height");
    const new_svg = try args.str("svg");
    const svg_stroke = try args.num("svg_stroke_width");
    const fit = try args.choice(model.Fit, "fit");
    const locked = try args.flag("locked");
    const hidden = try args.flag("hidden");
    const sl = try ex.slideAt(args);
    const e = try ex.element(sl, args);
    // locked:false unlocks first, so the same call can then change it.
    if (!(locked != null and !locked.?)) try ex.editable(e);
    const kind = e.kind();
    const is_text = kind == .text or kind == .table;
    const styles_text = size != null or bold != null or italic != null or underline != null or font != null or
        alignment != null or anchor != null or line_height != null;
    if (new_text != null and kind != .text) return ex.fail("only text boxes have text; element {d} is {s}", .{ e.id, @tagName(kind) });
    if (styles_text and !is_text) return ex.fail("text styling does not apply to {s} elements", .{@tagName(kind)});
    if (new_svg != null and kind != .svg) return ex.fail("svg markup only applies to svg elements", .{});
    if (svg_stroke != null and kind != .svg) return ex.fail("svg_stroke_width only applies to svg elements; use stroke_width for the outline of a {s}", .{@tagName(kind)});
    if (fit != null and kind != .image) return ex.fail("fit only applies to images", .{});
    if (color != null and kind == .image) return ex.fail("color does not apply to images", .{});
    if (new_svg) |source| try checkSvg(ex, source);
    ex.touch();
    const ids = [_]u32{e.id};
    if (new_text) |t| {
        const tx = &e.body.text;
        const st = ops.styleAt(tx, 0);
        ops.setPlain(ex.a, tx, t, st) catch return error.OutOfMemory;
    }
    if (x) |v| e.x = v;
    if (y) |v| e.y = v;
    if (w) |v| e.w = @max(v, 1);
    if (h) |v| e.h = @max(v, 1);
    if (rot) |v| ops.setRotation(sl, &ids, v);
    if (opacity) |v| ops.setOpacity(sl, &ids, v);
    if (fill) |c| e.fill = fillOf(c);
    if (solid(color)) |v| switch (kind) {
        .text, .table => ops.applyTextStyle(ex.a, sl, &ids, .{ .color = v }) catch return error.OutOfMemory,
        .svg => ops.setSvgColor(sl, &ids, v),
        .shape => e.fill = .{ .solid = v },
        .image => {},
    };
    applyStroke(e, stroke_color, stroke_width);
    if (radius) |r| e.radii = model.Radii.all(@max(r, 0));
    if (size) |v| ops.applyTextStyle(ex.a, sl, &ids, .{ .size = std.math.clamp(v, 1, 500) }) catch return error.OutOfMemory;
    if (bold) |v| ops.applyTextStyle(ex.a, sl, &ids, .{ .bold = v }) catch return error.OutOfMemory;
    if (italic) |v| ops.applyTextStyle(ex.a, sl, &ids, .{ .italic = v }) catch return error.OutOfMemory;
    if (underline) |v| ops.applyTextStyle(ex.a, sl, &ids, .{ .underline = v }) catch return error.OutOfMemory;
    if (font) |v| ops.applyTextStyle(ex.a, sl, &ids, .{ .font = model.FontName.of(v) }) catch return error.OutOfMemory;
    if (alignment) |v| ops.setAlign(sl, &ids, v);
    if (anchor) |v| ops.setAnchor(sl, &ids, v);
    if (line_height) |v| ops.setLineHeight(sl, &ids, std.math.clamp(v, 0.5, 4));
    if (new_svg) |source| {
        const sv = &e.body.svg;
        sv.source.clearRetainingCapacity();
        sv.source.appendSlice(ex.a, source) catch return error.OutOfMemory;
    }
    if (svg_stroke) |v| ops.setSvgStrokeWidth(sl, &ids, v);
    if (fit) |v| ops.setImageFit(sl, &ids, v);
    if (locked) |v| e.locked = v;
    if (hidden) |v| e.hidden = v;
    switch (e.body) {
        .text => |*t| {
            if (h != null) t.auto_height = false;
            if (w != null) t.auto_width = false;
            if (t.auto_height or t.auto_width) ex.hooks.fit(ex.hooks.ctx, e);
        },
        .table => ex.hooks.fit(ex.hooks.ctx, e),
        else => {},
    }
    ex.hooks.select(ex.hooks.ctx, e.id);
    try report(ex, e);
}

/// copy_element: a piece already in the deck used again, on its slide or on
/// another one. The original is only read, so any element can be copied, a
/// locked one or one outside the user's selection too.
pub fn copyElement(ex: *Exec, args: *Args) Fail!void {
    const id = (try args.int("id")) orelse return ex.fail("id is required", .{});
    const target = try ex.slideIndex(try args.int("slide"));
    const from = if (try args.int("from_slide")) |n| try ex.slideIndex(n) else target;
    const x = try args.num("x");
    const y = try args.num("y");
    const w = try args.num("w");
    const h = try args.num("h");
    const rot = try args.num("rot");
    const opacity = try args.num("opacity");
    const locked = try args.flag("locked");
    const source = if (id < 0 or id > std.math.maxInt(u32)) null else ex.deck.slides.items[from].find(@intCast(id));
    const original = source orelse return ex.fail("element {d} does not exist on slide {d}; give from_slide, or call get_deck for the ids", .{ id, from + 1 });
    const sl = try ex.slideAt(args);
    // Cloned before the list grows: growing it can move the original.
    var copy = original.clone(ex.a) catch return error.OutOfMemory;
    sl.elements.ensureUnusedCapacity(ex.a, 1) catch {
        copy.deinit(ex.a);
        return error.OutOfMemory;
    };
    ex.touch();
    copy.id = sl.newId();
    const flows = copy.kind() == .text or copy.kind() == .table;
    const ratio = if (copy.w > 0) copy.h / copy.w else 1;
    if (w) |v| {
        copy.w = @max(v, 1);
        if (h == null and !flows) copy.h = @max(copy.w * ratio, 1);
    }
    if (h) |v| {
        copy.h = @max(v, 1);
        if (w == null and !flows and ratio > 0) copy.w = @max(copy.h / ratio, 1);
    }
    if (x) |v| copy.x = v;
    if (y) |v| copy.y = v;
    if (copy.body == .text) {
        if (w != null) copy.body.text.auto_width = false;
        if (h != null) copy.body.text.auto_height = false;
    }
    settle(&copy, opacity, locked orelse copy.locked);
    const ids = [_]u32{copy.id};
    if (from == target) {
        const at = for (sl.elements.items, 0..) |*e, i| {
            if (e.id == @as(u32, @intCast(id))) break i + 1;
        } else sl.elements.items.len;
        sl.elements.insertAssumeCapacity(at, copy);
    } else sl.elements.appendAssumeCapacity(copy);
    if (rot) |v| ops.setRotation(sl, &ids, v);
    const e = sl.find(ids[0]).?;
    if (flows) ex.hooks.fit(ex.hooks.ctx, e);
    ex.hooks.select(ex.hooks.ctx, e.id);
    ex.hooks.appeared(ex.hooks.ctx, e.id);
    try report(ex, e);
    if (e.locked) try ex.out.appendSlice(ex.a, ",\"locked\":true");
}

pub fn deleteElement(ex: *Exec, args: *Args) Fail!void {
    const sl = try ex.slideAt(args);
    const e = try ex.element(sl, args);
    try ex.editable(e);
    const ids = [_]u32{e.id};
    ex.touch();
    ops.removeIds(ex.a, sl, &ids);
    try ex.out.writer(ex.a).print(",\"slide\":{d},\"deleted\":{d}", .{ ex.current.* + 1, ids[0] });
}

pub fn reorderElement(ex: *Exec, args: *Args) Fail!void {
    const order = (try args.choice(ops.Order, "order")) orelse return ex.fail("order is required", .{});
    const sl = try ex.slideAt(args);
    const e = try ex.element(sl, args);
    try ex.editable(e);
    const ids = [_]u32{e.id};
    ex.touch();
    ops.reorder(sl, &ids, order);
    try report(ex, e);
}

const Picture = struct {
    cuts: usize = 0,
    last: exec.Cut = .subject,
    placed: usize = 0,
    current: usize = 0,

    fn of(ctx: ?*anyopaque) *Picture {
        return @ptrCast(@alignCast(ctx.?));
    }

    fn none(_: ?*anyopaque) void {}

    fn noFit(_: ?*anyopaque, _: *model.Element) void {}

    fn noFitWithin(_: ?*anyopaque, _: *model.Element, _: f32) bool {
        return false;
    }

    fn noGo(_: ?*anyopaque, _: usize) void {}

    fn noSelect(_: ?*anyopaque, _: u32) void {}

    fn readFile(_: ?*anyopaque, a: std.mem.Allocator, _: []const u8) ?[]u8 {
        return a.dupe(u8, "jpeg bytes of a generated picture") catch null;
    }

    fn putImage(ctx: ?*anyopaque, bytes: []const u8) ?exec.ImageAsset {
        const p = of(ctx);
        p.placed = bytes.len;
        return .{ .name = model.AssetName.of("img-test.png"), .w = 300, .h = 150 };
    }

    fn cutOut(ctx: ?*anyopaque, a: std.mem.Allocator, _: []const u8, how: exec.Cut) ?[]u8 {
        const p = of(ctx);
        p.cuts += 1;
        p.last = how;
        return a.dupe(u8, "cut png") catch null;
    }

    fn hooks(self: *Picture) exec.Hooks {
        return .{
            .ctx = self,
            .record = none,
            .changed = none,
            .fit = noFit,
            .fit_within = noFitWithin,
            .go_to = noGo,
            .deselect = none,
            .select = noSelect,
            .read_file = readFile,
            .put_image = putImage,
            .cut_out = cutOut,
        };
    }
};

test "a generated picture becomes a cut-out subject or a full-slide effect layer, an attached one stays whole" {
    const tools = @import("codex_deck_tools.zig");
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    _ = try ops.addSlide(a, &deck, null);
    var pic = Picture{};
    const attached = [_][]const u8{"C:\\fotos\\logo.png"};
    const folders = [_][]const u8{"C:\\brain\\abc"};
    var ex = Exec{ .a = a, .deck = &deck, .current = &pic.current, .hooks = pic.hooks(), .attached = &attached, .generated = &folders };
    defer ex.deinit();

    const generated = try tools.run(&ex, "add_image", "{\"path\":\"C:\\\\brain\\\\abc\\\\shark.jpg\"}");
    defer a.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "\"background_removed\":true") != null);
    try std.testing.expectEqual(@as(usize, 1), pic.cuts);
    try std.testing.expectEqual("cut png".len, pic.placed);

    const whole = try tools.run(&ex, "add_image", "{\"path\":\"C:\\\\brain\\\\abc\\\\scene.png\",\"layer\":\"whole\"}");
    defer a.free(whole);
    try std.testing.expect(std.mem.indexOf(u8, whole, "\"background_removed\":false") != null);
    try std.testing.expectEqual(@as(usize, 1), pic.cuts);

    const own = try tools.run(&ex, "add_image", "{\"path\":\"C:\\\\fotos\\\\logo.png\"}");
    defer a.free(own);
    try std.testing.expect(std.mem.indexOf(u8, own, "background_removed") == null);
    try std.testing.expectEqual(@as(usize, 1), pic.cuts);

    const glow = try tools.run(&ex, "add_image", "{\"path\":\"C:\\\\brain\\\\abc\\\\particles.jpg\",\"layer\":\"effect\"}");
    defer a.free(glow);
    try std.testing.expect(std.mem.indexOf(u8, glow, "\"layer\":\"effect\",\"background_removed\":true") != null);
    try std.testing.expectEqual(@as(usize, 2), pic.cuts);
    try std.testing.expectEqual(exec.Cut.effect, pic.last);
    const full = deck.slides.items[0].elements.items[3];
    try std.testing.expectEqual(@as(f32, 0), full.x);
    try std.testing.expectEqual(@as(f32, 0), full.y);
    try std.testing.expectEqual(deck.canvas_w, full.w);
    try std.testing.expectEqual(deck.canvas_h, full.h);
    try std.testing.expect(full.locked);
    try std.testing.expect(!deck.slides.items[0].elements.items[0].locked);

    const wrong = try tools.run(&ex, "add_image", "{\"path\":\"C:\\\\brain\\\\abc\\\\x.jpg\",\"layer\":\"fondo\"}");
    defer a.free(wrong);
    try std.testing.expect(std.mem.indexOf(u8, wrong, "\"ok\":false") != null);
    try std.testing.expectEqual(@as(usize, 4), deck.slides.items[0].elements.items.len);
}

test "copy_element uses a piece again on its slide and on another one" {
    const tools = @import("codex_deck_tools.zig");
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    _ = try ops.addSlide(a, &deck, null);
    _ = try ops.addSlide(a, &deck, null);
    const first = &deck.slides.items[0];
    const id = try ops.addImage(a, first, "img-bubble.png", 200, 100, deck.canvas_w, deck.canvas_h);
    first.find(id).?.locked = true;
    _ = try ops.addShape(a, first, .rect, 0, 0, 10, 10, .none);
    var pic = Picture{};
    const scope = [_]exec.Scoped{.{ .slide = 1, .id = 99 }};
    var ex = Exec{ .a = a, .deck = &deck, .current = &pic.current, .hooks = pic.hooks(), .scope = &scope };
    defer ex.deinit();
    var buf: [160]u8 = undefined;

    const near = try tools.run(&ex, "copy_element", try std.fmt.bufPrint(&buf, "{{\"slide\":1,\"id\":{d},\"x\":30,\"y\":40,\"w\":50,\"opacity\":0.5,\"rot\":90}}", .{id}));
    defer a.free(near);
    try std.testing.expect(std.mem.indexOf(u8, near, "\"ok\":true") != null);
    const items = deck.slides.items[0].elements.items;
    try std.testing.expectEqual(@as(usize, 3), items.len);
    const copy = items[1];
    try std.testing.expect(copy.id != id);
    try std.testing.expectEqual([4]f32{ 30, 40, 50, 25 }, [4]f32{ copy.x, copy.y, copy.w, copy.h });
    try std.testing.expectEqual(@as(f32, 0.5), copy.opacity);
    try std.testing.expectEqual(@as(f32, 90), copy.rot);
    try std.testing.expect(copy.locked);
    try std.testing.expectEqualStrings("img-bubble.png", copy.body.image.asset.slice());

    const far = try tools.run(&ex, "copy_element", try std.fmt.bufPrint(&buf, "{{\"from_slide\":1,\"slide\":2,\"id\":{d},\"locked\":false}}", .{id}));
    defer a.free(far);
    try std.testing.expectEqual(@as(usize, 1), deck.slides.items[1].elements.items.len);
    const there = deck.slides.items[1].elements.items[0];
    try std.testing.expect(!there.locked);
    try std.testing.expectEqual(items[0].w, there.w);
    try std.testing.expectEqualStrings("img-bubble.png", there.body.image.asset.slice());

    const missing = try tools.run(&ex, "copy_element", "{\"slide\":2,\"id\":77}");
    defer a.free(missing);
    try std.testing.expect(std.mem.indexOf(u8, missing, "from_slide") != null);
    try std.testing.expectEqual(@as(usize, 1), deck.slides.items[1].elements.items.len);
}
