const std = @import("std");
const builtin = @import("builtin");

pub const max_texture_dim: u32 = 512;
const jpeg_quality: u32 = 92;

const Guid = extern struct {
    data1: u32,
    data2: u16,
    data3: u16,
    data4: [8]u8,
};

const jpeg_encoder = Guid{ .data1 = 0x557cf401, .data2 = 0x1a04, .data3 = 0x11d3, .data4 = .{ 0x9a, 0x73, 0x00, 0x00, 0xf8, 0x1e, 0xf3, 0x2e } };
const encoder_quality = Guid{ .data1 = 0x1d5be4b5, .data2 = 0xfa4a, .data3 = 0x452d, .data4 = .{ 0x9c, 0xdd, 0x5d, 0xb3, 0x51, 0x05, 0xe7, 0xeb } };

const EncoderParameter = extern struct {
    guid: Guid,
    count: u32,
    kind: u32,
    value: *const anyopaque,
};

const EncoderParameters = extern struct {
    count: u32,
    param: [1]EncoderParameter,
};

const StartupInput = extern struct {
    version: u32 = 1,
    debug_callback: ?*anyopaque = null,
    suppress_thread: i32 = 0,
    suppress_codecs: i32 = 0,
};

const Stream = extern struct {
    vtable: [*]const *const anyopaque,
};

extern "kernel32" fn LoadLibraryW(name: [*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;

const Api = struct {
    mem_stream: *const fn (?[*]const u8, u32) callconv(.winapi) ?*Stream,
    startup: *const fn (*usize, *const StartupInput, ?*anyopaque) callconv(.winapi) i32,
    shutdown: *const fn (usize) callconv(.winapi) void,
    from_stream: *const fn (*Stream, *?*anyopaque) callconv(.winapi) i32,
    width: *const fn (*anyopaque, *u32) callconv(.winapi) i32,
    height: *const fn (*anyopaque, *u32) callconv(.winapi) i32,
    from_scan0: *const fn (i32, i32, i32, i32, ?[*]u8, *?*anyopaque) callconv(.winapi) i32,
    graphics: *const fn (*anyopaque, *?*anyopaque) callconv(.winapi) i32,
    interpolation: *const fn (*anyopaque, i32) callconv(.winapi) i32,
    pixel_offset: *const fn (*anyopaque, i32) callconv(.winapi) i32,
    draw_rect: *const fn (*anyopaque, *anyopaque, i32, i32, i32, i32) callconv(.winapi) i32,
    delete_graphics: *const fn (*anyopaque) callconv(.winapi) i32,
    save: *const fn (*anyopaque, *Stream, *const Guid, *const EncoderParameters) callconv(.winapi) i32,
    dispose: *const fn (*anyopaque) callconv(.winapi) i32,
};

fn bind(comptime T: type, module: *anyopaque, name: [*:0]const u8) ?T {
    return @ptrCast(GetProcAddress(module, name) orelse return null);
}

fn load() ?Api {
    const shl = LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("shlwapi.dll")) orelse return null;
    const gp = LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("gdiplus.dll")) orelse return null;
    return .{
        .mem_stream = bind(@FieldType(Api, "mem_stream"), shl, "SHCreateMemStream") orelse return null,
        .startup = bind(@FieldType(Api, "startup"), gp, "GdiplusStartup") orelse return null,
        .shutdown = bind(@FieldType(Api, "shutdown"), gp, "GdiplusShutdown") orelse return null,
        .from_stream = bind(@FieldType(Api, "from_stream"), gp, "GdipCreateBitmapFromStream") orelse return null,
        .width = bind(@FieldType(Api, "width"), gp, "GdipGetImageWidth") orelse return null,
        .height = bind(@FieldType(Api, "height"), gp, "GdipGetImageHeight") orelse return null,
        .from_scan0 = bind(@FieldType(Api, "from_scan0"), gp, "GdipCreateBitmapFromScan0") orelse return null,
        .graphics = bind(@FieldType(Api, "graphics"), gp, "GdipGetImageGraphicsContext") orelse return null,
        .interpolation = bind(@FieldType(Api, "interpolation"), gp, "GdipSetInterpolationMode") orelse return null,
        .pixel_offset = bind(@FieldType(Api, "pixel_offset"), gp, "GdipSetPixelOffsetMode") orelse return null,
        .draw_rect = bind(@FieldType(Api, "draw_rect"), gp, "GdipDrawImageRectI") orelse return null,
        .delete_graphics = bind(@FieldType(Api, "delete_graphics"), gp, "GdipDeleteGraphics") orelse return null,
        .save = bind(@FieldType(Api, "save"), gp, "GdipSaveImageToStream") orelse return null,
        .dispose = bind(@FieldType(Api, "dispose"), gp, "GdipDisposeImage") orelse return null,
    };
}

