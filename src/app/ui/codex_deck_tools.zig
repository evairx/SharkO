const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const ops = motor.deck.ops;
const tools = @import("../codex/tools.zig");
const wire = @import("../codex/wire.zig");
const exec = @import("codex_deck_exec.zig");
const slides = @import("codex_deck_slides.zig");
const elements = @import("codex_deck_elements.zig");
const view = @import("codex_deck_view.zig");

pub const Exec = exec.Exec;
pub const Hooks = exec.Hooks;
pub const ImageAsset = exec.ImageAsset;
pub const Scoped = exec.Scoped;
pub const Cut = exec.Cut;

const Handler = *const fn (*Exec, *exec.Args) exec.Fail!void;

const Entry = struct { name: []const u8, run: Handler };

const table = [_]Entry{
    .{ .name = "get_deck", .run = slides.getDeck },
    .{ .name = tools.screenshot_tool, .run = view.screenshot },
    .{ .name = "add_slide", .run = slides.addSlide },
    .{ .name = "delete_slide", .run = slides.deleteSlide },
    .{ .name = "duplicate_slide", .run = slides.duplicateSlide },
    .{ .name = "move_slide", .run = slides.moveSlide },
    .{ .name = "select_slide", .run = slides.selectSlide },
    .{ .name = "set_slide_background", .run = slides.setBackground },
    .{ .name = "add_text", .run = elements.addText },
    .{ .name = "add_shape", .run = elements.addShape },
    .{ .name = "add_svg", .run = elements.addSvg },
    .{ .name = "add_image", .run = elements.addImage },
    .{ .name = "update_element", .run = elements.updateElement },
    .{ .name = "copy_element", .run = elements.copyElement },
    .{ .name = "delete_element", .run = elements.deleteElement },
    .{ .name = "reorder_element", .run = elements.reorderElement },
    .{ .name = "undo", .run = slides.undo },
    .{ .name = "redo", .run = slides.redo },
};

fn errorReply(ex: *Exec, text: []const u8) std.mem.Allocator.Error![]u8 {
    ex.out.clearRetainingCapacity();
    try ex.out.appendSlice(ex.a, "{\"ok\":false,\"error\":");
    try wire.writeJsonString(&ex.out, ex.a, text);
    try ex.out.append(ex.a, '}');
    return ex.out.toOwnedSlice(ex.a);
}

pub fn run(ex: *Exec, name: []const u8, arguments: []const u8) std.mem.Allocator.Error![]u8 {
    ex.out.clearRetainingCapacity();
    ex.msg_len = 0;
    ex.nextCall();
    var args = exec.Args.parse(ex.a, arguments) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return errorReply(ex, "the arguments are not a valid JSON object"),
    };
    defer args.deinit();
    var handler: ?Handler = null;
    for (table) |entry| {
        if (std.mem.eql(u8, entry.name, name)) handler = entry.run;
    }
    const handle = handler orelse {
        var buf: [120]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "unknown tool '{s}'", .{name[0..@min(name.len, 60)]}) catch "unknown tool";
        return errorReply(ex, text);
    };
    try ex.out.appendSlice(ex.a, "{\"ok\":true");
    handle(ex, &args) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Tool => return errorReply(ex, ex.message()),
        error.BadArg, error.BadJson => {
            var buf: [120]u8 = undefined;
            const text = std.fmt.bufPrint(&buf, "invalid value for '{s}'", .{args.bad[0..@min(args.bad.len, 40)]}) catch "invalid argument";
            return errorReply(ex, text);
        },
    };
    try ex.out.append(ex.a, '}');
    return ex.out.toOwnedSlice(ex.a);
}

pub fn runBatch(ex: *Exec, calls: []const wire.Call) std.mem.Allocator.Error![][]u8 {
    const a = ex.a;
    const results = try a.alloc([]u8, calls.len);
    var done: usize = 0;
    errdefer {
        for (results[0..done]) |r| a.free(r);
        a.free(results);
    }
    for (calls) |c| {
        const reply = try run(ex, c.name, c.arguments);
        results[done] = reply;
        done += 1;
    }
    ex.finish();
    return results;
}

