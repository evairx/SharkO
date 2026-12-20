//! QR Code encoder (ISO/IEC 18004, Model 2), written from the public
//! standard: byte mode (UTF-8), versions 1 to 40, the four error correction
//! levels, Reed-Solomon over GF(256) and the eight masks with the
//! standard's penalty rules. No allocation: the matrix is a fixed array.

const std = @import("std");

pub const max_version: u8 = 40;
pub const max_size: usize = 17 + 4 * max_version;
/// Bytes byte mode holds at version 40, level L.
pub const max_bytes: usize = 2953;

pub const Ecc = enum(u2) {
    low,
    medium,
    quartile,
    high,

    fn formatBits(self: Ecc) u32 {
        return switch (self) {
            .low => 1,
            .medium => 0,
            .quartile => 3,
            .high => 2,
        };
    }
};

pub const Error = error{TooLong};

/// A finished symbol: `size` x `size` modules, `true` is dark.
pub const Matrix = struct {
    size: usize = 0,
    version: u8 = 0,
    ecc: Ecc = .medium,
    mask: u3 = 0,
    dark: [max_size][max_size]bool = undefined,
    func: [max_size][max_size]bool = undefined,

    pub fn get(self: *const Matrix, x: usize, y: usize) bool {
        return x < self.size and y < self.size and self.dark[y][x];
    }

    /// Inside one of the three 7x7 finder patterns (the "eyes").
    pub fn inEye(self: *const Matrix, x: usize, y: usize) bool {
        const n = self.size;
        if (y < 7 and x < 7) return true;
        if (y < 7 and x + 7 >= n) return true;
        if (x < 7 and y + 7 >= n) return true;
        return false;
    }

    fn set(self: *Matrix, x: usize, y: usize, v: bool) void {
        self.dark[y][x] = v;
    }

    fn setFn(self: *Matrix, x: usize, y: usize, v: bool) void {
        self.dark[y][x] = v;
        self.func[y][x] = true;
    }
};

const ecc_per_block = [4][41]i8{
    .{ -1, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28, 28, 28, 30, 30, 26, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30 },
    .{ -1, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26, 26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28 },
    .{ -1, 13, 22, 18, 26, 18, 24, 18, 22, 20, 24, 28, 26, 24, 20, 30, 24, 28, 28, 26, 30, 28, 30, 30, 30, 30, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30 },
    .{ -1, 17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24, 30, 28, 28, 26, 28, 30, 24, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30 },
};

const num_blocks = [4][41]i8{
    .{ -1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8, 8, 9, 9, 10, 12, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19, 20, 21, 22, 24, 25 },
    .{ -1, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16, 17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49 },
    .{ -1, 1, 1, 2, 2, 4, 4, 6, 6, 8, 8, 8, 10, 12, 16, 12, 17, 16, 18, 21, 20, 23, 23, 25, 27, 29, 34, 34, 35, 38, 40, 43, 45, 48, 51, 53, 56, 59, 62, 65, 68 },
    .{ -1, 1, 1, 2, 4, 4, 4, 5, 6, 8, 8, 11, 11, 16, 16, 18, 16, 19, 21, 25, 25, 25, 34, 30, 32, 35, 37, 40, 42, 45, 48, 51, 54, 57, 60, 63, 66, 70, 74, 77, 81 },
};

fn rawDataModules(ver: usize) usize {
    var r: usize = (16 * ver + 128) * ver + 64;
    if (ver >= 2) {
        const n = ver / 7 + 2;
        r -= (25 * n - 10) * n - 55;
        if (ver >= 7) r -= 36;
    }
    return r;
}

fn dataCodewords(ver: usize, ecc: Ecc) usize {
    const e = @intFromEnum(ecc);
    const per: usize = @intCast(ecc_per_block[e][ver]);
    const blocks: usize = @intCast(num_blocks[e][ver]);
    return rawDataModules(ver) / 8 - per * blocks;
}

fn countBits(ver: usize) usize {
    return if (ver <= 9) 8 else 16;
}

/// Bits a byte-mode segment of `len` bytes takes at `ver`.
fn segmentBits(ver: usize, len: usize) usize {
    return 4 + countBits(ver) + 8 * len;
}

/// The smallest version that holds `data` at `ecc`, if any.
pub fn fitVersion(len: usize, ecc: Ecc) ?u8 {
    var v: usize = 1;
    while (v <= max_version) : (v += 1) {
        if (segmentBits(v, len) <= dataCodewords(v, ecc) * 8) return @intCast(v);
    }
    return null;
}

