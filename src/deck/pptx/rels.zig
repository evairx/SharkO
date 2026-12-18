const std = @import("std");
const xml = @import("xml.zig");
const Media = @import("media.zig").Media;

const rel_ns = "http://schemas.openxmlformats.org/package/2006/relationships";
const rel_base = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/";

pub const Rels = struct {
    a: std.mem.Allocator,
    images: std.ArrayListUnmanaged(u32) = .{},
    links: std.ArrayListUnmanaged([]const u8) = .{},

    pub fn init(a: std.mem.Allocator) Rels {
        return .{ .a = a };
    }

    pub fn image(self: *Rels, media_index: u32) xml.Err![]const u8 {
        for (self.images.items, 0..) |m, i| {
            if (m == media_index) return std.fmt.allocPrint(self.a, "rId{d}", .{i + 2});
        }
        try self.images.append(self.a, media_index);
        return std.fmt.allocPrint(self.a, "rId{d}", .{self.images.items.len + 1});
    }

    pub fn link(self: *Rels, url: []const u8) xml.Err!?[]const u8 {
        if (!allowed(url)) return null;
        for (self.links.items, 0..) |u, i| {
            if (std.mem.eql(u8, u, url)) return try std.fmt.allocPrint(self.a, "rIdLink{d}", .{i + 1});
        }
        try self.links.append(self.a, url);
        return try std.fmt.allocPrint(self.a, "rIdLink{d}", .{self.links.items.len});
    }

    pub fn write(self: *const Rels, b: *xml.Buf, media: *const Media) xml.Err!void {
        try b.raw(xml.decl);
        try b.raw("<Relationships xmlns=\"" ++ rel_ns ++ "\">");
        try b.raw("<Relationship Id=\"rId1\" Type=\"" ++ rel_base ++ "slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/>");
        for (self.images.items, 0..) |m, i| {
            try b.print("<Relationship Id=\"rId{d}\" Type=\"" ++ rel_base ++ "image\" Target=\"../media/", .{i + 2});
            try b.esc(media.entries.items[m].name);
            try b.raw("\"/>");
        }
        for (self.links.items, 0..) |u, i| {
            try b.print("<Relationship Id=\"rIdLink{d}\" Type=\"" ++ rel_base ++ "hyperlink\" Target=\"", .{i + 1});
            try b.esc(u);
            try b.raw("\" TargetMode=\"External\"/>");
        }
        try b.raw("</Relationships>");
    }
};

fn allowed(url: []const u8) bool {
    const prefixes = [_][]const u8{ "http://", "https://", "mailto:", "tel:" };
    for (prefixes) |p| {
        if (url.len > p.len and std.ascii.eqlIgnoreCase(url[0..p.len], p)) return true;
    }
    return false;
}
