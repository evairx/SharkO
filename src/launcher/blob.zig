//! Files the exe carries deflated (build.zig packs them with src/tools/blobpack.zig into the
//! `launcher_blobs` module): engine.dll and the labels that only show when an update needs the
//! user. Unpacked on demand into memory from the process heap.
const std = @import("std");
const w = @import("win32");

/// Unpacks `b` (`.size`, `.sha256`, `.deflated`) and checks its SHA-256. The caller frees it with
/// `free`.
pub fn unpack(comptime b: anytype) ![]u8 {
    const buf = try w.heap_allocator.alloc(u8, b.size);
    errdefer w.heap_allocator.free(buf);
    var in = std.io.fixedBufferStream(b.deflated);
    var out = std.io.fixedBufferStream(buf);
    try std.compress.flate.decompress(in.reader(), out.writer());
    if (out.pos != b.size) return error.BadBlob;
    var sum: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(buf, &sum, .{});
    if (!std.mem.eql(u8, &sum, &b.sha256)) return error.BadBlob;
    return buf;
}

pub fn free(bytes: []u8) void {
    w.heap_allocator.free(bytes);
}