const Fake = struct {
    current: usize = 0,
    records: usize = 0,
    changes: usize = 0,
    fits: usize = 0,
    selected: u32 = 0,
    /// Steps the fake history can still undo.
    history: usize = 0,
    undone: usize = 0,
    appeared: usize = 0,

    fn of(ctx: ?*anyopaque) *Fake {
        return @ptrCast(@alignCast(ctx.?));
    }

    fn record(ctx: ?*anyopaque) void {
        of(ctx).records += 1;
    }

    fn changed(ctx: ?*anyopaque) void {
        of(ctx).changes += 1;
    }

    fn fit(ctx: ?*anyopaque, e: *model.Element) void {
        of(ctx).fits += 1;
        e.h = 99;
    }

    fn fitWithin(ctx: ?*anyopaque, e: *model.Element, max_w: f32) bool {
        of(ctx).fits += 1;
        e.h = 99;
        e.w = @min(e.w, max_w);
        return false;
    }

    fn goTo(ctx: ?*anyopaque, index: usize) void {
        of(ctx).current = index;
    }

    fn deselect(ctx: ?*anyopaque) void {
        of(ctx).selected = 0;
    }

    fn select(ctx: ?*anyopaque, id: u32) void {
        of(ctx).selected = id;
    }

    fn readFile(_: ?*anyopaque, a: std.mem.Allocator, path: []const u8) ?[]u8 {
        if (!std.mem.eql(u8, path, "C:\\fotos\\logo.png")) return null;
        return a.dupe(u8, "\x89PNG\r\n\x1a\n") catch null;
    }

    fn undo(ctx: ?*anyopaque) bool {
        const f = of(ctx);
        if (f.history == 0) return false;
        f.history -= 1;
        f.undone += 1;
        return true;
    }

    fn appear(ctx: ?*anyopaque, _: u32) void {
        of(ctx).appeared += 1;
    }

    fn putImage(_: ?*anyopaque, bytes: []const u8) ?ImageAsset {
        if (bytes.len < 8) return null;
        return .{ .name = model.AssetName.of("img-test.png"), .w = 400, .h = 200 };
    }
};

fn hooksFor(f: *Fake) Hooks {
    return .{
        .ctx = f,
        .record = Fake.record,
        .changed = Fake.changed,
        .fit = Fake.fit,
        .fit_within = Fake.fitWithin,
        .go_to = Fake.goTo,
        .deselect = Fake.deselect,
        .select = Fake.select,
        .read_file = Fake.readFile,
        .put_image = Fake.putImage,
        .undo = Fake.undo,
        .appeared = Fake.appear,
    };
}

fn callTool(ex: *Exec, name: []const u8, arguments: []const u8) !std.json.Parsed(std.json.Value) {
    const reply = try run(ex, name, arguments);
    defer ex.a.free(reply);
    return std.json.parseFromSlice(std.json.Value, ex.a, reply, .{ .allocate = .alloc_always });
}

fn expectOk(parsed: std.json.Parsed(std.json.Value)) !std.json.ObjectMap {
    try std.testing.expect(parsed.value.object.get("ok").?.bool);
    return parsed.value.object;
}

test "every advertised tool has a handler" {
    for (tools.defs) |d| {
        var found = false;
        for (table) |entry| {
            if (std.mem.eql(u8, entry.name, d.name)) found = true;
        }
        try std.testing.expect(found);
    }
    try std.testing.expectEqual(tools.defs.len, table.len);
}