const BitBuf = struct {
    bytes: [3706]u8 = undefined,
    len: usize = 0,

    fn put(self: *BitBuf, val: u32, n: usize) void {
        var i: usize = n;
        while (i > 0) {
            i -= 1;
            const bit: u8 = @intCast((val >> @intCast(i)) & 1);
            if (self.len % 8 == 0) self.bytes[self.len / 8] = 0;
            self.bytes[self.len / 8] |= bit << @intCast(7 - self.len % 8);
            self.len += 1;
        }
    }
};

fn gfMul(x: u8, y: u8) u8 {
    var z: u32 = 0;
    var i: i32 = 7;
    while (i >= 0) : (i -= 1) {
        z = (z << 1) ^ ((z >> 7) * 0x11D);
        z ^= ((@as(u32, y) >> @intCast(i)) & 1) * x;
    }
    return @intCast(z & 0xFF);
}

fn rsDivisor(degree: usize, out: []u8) void {
    @memset(out[0..degree], 0);
    out[degree - 1] = 1;
    var root: u8 = 1;
    for (0..degree) |_| {
        for (0..degree) |j| {
            out[j] = gfMul(out[j], root);
            if (j + 1 < degree) out[j] ^= out[j + 1];
        }
        root = gfMul(root, 0x02);
    }
}

fn rsRemainder(data: []const u8, div: []const u8, out: []u8) void {
    const n = div.len;
    @memset(out[0..n], 0);
    for (data) |b| {
        const factor = b ^ out[0];
        std.mem.copyForwards(u8, out[0 .. n - 1], out[1..n]);
        out[n - 1] = 0;
        for (0..n) |i| out[i] ^= gfMul(div[i], factor);
    }
}

pub const Options = struct {
    ecc: Ecc = .medium,
    /// Null picks the mask with the lowest penalty.
    mask: ?u3 = null,
    /// Raise the level when the same version still holds the data.
    boost: bool = true,
};

/// Encodes `data` (bytes, UTF-8 for text) in byte mode at the smallest
/// version for `opt.ecc`.
pub fn encode(out: *Matrix, data: []const u8, opt: Options) Error!void {
    const ver: usize = fitVersion(data.len, opt.ecc) orelse return error.TooLong;
    const mask = opt.mask;
    var ecc = opt.ecc;
    if (opt.boost) for ([_]Ecc{ .medium, .quartile, .high }) |e| {
        if (@intFromEnum(e) > @intFromEnum(ecc) and segmentBits(ver, data.len) <= dataCodewords(ver, e) * 8) ecc = e;
    };
    const cap = dataCodewords(ver, ecc);

    var bb: BitBuf = .{};
    bb.put(0b0100, 4);
    bb.put(@intCast(data.len), countBits(ver));
    for (data) |b| bb.put(b, 8);
    const cap_bits = cap * 8;
    bb.put(0, @min(4, cap_bits - bb.len));
    bb.put(0, (8 - bb.len % 8) % 8);
    var pad: u32 = 0xEC;
    while (bb.len < cap_bits) {
        bb.put(pad, 8);
        pad ^= 0xEC ^ 0x11;
    }

    var codewords: [3706]u8 = undefined;
    const total = interleave(bb.bytes[0..cap], ver, ecc, &codewords);

    out.size = 17 + 4 * ver;
    out.version = @intCast(ver);
    out.ecc = ecc;
    for (0..out.size) |y| {
        @memset(out.dark[y][0..out.size], false);
        @memset(out.func[y][0..out.size], false);
    }
    drawFunctions(out);
    drawCodewords(out, codewords[0..total]);

    var best: u3 = 0;
    if (mask) |m| {
        best = m;
    } else {
        var best_pen: usize = std.math.maxInt(usize);
        var m: u4 = 0;
        while (m < 8) : (m += 1) {
            const mm: u3 = @intCast(m);
            applyMask(out, mm);
            drawFormat(out, mm);
            const pen = penalty(out);
            if (pen < best_pen) {
                best_pen = pen;
                best = mm;
            }
            applyMask(out, mm);
        }
    }
    out.mask = best;
    applyMask(out, best);
    drawFormat(out, best);
}

