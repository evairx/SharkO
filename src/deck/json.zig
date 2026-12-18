const std = @import("std");
const model = @import("model.zig");
const encode = @import("json/encode.zig");
const decode = @import("json/decode.zig");

pub const schema_version: u32 = 1;

pub const Error = error{ BadJson, OutOfMemory };

pub const SlideParts = struct {
    texts: []u8,
    skeleton: []u8,

    pub fn deinit(self: *SlideParts, a: std.mem.Allocator) void {
        a.free(self.texts);
        a.free(self.skeleton);
        self.* = undefined;
    }
};

pub fn encodeManifest(a: std.mem.Allocator, deck: *const model.Deck) Error![]u8 {
    return encode.manifest(a, deck);
}

pub fn decodeManifest(a: std.mem.Allocator, bytes: []const u8, deck: *model.Deck) Error!void {
    return decode.manifest(a, bytes, deck);
}

pub fn encodeSlide(a: std.mem.Allocator, slide: *const model.Slide) Error!SlideParts {
    const texts = try encode.texts(a, slide);
    errdefer a.free(texts);
    return .{ .texts = texts, .skeleton = try encode.skeleton(a, slide) };
}

pub fn decodeSlide(a: std.mem.Allocator, texts: []const u8, skeleton: []const u8, slide: *model.Slide) Error!void {
    return decode.slide(a, texts, skeleton, slide);
}

pub fn encodeElements(a: std.mem.Allocator, elements: []const model.Element) Error![]u8 {
    return encode.elements(a, elements);
}

pub fn decodeElements(a: std.mem.Allocator, bytes: []const u8, out: *std.ArrayListUnmanaged(model.Element)) Error!void {
    return decode.clipboard(a, bytes, out);
}
