const std = @import("std");
const model = @import("model.zig");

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
    _ = deck;
    return a.dupe(u8, "{}");
}

pub fn decodeManifest(a: std.mem.Allocator, bytes: []const u8, deck: *model.Deck) Error!void {
    _ = a;
    _ = bytes;
    _ = deck;
    return error.BadJson;
}

pub fn encodeSlide(a: std.mem.Allocator, slide: *const model.Slide) Error!SlideParts {
    _ = slide;
    const texts = try a.dupe(u8, "[]");
    errdefer a.free(texts);
    return .{ .texts = texts, .skeleton = try a.dupe(u8, "{}") };
}

pub fn decodeSlide(a: std.mem.Allocator, texts: []const u8, skeleton: []const u8, slide: *model.Slide) Error!void {
    _ = a;
    _ = texts;
    _ = skeleton;
    _ = slide;
    return error.BadJson;
}

pub fn encodeElements(a: std.mem.Allocator, elements: []const model.Element) Error![]u8 {
    _ = elements;
    return a.dupe(u8, "[]");
}

pub fn decodeElements(a: std.mem.Allocator, bytes: []const u8, out: *std.ArrayListUnmanaged(model.Element)) Error!void {
    _ = a;
    _ = bytes;
    _ = out;
    return error.BadJson;
}
