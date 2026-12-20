//! The settings and text a QR's SVG carries in a comment, so the menu can
//! open a QR on the slide again and edit it.

const std = @import("std");
const style = @import("style.zig");
const encode = @import("encode.zig");
const Matrix = encode.Matrix;
const Out = style.Out;
const Config = style.Config;
const Body = style.Body;
const Frame = style.Frame;
const Ball = style.Ball;
const Paint = style.Paint;
const PaintKind = style.PaintKind;
const max_stops = style.max_stops;
const svg = style.svg;

/// The comment a QR's SVG carries, so the menu can open it again with its
/// settings and text: `sharko-qr:1;key=value;...`, the text in hex.
pub const meta_tag = "sharko-qr:1";

pub fn writeMeta(a: std.mem.Allocator, cfg: *const Config, text: []const u8) ![]u8 {
    var o = Out.init(a);
    errdefer o.deinit();
    const w = o.writer();
    try w.print(meta_tag ++ ";b={d};f={d};e={d};g={X:0>8};fc={X:0>8};bc={X:0>8};l={d};m={d};x=", .{
        @intFromEnum(cfg.body),           @intFromEnum(cfg.frame), @intFromEnum(cfg.ball),
        cfg.bg,                           cfg.frame_color,         cfg.ball_color,
        @intFromBool(cfg.eyes_like_body), cfg.margin,
    });
    for (cfg.flips) |fl| try w.print("{d}", .{@as(u8, @intFromBool(fl.h)) | (@as(u8, @intFromBool(fl.v)) << 1)});
    const p = &cfg.paint;
    try w.print(";p={d},{d},{X:0>8}", .{ @intFromEnum(p.kind), @as(i32, @intFromFloat(@round(p.angle))), p.color });
    for (p.stops[0..@min(p.count, max_stops)]) |st| try w.print(",{d}:{X:0>8}", .{ @as(u32, @intFromFloat(@round(std.math.clamp(st.pos, 0, 1) * 1000))), st.color });
    try w.writeAll(";d=");
    for (text) |c| try w.print("{X:0>2}", .{c});
    return o.toOwnedSlice();
}

fn enumOr(comptime E: type, v: []const u8, d: E) E {
    const n = std.fmt.parseInt(u8, v, 10) catch return d;
    return std.meta.intToEnum(E, n) catch d;
}

