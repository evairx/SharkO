const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const ops = motor.deck.ops;
const exec = @import("codex_deck_exec.zig");
const read = @import("codex_deck_read.zig");
const args_mod = @import("codex_deck_args.zig");
const elements = @import("codex_deck_elements.zig");
const view = @import("codex_deck_view.zig");

const Exec = exec.Exec;
const Args = exec.Args;
const Fail = exec.Fail;

fn reportSlide(ex: *Exec, index: usize) Fail!void {
    try ex.out.writer(ex.a).print(",\"slide\":{d},\"slide_count\":{d}", .{ index + 1, ex.deck.slides.items.len });
}

pub fn getDeck(ex: *Exec, args: *Args) Fail!void {
    const number = try args.int("slide");
    const only: ?usize = if (number != null) try ex.slideIndex(number) else null;
    try read.writeDeck(&ex.out, ex.a, ex.deck, ex.current.*, only);
    if (only == null) try view.writeFonts(ex);
}

pub fn addSlide(ex: *Exec, args: *Args) Fail!void {
    const after = try args.int("after");
    const bg = try args.color("background");
    const count: i64 = @intCast(ex.deck.slides.items.len);
    if (after) |v| {
        if (v < 0 or v > count) return ex.fail("after must be between 0 and {d}", .{count});
    }
    ex.touch();
    const anchor: ?usize = if (after) |v| (if (v >= 1) @as(usize, @intCast(v - 1)) else null) else null;
    var index = ops.addSlide(ex.a, ex.deck, anchor) catch return error.OutOfMemory;
    if (after != null and after.? == 0) {
        ops.moveSlide(ex.deck, index, 0);
        index = 0;
    }
    if (bg) |c| switch (c) {
        .argb => |v| ex.deck.slides.items[index].bg = .{ .solid = v | 0xFF000000 },
        .none => {},
    };
    ex.show(index);
    try reportSlide(ex, index);
}

pub fn deleteSlide(ex: *Exec, args: *Args) Fail!void {
    const number = (try args.int("slide")) orelse return ex.fail("slide is required", .{});
    const index = try ex.slideIndex(number);
    ex.touch();
    ops.deleteSlide(ex.a, ex.deck, index);
    const len = ex.deck.slides.items.len;
    var cur = ex.current.*;
    if (cur > index) cur -= 1;
    ex.show(@min(cur, len - 1));
    try reportSlide(ex, ex.current.*);
}

pub fn duplicateSlide(ex: *Exec, args: *Args) Fail!void {
    const number = (try args.int("slide")) orelse return ex.fail("slide is required", .{});
    const index = try ex.slideIndex(number);
    ex.touch();
    const copy = ops.duplicateSlide(ex.a, ex.deck, index) catch return error.OutOfMemory;
    ex.show(copy);
    try reportSlide(ex, copy);
}

pub fn moveSlide(ex: *Exec, args: *Args) Fail!void {
    const from = try ex.slideIndex((try args.int("from")) orelse return ex.fail("from is required", .{}));
    const to = try ex.slideIndex((try args.int("to")) orelse return ex.fail("to is required", .{}));
    const cur_id = ex.deck.slides.items[ex.current.*].id;
    ex.touch();
    ops.moveSlide(ex.deck, from, to);
    ex.show(ex.deck.slideIndex(cur_id.slice()) orelse ex.current.*);
    try reportSlide(ex, to);
}

pub fn selectSlide(ex: *Exec, args: *Args) Fail!void {
    const number = (try args.int("slide")) orelse return ex.fail("slide is required", .{});
    const index = try ex.slideIndex(number);
    ex.hooks.go_to(ex.hooks.ctx, index);
    ex.current.* = index;
    try reportSlide(ex, index);
}

fn opaqueColor(ex: *Exec, text: []const u8, field: []const u8) Fail!u32 {
    const parsed = args_mod.parseColor(text) orelse return ex.fail("{s} must be #RRGGBB", .{field});
    return switch (parsed) {
        .argb => |v| v | 0xFF000000,
        .none => ex.fail("a slide background cannot be transparent; use #RRGGBB or 'theme'", .{}),
    };
}

