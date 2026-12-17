const std = @import("std");
const shark_outline = @import("../shark_outline.zig");
const max_pieces = shark_outline.max_pieces;
const Silhouette = shark_outline.Silhouette;
const lessXY = shark_outline.lessXY;

pub const Clip = struct { x0: i32, y0: i32, x1: i32, y1: i32 };
const sub_rows = 4;

pub fn bounds(s: *const Silhouette, dx: f32, dy: f32, clip: Clip) ?Clip {
    if (s.n == 0) return null;
    const b = Clip{
        .x0 = @max(clip.x0, toPixel(@floor(s.x0 + dx))),
        .y0 = @max(clip.y0, toPixel(@floor(s.y0 + dy))),
        .x1 = @min(clip.x1, toPixel(@ceil(s.x1 + dx))),
        .y1 = @min(clip.y1, toPixel(@ceil(s.y1 + dy))),
    };
    return if (b.x0 < b.x1 and b.y0 < b.y1) b else null;
}

fn toPixel(v: f32) i32 {
    return @intFromFloat(std.math.clamp(v, -1_000_000.0, 1_000_000.0));
}

pub fn cover(s: *const Silhouette, dx: f32, dy: f32, clip: Clip, scratch: []f32, sink: anytype) void {
    const b = bounds(s, dx, dy, clip) orelse return;
    if (scratch.len == 0) return;
    const strip: i32 = @intCast(@min(scratch.len, 1 << 20));
    var spans: [max_pieces][2]f32 = undefined;
    var x0 = b.x0;
    while (x0 < b.x1) : (x0 += strip) {
        const cov = scratch[0..@intCast(@min(strip, b.x1 - x0))];
        const left: f32 = @floatFromInt(x0);
        var y = b.y0;
        while (y < b.y1) : (y += 1) {
            @memset(cov, 0);
            var any = false;
            for (0..sub_rows) |k| {
                const sy = @as(f32, @floatFromInt(y)) + (@as(f32, @floatFromInt(k)) + 0.5) / sub_rows - dy;
                var n: usize = 0;
                for (s.pieces[0..s.n]) |*pc| {
                    if (sy < pc.y0 or sy >= pc.y1) continue;
                    const span = pc.across(sy) orelse continue;
                    spans[n] = .{ span[0] + dx - left, span[1] + dx - left };
                    n += 1;
                }
                if (n == 0) continue;
                any = true;
                std.sort.insertion([2]f32, spans[0..n], {}, lessXY);
                var run = spans[0];
                for (spans[1..n]) |sp| {
                    if (sp[0] <= run[1]) {
                        run[1] = @max(run[1], sp[1]);
                    } else {
                        addSpan(cov, run[0], run[1]);
                        run = sp;
                    }
                }
                addSpan(cov, run[0], run[1]);
            }
            if (any) sink.row(y, x0, cov);
        }
    }
}

fn addSpan(cov: []f32, l_raw: f32, r_raw: f32) void {
    const w: f32 = 1.0 / @as(f32, sub_rows);
    const len: f32 = @floatFromInt(cov.len);
    const l = @max(l_raw, 0);
    const r = @min(r_raw, len);
    if (!(r > l)) return;
    const il: usize = @intFromFloat(l);
    const ir: usize = @intFromFloat(r);
    if (il == ir) {
        cov[il] += (r - l) * w;
        return;
    }
    cov[il] += (@as(f32, @floatFromInt(il + 1)) - l) * w;
    for (cov[il + 1 .. ir]) |*c| c.* += w;
    if (ir < cov.len) cov[ir] += (r - @as(f32, @floatFromInt(ir))) * w;
}

pub fn shade(c: [4]f32, cov: f32) [4]u8 {
    return .{ unit8(c[0] * cov), unit8(c[1] * cov), unit8(c[2] * cov), unit8(c[3] * cov) };
}

fn unit8(f: f32) u8 {
    if (!(f > 0)) return 0;
    if (f >= 1) return 255;
    return @intFromFloat(f * 255 + 0.5);
}

pub fn waterColorAt(v_raw: f32) [3]f32 {
    const v = std.math.clamp(v_raw, 0.0, 1.0);
    const top = [3]f32{ 0.056, 0.335, 0.525 };
    const mid = [3]f32{ 0.022, 0.155, 0.285 };
    const bot = [3]f32{ 0.008, 0.054, 0.120 };
    const glow = @exp(-v * 3.4);
    var c: [3]f32 = undefined;
    for (0..3) |i| {
        c[i] = if (v < 0.44) mix(top[i], mid[i], smooth01(v / 0.44)) else mix(mid[i], bot[i], smooth01((v - 0.44) / 0.56));
    }
    return .{ c[0] + 0.040 * glow, c[1] + 0.20 * glow, c[2] + 0.30 * glow };
}

pub fn mix(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

fn smooth01(x_raw: f32) f32 {
    const x = std.math.clamp(x_raw, 0.0, 1.0);
    return x * x * (3.0 - 2.0 * x);
}