test "the model builds a slide edit by edit and every edit is its own undo step" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    _ = try ops.addSlide(a, &deck, null);
    var fake = Fake{};
    var ex = Exec{ .a = a, .deck = &deck, .current = &fake.current, .hooks = hooksFor(&fake) };
    defer ex.deinit();

    const calls = [_]wire.Call{
        .{ .call_id = "1", .name = "set_slide_background", .arguments = "{\"color\":\"#0B2A44\"}" },
        .{ .call_id = "2", .name = "add_text", .arguments = "{\"text\":\"Hola\\nmundo\",\"size\":48,\"bold\":true,\"color\":\"#FFFFFF\",\"align\":\"center\",\"x\":100,\"y\":50,\"w\":600,\"line_height\":1.02}" },
        .{ .call_id = "3", .name = "add_shape", .arguments = "{\"kind\":\"star\",\"x\":900,\"y\":100,\"w\":120,\"h\":120,\"fill\":\"#FFC107\",\"stroke_color\":\"#000000\"}" },
        .{ .call_id = "4", .name = "get_deck", .arguments = "{}" },
    };
    const results = try runBatch(&ex, &calls);
    defer {
        for (results) |r| a.free(r);
        a.free(results);
    }
    try std.testing.expectEqual(@as(usize, 3), fake.records);
    try std.testing.expectEqual(@as(usize, 1), fake.changes);
    const sl = &deck.slides.items[0];
    try std.testing.expectEqual(@as(u32, 0xFF0B2A44), sl.bg.solid);
    try std.testing.expectEqual(@as(usize, 2), sl.elements.items.len);
    const t = &sl.elements.items[0].body.text;
    try std.testing.expectEqualStrings("Hola\nmundo", t.str());
    try std.testing.expectEqual(model.Align.center, t.@"align");
    try std.testing.expectEqual(@as(f32, 1.02), t.line_height);
    try std.testing.expectEqual(@as(f32, 48), ops.styleAt(t, 0).size);
    try std.testing.expect(ops.styleAt(t, 0).bold);
    try std.testing.expectEqual(@as(u32, 0xFFFFFFFF), ops.styleAt(t, 0).color);
    try std.testing.expectEqual(@as(f32, 99), sl.elements.items[0].h);
    try std.testing.expect(sl.elements.items[1].borders.any());
    try std.testing.expectEqual(@as(u32, 2), fake.selected);
    const deck_json = try std.json.parseFromSlice(std.json.Value, a, results[3], .{});
    defer deck_json.deinit();
    const listed = deck_json.value.object.get("slides").?.array.items[0].object.get("elements").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), listed.len);
    try std.testing.expectEqualStrings("star", listed[1].object.get("shape").?.string);
}

test "update_element changes text, geometry and colors and delete_element removes it" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    _ = try ops.addSlide(a, &deck, null);
    var fake = Fake{};
    var ex = Exec{ .a = a, .deck = &deck, .current = &fake.current, .hooks = hooksFor(&fake) };
    defer ex.deinit();

    var added = try callTool(&ex, "add_text", "{\"text\":\"Título\"}");
    defer added.deinit();
    const id = (try expectOk(added)).get("id").?.integer;
    var buf: [200]u8 = undefined;
    const update = try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"text\":\"Nuevo\",\"x\":10,\"y\":20,\"w\":300,\"size\":64,\"color\":\"#FF0000\",\"italic\":true,\"opacity\":0.5,\"rot\":15}}", .{id});
    var updated = try callTool(&ex, "update_element", update);
    defer updated.deinit();
    _ = try expectOk(updated);
    const e = &deck.slides.items[0].elements.items[0];
    try std.testing.expectEqualStrings("Nuevo", e.body.text.str());
    try std.testing.expectEqual(@as(f32, 10), e.x);
    try std.testing.expectEqual(@as(f32, 300), e.w);
    try std.testing.expectEqual(@as(f32, 64), ops.styleAt(&e.body.text, 0).size);
    try std.testing.expectEqual(@as(u32, 0xFFFF0000), ops.styleAt(&e.body.text, 0).color);
    try std.testing.expect(ops.styleAt(&e.body.text, 0).italic);
    try std.testing.expectEqual(@as(f32, 0.5), e.opacity);
    try std.testing.expectEqual(@as(f32, 15), e.rot);

    const remove = try std.fmt.bufPrint(&buf, "{{\"id\":{d}}}", .{id});
    var removed = try callTool(&ex, "delete_element", remove);
    defer removed.deinit();
    _ = try expectOk(removed);
    try std.testing.expectEqual(@as(usize, 0), deck.slides.items[0].elements.items.len);
}