fn release(s: *Stream) void {
    const f: *const fn (*Stream) callconv(.winapi) u32 = @ptrCast(s.vtable[2]);
    _ = f(s);
}

fn seek(s: *Stream, offset: i64, origin: u32) ?u64 {
    const f: *const fn (*Stream, i64, u32, ?*u64) callconv(.winapi) i32 = @ptrCast(s.vtable[5]);
    var pos: u64 = 0;
    if (f(s, offset, origin, &pos) < 0) return null;
    return pos;
}

fn readAll(s: *Stream, out: []u8) bool {
    const f: *const fn (*Stream, [*]u8, u32, ?*u32) callconv(.winapi) i32 = @ptrCast(s.vtable[3]);
    var got: u32 = 0;
    if (f(s, out.ptr, @intCast(out.len), &got) < 0) return false;
    return got == out.len;
}

pub fn shrinkJpeg(a: std.mem.Allocator, bytes: []const u8) !?[]u8 {
    if (builtin.os.tag != .windows) return null;
    if (bytes.len == 0 or bytes.len > std.math.maxInt(u32)) return null;
    const api = load() orelse return null;
    var token: usize = 0;
    if (api.startup(&token, &StartupInput{}, null) != 0) return null;
    defer api.shutdown(token);

    const in = api.mem_stream(bytes.ptr, @intCast(bytes.len)) orelse return null;
    defer release(in);
    var src: ?*anyopaque = null;
    if (api.from_stream(in, &src) != 0 or src == null) return null;
    defer _ = api.dispose(src.?);

    var sw: u32 = 0;
    var sh: u32 = 0;
    if (api.width(src.?, &sw) != 0 or api.height(src.?, &sh) != 0) return null;
    var dw = sw;
    var dh = sh;
    while (dw > max_texture_dim or dh > max_texture_dim) {
        dw = @max(dw / 2, 1);
        dh = @max(dh / 2, 1);
    }
    if (dw == sw and dh == sh) return null;

    var dst: ?*anyopaque = null;
    if (api.from_scan0(@intCast(dw), @intCast(dh), 0, 0x00021808, null, &dst) != 0 or dst == null) return null;
    defer _ = api.dispose(dst.?);
    var g: ?*anyopaque = null;
    if (api.graphics(dst.?, &g) != 0 or g == null) return null;
    _ = api.interpolation(g.?, 7);
    _ = api.pixel_offset(g.?, 4);
    const drawn = api.draw_rect(g.?, src.?, 0, 0, @intCast(dw), @intCast(dh));
    _ = api.delete_graphics(g.?);
    if (drawn != 0) return null;

    const out = api.mem_stream(null, 0) orelse return null;
    defer release(out);
    const quality: u32 = jpeg_quality;
    const params = EncoderParameters{
        .count = 1,
        .param = .{.{ .guid = encoder_quality, .count = 1, .kind = 4, .value = &quality }},
    };
    if (api.save(dst.?, out, &jpeg_encoder, &params) != 0) return null;
    const size = seek(out, 0, 2) orelse return null;
    if (size == 0 or size >= bytes.len) return null;
    _ = seek(out, 0, 0) orelse return null;
    const buf = try a.alloc(u8, @intCast(size));
    if (!readAll(out, buf)) return null;
    return buf;
}
