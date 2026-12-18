const std = @import("std");
const model = @import("model.zig");
const types = @import("pptx/types.zig");
const zip = @import("pptx/zip.zig");
const xml = @import("pptx/xml.zig");
const package = @import("pptx/package.zig");
const fonts = @import("pptx/fonts.zig");
const slide_mod = @import("pptx/slide.zig");
const Media = @import("pptx/media.zig").Media;
const Ctx = @import("pptx/ctx.zig").Ctx;
pub const font = @import("pptx/font.zig");
pub const raster = @import("pptx/raster.zig");

pub const Error = types.Error;
pub const Assets = types.Assets;
pub const FontFiles = types.FontFiles;
pub const Options = types.Options;

fn mapZip(e: zip.Error) Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooLarge => error.WriteFailed,
    };
}

fn put(w: *zip.Writer, name: []const u8, b: *const xml.Buf, deflate: bool) Error!void {
    w.add(name, b.bytes(), deflate) catch |e| return mapZip(e);
}

pub fn compile(a: std.mem.Allocator, deck: *const model.Deck, opts: Options) Error![]u8 {
    if (deck.slides.items.len == 0) return error.Empty;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ar = arena.allocator();

    var media = Media.init(ar);
    const ctx = Ctx.init(ar, deck, opts.assets, &media);
    const built = try ar.alloc(slide_mod.Built, deck.slides.items.len);
    for (deck.slides.items, built) |*s, *out| out.* = try slide_mod.build(&ctx, s);
    const embedded = try fonts.embed(ar, deck, opts);
    const lay = package.Layout{
        .slides = deck.slides.items.len,
        .emu_w = ctx.emu_w,
        .emu_h = ctx.emu_h,
        .embedded = embedded,
    };

    var w = zip.Writer.init(a, opts.now_unix_s);
    errdefer w.deinit();
    var b = xml.Buf.init(ar);

    try package.contentTypes(&b, lay, &media);
    try put(&w, "[Content_Types].xml", &b, opts.compress);
    b.list.clearRetainingCapacity();
    try package.rootRels(&b);
    try put(&w, "_rels/.rels", &b, opts.compress);
    b.list.clearRetainingCapacity();
    try package.core(&b, deck, opts.now_unix_s);
    try put(&w, "docProps/core.xml", &b, opts.compress);
    b.list.clearRetainingCapacity();
    try package.app(&b, lay.slides);
    try put(&w, "docProps/app.xml", &b, opts.compress);
    b.list.clearRetainingCapacity();
    try package.presentation(&b, lay);
    try put(&w, "ppt/presentation.xml", &b, opts.compress);
    b.list.clearRetainingCapacity();
    try package.presentationRels(&b, lay);
    try put(&w, "ppt/_rels/presentation.xml.rels", &b, opts.compress);
    b.list.clearRetainingCapacity();
    try package.presProps(&b);
    try put(&w, "ppt/presProps.xml", &b, opts.compress);
    b.list.clearRetainingCapacity();
    try package.viewProps(&b);
    try put(&w, "ppt/viewProps.xml", &b, opts.compress);
    b.list.clearRetainingCapacity();
    try package.tableStyles(&b);
    try put(&w, "ppt/tableStyles.xml", &b, opts.compress);
    b.list.clearRetainingCapacity();
    try package.master(&b);
    try put(&w, "ppt/slideMasters/slideMaster1.xml", &b, opts.compress);
    b.list.clearRetainingCapacity();
    try package.masterRels(&b);
    try put(&w, "ppt/slideMasters/_rels/slideMaster1.xml.rels", &b, opts.compress);
    b.list.clearRetainingCapacity();
    try package.layout(&b);
    try put(&w, "ppt/slideLayouts/slideLayout1.xml", &b, opts.compress);
    b.list.clearRetainingCapacity();
    try package.layoutRels(&b);
    try put(&w, "ppt/slideLayouts/_rels/slideLayout1.xml.rels", &b, opts.compress);
    b.list.clearRetainingCapacity();
    try package.theme(&b, deck);
    try put(&w, "ppt/theme/theme1.xml", &b, opts.compress);

    var name = std.ArrayListUnmanaged(u8){};
    for (built, 0..) |s, i| {
        name.clearRetainingCapacity();
        try name.writer(ar).print("ppt/slides/slide{d}.xml", .{i + 1});
        w.add(name.items, s.xml, opts.compress) catch |e| return mapZip(e);
        name.clearRetainingCapacity();
        try name.writer(ar).print("ppt/slides/_rels/slide{d}.xml.rels", .{i + 1});
        w.add(name.items, s.rels, opts.compress) catch |e| return mapZip(e);
    }
    for (media.entries.items) |e| {
        name.clearRetainingCapacity();
        try name.writer(ar).print("ppt/media/{s}", .{e.name});
        w.add(name.items, e.bytes, false) catch |err| return mapZip(err);
    }
    for (embedded.files, 0..) |data, i| {
        name.clearRetainingCapacity();
        try name.writer(ar).print("ppt/fonts/font{d}.fntdata", .{i + 1});
        w.add(name.items, data, false) catch |err| return mapZip(err);
    }
    return w.finish() catch |e| mapZip(e);
}

pub fn writeFile(a: std.mem.Allocator, deck: *const model.Deck, opts: Options, path_utf8: []const u8) Error!void {
    if (path_utf8.len == 0 or path_utf8.len + 8 > 32000) return error.PathTooLong;
    const bytes = try compile(a, deck, opts);
    defer a.free(bytes);
    const part = std.fmt.allocPrint(a, "{s}.part", .{path_utf8}) catch return error.OutOfMemory;
    defer a.free(part);
    const dir = std.fs.cwd();
    {
        const file = dir.createFile(part, .{}) catch return error.WriteFailed;
        defer file.close();
        file.writeAll(bytes) catch {
            dir.deleteFile(part) catch {};
            return error.WriteFailed;
        };
    }
    dir.rename(part, path_utf8) catch {
        dir.deleteFile(part) catch {};
        return error.WriteFailed;
    };
}