test "with selected elements the turn changes only those" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    _ = try ops.addSlide(a, &deck, null);
    var fake = Fake{};
    var ex = Exec{ .a = a, .deck = &deck, .current = &fake.current, .hooks = hooksFor(&fake) };
    defer ex.deinit();
    var first = try callTool(&ex, "add_text", "{\"text\":\"Uno\"}");
    defer first.deinit();
    const id1 = (try expectOk(first)).get("id").?.integer;
    var second = try callTool(&ex, "add_text", "{\"text\":\"Dos\"}");
    defer second.deinit();
    const id2 = (try expectOk(second)).get("id").?.integer;
    const scope = [_]Scoped{.{ .slide = 0, .id = @intCast(id2) }};
    ex.scope = &scope;
    var buf: [120]u8 = undefined;
    var other = try callTool(&ex, "update_element", try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"text\":\"X\"}}", .{id1}));
    defer other.deinit();
    try std.testing.expect(!other.value.object.get("ok").?.bool);
    var gone = try callTool(&ex, "delete_element", try std.fmt.bufPrint(&buf, "{{\"id\":{d}}}", .{id1}));
    defer gone.deinit();
    try std.testing.expect(!gone.value.object.get("ok").?.bool);
    var mine = try callTool(&ex, "update_element", try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"text\":\"Nuevo\"}}", .{id2}));
    defer mine.deinit();
    _ = try expectOk(mine);
    try std.testing.expectEqualStrings("Uno", deck.slides.items[0].elements.items[0].body.text.str());
    try std.testing.expectEqualStrings("Nuevo", deck.slides.items[0].elements.items[1].body.text.str());
}

test "slides can be added, duplicated, moved, selected and deleted" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    _ = try ops.addSlide(a, &deck, null);
    var fake = Fake{};
    var ex = Exec{ .a = a, .deck = &deck, .current = &fake.current, .hooks = hooksFor(&fake) };
    defer ex.deinit();

    var p1 = try callTool(&ex, "add_slide", "{\"background\":\"#112233\"}");
    defer p1.deinit();
    _ = try expectOk(p1);
    var p2 = try callTool(&ex, "add_slide", "{\"after\":0}");
    defer p2.deinit();
    _ = try expectOk(p2);
    try std.testing.expectEqual(@as(usize, 3), deck.slides.items.len);
    try std.testing.expectEqual(@as(usize, 0), ex.current.*);
    var p3 = try callTool(&ex, "duplicate_slide", "{\"slide\":3}");
    defer p3.deinit();
    _ = try expectOk(p3);
    try std.testing.expectEqual(@as(usize, 4), deck.slides.items.len);
    try std.testing.expectEqual(@as(u32, 0xFF112233), deck.slides.items[3].bg.solid);
    var p4 = try callTool(&ex, "move_slide", "{\"from\":4,\"to\":1}");
    defer p4.deinit();
    _ = try expectOk(p4);
    try std.testing.expectEqual(@as(u32, 0xFF112233), deck.slides.items[0].bg.solid);
    var p5 = try callTool(&ex, "select_slide", "{\"slide\":2}");
    defer p5.deinit();
    _ = try expectOk(p5);
    try std.testing.expectEqual(@as(usize, 1), fake.current);
    var p6 = try callTool(&ex, "delete_slide", "{\"slide\":1}");
    defer p6.deinit();
    _ = try expectOk(p6);
    try std.testing.expectEqual(@as(usize, 3), deck.slides.items.len);
    try std.testing.expectEqual(@as(usize, 0), ex.current.*);
}