/// A slide's background without any rectangle: a color, a two-color
/// gradient, a picture (local path or data URL) or the theme's, on one slide
/// or on every slide.
pub fn setBackground(ex: *Exec, args: *Args) Fail!void {
    const text = try args.str("color");
    const color2 = try args.str("color2");
    const angle = try args.num("angle");
    const path = try args.str("image_path");
    const data_url = try args.str("image_data_url");
    const all = (try args.flag("all_slides")) orelse false;
    const bg: model.Background = blk: {
        if (path != null or data_url != null) {
            const bytes = blk2: {
                if (path) |p| {
                    if (ex.isGenerated(p) and !ex.isUserAttached(p)) return ex.fail("a background is one solid color: place {s} as its own element with add_image", .{p});
                    if (!ex.isAttached(p)) return ex.fail("only pictures the user attached or your image tool made in this chat can be used, not {s}", .{p});
                    break :blk2 ex.hooks.read_file(ex.hooks.ctx, ex.a, p) orelse return ex.fail("the file could not be read: {s}", .{p});
                }
                break :blk2 elements.decodeDataUrl(ex.a, data_url.?) orelse return ex.fail("image_data_url must look like data:image/png;base64,...", .{});
            };
            defer ex.a.free(bytes);
            const asset = ex.hooks.put_image(ex.hooks.ctx, bytes) orelse return ex.fail("the picture was not added: use a PNG, JPEG, GIF or BMP file", .{});
            break :blk .{ .image = asset.name };
        }
        const t = text orelse return ex.fail("give color (and color2 for a gradient), image_path or image_data_url", .{});
        if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, t, " "), "theme")) break :blk .theme;
        const c1 = try opaqueColor(ex, t, "color");
        if (color2) |t2| {
            const c2 = try opaqueColor(ex, t2, "color2");
            break :blk .{ .gradient = model.Gradient.two(c1, c2, angle orelse 90) };
        }
        break :blk .{ .solid = c1 };
    };
    if (all) {
        ex.touch();
        for (ex.deck.slides.items) |*o| o.bg = bg;
        try ex.out.writer(ex.a).print(",\"slides_changed\":{d}", .{ex.deck.slides.items.len});
        return reportSlide(ex, ex.current.*);
    }
    const sl = try ex.slideAt(args);
    ex.touch();
    sl.bg = bg;
    try reportSlide(ex, ex.current.*);
}

fn historyStep(ex: *Exec, args: *Args, forward: bool) Fail!void {
    if (ex.scope.len > 0) return ex.fail("the user selected elements to edit with this message; undo and redo change the whole presentation, so edit those elements directly instead", .{});
    const want = (try args.int("steps")) orelse 1;
    if (want < 1 or want > max_history_steps) return ex.fail("steps must be between 1 and {d}", .{max_history_steps});
    // Changes made earlier in this batch reach the editor first, so the
    // step goes back from what the user sees now.
    ex.finish();
    var done: i64 = 0;
    while (done < want) : (done += 1) {
        const moved = if (forward) ex.hooks.redo(ex.hooks.ctx) else ex.hooks.undo(ex.hooks.ctx);
        if (!moved) break;
    }
    ex.nextCall();
    const left = if (forward) "nothing left to redo" else "nothing left to undo";
    try ex.out.writer(ex.a).print(",\"{s}\":{d},\"slide\":{d},\"slide_count\":{d}", .{ if (forward) "redone" else "undone", done, ex.current.* + 1, ex.deck.slides.items.len });
    if (done < want) try ex.out.writer(ex.a).print(",\"note\":\"{s}\"", .{left});
}

pub const max_history_steps = 50;

/// One step back in the editor's history (the top bar's undo, Ctrl+Z), or
/// `steps` of them; each of the assistant's edits is one step.
pub fn undo(ex: *Exec, args: *Args) Fail!void {
    try historyStep(ex, args, false);
}

/// One step forward again (the top bar's redo, Ctrl+Y), or `steps` of them.
pub fn redo(ex: *Exec, args: *Args) Fail!void {
    try historyStep(ex, args, true);
}
