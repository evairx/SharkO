const std = @import("std");
const r = @import("../../renderer.zig");
const raster = @import("../../raster.zig");

const ReferenceEdgeGlow = struct {
    fn smoothstep(edge0: f32, edge1: f32, value: f32) f32 {
        const t = std.math.clamp((value - edge0) / (edge1 - edge0), 0, 1);
        return t * t * (3 - 2 * t);
    }

    fn mul255(a: u32, b: u32) u32 {
        const t = a * b + 128;
        return (t + (t >> 8)) >> 8;
    }

    fn blend(dst: *u32, sr: u32, sg: u32, sb: u32, sa: u32) void {
        if (sa >= 255) {
            dst.* = sr << 16 | sg << 8 | sb;
            return;
        }
        if (sa == 0 and (sr | sg | sb) == 0) return;
        const ia = 255 - sa;
        const d = dst.*;
        const rr: u32 = @min(sr + mul255((d >> 16) & 255, ia), 255);
        const gg: u32 = @min(sg + mul255((d >> 8) & 255, ia), 255);
        const bb: u32 = @min(sb + mul255(d & 255, ia), 255);
        dst.* = rr << 16 | gg << 8 | bb;
    }

    fn paint(px: []u32, stride: usize, w: i32, h: i32, v: []const f32) void {
        const x0 = v[0];
        const y0 = v[1];
        const ix0 = @max(@as(i32, @intFromFloat(@ceil(x0 - 0.5))), 0);
        const iy0 = @max(@as(i32, @intFromFloat(@ceil(y0 - 0.5))), 0);
        const ix1 = @min(@as(i32, @intFromFloat(@ceil(v[2] - 0.5))), w);
        const iy1 = @min(@as(i32, @intFromFloat(@ceil(v[3] - 0.5))), h);
        const bx = (v[6] - v[4]) / (v[2] - x0);
        const by = (v[7] - v[5]) / (v[3] - y0);
        const hw = v[8];
        const hh = v[9];
        var y = iy0;
        while (y < iy1) : (y += 1) {
            const local_y = v[5] + (@as(f32, @floatFromInt(y)) + 0.5 - y0) * by;
            var x = ix0;
            while (x < ix1) : (x += 1) {
                const local_x = v[4] + (@as(f32, @floatFromInt(x)) + 0.5 - x0) * bx;
                const radius = if (local_y < 0)
                    (if (local_x < 0) v[12] else v[13])
                else
                    (if (local_x < 0) v[15] else v[14]);
                const qx = @abs(local_x) - hw + radius;
                const qy = @abs(local_y) - hh + radius;
                const ox = @max(qx, 0);
                const oy = @max(qy, 0);
                const distance = @sqrt(ox * ox + oy * oy) + @min(@max(qx, qy), 0) - radius;
                const radial_x = local_x / @max(hw, 1);
                const radial_y = local_y / @max(hh, 1);
                const radial_len = @sqrt(@max(radial_x * radial_x + radial_y * radial_y, 0.0001));
                const direction = (radial_x * v[20] + radial_y * v[21]) / radial_len;
                const core = smoothstep(v[22], 1, direction);
                const halo = smoothstep(0.78, 1, direction);
                const ring = 1 - smoothstep(0, @max(v[10], 0.5), @abs(distance));
                const opacity = (0.72 * core + 0.22 * halo) * ring * v[23];
                if (opacity <= 0) continue;
                blend(&px[@as(usize, @intCast(y)) * stride + @as(usize, @intCast(x))], raster.u8v(v[16] * opacity), raster.u8v(v[17] * opacity), raster.u8v(v[18] * opacity), raster.u8v(v[19] * opacity));
            }
        }
    }
};

test "edge glow skips only the dark interior: bit-identical to evaluating every pixel" {
    const a = std.testing.allocator;
    const W: i32 = 720;
    const H: i32 = 220;
    const n: usize = @intCast(W * H);
    const background = try a.alloc(u32, n);
    defer a.free(background);
    const got = try a.alloc(u32, n);
    defer a.free(got);
    const want = try a.alloc(u32, n);
    defer a.free(want);

    const Case = struct { x: f32, y: f32, w: f32, h: f32, radii: r.Radii, angle: f32, ring: f32, strength: f32 };
    const cases = [_]Case{
        .{ .x = 10, .y = 10, .w = 80, .h = 60, .radii = .{ .tl = 12, .tr = 12, .br = 12, .bl = 12 }, .angle = 0, .ring = 2.5, .strength = 1 },
        .{ .x = 40, .y = 30, .w = 630, .h = 126, .radii = .{ .tl = 18, .tr = 18, .br = 18, .bl = 18 }, .angle = 2.2, .ring = 14, .strength = 0.26 },
        .{ .x = 40, .y = 30, .w = 630, .h = 126, .radii = .{ .tl = 18, .tr = 18, .br = 18, .bl = 18 }, .angle = 4.1, .ring = 2.5, .strength = 1 },
        .{ .x = 25.3, .y = 17.7, .w = 600.6, .h = 150.2, .radii = .{ .tl = 6, .tr = 30, .br = 0, .bl = 18 }, .angle = 5.5, .ring = 14, .strength = 0.6 },
        .{ .x = 100.5, .y = 60.25, .w = 300, .h = 40, .radii = .{ .tl = 20, .tr = 20, .br = 20, .bl = 20 }, .angle = 1.3, .ring = 0.2, .strength = 0.8 },
        .{ .x = -50, .y = -20, .w = 800, .h = 260, .radii = .{ .tl = 40, .tr = 40, .br = 40, .bl = 40 }, .angle = 3.0, .ring = 14, .strength = 1 },
    };

    var rs = raster.Raster.init(a);
    defer rs.deinit();
    var rr = r.Renderer.init(a);
    defer rr.deinit();
    const clip = [_]raster.irect{.{ .x0 = 0, .y0 = 0, .x1 = W, .y1 = H }};

    for (cases) |c| {
        rs.setTarget(background, W, H, W);
        rr.begin(W, H, 1);
        rr.clearColor(.{ .r = 0.02, .g = 0.05, .b = 0.1, .a = 1 });
        rr.linearGradient(0, 0, @floatFromInt(W), @floatFromInt(H), .{}, .{ .r = 0.05, .g = 0.1, .b = 0.2, .a = 1 }, .{ .r = 0.3, .g = 0.2, .b = 0.1, .a = 1 }, 0.4);
        rr.flush();
        rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);
        @memcpy(want, background);

        rs.setTarget(got, W, H, W);
        rr.begin(W, H, 1);
        rr.clearColor(.{ .r = 0.02, .g = 0.05, .b = 0.1, .a = 1 });
        rr.linearGradient(0, 0, @floatFromInt(W), @floatFromInt(H), .{}, .{ .r = 0.05, .g = 0.1, .b = 0.2, .a = 1 }, .{ .r = 0.3, .g = 0.2, .b = 0.1, .a = 1 }, 0.4);
        rr.edgeGlow(c.x, c.y, c.w, c.h, c.radii, c.angle, c.ring, c.strength);
        rr.flush();
        rs.frame(rr.clear, rr.verts.items, rr.ops.items, rr.stage.items, &clip);

        const glow_quad = rr.verts.items[rr.verts.items.len - r.floats_per_quad ..];
        ReferenceEdgeGlow.paint(want, @intCast(W), W, H, glow_quad);
        try std.testing.expectEqualSlices(u32, want, got);
    }
}
