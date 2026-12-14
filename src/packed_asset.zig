//! Inflates assets the build packed with `src/tools/glbpack.zig` (raw deflate, std.compress.flate).
//! Runs once at startup; the caller frees the returned bytes when it has read them.
const std = @import("std");

/// Inflates `data` into a new buffer of exactly `size` bytes.
pub fn inflate(a: std.mem.Allocator, data: []const u8, size: usize) ![]u8 {
    const out = try a.alloc(u8, size);
    errdefer a.free(out);
    var in = std.io.fixedBufferStream(data);
    var sink = std.io.fixedBufferStream(out);
    try std.compress.flate.decompress(in.reader(), sink.writer());
    if (sink.pos != size) return error.PackedSizeMismatch;
    return out;
}

test "inflates what std deflate packed" {
    const a = std.testing.allocator;
    const text = "glTF glTF glTF " ** 64;
    var packed_bytes = std.ArrayList(u8).init(a);
    defer packed_bytes.deinit();
    var in = std.io.fixedBufferStream(text);
    try std.compress.flate.compress(in.reader(), packed_bytes.writer(), .{ .level = .best });
    const back = try inflate(a, packed_bytes.items, text.len);
    defer a.free(back);
    try std.testing.expectEqualStrings(text, back);
}