fn interleave(data: []const u8, ver: usize, ecc: Ecc, out: []u8) usize {
    const e = @intFromEnum(ecc);
    const blocks: usize = @intCast(num_blocks[e][ver]);
    const ecc_len: usize = @intCast(ecc_per_block[e][ver]);
    const raw = rawDataModules(ver) / 8;
    const short_blocks = blocks - raw % blocks;
    const short_len = raw / blocks;

    var div: [30]u8 = undefined;
    rsDivisor(ecc_len, &div);

    // Every block, data then ECC, at a fixed stride of `short_len + 1`.
    var blk: [81 * 154]u8 = undefined;
    const stride = short_len + 1;
    var k: usize = 0;
    for (0..blocks) |i| {
        const dlen = short_len - ecc_len + @as(usize, if (i < short_blocks) 0 else 1);
        const row = blk[i * stride ..][0..stride];
        @memcpy(row[0..dlen], data[k..][0..dlen]);
        k += dlen;
        var rem: [30]u8 = undefined;
        rsRemainder(row[0..dlen], div[0..ecc_len], &rem);
        // A short block leaves its last data slot empty (skipped below).
        const eat = short_len - ecc_len + 1;
        @memcpy(row[eat..][0..ecc_len], rem[0..ecc_len]);
    }
    var n: usize = 0;
    for (0..stride) |i| {
        for (0..blocks) |j| {
            if (i != short_len - ecc_len or j >= short_blocks) {
                out[n] = blk[j * stride + i];
                n += 1;
            }
        }
    }
    return n;
}

fn alignPositions(ver: usize, out: *[7]usize) usize {
    if (ver == 1) return 0;
    const n = ver / 7 + 2;
    const step = (ver * 8 + n * 3 + 5) / (n * 4 - 4) * 2;
    out[0] = 6;
    var pos: usize = 17 + 4 * ver - 7;
    var i: usize = n - 1;
    while (i >= 1) : (i -= 1) {
        out[i] = pos;
        pos -%= step;
    }
    return n;
}

fn drawFunctions(m: *Matrix) void {
    const n = m.size;
    for (0..n) |i| {
        m.setFn(6, i, i % 2 == 0);
        m.setFn(i, 6, i % 2 == 0);
    }
    finder(m, 3, 3);
    finder(m, n - 4, 3);
    finder(m, 3, n - 4);
    var pos: [7]usize = undefined;
    const na = alignPositions(m.version, &pos);
    for (0..na) |i| {
        for (0..na) |j| {
            if ((i == 0 and j == 0) or (i == 0 and j == na - 1) or (i == na - 1 and j == 0)) continue;
            for (0..5) |dy| for (0..5) |dx| {
                const ax = @as(i32, @intCast(dx)) - 2;
                const ay = @as(i32, @intCast(dy)) - 2;
                const d = @max(@abs(ax), @abs(ay));
                m.setFn(pos[i] + dx - 2, pos[j] + dy - 2, d != 1);
            };
        }
    }
    drawFormat(m, 0);
    if (m.version >= 7) {
        var rem: u32 = m.version;
        for (0..12) |_| rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
        const bits: u32 = (@as(u32, m.version) << 12) | rem;
        for (0..18) |i| {
            const bit = ((bits >> @intCast(i)) & 1) != 0;
            const a = n - 11 + i % 3;
            const b = i / 3;
            m.setFn(a, b, bit);
            m.setFn(b, a, bit);
        }
    }
}

fn finder(m: *Matrix, cx: usize, cy: usize) void {
    var dy: i32 = -4;
    while (dy <= 4) : (dy += 1) {
        var dx: i32 = -4;
        while (dx <= 4) : (dx += 1) {
            const x = @as(i32, @intCast(cx)) + dx;
            const y = @as(i32, @intCast(cy)) + dy;
            if (x < 0 or y < 0 or x >= m.size or y >= m.size) continue;
            const d = @max(@abs(dx), @abs(dy));
            m.setFn(@intCast(x), @intCast(y), d != 2 and d != 4);
        }
    }
}

fn drawFormat(m: *Matrix, mask: u3) void {
    const data: u32 = (m.ecc.formatBits() << 3) | mask;
    var rem = data;
    for (0..10) |_| rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    const bits = ((data << 10) | rem) ^ 0x5412;
    const n = m.size;
    const bit = struct {
        fn at(b: u32, i: usize) bool {
            return ((b >> @intCast(i)) & 1) != 0;
        }
    }.at;
    for (0..6) |i| m.setFn(8, i, bit(bits, i));
    m.setFn(8, 7, bit(bits, 6));
    m.setFn(8, 8, bit(bits, 7));
    m.setFn(7, 8, bit(bits, 8));
    for (9..15) |i| m.setFn(14 - i, 8, bit(bits, i));
    for (0..8) |i| m.setFn(n - 1 - i, 8, bit(bits, i));
    for (8..15) |i| m.setFn(8, n - 15 + i, bit(bits, i));
    m.setFn(8, n - 8, true);
}