/// Reads the settings and text a QR's SVG carries into `cfg` and `text`
/// (which the text must fit); null when `source` is not a QR of ours.
pub fn readMeta(source: []const u8, cfg: *Config, text: []u8) ?[]const u8 {
    const at = std.mem.indexOf(u8, source, "<!--" ++ meta_tag) orelse return null;
    const start = at + 4;
    const end = std.mem.indexOfPos(u8, source, start, "-->") orelse return null;
    var c: Config = .{};
    var tn: usize = 0;
    var it = std.mem.splitScalar(u8, source[start..end], ';');
    _ = it.next();
    while (it.next()) |kv| {
        const eq = std.mem.indexOfScalar(u8, kv, '=') orelse continue;
        const k = kv[0..eq];
        const v = kv[eq + 1 ..];
        if (std.mem.eql(u8, k, "b")) c.body = enumOr(Body, v, c.body) else if (std.mem.eql(u8, k, "f")) c.frame = enumOr(Frame, v, c.frame) else if (std.mem.eql(u8, k, "e")) c.ball = enumOr(Ball, v, c.ball) else if (std.mem.eql(u8, k, "g")) c.bg = std.fmt.parseInt(u32, v, 16) catch c.bg else if (std.mem.eql(u8, k, "fc")) c.frame_color = std.fmt.parseInt(u32, v, 16) catch c.frame_color else if (std.mem.eql(u8, k, "bc")) c.ball_color = std.fmt.parseInt(u32, v, 16) catch c.ball_color else if (std.mem.eql(u8, k, "l")) c.eyes_like_body = !std.mem.eql(u8, v, "0") else if (std.mem.eql(u8, k, "m")) c.margin = std.fmt.parseInt(u8, v, 10) catch c.margin else if (std.mem.eql(u8, k, "x")) {
            for (v[0..@min(v.len, 3)], 0..) |ch, i| {
                const bits = ch -% '0';
                c.flips[i] = .{ .h = bits & 1 != 0, .v = bits & 2 != 0 };
            }
        } else if (std.mem.eql(u8, k, "p")) {
            var pi = std.mem.splitScalar(u8, v, ',');
            c.paint.kind = enumOr(PaintKind, pi.next() orelse "", .solid);
            c.paint.angle = @floatFromInt(std.fmt.parseInt(i32, pi.next() orelse "", 10) catch 135);
            c.paint.color = std.fmt.parseInt(u32, pi.next() orelse "", 16) catch 0xFF000000;
            c.paint.count = 0;
            while (pi.next()) |stop| {
                if (c.paint.count >= max_stops) break;
                const colon = std.mem.indexOfScalar(u8, stop, ':') orelse continue;
                const pos = std.fmt.parseInt(u32, stop[0..colon], 10) catch continue;
                const col = std.fmt.parseInt(u32, stop[colon + 1 ..], 16) catch continue;
                c.paint.stops[c.paint.count] = .{ .pos = @as(f32, @floatFromInt(@min(pos, 1000))) / 1000, .color = col };
                c.paint.count += 1;
            }
        } else if (std.mem.eql(u8, k, "d")) {
            var i: usize = 0;
            while (i + 1 < v.len and tn < text.len) : (i += 2) {
                text[tn] = std.fmt.parseInt(u8, v[i .. i + 2], 16) catch return null;
                tn += 1;
            }
        }
    }
    cfg.* = c;
    return text[0..tn];
}

test "a QR's settings and text come back from its SVG" {
    const a = std.testing.allocator;
    var cfg: Config = .{ .body = .liquid, .frame = .leaf, .ball = .dots, .bg = 0x00FFFFFF, .eyes_like_body = false, .frame_color = 0xFF112233, .ball_color = 0xFF445566 };
    cfg.paint = Paint.two(.radial, 0xFF939393, 0xFF0277BD, 45);
    cfg.flips = .{ .{}, .{ .h = true }, .{ .h = true, .v = true } };
    const meta = try writeMeta(a, &cfg, "https://ñ.cl/a;b=c-->");
    defer a.free(meta);
    try std.testing.expect(std.mem.indexOf(u8, meta, "--") == null);
    var m: Matrix = .{};
    try encode.encode(&m, "x", .{});
    const src = try svg(a, &m, &cfg, meta);
    defer a.free(src);
    var back: Config = .{};
    var buf: [64]u8 = undefined;
    const text = readMeta(src, &back, &buf).?;
    try std.testing.expectEqualStrings("https://ñ.cl/a;b=c-->", text);
    try std.testing.expectEqual(cfg.body, back.body);
    try std.testing.expectEqual(cfg.frame, back.frame);
    try std.testing.expectEqual(cfg.ball, back.ball);
    try std.testing.expectEqual(cfg.bg, back.bg);
    try std.testing.expectEqual(cfg.eyes_like_body, back.eyes_like_body);
    try std.testing.expectEqual(cfg.ball_color, back.ball_color);
    try std.testing.expectEqual(cfg.flips[2].v, back.flips[2].v);
    try std.testing.expectEqual(cfg.flips[1].h, back.flips[1].h);
    try std.testing.expectEqual(cfg.paint.kind, back.paint.kind);
    try std.testing.expectEqual(@as(u8, 2), back.paint.count);
    try std.testing.expectEqual(@as(u32, 0xFF0277BD), back.paint.stops[1].color);
    try std.testing.expectEqual(@as(?[]const u8, null), readMeta("<svg/>", &back, &buf));
}
