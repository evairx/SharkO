const std = @import("std");

/// Pictures larger than this on their long side are scaled down before the
/// cut, so a generated picture never costs more than a few megabytes.
pub const max_side: u32 = 2048;

/// A picture as straight (not premultiplied) RGBA rows, owned by the caller.
pub const Image = struct {
    w: u32,
    h: u32,
    rgba: []u8,
};

/// The part of the picture that keeps something visible after the cut.
pub const Box = struct {
    x: u32,
    y: u32,
    w: u32,
    h: u32,
};

/// How far (0 to 255, the root mean square of the three channel
/// differences) a color may be from the backdrop color: up to `clear` it
/// becomes fully transparent, from `solid` on it stays opaque, and between
/// the two it fades, which keeps soft, anti-aliased edges.
pub const Options = struct {
    clear: u8 = 24,
    solid: u8 = 64,
    /// At least this share of the border must be the backdrop color, or the
    /// picture has no flat backdrop and is left as it is.
    border_share: f32 = 0.6,
    /// At least this share of the picture must go, or nothing is cut.
    min_removed: f32 = 0.01,
};

const background: u8 = 1;
const kept: u8 = 2;

/// Makes the flat backdrop of `img` transparent in place: the color most of
/// the border shares, and everything of that color reached from the border
/// or enclosed in large patches (the hole of a ring, the space between an
/// arm and a body). Edge pixels get partial transparency and lose the
/// backdrop's tint. Returns the box that still holds something, or null
/// when the picture has no flat backdrop, is already transparent at its
/// border, or would lose almost nothing or everything; then `img` is
/// unchanged.
pub fn cut(a: std.mem.Allocator, img: Image, opt: Options) !?Box {
    if (img.w < 8 or img.h < 8) return null;
    const count = @as(usize, img.w) * img.h;
    if (img.rgba.len < count * 4) return null;
    if (transparentBorder(img)) return null;
    const key = backdrop(img);
    const dist = try a.alloc(u8, count);
    defer a.free(dist);
    for (dist, 0..) |*d, i| d.* = distance(img.rgba[i * 4 ..][0..3], key);
    if (borderShare(img, dist, opt.solid) < opt.border_share) return null;

    const alpha = try a.alloc(u8, count);
    defer a.free(alpha);
    @memset(alpha, 255);
    const mark = try a.alloc(u8, count);
    defer a.free(mark);
    @memset(mark, 0);
    const queue = try a.alloc(u32, count);
    defer a.free(queue);

    const grow = midpoint(opt);
    var len: usize = 0;
    for (0..img.w) |x| {
        len = seed(dist, mark, alpha, queue, len, @intCast(x), opt, grow);
        len = seed(dist, mark, alpha, queue, len, @intCast(x + (img.h - 1) * @as(usize, img.w)), opt, grow);
    }
    for (1..img.h - 1) |y| {
        len = seed(dist, mark, alpha, queue, len, @intCast(y * img.w), opt, grow);
        len = seed(dist, mark, alpha, queue, len, @intCast(y * img.w + img.w - 1), opt, grow);
    }
    flood(img, dist, mark, alpha, queue, len, opt, grow);
    try clearHoles(a, img, dist, mark, alpha, queue, opt);
    soften(img, dist, mark, alpha, queue, key, opt);

    var removed: usize = 0;
    for (alpha) |v| removed += @intFromBool(v == 0);
    const share = @as(f32, @floatFromInt(removed)) / @as(f32, @floatFromInt(count));
    if (share < opt.min_removed or removed == count) return null;
    const box = bounds(img, alpha) orelse return null;
    apply(img, alpha, key);
    return box;
}

/// The rows of `box` as a new RGBA buffer owned by `a`.
pub fn crop(a: std.mem.Allocator, img: Image, box: Box) ![]u8 {
    const row = @as(usize, box.w) * 4;
    const out = try a.alloc(u8, row * box.h);
    for (0..box.h) |r| {
        const from = ((box.y + r) * @as(usize, img.w) + box.x) * 4;
        @memcpy(out[r * row ..][0..row], img.rgba[from..][0..row]);
    }
    return out;
}