test "images come from an attached path or a data url and svg markup is validated" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    _ = try ops.addSlide(a, &deck, null);
    var fake = Fake{};
    const attached = [_][]const u8{ "C:\\fotos\\logo.png", "C:\\nada.png" };
    var ex = Exec{ .a = a, .deck = &deck, .current = &fake.current, .hooks = hooksFor(&fake), .attached = &attached };
    defer ex.deinit();

    var foreign = try callTool(&ex, "add_image", "{\"path\":\"C:\\\\Users\\\\x\\\\otra.png\"}");
    defer foreign.deinit();
    try std.testing.expect(!foreign.value.object.get("ok").?.bool);
    try std.testing.expectEqual(@as(usize, 0), deck.slides.items[0].elements.items.len);

    var img = try callTool(&ex, "add_image", "{\"path\":\"C:\\\\fotos\\\\logo.png\",\"w\":200,\"x\":50,\"y\":60}");
    defer img.deinit();
    _ = try expectOk(img);
    const e = &deck.slides.items[0].elements.items[0];
    try std.testing.expectEqualStrings("img-test.png", e.body.image.asset.slice());
    try std.testing.expectEqual(@as(f32, 200), e.w);
    try std.testing.expectEqual(@as(f32, 100), e.h);
    try std.testing.expectEqual(@as(f32, 50), e.x);

    var url = try callTool(&ex, "add_image", "{\"data_url\":\"data:image/png;base64,iVBORw0KGgo=\"}");
    defer url.deinit();
    _ = try expectOk(url);
    try std.testing.expectEqual(@as(usize, 2), deck.slides.items[0].elements.items.len);

    var missing = try callTool(&ex, "add_image", "{\"path\":\"C:\\\\nada.png\"}");
    defer missing.deinit();
    try std.testing.expect(!missing.value.object.get("ok").?.bool);

    const markup = "<svg viewBox=\\\"0 0 24 24\\\"><circle cx=\\\"12\\\" cy=\\\"12\\\" r=\\\"9\\\" fill=\\\"currentColor\\\"/></svg>";
    var svg = try callTool(&ex, "add_svg", "{\"svg\":\"" ++ markup ++ "\",\"color\":\"#00AA55\",\"w\":80,\"h\":80}");
    defer svg.deinit();
    _ = try expectOk(svg);
    const sv = &deck.slides.items[0].elements.items[2].body.svg;
    try std.testing.expectEqual(@as(u32, 0xFF00AA55), sv.color);
    const id = deck.slides.items[0].elements.items[2].id;
    var buf: [64]u8 = undefined;
    const recolor = try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"color\":\"#FF00FF\"}}", .{id});
    var recolored = try callTool(&ex, "update_element", recolor);
    defer recolored.deinit();
    _ = try expectOk(recolored);
    try std.testing.expectEqual(@as(u32, 0xFFFF00FF), deck.slides.items[0].elements.items[2].body.svg.color);

    var bad = try callTool(&ex, "add_svg", "{\"svg\":\"no es svg\"}");
    defer bad.deinit();
    try std.testing.expect(!bad.value.object.get("ok").?.bool);
}

test "bad calls answer ok false without touching the deck" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    _ = try ops.addSlide(a, &deck, null);
    var fake = Fake{};
    var ex = Exec{ .a = a, .deck = &deck, .current = &fake.current, .hooks = hooksFor(&fake) };
    defer ex.deinit();

    const cases = [_][2][]const u8{
        .{ "nope", "{}" },
        .{ "add_text", "not json" },
        .{ "add_text", "{}" },
        .{ "add_text", "{\"text\":\"x\",\"size\":\"big\"}" },
        .{ "add_text", "{\"text\":\"x\",\"slide\":9}" },
        .{ "add_shape", "{\"kind\":\"blob\"}" },
        .{ "update_element", "{\"id\":77,\"x\":1}" },
        .{ "delete_element", "{}" },
        .{ "set_slide_background", "{\"color\":\"rojo\"}" },
        .{ "move_slide", "{\"from\":1,\"to\":5}" },
    };
    for (cases) |c| {
        var parsed = try callTool(&ex, c[0], c[1]);
        defer parsed.deinit();
        try std.testing.expect(!parsed.value.object.get("ok").?.bool);
        try std.testing.expect(parsed.value.object.get("error").?.string.len > 0);
    }
    try std.testing.expectEqual(@as(usize, 0), deck.slides.items[0].elements.items.len);
    try std.testing.expectEqual(@as(usize, 0), fake.records);
}