fn drawCodewords(m: *Matrix, data: []const u8) void {
    const n = m.size;
    var i: usize = 0;
    var right: usize = n - 1;
    while (right >= 1) {
        if (right == 6) right = 5;
        for (0..n) |vert| {
            for (0..2) |j| {
                const x = right - j;
                const upward = ((right + 1) & 2) == 0;
                const y = if (upward) n - 1 - vert else vert;
                if (!m.func[y][x] and i < data.len * 8) {
                    m.set(x, y, ((data[i >> 3] >> @intCast(7 - (i & 7))) & 1) != 0);
                    i += 1;
                }
            }
        }
        if (right < 2) break;
        right -= 2;
    }
}

fn maskBit(mask: u3, x: usize, y: usize) bool {
    return switch (mask) {
        0 => (x + y) % 2 == 0,
        1 => y % 2 == 0,
        2 => x % 3 == 0,
        3 => (x + y) % 3 == 0,
        4 => (x / 3 + y / 2) % 2 == 0,
        5 => x * y % 2 + x * y % 3 == 0,
        6 => (x * y % 2 + x * y % 3) % 2 == 0,
        7 => ((x + y) % 2 + x * y % 3) % 2 == 0,
    };
}

fn applyMask(m: *Matrix, mask: u3) void {
    for (0..m.size) |y| for (0..m.size) |x| {
        if (!m.func[y][x] and maskBit(mask, x, y)) m.dark[y][x] = !m.dark[y][x];
    };
}

/// The standard's four penalty rules (runs, 2x2 blocks, finder-like
/// patterns, dark balance).
fn penalty(m: *const Matrix) usize {
    const n = m.size;
    var p: usize = 0;
    // Rule 1 and 3 on rows and columns.
    for (0..2) |dir| {
        for (0..n) |a| {
            var run: usize = 0;
            var last = false;
            for (0..n) |b| {
                const v = if (dir == 0) m.dark[a][b] else m.dark[b][a];
                if (b > 0 and v == last) {
                    run += 1;
                } else {
                    if (run >= 5) p += 3 + run - 5;
                    run = 1;
                    last = v;
                }
            }
            if (run >= 5) p += 3 + run - 5;
            // 1:1:3:1:1 with four light modules on a side.
            if (n >= 11) {
                for (0..n - 10) |b| {
                    const pat = [_]bool{ true, false, true, true, true, false, true, false, false, false, false };
                    var fwd = true;
                    var back = true;
                    for (0..11) |k| {
                        const v = if (dir == 0) m.dark[a][b + k] else m.dark[b + k][a];
                        if (v != pat[k]) fwd = false;
                        if (v != pat[10 - k]) back = false;
                    }
                    if (fwd) p += 40;
                    if (back) p += 40;
                }
            }
        }
    }
    // Rule 2.
    for (0..n - 1) |y| for (0..n - 1) |x| {
        const c = m.dark[y][x];
        if (c == m.dark[y][x + 1] and c == m.dark[y + 1][x] and c == m.dark[y + 1][x + 1]) p += 3;
    };
    // Rule 4.
    var dark: usize = 0;
    for (0..n) |y| for (0..n) |x| {
        if (m.dark[y][x]) dark += 1;
    };
    const total = n * n;
    const diff = if (dark * 20 > total * 10) dark * 20 - total * 10 else total * 10 - dark * 20;
    p += (diff / total) * 10;
    return p;
}

test "version fit grows with the data" {
    try std.testing.expectEqual(@as(?u8, 1), fitVersion(14, .medium));
    try std.testing.expectEqual(@as(?u8, 2), fitVersion(15, .medium));
    try std.testing.expectEqual(@as(?u8, 40), fitVersion(max_bytes, .low));
    try std.testing.expectEqual(@as(?u8, null), fitVersion(max_bytes + 1, .low));
}

test "Reed-Solomon of the standard's worked example" {
    // ISO/IEC 18004 annex I: "01234567" at 1-M, data codewords and ECC.
    const data = [_]u8{ 0x10, 0x20, 0x0C, 0x56, 0x61, 0x80, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11 };
    var div: [10]u8 = undefined;
    rsDivisor(10, &div);
    var rem: [10]u8 = undefined;
    rsRemainder(&data, &div, &rem);
    try std.testing.expectEqualSlices(u8, &.{ 0xA5, 0x24, 0xD4, 0xC1, 0xED, 0x36, 0xC7, 0x87, 0x2C, 0x55 }, &rem);
}

test "a symbol has its three finders and dark module" {
    var m: Matrix = .{};
    try encode(&m, "https://example.com", .{});
    try std.testing.expectEqual(@as(usize, 25), m.size);
    try std.testing.expect(m.get(0, 0) and m.get(6, 6) and !m.get(1, 1) and m.get(3, 3));
    try std.testing.expect(m.get(m.size - 1, 0) and m.get(0, m.size - 1));
    try std.testing.expect(m.get(8, m.size - 8));
}
