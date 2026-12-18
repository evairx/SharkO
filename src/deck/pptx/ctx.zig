const std = @import("std");
const model = @import("../model.zig");
const types = @import("types.zig");
const xml = @import("xml.zig");
const Media = @import("media.zig").Media;

pub const slide_w_emu: f64 = 12192000;

pub const Ctx = struct {
    a: std.mem.Allocator,
    deck: *const model.Deck,
    assets: ?types.Assets,
    scale: f64,
    emu_w: i64,
    emu_h: i64,
    media: *Media,

    pub fn init(a: std.mem.Allocator, deck: *const model.Deck, assets: ?types.Assets, media: *Media) Ctx {
        const cw: f64 = if (deck.canvas_w > 1) deck.canvas_w else model.canvas_w;
        const ch: f64 = if (deck.canvas_h > 1) deck.canvas_h else model.canvas_h;
        const scale = slide_w_emu / cw;
        return .{
            .a = a,
            .deck = deck,
            .assets = assets,
            .scale = scale,
            .emu_w = @intFromFloat(slide_w_emu),
            .emu_h = xml.round(ch * scale),
            .media = media,
        };
    }

    pub fn emu(self: *const Ctx, px: f64) i64 {
        return xml.round(px * self.scale);
    }
};