test "set_slide_background sets a gradient on every slide and a picture on one, without rectangles" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    _ = try ops.addSlide(a, &deck, null);
    _ = try ops.addSlide(a, &deck, null);
    var fake = Fake{};
    var ex = Exec{ .a = a, .deck = &deck, .current = &fake.current, .hooks = hooksFor(&fake) };
    defer ex.deinit();

    var grad = try callTool(&ex, "set_slide_background", "{\"color\":\"#112233\",\"color2\":\"#445566\",\"angle\":180,\"all_slides\":true}");
    defer grad.deinit();
    try std.testing.expectEqual(@as(i64, 2), (try expectOk(grad)).get("slides_changed").?.integer);
    for (deck.slides.items) |*sl| {
        try std.testing.expectEqual(@as(u8, 2), sl.bg.gradient.count);
        try std.testing.expectEqual(@as(f32, 180), sl.bg.gradient.angle);
        try std.testing.expectEqual(@as(u32, 0xFF445566), sl.bg.gradient.stops[1].color);
        try std.testing.expectEqual(@as(usize, 0), sl.elements.items.len);
    }
    var stranger = try callTool(&ex, "set_slide_background", "{\"slide\":2,\"image_path\":\"C:\\\\fotos\\\\logo.png\"}");
    defer stranger.deinit();
    try std.testing.expect(!stranger.value.object.get("ok").?.bool);
    const attached = [_][]const u8{"C:\\fotos\\logo.png"};
    ex.attached = &attached;
    var pic = try callTool(&ex, "set_slide_background", "{\"slide\":2,\"image_path\":\"C:\\\\fotos\\\\logo.png\"}");
    defer pic.deinit();
    _ = try expectOk(pic);
    try std.testing.expectEqualStrings("img-test.png", deck.slides.items[1].bg.image.slice());
    try std.testing.expect(deck.slides.items[0].bg == .gradient);
    var none = try callTool(&ex, "set_slide_background", "{}");
    defer none.deinit();
    try std.testing.expect(!none.value.object.get("ok").?.bool);
}

test "a locked element refuses changes until the model unlocks it on purpose" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    _ = try ops.addSlide(a, &deck, null);
    var fake = Fake{};
    var ex = Exec{ .a = a, .deck = &deck, .current = &fake.current, .hooks = hooksFor(&fake) };
    defer ex.deinit();

    var added = try callTool(&ex, "add_shape", "{\"kind\":\"rect\",\"locked\":true}");
    defer added.deinit();
    const id = (try expectOk(added)).get("id").?.integer;
    const e = deck.slides.items[0].find(@intCast(id)).?;
    try std.testing.expect(e.locked);
    var buf: [120]u8 = undefined;
    var moved = try callTool(&ex, "update_element", try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"x\":5}}", .{id}));
    defer moved.deinit();
    try std.testing.expect(!moved.value.object.get("ok").?.bool);
    var gone = try callTool(&ex, "delete_element", try std.fmt.bufPrint(&buf, "{{\"id\":{d}}}", .{id}));
    defer gone.deinit();
    try std.testing.expect(!gone.value.object.get("ok").?.bool);
    var unlocked = try callTool(&ex, "update_element", try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"locked\":false,\"x\":5}}", .{id}));
    defer unlocked.deinit();
    _ = try expectOk(unlocked);
    const e2 = deck.slides.items[0].find(@intCast(id)).?;
    try std.testing.expect(!e2.locked);
    try std.testing.expectEqual(@as(f32, 5), e2.x);
    var relocked = try callTool(&ex, "update_element", try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"locked\":true}}", .{id}));
    defer relocked.deinit();
    _ = try expectOk(relocked);
    try std.testing.expect(deck.slides.items[0].find(@intCast(id)).?.locked);
    var off = try callTool(&ex, "update_element", try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"locked\":false,\"hidden\":true}}", .{id}));
    defer off.deinit();
    _ = try expectOk(off);
    try std.testing.expect(deck.slides.items[0].find(@intCast(id)).?.hidden);
}