/// Turns premultiplied BGRA (what GDI+ decodes) into straight RGBA, in place.
pub fn fromPremultipliedBgra(px: []u8) void {
    var i: usize = 0;
    while (i + 3 < px.len) : (i += 4) {
        std.mem.swap(u8, &px[i], &px[i + 2]);
        const al: u32 = px[i + 3];
        if (al == 0 or al == 255) continue;
        for (px[i .. i + 3]) |*c| c.* = @intCast(@min(255, (@as(u32, c.*) * 255 + al / 2) / al));
    }
}

fn midpoint(opt: Options) u8 {
    return @intCast((@as(u16, opt.clear) + opt.solid) / 2);
}

fn distance(c: *const [3]u8, key: [3]u8) u8 {
    var sum: u32 = 0;
    for (0..3) |i| {
        const d = @as(i32, c[i]) - key[i];
        sum += @intCast(d * d);
    }
    const rms = @sqrt(@as(f32, @floatFromInt(sum)) / 3);
    return @intFromFloat(@min(255, @round(rms)));
}

fn alphaOf(d: u8, opt: Options) u8 {
    if (d <= opt.clear) return 0;
    if (d >= opt.solid) return 255;
    const t = @as(f32, @floatFromInt(d - opt.clear)) / @as(f32, @floatFromInt(opt.solid - opt.clear));
    return @intFromFloat(@round(t * 255));
}

fn borderIndex(img: Image, n: usize) usize {
    const w: usize = img.w;
    const h: usize = img.h;
    if (n < w) return n;
    if (n < 2 * w) return (h - 1) * w + (n - w);
    const k = n - 2 * w;
    const y = 1 + k / 2;
    return if (k % 2 == 0) y * w else y * w + w - 1;
}

fn borderCount(img: Image) usize {
    return 2 * @as(usize, img.w) + 2 * (@as(usize, img.h) - 2);
}

fn transparentBorder(img: Image) bool {
    for (0..borderCount(img)) |n| {
        if (img.rgba[borderIndex(img, n) * 4 + 3] < 250) return true;
    }
    return false;
}

fn backdrop(img: Image) [3]u8 {
    var hist = [_][256]u32{[_]u32{0} ** 256} ** 3;
    const n = borderCount(img);
    for (0..n) |k| {
        const p = borderIndex(img, k) * 4;
        for (0..3) |c| hist[c][img.rgba[p + c]] += 1;
    }
    var key: [3]u8 = undefined;
    for (0..3) |c| {
        var seen: usize = 0;
        for (hist[c], 0..) |v, i| {
            seen += v;
            if (seen * 2 >= n) {
                key[c] = @intCast(i);
                break;
            }
        }
    }
    return key;
}

fn borderShare(img: Image, dist: []const u8, solid: u8) f32 {
    const n = borderCount(img);
    var near: usize = 0;
    for (0..n) |k| near += @intFromBool(dist[borderIndex(img, k)] < solid);
    return @as(f32, @floatFromInt(near)) / @as(f32, @floatFromInt(n));
}

fn seed(dist: []const u8, mark: []u8, alpha: []u8, queue: []u32, len: usize, p: u32, opt: Options, grow: u8) usize {
    if (mark[p] != 0 or dist[p] >= opt.solid) return len;
    mark[p] = background;
    alpha[p] = alphaOf(dist[p], opt);
    if (dist[p] >= grow) return len;
    queue[len] = p;
    return len + 1;
}

fn flood(img: Image, dist: []const u8, mark: []u8, alpha: []u8, queue: []u32, start: usize, opt: Options, grow: u8) void {
    var head: usize = 0;
    var len = start;
    while (head < len) : (head += 1) {
        const p = queue[head];
        const x = p % img.w;
        const y = p / img.w;
        if (x > 0) len = seed(dist, mark, alpha, queue, len, p - 1, opt, grow);
        if (x + 1 < img.w) len = seed(dist, mark, alpha, queue, len, p + 1, opt, grow);
        if (y > 0) len = seed(dist, mark, alpha, queue, len, p - img.w, opt, grow);
        if (y + 1 < img.h) len = seed(dist, mark, alpha, queue, len, p + img.w, opt, grow);
    }
}

