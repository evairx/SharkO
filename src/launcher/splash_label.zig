const std = @import("std");
const w = @import("win32");
const console = @import("console.zig");
const blob = @import("blob.zig");

pub const Label = struct {
    width: f32,
    ascent: f32,
    line_h: f32,
    masks: [8]Mask = undefined,
    count: usize = 0,
};

pub const Mask = struct { pct: u16, w: i32, h: i32, left: i32, top: i32, px: []const u8 };
pub const Placed = struct { mask: ?*const Mask = null, x: i32 = 0, y: i32 = 0 };
pub const Box = struct { x0: i32 = 0, y0: i32 = 0, x1: i32 = 0, y1: i32 = 0 };

pub fn unpackLabel(comptime b: anytype) Label {
    const bytes = blob.unpack(b) catch {
        console.print("[launcher] ERROR: no pude desempacar un texto de la ventana.", .{});
        return .{ .width = 0, .ascent = 0, .line_h = 0 };
    };
    return parseLabel(bytes) catch .{ .width = 0, .ascent = 0, .line_h = 0 };
}

fn parseLabel(f: []const u8) !Label {
    if (f.len < 24 or !std.mem.eql(u8, f[0..4], "LTXT") or rd(u32, f, 4) != 1) return error.BadLabel;
    var label_out: Label = .{
        .width = @bitCast(rd(u32, f, 8)),
        .ascent = @bitCast(rd(u32, f, 12)),
        .line_h = @bitCast(rd(u32, f, 16)),
    };
    const count = rd(u32, f, 20);
    var at: usize = 24;
    var i: usize = 0;
    while (i < count and i < label_out.masks.len) : (i += 1) {
        if (at + 12 > f.len) return error.BadLabel;
        const mw: i32 = rd(u16, f, at + 2);
        const mh: i32 = rd(u16, f, at + 4);
        const len: usize = @intCast(mw * mh);
        if (at + 12 + len > f.len) return error.BadLabel;
        label_out.masks[i] = .{
            .pct = rd(u16, f, at),
            .w = mw,
            .h = mh,
            .left = @as(i16, @bitCast(rd(u16, f, at + 6))),
            .top = @as(i16, @bitCast(rd(u16, f, at + 8))),
            .px = f[at + 12 ..][0..len],
        };
        at += 12 + len;
    }
    label_out.count = i;
    return label_out;
}

fn rd(comptime T: type, f: []const u8, at: usize) T {
    return std.mem.readInt(T, f[at..][0..@sizeOf(T)], .little);
}
