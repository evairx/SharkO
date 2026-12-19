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

fn reportSlide(ex: *Exec, index: usize) Fail!void {
    try ex.out.writer(ex.a).print(",\"slide\":{d},\"slide_count\":{d}", .{ index + 1, ex.deck.slides.items.len });
}

pub fn getDeck(ex: *Exec, args: *Args) Fail!void {
    const number = try args.int("slide");
    const only: ?usize = if (number != null) try ex.slideIndex(number) else null;
    try read.writeDeck(&ex.out, ex.a, ex.deck, ex.current.*, only);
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

pub fn setBackground(ex: *Exec, args: *Args) Fail!void {
    const text = (try args.str("color")) orelse return ex.fail("color is required", .{});
    const sl = try ex.slideAt(args);
    const bg: model.Background = blk: {
        if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, text, " "), "theme")) break :blk .theme;
        const parsed = args_mod.parseColor(text) orelse return ex.fail("color must be #RRGGBB or 'theme'", .{});
        switch (parsed) {
            .argb => |v| break :blk .{ .solid = v | 0xFF000000 },
            .none => return ex.fail("a slide background cannot be transparent; use #RRGGBB or 'theme'", .{}),
        }
    };
    ex.touch();
    sl.bg = bg;
    try reportSlide(ex, ex.current.*);
}