fn clearHoles(a: std.mem.Allocator, img: Image, dist: []const u8, mark: []u8, alpha: []u8, queue: []u32, opt: Options) !void {
    const count = dist.len;
    const min_hole = @max(64, count / 500);
    const part = try a.alloc(u32, count);
    defer a.free(part);
    for (0..count) |start| {
        if (mark[start] != 0 or dist[start] > opt.clear) continue;
        var len: usize = 1;
        part[0] = @intCast(start);
        mark[start] = kept;
        var head: usize = 0;
        while (head < len) : (head += 1) {
            const p = part[head];
            const x = p % img.w;
            const y = p / img.w;
            const next = [4]?u32{
                if (x > 0) p - 1 else null,
                if (x + 1 < img.w) p + 1 else null,
                if (y > 0) p - img.w else null,
                if (y + 1 < img.h) p + img.w else null,
            };
            for (next) |maybe| {
                const q = maybe orelse continue;
                if (mark[q] != 0 or dist[q] > opt.clear) continue;
                mark[q] = kept;
                part[len] = q;
                len += 1;
            }
        }
        if (len < min_hole) continue;
        for (part[0..len]) |p| {
            mark[p] = 0;
        }
        var qlen: usize = 0;
        for (part[0..len]) |p| qlen = seed(dist, mark, alpha, queue, qlen, p, opt, midpoint(opt));
        flood(img, dist, mark, alpha, queue, qlen, opt, midpoint(opt));
    }
}

const band: u8 = 2;
const reach: usize = 3;

/// Rebuilds the transparency of the pixels next to the cut: each is read as
/// a mix of the backdrop and the most distinct solid color around it, so a
/// blurred edge fades in step with its mix instead of keeping a pale halo.
fn soften(img: Image, dist: []const u8, mark: []u8, alpha: []u8, queue: []u32, key: [3]u8, opt: Options) void {
    @memset(mark, 0);
    var len: usize = 0;
    for (0..alpha.len) |p| {
        if (alpha[p] != 0 or !touches(img, alpha, @intCast(p))) continue;
        mark[p] = 1;
        queue[len] = @intCast(p);
        len += 1;
    }
    const sources = len;
    var head: usize = 0;
    while (head < len) : (head += 1) {
        const p = queue[head];
        if (mark[p] > band) continue;
        const x = p % img.w;
        const y = p / img.w;
        const next = [4]?u32{
            if (x > 0) p - 1 else null,
            if (x + 1 < img.w) p + 1 else null,
            if (y > 0) p - img.w else null,
            if (y + 1 < img.h) p + img.w else null,
        };
        for (next) |maybe| {
            const q = maybe orelse continue;
            if (alpha[q] == 0 or mark[q] != 0) continue;
            mark[q] = mark[p] + 1;
            queue[len] = q;
            len += 1;
        }
    }
    for (queue[sources..len]) |p| {
        const solid = inside(img, dist, mark, p) orelse continue;
        if (dist[solid] < opt.solid) continue;
        const c = img.rgba[p * 4 ..][0..3];
        const f = img.rgba[solid * 4 ..][0..3];
        var dot: f32 = 0;
        var len2: f32 = 0;
        for (0..3) |i| {
            const fv = @as(f32, @floatFromInt(f[i])) - @as(f32, @floatFromInt(key[i]));
            const cv = @as(f32, @floatFromInt(c[i])) - @as(f32, @floatFromInt(key[i]));
            dot += fv * cv;
            len2 += fv * fv;
        }
        const t = std.math.clamp(dot / len2, 0, 1);
        alpha[p] = if (t > 0.98) 255 else @intFromFloat(@round(t * 255));
    }
}

fn touches(img: Image, alpha: []const u8, p: u32) bool {
    const x = p % img.w;
    const y = p / img.w;
    if (x > 0 and alpha[p - 1] != 0) return true;
    if (x + 1 < img.w and alpha[p + 1] != 0) return true;
    if (y > 0 and alpha[p - img.w] != 0) return true;
    if (y + 1 < img.h and alpha[p + img.w] != 0) return true;
    return false;
}

