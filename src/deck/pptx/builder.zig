const std = @import("std");
const model = @import("../model.zig");
const xml = @import("xml.zig");
const text = @import("text.zig");
const Ctx = @import("ctx.zig").Ctx;
const Rels = @import("rels.zig").Rels;

pub const Frame = struct {
    x: i64,
    y: i64,
    cx: i64,
    cy: i64,
    w: f64,
    h: f64,
    rot: i64,
};

pub const Builder = struct {
    ctx: *const Ctx,
    nodes: xml.Buf,
    rels: Rels,
    next_id: u32 = 2,
    /// The element being written is a hidden layer.
    hidden: bool = false,

    pub fn init(ctx: *const Ctx) Builder {
        return .{ .ctx = ctx, .nodes = xml.Buf.init(ctx.a), .rels = Rels.init(ctx.a) };
    }

    /// What a hidden layer adds to its `p:cNvPr`: PowerPoint keeps it in the
    /// selection pane with its eye closed.
    pub fn eye(self: *const Builder) []const u8 {
        return if (self.hidden) " hidden=\"1\"" else "";
    }

    pub fn nextId(self: *Builder) u32 {
        const id = self.next_id;
        self.next_id += 1;
        return id;
    }

    pub fn env(self: *Builder, opacity: f32) text.Env {
        return .{
            .scale = self.ctx.scale,
            .opacity = opacity,
            .rels = &self.rels,
            .font = self.ctx.deck.theme.font.slice(),
        };
    }

    pub fn frame(self: *const Builder, x: f32, y: f32, w: f32, h: f32, rot: f32) Frame {
        const c = self.ctx;
        const r: f64 = if (rot == rot) rot else 0;
        return .{
            .x = c.emu(x),
            .y = c.emu(y),
            .cx = @max(1270, c.emu(w)),
            .cy = @max(1270, c.emu(h)),
            .w = @max(w, 0),
            .h = @max(h, 0),
            .rot = if (@abs(r) > 0.1) @mod(xml.round(r * 60000), 21600000) else 0,
        };
    }
};

pub fn xfrm(b: *xml.Buf, tag: []const u8, f: Frame) xml.Err!void {
    try b.print("<{s}", .{tag});
    if (f.rot != 0) try b.print(" rot=\"{d}\"", .{f.rot});
    try b.print("><a:off x=\"{d}\" y=\"{d}\"/><a:ext cx=\"{d}\" cy=\"{d}\"/></{s}>", .{ f.x, f.y, f.cx, f.cy, tag });
}