test "undo goes back one edit at a time and says when nothing is left" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    _ = try ops.addSlide(a, &deck, null);
    var fake = Fake{ .history = 2 };
    var ex = Exec{ .a = a, .deck = &deck, .current = &fake.current, .hooks = hooksFor(&fake) };
    defer ex.deinit();
    {
        const r = try callTool(&ex, "undo", "{}");
        defer r.deinit();
        const o = try expectOk(r);
        try std.testing.expectEqual(@as(i64, 1), o.get("undone").?.integer);
    }
    {
        const r = try callTool(&ex, "undo", "{\"steps\":5}");
        defer r.deinit();
        const o = try expectOk(r);
        try std.testing.expectEqual(@as(i64, 1), o.get("undone").?.integer);
        try std.testing.expect(o.get("note") != null);
    }
    try std.testing.expectEqual(@as(usize, 2), fake.undone);
    {
        const r = try callTool(&ex, "redo", "{\"steps\":0}");
        defer r.deinit();
        try std.testing.expect(!r.value.object.get("ok").?.bool);
    }
}

test "an svg's own line thickness changes with svg_stroke_width and elements fade in" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    _ = try ops.addSlide(a, &deck, null);
    var fake = Fake{};
    var ex = Exec{ .a = a, .deck = &deck, .current = &fake.current, .hooks = hooksFor(&fake) };
    defer ex.deinit();
    const icon = "{\"svg\":\"<svg viewBox=\\\"0 0 24 24\\\" fill=\\\"none\\\" stroke=\\\"currentColor\\\" stroke-width=\\\"2\\\"><path d=\\\"M6 9l6 6l6 -6\\\"/></svg>\"}";
    {
        const r = try callTool(&ex, "add_svg", icon);
        defer r.deinit();
        _ = try expectOk(r);
    }
    {
        const r = try callTool(&ex, "get_deck", "{}");
        defer r.deinit();
        const o = try expectOk(r);
        const el = o.get("slides").?.array.items[0].object.get("elements").?.array.items[0].object;
        try std.testing.expectEqual(@as(i64, 2), el.get("svg_stroke_width").?.integer);
    }
    try std.testing.expectEqual(@as(usize, 1), fake.appeared);
    const id = deck.slides.items[0].elements.items[0].id;
    var buf: [96]u8 = undefined;
    const upd = try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"svg_stroke_width\":3.5}}", .{id});
    {
        const r = try callTool(&ex, "update_element", upd);
        defer r.deinit();
        _ = try expectOk(r);
    }
    try std.testing.expectEqual(@as(f32, 3.5), deck.slides.items[0].elements.items[0].body.svg.stroke_width);
    {
        const r = try callTool(&ex, "add_shape", "{\"kind\":\"rect\"}");
        defer r.deinit();
        _ = try expectOk(r);
    }
    const shape_id = deck.slides.items[0].elements.items[1].id;
    const bad = try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"svg_stroke_width\":3}}", .{shape_id});
    {
        const r = try callTool(&ex, "update_element", bad);
        defer r.deinit();
        try std.testing.expect(!r.value.object.get("ok").?.bool);
    }
}
