const std = @import("std");
const model = @import("../model.zig");

pub const Ids = []const u32;
pub const IdList = std.ArrayListUnmanaged(u32);

pub const Box = struct {
    x0: f32 = 0,
    y0: f32 = 0,
    x1: f32 = 0,
    y1: f32 = 0,

    pub fn w(b: Box) f32 {
        return b.x1 - b.x0;
    }

    pub fn h(b: Box) f32 {
        return b.y1 - b.y0;
    }

    pub fn join(b: Box, o: Box) Box {
        return .{ .x0 = @min(b.x0, o.x0), .y0 = @min(b.y0, o.y0), .x1 = @max(b.x1, o.x1), .y1 = @max(b.y1, o.y1) };
    }

    pub fn overlaps(b: Box, o: Box) bool {
        return !(o.x0 > b.x1 or o.x1 < b.x0 or o.y0 > b.y1 or o.y1 < b.y0);
    }
};

pub const StyleChange = union(enum) {
    font: model.FontName,
    size: f32,
    bold: bool,
    italic: bool,
    underline: bool,
    strike: bool,
    color: u32,
    spacing: f32,
};

pub const StyleSummary = struct {
    font: ?model.FontName = null,
    size: ?f32 = null,
    bold: ?bool = null,
    italic: ?bool = null,
    underline: ?bool = null,
    strike: ?bool = null,
    color: ?u32 = null,
    spacing: ?f32 = null,
};

pub const Order = enum { front, forward, backward, back };
pub const AlignTo = enum { left, hcenter, right, top, vmiddle, bottom };
pub const CellRef = struct { r: usize, c: usize };

pub fn inIds(ids: Ids, id: u32) bool {
    for (ids) |i| if (i == id) return true;
    return false;
}
