//! The three eyes (finder patterns): where they sit, their mirrors, and
//! the shapes of their frame and center.

const std = @import("std");
const style = @import("style.zig");
const encode = @import("encode.zig");
const Matrix = encode.Matrix;
const Out = style.Out;
const Pen = style.Pen;
const Config = style.Config;
const Flip = style.Flip;
const Frame = style.Frame;
const Ball = style.Ball;
const r4 = style.r4;

const Eye = struct { x: f32, y: f32, flip: Flip };

pub fn eyes(m: *const Matrix, cfg: *const Config) [3]Eye {
    const off: f32 = @floatFromInt(cfg.margin);
    const far: f32 = @as(f32, @floatFromInt(m.size - 7)) + off;
    return .{
        .{ .x = off, .y = off, .flip = cfg.flips[0] },
        .{ .x = far, .y = off, .flip = cfg.flips[1] },
        .{ .x = off, .y = far, .flip = cfg.flips[2] },
    };
}

pub fn eyePen(o: *Out, e: Eye) Pen {
    return .{ .o = o, .fx = if (e.flip.h) e.x + 3.5 else null, .fy = if (e.flip.v) e.y + 3.5 else null };
}

pub fn drawFrame(pen: Pen, f: Frame, x: f32, y: f32) !void {
    switch (f) {
        .square => {
            try pen.box(x, y, 7, 7, r4(0), false);
            try pen.box(x + 1, y + 1, 5, 5, r4(0), true);
        },
        .rounded => {
            try pen.box(x, y, 7, 7, r4(1.8), false);
            try pen.box(x + 1, y + 1, 5, 5, r4(0.9), true);
        },
        .circle => {
            try pen.circle(x + 3.5, y + 3.5, 3.5, false);
            try pen.circle(x + 3.5, y + 3.5, 2.5, true);
        },
        .leaf => {
            try pen.box(x, y, 7, 7, .{ 3, 0, 3, 0 }, false);
            try pen.box(x + 1, y + 1, 5, 5, .{ 2, 0, 2, 0 }, true);
        },
        .drop => {
            try pen.box(x, y, 7, 7, .{ 3, 3, 0, 3 }, false);
            try pen.box(x + 1, y + 1, 5, 5, .{ 2, 2, 0, 2 }, true);
        },
        .cut => {
            try pen.cut(x, y, 7, 1.8, false);
            try pen.cut(x + 1, y + 1, 5, 1.1, true);
        },
        .dots => {
            for (0..7) |i| for (0..7) |j| {
                if (i != 0 and i != 6 and j != 0 and j != 6) continue;
                try pen.circle(x + @as(f32, @floatFromInt(i)) + 0.5, y + @as(f32, @floatFromInt(j)) + 0.5, 0.5, false);
            };
        },
    }
}

pub fn drawBall(pen: Pen, b: Ball, x0: f32, y0: f32) !void {
    const x = x0 + 2;
    const y = y0 + 2;
    switch (b) {
        .square => try pen.box(x, y, 3, 3, r4(0), false),
        .rounded => try pen.box(x, y, 3, 3, r4(0.8), false),
        .circle => try pen.circle(x + 1.5, y + 1.5, 1.5, false),
        .leaf => try pen.box(x, y, 3, 3, .{ 1.5, 0, 1.5, 0 }, false),
        .drop => try pen.box(x, y, 3, 3, .{ 1.5, 1.5, 0, 1.5 }, false),
        .diamond => try pen.poly(&.{ .{ x + 1.5, y - 0.2 }, .{ x + 3.2, y + 1.5 }, .{ x + 1.5, y + 3.2 }, .{ x - 0.2, y + 1.5 } }),
        .cut => try pen.cut(x, y, 3, 0.9, false),
        // Scanners find an eye by its solid center, so the dots overlap and
        // the bars leave only a hairline between them.
        .dots => {
            try pen.box(x + 0.5, y + 0.5, 2, 2, r4(0), false);
            for (0..3) |i| for (0..3) |j| {
                try pen.circle(x + @as(f32, @floatFromInt(i)) + 0.5, y + @as(f32, @floatFromInt(j)) + 0.5, 0.56, false);
            };
        },
        .bars_v => for (0..3) |i| {
            try pen.box(x + @as(f32, @floatFromInt(i)) + 0.03, y, 0.94, 3, r4(0.47), false);
        },
        .bars_h => for (0..3) |i| {
            try pen.box(x, y + @as(f32, @floatFromInt(i)) + 0.03, 3, 0.94, r4(0.47), false);
        },
        .star => {
            const cx = x + 1.5;
            const cy = y + 1.5;
            try pen.poly(&.{
                .{ cx, y - 0.3 }, .{ cx + 0.95, cy - 0.95 }, .{ x + 3.3, cy }, .{ cx + 0.95, cy + 0.95 },
                .{ cx, y + 3.3 }, .{ cx - 0.95, cy + 0.95 }, .{ x - 0.3, cy }, .{ cx - 0.95, cy - 0.95 },
            });
        },
    }
}
