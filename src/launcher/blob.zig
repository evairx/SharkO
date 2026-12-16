//! Text labels the exe carries packed (build.zig packs them with src/tools/blobpack.zig into the
//! `launcher_blobs` module): headers as they are, masks at 16 levels with runs of empty pixels
//! counted. Unpacked on demand into memory from the process heap.
const std = @import("std");
const w = @import("win32");

/// The same numbers as src/tools/blobpack.zig.
const literal_tokens = 128;
const min_run = 3;

/// Unpacks `b` (`.size`, `.sha256`, `.data`) and checks its SHA-256. The caller frees it with
/// `free`.
pub fn unpack(comptime b: anytype) ![]u8 {
    const buf = try w.heap_allocator.alloc(u8, b.size);
    errdefer w.heap_allocator.free(buf);
    try unpackInto(b.data, buf);
    var sum: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(buf, &sum, .{});
    if (!std.mem.eql(u8, &sum, &b.sha256)) return error.BadBlob;
    return buf;
}

pub fn free(bytes: []u8) void {
    w.heap_allocator.free(bytes);
}

fn unpackInto(src: []const u8, dst: []u8) !void {
    if (src.len < 24 or dst.len < 24) return error.BadBlob;
    @memcpy(dst[0..24], src[0..24]);
    const count = std.mem.readInt(u32, src[20..24], .little);
    var s: usize = 24;
    var d: usize = 24;
    var m: u32 = 0;
    while (m < count) : (m += 1) {
        if (s + 12 > src.len or d + 12 > dst.len) return error.BadBlob;
        @memcpy(dst[d .. d + 12], src[s .. s + 12]);
        const mw: usize = std.mem.readInt(u16, src[s + 2 ..][0..2], .little);
        const mh: usize = std.mem.readInt(u16, src[s + 4 ..][0..2], .little);
        s += 12;
        d += 12;
        const end = d + mw * mh;
        if (end > dst.len) return error.BadBlob;
        while (d < end) {
            if (s >= src.len) return error.BadBlob;
            const t = src[s];
            s += 1;
            if (t >= literal_tokens) {
                const n: usize = t - literal_tokens + min_run;
                if (d + n > end) return error.BadBlob;
                @memset(dst[d .. d + n], 0);
                d += n;
            } else {
                const n: usize = @as(usize, t) + 1;
                if (d + n > end or s + (n + 1) / 2 > src.len) return error.BadBlob;
                var k: usize = 0;
                while (k < n) : (k += 1) {
                    const byte = src[s + k / 2];
                    const v = if (k % 2 == 0) byte & 0x0F else byte >> 4;
                    dst[d + k] = v * 17;
                }
                s += (n + 1) / 2;
                d += n;
            }
        }
    }
    if (s != src.len or d != dst.len) return error.BadBlob;
}

test "a packed label comes back with its headers and its masks at 16 levels" {
    // One 5x2 mask: a run of 3 empty pixels, then 7 literals.
    const header = "LTXT" ++ [_]u8{ 1, 0, 0, 0 } ++ [_]u8{0} ** 12 ++ [_]u8{ 1, 0, 0, 0 };
    const mask_header = [_]u8{ 100, 0, 5, 0, 2, 0, 0, 0, 0, 0, 0, 0 };
    const src = header ++ mask_header ++ [_]u8{ 128, 6, 0xF1, 0x52, 0x0A, 0x03 };
    var dst: [24 + 12 + 10]u8 = undefined;
    try unpackInto(&src, &dst);
    try std.testing.expectEqualSlices(u8, header ++ mask_header, dst[0..36]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 17, 255, 34, 85, 170, 0, 51 }, dst[36..]);
}