/// The pixel farthest from the backdrop among the solid ones (away from the
/// cut) within `reach` of `p`.
fn inside(img: Image, dist: []const u8, mark: []const u8, p: u32) ?u32 {
    const x: usize = p % img.w;
    const y: usize = p / img.w;
    var best: ?u32 = null;
    var y2 = y -| reach;
    while (y2 <= @min(y + reach, img.h - 1)) : (y2 += 1) {
        var x2 = x -| reach;
        while (x2 <= @min(x + reach, img.w - 1)) : (x2 += 1) {
            const q: u32 = @intCast(y2 * img.w + x2);
            if (mark[q] != 0) continue;
            if (best == null or dist[q] > dist[best.?]) best = q;
        }
    }
    return best;
}

fn bounds(img: Image, alpha: []const u8) ?Box {
    var x0: u32 = img.w;
    var y0: u32 = img.h;
    var x1: u32 = 0;
    var y1: u32 = 0;
    for (0..img.h) |y| {
        for (0..img.w) |x| {
            if (alpha[y * img.w + x] == 0) continue;
            x0 = @min(x0, @as(u32, @intCast(x)));
            y0 = @min(y0, @as(u32, @intCast(y)));
            x1 = @max(x1, @as(u32, @intCast(x)));
            y1 = @max(y1, @as(u32, @intCast(y)));
        }
    }
    if (x1 < x0) return null;
    return .{ .x = x0, .y = y0, .w = x1 - x0 + 1, .h = y1 - y0 + 1 };
}

fn apply(img: Image, alpha: []const u8, key: [3]u8) void {
    for (alpha, 0..) |al, i| {
        const px = img.rgba[i * 4 ..][0..4];
        px[3] = al;
        if (al == 255) continue;
        if (al == 0) {
            @memset(px[0..3], 0);
            continue;
        }
        const t = @as(f32, @floatFromInt(al)) / 255;
        for (0..3) |c| {
            const mixed = @as(f32, @floatFromInt(px[c]));
            const back = @as(f32, @floatFromInt(key[c]));
            const fore = (mixed - (1 - t) * back) / t;
            px[c] = @intFromFloat(std.math.clamp(@round(fore), 0, 255));
        }
    }
}

fn fill(img: Image, c: [4]u8) void {
    var i: usize = 0;
    while (i < img.rgba.len) : (i += 4) @memcpy(img.rgba[i..][0..4], &c);
}

fn put(img: Image, x: usize, y: usize, c: [4]u8) void {
    @memcpy(img.rgba[(y * img.w + x) * 4 ..][0..4], &c);
}

fn at(img: Image, x: usize, y: usize) [4]u8 {
    return img.rgba[(y * img.w + x) * 4 ..][0..4].*;
}

fn testImage(a: std.mem.Allocator, w: u32, h: u32) !Image {
    return .{ .w = w, .h = h, .rgba = try a.alloc(u8, @as(usize, w) * h * 4) };
}

test "a red disc on a noisy white backdrop keeps only the disc" {
    const a = std.testing.allocator;
    const img = try testImage(a, 64, 48);
    defer a.free(img.rgba);
    var prng = std.Random.DefaultPrng.init(7);
    const rnd = prng.random();
    for (0..img.h) |y| {
        for (0..img.w) |x| {
            const dx = @as(f32, @floatFromInt(x)) - 32;
            const dy = @as(f32, @floatFromInt(y)) - 24;
            if (dx * dx + dy * dy <= 144) {
                put(img, x, y, .{ 220, 30, 40, 255 });
            } else {
                const v: u8 = 255 - rnd.intRangeAtMost(u8, 0, 9);
                put(img, x, y, .{ v, v, @max(v, 250), 255 });
            }
        }
    }
    const box = (try cut(a, img, .{})).?;
    try std.testing.expectEqual(@as(u8, 0), at(img, 1, 1)[3]);
    try std.testing.expectEqual(@as(u8, 0), at(img, 62, 46)[3]);
    try std.testing.expectEqual([4]u8{ 220, 30, 40, 255 }, at(img, 32, 24));
    try std.testing.expect(box.x >= 19 and box.x <= 21);
    try std.testing.expect(box.w >= 23 and box.w <= 26);
    try std.testing.expect(box.y >= 11 and box.y <= 13);
}

