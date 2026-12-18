const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const ops = motor.deck.ops;
const state = @import("../state.zig");
const text_layout = @import("../text_layout.zig");
const geom = @import("../input/geom.zig");

const SlidesState = state.SlidesState;

pub const Spot = struct {
    layout: *const text_layout.Layout,
    ox: f32,
    oy: f32,
    box: ops.Box,
};

fn shift(anchor: model.Anchor, room: f32, used: f32) f32 {
    return switch (anchor) {
        .top => 0,
        .middle => @max((room - used) / 2, 0),
        .bottom => @max(room - used, 0),
    };
}

pub fn spot(s: *SlidesState, e: *const model.Element, cell: ?ops.CellRef) ?Spot {
    const l = text_layout.of(s, e.id, cell) orelse return null;
    switch (e.body) {
        .text => |*t| return .{
            .layout = l,
            .ox = e.x,
            .oy = e.y + shift(t.anchor, e.h, l.height),
            .box = ops.elementBox(e),
        },
        .table => |*t| {
            const c = cell orelse return null;
            if (c.r >= t.rows or c.c >= t.cols) return null;
            const ce = t.cellConst(c.r, c.c);
            const b = ops.tableCellBox(e, c.r, c.c);
            return .{
                .layout = l,
                .ox = b.x0 + ce.pad,
                .oy = b.y0 + ce.pad + shift(ce.valign, b.h() - 2 * ce.pad, l.height),
                .box = b,
            };
        },
        else => return null,
    }
}

pub fn unturn(e: *const model.Element, p: geom.Vec) geom.Vec {
    return geom.rotate(p, e.center(), -e.rot);
}

pub fn byteAt(s: *SlidesState, e: *const model.Element, cell: ?ops.CellRef, p: geom.Vec) ?u32 {
    const sp = spot(s, e, cell) orelse return null;
    const q = unturn(e, p);
    return text_layout.hit(sp.layout, q[0] - sp.ox, q[1] - sp.oy);
}

pub fn endOf(e: *const model.Element, cell: ?ops.CellRef) u32 {
    return switch (e.body) {
        .text => |*t| @intCast(t.text.items.len),
        .table => |*t| blk: {
            const c = cell orelse break :blk 0;
            if (c.r >= t.rows or c.c >= t.cols) break :blk 0;
            break :blk @intCast(t.cellConst(c.r, c.c).text.text.items.len);
        },
        else => 0,
    };
}
