const std = @import("std");

pub const Error = error{ OutOfMemory, Empty, WriteFailed, PathTooLong };

pub const Page = struct {
    w_pt: f32,
    h_pt: f32,
    px_w: u32,
    px_h: u32,
    rgb: []const u8,
};

pub const Options = struct {
    compress: bool = true,
    title: []const u8 = "",
};

fn CountingWriter(comptime W: type) type {
    return struct {
        inner: W,
        count: usize = 0,

        const Self = @This();
        pub const WriteError = W.Error;
        pub const Writer = std.io.Writer(*Self, WriteError, put);

        fn put(self: *Self, bytes: []const u8) WriteError!usize {
            const n = try self.inner.write(bytes);
            self.count += n;
            return n;
        }

        pub fn writer(self: *Self) Writer {
            return .{ .context = self };
        }
    };
}

pub fn write(a: std.mem.Allocator, pages: []const Page, opts: Options, out: anytype) !void {
    if (pages.len == 0) return error.Empty;
    var cw = CountingWriter(@TypeOf(out)){ .inner = out };
    const wr = cw.writer();
    const n_obj = 3 + pages.len * 3;
    const offsets = try a.alloc(usize, n_obj + 1);
    defer a.free(offsets);
    @memset(offsets, 0);

    try wr.writeAll("%PDF-1.4\n%\xE2\xE3\xCF\xD3\n");

    offsets[1] = cw.count;
    try wr.writeAll("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");

    offsets[2] = cw.count;
    try wr.writeAll("2 0 obj\n<< /Type /Pages /Kids [");
    for (0..pages.len) |i| try wr.print(" {d} 0 R", .{4 + i * 3});
    try wr.print(" ] /Count {d} >>\nendobj\n", .{pages.len});

    offsets[3] = cw.count;
    try wr.writeAll("3 0 obj\n<< /Title ");
    try writeText(wr, opts.title);
    try wr.writeAll(" >>\nendobj\n");

    var packed_buf = std.ArrayListUnmanaged(u8){};
    defer packed_buf.deinit(a);
    var content_buf: [160]u8 = undefined;
    for (pages, 0..) |p, i| {
        const page_id = 4 + i * 3;
        const content_id = page_id + 1;
        const image_id = page_id + 2;
        const content = try std.fmt.bufPrint(&content_buf, "q\n{d:.2} 0 0 {d:.2} 0 0 cm\n/Im0 Do\nQ\n", .{ p.w_pt, p.h_pt });

        offsets[page_id] = cw.count;
        try wr.print("{d} 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {d:.2} {d:.2}] /Resources << /XObject << /Im0 {d} 0 R >> >> /Contents {d} 0 R >>\nendobj\n", .{ page_id, p.w_pt, p.h_pt, image_id, content_id });

        offsets[content_id] = cw.count;
        try wr.print("{d} 0 obj\n<< /Length {d} >>\nstream\n", .{ content_id, content.len });
        try wr.writeAll(content);
        try wr.writeAll("\nendstream\nendobj\n");

        var data: []const u8 = p.rgb;
        if (opts.compress) {
            packed_buf.clearRetainingCapacity();
            var fbs = std.io.fixedBufferStream(p.rgb);
            try std.compress.zlib.compress(fbs.reader(), packed_buf.writer(a), .{});
            data = packed_buf.items;
        }
        offsets[image_id] = cw.count;
        try wr.print("{d} 0 obj\n<< /Type /XObject /Subtype /Image /Width {d} /Height {d} /ColorSpace /DeviceRGB /BitsPerComponent 8{s} /Length {d} >>\nstream\n", .{ image_id, p.px_w, p.px_h, if (opts.compress) " /Filter /FlateDecode" else "", data.len });
        try wr.writeAll(data);
        try wr.writeAll("\nendstream\nendobj\n");
    }

    const xref_at = cw.count;
    try wr.print("xref\n0 {d}\n0000000000 65535 f \n", .{n_obj + 1});
    for (offsets[1..]) |off| try wr.print("{d:0>10} 00000 n \n", .{off});
    try wr.print("trailer\n<< /Size {d} /Root 1 0 R /Info 3 0 R >>\nstartxref\n{d}\n%%EOF\n", .{ n_obj + 1, xref_at });
}

