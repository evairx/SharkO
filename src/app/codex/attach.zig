const std = @import("std");
const motor = @import("motor");
const wire = @import("wire.zig");
const raster = motor.deck.pptx.raster;
const media = motor.media;

pub const max_side: u32 = 2048;
pub const fallback_sides = [_]u32{ 2048, 1280, 768 };
pub const max_image_bytes: usize = 6 * 1024 * 1024;
pub const passthrough_bytes: usize = 4 * 1024 * 1024;
pub const max_text_bytes: usize = 100 * 1024;

const image_exts = [_][]const u8{ ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tif", ".tiff" };

const text_exts = [_][]const u8{
    ".txt",
    ".md",
    ".csv",
    ".tsv",
    ".json",
    ".xml",
    ".svg",
    ".html",
    ".htm",
    ".css",
    ".js",
    ".ts",
    ".tsx",
    ".jsx",
    ".zig",
    ".py",
    ".c",
    ".h",
    ".cpp",
    ".rs",
    ".go",
    ".java",
    ".cs",
    ".yml",
    ".yaml",
    ".toml",
    ".ini",
    ".log",
    ".sql",
    ".sh",
    ".bat",
    ".ps1",
};

fn hasExt(name: []const u8, exts: []const []const u8) bool {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return false;
    for (exts) |ext| {
        if (std.ascii.eqlIgnoreCase(name[dot..], ext)) return true;
    }
    return false;
}

pub fn isImageName(name: []const u8) bool {
    return hasExt(name, &image_exts);
}

pub fn isTextName(name: []const u8) bool {
    return hasExt(name, &text_exts);
}

pub fn dupeRefs(a: std.mem.Allocator, files: []const wire.FileRef) ![]wire.FileRef {
    if (files.len == 0) return &.{};
    const out = try a.alloc(wire.FileRef, files.len);
    var done: usize = 0;
    errdefer {
        for (out[0..done]) |ref| freeRef(a, ref);
        a.free(out);
    }
    for (files) |file| {
        const name = try a.dupe(u8, file.name);
        errdefer a.free(name);
        const path = try a.dupe(u8, file.path);
        out[done] = .{ .name = name, .path = path };
        done += 1;
    }
    return out;
}

fn freeRef(a: std.mem.Allocator, ref: wire.FileRef) void {
    a.free(ref.name);
    a.free(ref.path);
}

pub fn freeRefs(a: std.mem.Allocator, files: []wire.FileRef) void {
    for (files) |ref| freeRef(a, ref);
    if (files.len > 0) a.free(files);
}

fn toStraightRgba(px: []u8) void {
    var i: usize = 0;
    while (i + 4 <= px.len) : (i += 4) {
        const b = px[i];
        const g = px[i + 1];
        const r = px[i + 2];
        const alpha: u32 = px[i + 3];
        if (alpha != 0 and alpha != 255) {
            px[i] = unpremultiply(r, alpha);
            px[i + 1] = unpremultiply(g, alpha);
            px[i + 2] = unpremultiply(b, alpha);
        } else {
            px[i] = r;
            px[i + 2] = b;
        }
    }
}

fn unpremultiply(v: u8, alpha: u32) u8 {
    return @intCast(@min(255, (@as(u32, v) * 255 + alpha / 2) / alpha));
}

pub fn imagePart(a: std.mem.Allocator, bytes: []const u8) !wire.Part {
    const mime = raster.mimeOf(bytes);
    if ((mime == .png or mime == .jpeg) and bytes.len <= passthrough_bytes) {
        if (raster.imageSize(bytes)) |size| {
            if (@max(size[0], size[1]) <= max_side) {
                return .{ .kind = .image, .mime = raster.mimeText(mime), .data = try a.dupe(u8, bytes) };
            }
        }
    }
    for (fallback_sides, 0..) |side, at| {
        const bitmap = try media.decodeRasterFit(a, bytes, side);
        defer a.free(bitmap.bgra);
        toStraightRgba(bitmap.bgra);
        const png = try raster.encodePng(a, bitmap.bgra, @intCast(bitmap.w), @intCast(bitmap.h));
        if (png.len <= max_image_bytes or at == fallback_sides.len - 1) {
            if (png.len > max_image_bytes) {
                a.free(png);
                return error.ImageTooLarge;
            }
            return .{ .kind = .image, .mime = "image/png", .data = png };
        }
        a.free(png);
    }
    return error.ImageTooLarge;
}

pub fn textPart(a: std.mem.Allocator, name: []const u8, bytes: []const u8) !wire.Part {
    var body = bytes;
    var cut = false;
    if (body.len > max_text_bytes) {
        var end: usize = max_text_bytes;
        while (end > 0 and (body[end] & 0xC0) == 0x80) end -= 1;
        body = body[0..end];
        cut = true;
    }
    if (!std.unicode.utf8ValidateSlice(body)) return error.NotText;
    const data = try std.fmt.allocPrint(a, "Attached file \"{s}\" ({d} bytes){s}:\n\n{s}", .{
        name,
        bytes.len,
        if (cut) ", truncated to the first 100 KB" else "",
        body,
    });
    return .{ .kind = .text, .data = data };
}

pub fn notePart(a: std.mem.Allocator, name: []const u8, reason: []const u8) ?wire.Part {
    const data = std.fmt.allocPrint(a, "Attached file \"{s}\": {s}", .{ name, reason }) catch return null;
    return .{ .kind = .text, .data = data };
}

fn prepareOne(a: std.mem.Allocator, file: wire.FileRef) ?wire.Part {
    const loaded = media.loadBytes(a, file.path, null) catch return notePart(a, file.name, "its content could not be read.");
    defer a.free(loaded.data);
    if (isImageName(file.name)) {
        if (imagePart(a, loaded.data)) |part| {
            return part;
        } else |_| {
            return notePart(a, file.name, "this image could not be decoded or is too large to send.");
        }
    }
    if (isTextName(file.name)) {
        if (textPart(a, file.name, loaded.data)) |part| {
            return part;
        } else |_| {
            return notePart(a, file.name, "this file is not readable text.");
        }
    }
    var buf: [160]u8 = undefined;
    const reason = std.fmt.bufPrint(&buf, "binary file of {d} bytes; its content is not available, only its name.", .{loaded.data.len}) catch "binary file; its content is not available, only its name.";
    return notePart(a, file.name, reason);
}

pub fn prepare(a: std.mem.Allocator, files: []const wire.FileRef) []wire.Part {
    var parts = std.ArrayListUnmanaged(wire.Part){};
    for (files) |file| {
        const part = prepareOne(a, file) orelse continue;
        parts.append(a, part) catch {
            a.free(part.data);
            continue;
        };
    }
    return parts.toOwnedSlice(a) catch {
        for (parts.items) |part| a.free(part.data);
        parts.deinit(a);
        return &.{};
    };
}

const testing = std.testing;

test "names are classified by extension" {
    try testing.expect(isImageName("Foto.JPG"));
    try testing.expect(!isImageName("notas.txt"));
    try testing.expect(isTextName("main.zig"));
    try testing.expect(isTextName("datos.CSV"));
    try testing.expect(!isTextName("informe.pdf"));
    try testing.expect(!isTextName("sin_extension"));
}

test "text files are inlined with their name and cut at the cap on a character boundary" {
    const a = testing.allocator;
    const small = try textPart(a, "a.txt", "hola ñ");
    defer a.free(small.data);
    try testing.expectEqualStrings("Attached file \"a.txt\" (7 bytes):\n\nhola ñ", small.data);

    const big = try a.alloc(u8, max_text_bytes + 10);
    defer a.free(big);
    @memset(big, 'x');
    big[max_text_bytes - 1] = 0xC3;
    big[max_text_bytes] = 0xB1;
    const cut = try textPart(a, "b.txt", big);
    defer a.free(cut.data);
    try testing.expect(std.mem.indexOf(u8, cut.data, "truncated") != null);
    try testing.expect(std.unicode.utf8ValidateSlice(cut.data));

    try testing.expectError(error.NotText, textPart(a, "c.txt", "\xFF\xFE\x00"));
}

test "small png and jpeg pass through unchanged" {
    const a = testing.allocator;
    const px = [_]u8{ 10, 20, 30, 255 } ** 16;
    const png = try raster.encodePng(a, &px, 4, 4);
    defer a.free(png);
    const part = try imagePart(a, png);
    defer a.free(part.data);
    try testing.expectEqualStrings("image/png", part.mime);
    try testing.expectEqualSlices(u8, png, part.data);
}

test "wide images are scaled down to the longest side cap" {
    const a = testing.allocator;
    const w: u32 = 2400;
    const h: u32 = 8;
    const px = try a.alloc(u8, @as(usize, w) * h * 4);
    defer a.free(px);
    @memset(px, 200);
    const png = try raster.encodePng(a, px, w, h);
    defer a.free(png);
    const part = try imagePart(a, png);
    defer a.free(part.data);
    const size = raster.imageSize(part.data).?;
    try testing.expectEqual(max_side, size[0]);
    try testing.expect(size[1] >= 1 and size[1] <= 8);
}

test "file refs are copied and freed" {
    const a = testing.allocator;
    const refs = try dupeRefs(a, &.{.{ .name = "a.png", .path = "C:\\x\\a.png" }});
    defer freeRefs(a, refs);
    try testing.expectEqualStrings("C:\\x\\a.png", refs[0].path);
    const none = try dupeRefs(a, &.{});
    freeRefs(a, none);
}
