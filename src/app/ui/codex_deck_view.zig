const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const exec = @import("codex_deck_exec.zig");
const shot = @import("../codex/shot.zig");

const Exec = exec.Exec;
const Args = exec.Args;
const Fail = exec.Fail;

/// The fonts SharkO itself draws with, on every machine.
pub const app_fonts = "[\"Lato\"]";

/// get_slide_screenshot: the slide as the editor draws it, as a PNG whose
/// base64 ends the result (`shot.field`).
pub fn screenshot(ex: *Exec, args: *Args) Fail!void {
    const index = try ex.slideIndex(try args.int("slide"));
    const png = ex.hooks.snapshot(ex.hooks.ctx, ex.a, index) orelse return ex.fail("the screenshot of slide {d} could not be taken", .{index + 1});
    defer ex.a.free(png);
    const size = pngSize(png) orelse return ex.fail("the screenshot of slide {d} could not be taken", .{index + 1});
    try ex.out.writer(ex.a).print(",\"slide\":{d},\"width\":{d},\"height\":{d},\"units_per_pixel\":{d}", .{ index + 1, size[0], size[1], unitsPerPixel(ex.deck, size[0]) });
    try ex.out.appendSlice(ex.a, shot.field);
    const encoder = std.base64.standard.Encoder;
    const n = encoder.calcSize(png.len);
    try ex.out.ensureUnusedCapacity(ex.a, n + 1);
    _ = encoder.encode(ex.out.addManyAsSliceAssumeCapacity(n), png);
    ex.out.appendAssumeCapacity('"');
}

fn unitsPerPixel(deck: *const model.Deck, width: u32) f32 {
    if (width == 0) return 1;
    return @round(deck.canvas_w / @as(f32, @floatFromInt(width)) * 100) / 100;
}

/// Width and height from a PNG's header.
pub fn pngSize(png: []const u8) ?[2]u32 {
    if (png.len < 24 or !std.mem.eql(u8, png[0..8], "\x89PNG\r\n\x1a\n")) return null;
    return .{ std.mem.readInt(u32, png[16..20], .big), std.mem.readInt(u32, png[20..24], .big) };
}

/// The fonts a text box may use: SharkO's own and the families installed in
/// Windows (the user's machine), for get_deck.
pub fn writeFonts(ex: *Exec) Fail!void {
    try ex.out.appendSlice(ex.a, ",\"fonts\":{\"app\":" ++ app_fonts ++ ",\"app_weights\":\"regular and bold, each with italic\",\"windows\":[");
    const ready = try ex.hooks.write_fonts(ex.hooks.ctx, ex.a, &ex.out);
    try ex.out.appendSlice(ex.a, "]");
    if (!ready) try ex.out.appendSlice(ex.a, ",\"windows_loading\":true");
    try ex.out.appendSlice(ex.a, ",\"use\":\"font in add_text or update_element takes any of these names exactly; a name that is not here draws as Lato\"}");
}

const Fake = struct {
    fn noop(_: ?*anyopaque) void {}
    fn fit(_: ?*anyopaque, _: *model.Element) void {}
    fn fitWithin(_: ?*anyopaque, _: *model.Element, _: f32) bool {
        return false;
    }
    fn goTo(_: ?*anyopaque, _: usize) void {}
    fn select(_: ?*anyopaque, _: u32) void {}
    fn readFile(_: ?*anyopaque, _: std.mem.Allocator, _: []const u8) ?[]u8 {
        return null;
    }
    fn putImage(_: ?*anyopaque, _: []const u8) ?exec.ImageAsset {
        return null;
    }
    fn snapshot(_: ?*anyopaque, a: std.mem.Allocator, index: usize) ?[]u8 {
        if (index != 1) return null;
        return a.dupe(u8, "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR\x00\x00\x05\x00\x00\x00\x02\xd0") catch null;
    }
    fn fonts(_: ?*anyopaque, a: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8)) error{OutOfMemory}!bool {
        try out.appendSlice(a, "\"Georgia\",\"Segoe UI\"");
        return true;
    }

    fn hooks() exec.Hooks {
        return .{
            .ctx = null,
            .record = noop,
            .changed = noop,
            .fit = fit,
            .fit_within = fitWithin,
            .go_to = goTo,
            .deselect = noop,
            .select = select,
            .read_file = readFile,
            .put_image = putImage,
            .snapshot = snapshot,
            .write_fonts = fonts,
        };
    }
};

test "a screenshot ends its result with the PNG and gives its size" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    _ = try motor.deck.ops.addSlide(a, &deck, null);
    _ = try motor.deck.ops.addSlide(a, &deck, null);
    var current: usize = 0;
    var ex = Exec{ .a = a, .deck = &deck, .current = &current, .hooks = Fake.hooks() };
    defer ex.deinit();
    var args = try Args.parse(a, "{\"slide\":2}");
    defer args.deinit();
    try ex.out.appendSlice(a, "{\"ok\":true");
    try screenshot(&ex, &args);
    try ex.out.append(a, '}');
    const picture = shot.split(ex.out.items).?;
    try std.testing.expect(std.mem.indexOf(u8, picture.head, "\"slide\":2,\"width\":1280,\"height\":720,\"units_per_pixel\":1") != null);
    const png = try shot.decode(a, picture);
    defer a.free(png);
    try std.testing.expectEqual([2]u32{ 1280, 720 }, pngSize(png).?);
    var first = try Args.parse(a, "{\"slide\":1}");
    defer first.deinit();
    try std.testing.expectError(error.Tool, screenshot(&ex, &first));
}

test "get_deck lists SharkO's fonts and the ones installed in Windows" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    var current: usize = 0;
    var ex = Exec{ .a = a, .deck = &deck, .current = &current, .hooks = Fake.hooks() };
    defer ex.deinit();
    try ex.out.appendSlice(a, "{\"ok\":true");
    try writeFonts(&ex);
    try ex.out.append(a, '}');
    const parsed = try std.json.parseFromSlice(std.json.Value, a, ex.out.items, .{});
    defer parsed.deinit();
    const fonts = parsed.value.object.get("fonts").?.object;
    try std.testing.expectEqualStrings("Lato", fonts.get("app").?.array.items[0].string);
    try std.testing.expectEqualStrings("Segoe UI", fonts.get("windows").?.array.items[1].string);
}