test "an edge pixel mixed with the backdrop fades and loses the backdrop's tint" {
    const a = std.testing.allocator;
    const img = try testImage(a, 16, 16);
    defer a.free(img.rgba);
    fill(img, .{ 255, 255, 255, 255 });
    for (4..12) |y| for (4..12) |x| put(img, x, y, .{ 0, 0, 200, 255 });
    put(img, 3, 7, .{ 128, 128, 228, 255 });
    _ = (try cut(a, img, .{})).?;
    const edge = at(img, 3, 7);
    try std.testing.expect(edge[3] > 110 and edge[3] < 145);
    try std.testing.expect(edge[0] < 8 and edge[1] < 8 and edge[2] > 190);
    try std.testing.expectEqual([4]u8{ 0, 0, 200, 255 }, at(img, 4, 7));
    try std.testing.expectEqual([4]u8{ 0, 0, 200, 255 }, at(img, 8, 8));
}

test "a large enclosed patch of the backdrop goes, a small one stays" {
    const a = std.testing.allocator;
    const img = try testImage(a, 120, 120);
    defer a.free(img.rgba);
    fill(img, .{ 0, 0, 0, 255 });
    for (20..100) |y| for (20..100) |x| put(img, x, y, .{ 250, 200, 0, 255 });
    for (40..80) |y| for (40..80) |x| put(img, x, y, .{ 0, 0, 0, 255 });
    for (24..27) |y| for (24..27) |x| put(img, x, y, .{ 0, 0, 0, 255 });
    _ = (try cut(a, img, .{})).?;
    try std.testing.expectEqual(@as(u8, 0), at(img, 60, 60)[3]);
    try std.testing.expectEqual(@as(u8, 255), at(img, 25, 25)[3]);
    try std.testing.expectEqual(@as(u8, 255), at(img, 30, 30)[3]);
}

test "a photo with no flat backdrop is left as it is" {
    const a = std.testing.allocator;
    const img = try testImage(a, 32, 32);
    defer a.free(img.rgba);
    for (0..img.h) |y| for (0..img.w) |x| put(img, x, y, .{ @intCast(x * 8), @intCast(y * 8), 90, 255 });
    const before = try a.dupe(u8, img.rgba);
    defer a.free(before);
    try std.testing.expect((try cut(a, img, .{})) == null);
    try std.testing.expectEqualSlices(u8, before, img.rgba);
}

test "a picture already transparent at its border is left as it is" {
    const a = std.testing.allocator;
    const img = try testImage(a, 16, 16);
    defer a.free(img.rgba);
    fill(img, .{ 255, 255, 255, 0 });
    for (4..12) |y| for (4..12) |x| put(img, x, y, .{ 10, 10, 10, 255 });
    try std.testing.expect((try cut(a, img, .{})) == null);
}

test "crop copies the box and premultiplied BGRA turns straight RGBA" {
    const a = std.testing.allocator;
    const img = try testImage(a, 4, 3);
    defer a.free(img.rgba);
    for (0..3) |y| for (0..4) |x| put(img, x, y, .{ @intCast(x), @intCast(y), 0, 255 });
    const out = try crop(a, img, .{ .x = 1, .y = 1, .w = 2, .h = 2 });
    defer a.free(out);
    try std.testing.expectEqualSlices(u8, &.{ 1, 1, 0, 255, 2, 1, 0, 255, 1, 2, 0, 255, 2, 2, 0, 255 }, out);
    var px = [_]u8{ 50, 25, 100, 128 };
    fromPremultipliedBgra(&px);
    try std.testing.expectEqualSlices(u8, &.{ 199, 50, 100, 128 }, &px);
}