fn writeText(wr: anytype, text: []const u8) !void {
    const view = std.unicode.Utf8View.init(text) catch return wr.writeAll("()");
    try wr.writeAll("<FEFF");
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp >= 0x10000) {
            const v = cp - 0x10000;
            try wr.print("{X:0>4}{X:0>4}", .{ 0xD800 + (v >> 10), 0xDC00 + (v & 0x3FF) });
        } else {
            try wr.print("{X:0>4}", .{cp});
        }
    }
    try wr.writeAll(">");
}

pub fn writeFile(a: std.mem.Allocator, pages: []const Page, opts: Options, path_utf8: []const u8) Error!void {
    if (path_utf8.len == 0 or path_utf8.len + 8 > 32000) return error.PathTooLong;
    const part = std.fmt.allocPrint(a, "{s}.part", .{path_utf8}) catch return error.OutOfMemory;
    defer a.free(part);
    const dir = std.fs.cwd();
    {
        const file = dir.createFile(part, .{}) catch return error.WriteFailed;
        defer file.close();
        var bw = std.io.bufferedWriter(file.writer());
        write(a, pages, opts, bw.writer()) catch |e| {
            dir.deleteFile(part) catch {};
            return if (e == error.OutOfMemory) error.OutOfMemory else if (e == error.Empty) error.Empty else error.WriteFailed;
        };
        bw.flush() catch {
            dir.deleteFile(part) catch {};
            return error.WriteFailed;
        };
    }
    dir.rename(part, path_utf8) catch {
        dir.deleteFile(part) catch {};
        return error.WriteFailed;
    };
}

fn checkXref(bytes: []const u8) !void {
    const sx = std.mem.lastIndexOf(u8, bytes, "startxref\n") orelse return error.NoXref;
    const rest = bytes[sx + "startxref\n".len ..];
    const nl = std.mem.indexOfScalar(u8, rest, '\n') orelse return error.NoXref;
    const at = try std.fmt.parseInt(usize, rest[0..nl], 10);
    try std.testing.expect(std.mem.startsWith(u8, bytes[at..], "xref\n"));
    var lines = std.mem.splitScalar(u8, bytes[at..], '\n');
    _ = lines.next();
    _ = lines.next();
    _ = lines.next();
    var obj: usize = 1;
    while (lines.next()) |ln| : (obj += 1) {
        if (!std.mem.endsWith(u8, ln, " n ")) break;
        const off = try std.fmt.parseInt(usize, ln[0..10], 10);
        var want_buf: [24]u8 = undefined;
        const want = try std.fmt.bufPrint(&want_buf, "{d} 0 obj", .{obj});
        try std.testing.expect(std.mem.startsWith(u8, bytes[off..], want));
    }
}

test "pdf pages hold one image each and the xref points at every object" {
    const a = std.testing.allocator;
    const rgb = [_]u8{ 255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255 };
    const pages = [_]Page{
        .{ .w_pt = 720, .h_pt = 405, .px_w = 2, .px_h = 2, .rgb = &rgb },
        .{ .w_pt = 720, .h_pt = 405, .px_w = 2, .px_h = 2, .rgb = &rgb },
    };
    for ([_]bool{ true, false }) |compress| {
        var out = std.ArrayList(u8).init(a);
        defer out.deinit();
        try write(a, &pages, .{ .compress = compress, .title = "Presentación" }, out.writer());
        const bytes = out.items;
        try std.testing.expect(std.mem.startsWith(u8, bytes, "%PDF-1.4"));
        try std.testing.expect(std.mem.endsWith(u8, bytes, "%%EOF\n"));
        try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, bytes, "/Type /Page "));
        try std.testing.expectEqual(compress, std.mem.indexOf(u8, bytes, "/FlateDecode") != null);
        try checkXref(bytes);
    }
}
