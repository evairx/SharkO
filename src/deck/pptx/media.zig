const std = @import("std");
const raster = @import("raster.zig");

pub const Entry = struct {
    hash: [32]u8,
    name: []const u8,
    mime: raster.Mime,
    bytes: []const u8,
};

pub const Media = struct {
    a: std.mem.Allocator,
    entries: std.ArrayListUnmanaged(Entry) = .{},

    pub fn init(a: std.mem.Allocator) Media {
        return .{ .a = a };
    }

    pub fn add(self: *Media, bytes: []const u8) std.mem.Allocator.Error!?u32 {
        if (bytes.len == 0) return null;
        const mime = raster.mimeOf(bytes);
        if (mime == .unknown) return null;
        var hash: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &hash, .{});
        for (self.entries.items, 0..) |e, i| {
            if (std.mem.eql(u8, &e.hash, &hash)) return @intCast(i);
        }
        const name = try std.fmt.allocPrint(self.a, "image{d}.{s}", .{ self.entries.items.len + 1, raster.extOf(mime) });
        const copy = try self.a.dupe(u8, bytes);
        try self.entries.append(self.a, .{ .hash = hash, .name = name, .mime = mime, .bytes = copy });
        return @intCast(self.entries.items.len - 1);
    }
};
