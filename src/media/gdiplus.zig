const std = @import("std");
const w = @import("../win32.zig");
const media = @import("../media.zig");
const DecodedBitmap = media.DecodedBitmap;
const MediaError = media.MediaError;
const max_media_bytes = media.max_media_bytes;

const IStreamVTable = extern struct {
    QueryInterface: *const fn (*IStream, *const anyopaque, *?*anyopaque) callconv(.winapi) i32,
    AddRef: *const fn (*IStream) callconv(.winapi) u32,
    Release: *const fn (*IStream) callconv(.winapi) u32,
};

const IStream = extern struct {
    vtable: *const IStreamVTable,
};

const GdiplusStartupInput = extern struct {
    GdiplusVersion: u32 = 1,
    DebugEventCallback: ?*anyopaque = null,
    SuppressBackgroundThread: i32 = 0,
    SuppressExternalCodecs: i32 = 0,
};

const GpRect = extern struct {
    X: i32,
    Y: i32,
    Width: i32,
    Height: i32,
};

const GpBitmapData = extern struct {
    Width: u32 = 0,
    Height: u32 = 0,
    Stride: i32 = 0,
    PixelFormat: i32 = 0,
    Scan0: ?[*]u8 = null,
    Reserved: usize = 0,
};

const GpPropertyItem = extern struct {
    id: u32,
    length: u32,
    type: u16,
    value: ?*anyopaque,
};

const GdiPlusApi = struct {
    shl: w.HINSTANCE,
    gp: w.HINSTANCE,
    create_mem_stream: *const fn ([*]const u8, u32) callconv(.winapi) ?*IStream,
    startup: *const fn (*usize, *const GdiplusStartupInput, ?*anyopaque) callconv(.winapi) i32,
    shutdown: *const fn (usize) callconv(.winapi) void,
    create_bitmap_from_stream: *const fn (*IStream, *?*anyopaque) callconv(.winapi) i32,
    get_image_width: *const fn (*anyopaque, *u32) callconv(.winapi) i32,
    get_image_height: *const fn (*anyopaque, *u32) callconv(.winapi) i32,
    lock_bits: *const fn (*anyopaque, *const GpRect, u32, i32, *GpBitmapData) callconv(.winapi) i32,
    unlock_bits: *const fn (*anyopaque, *GpBitmapData) callconv(.winapi) i32,
    dispose_image: *const fn (*anyopaque) callconv(.winapi) i32,
    get_property_item_size: *const fn (*anyopaque, u32, *u32) callconv(.winapi) i32,
    get_property_item: *const fn (*anyopaque, u32, u32, *GpPropertyItem) callconv(.winapi) i32,
    rotate_flip: *const fn (*anyopaque, i32) callconv(.winapi) i32,
};

fn loadGdiPlus() ?GdiPlusApi {
    const shl = w.LoadLibraryW(w.utf16z("shlwapi.dll")) orelse return null;
    const gp = w.LoadLibraryW(w.utf16z("gdiplus.dll")) orelse {
        _ = w.FreeLibrary(shl);
        return null;
    };
    if (bindGdiPlus(shl, gp)) |api| return api;
    _ = w.FreeLibrary(gp);
    _ = w.FreeLibrary(shl);
    return null;
}

fn bindGdiPlus(shl: w.HINSTANCE, gp: w.HINSTANCE) ?GdiPlusApi {
    return .{
        .shl = shl,
        .gp = gp,
        .create_mem_stream = @ptrCast(w.GetProcAddress(shl, "SHCreateMemStream") orelse return null),
        .startup = @ptrCast(w.GetProcAddress(gp, "GdiplusStartup") orelse return null),
        .shutdown = @ptrCast(w.GetProcAddress(gp, "GdiplusShutdown") orelse return null),
        .create_bitmap_from_stream = @ptrCast(w.GetProcAddress(gp, "GdipCreateBitmapFromStream") orelse return null),
        .get_image_width = @ptrCast(w.GetProcAddress(gp, "GdipGetImageWidth") orelse return null),
        .get_image_height = @ptrCast(w.GetProcAddress(gp, "GdipGetImageHeight") orelse return null),
        .lock_bits = @ptrCast(w.GetProcAddress(gp, "GdipBitmapLockBits") orelse return null),
        .unlock_bits = @ptrCast(w.GetProcAddress(gp, "GdipBitmapUnlockBits") orelse return null),
        .dispose_image = @ptrCast(w.GetProcAddress(gp, "GdipDisposeImage") orelse return null),
        .get_property_item_size = @ptrCast(w.GetProcAddress(gp, "GdipGetPropertyItemSize") orelse return null),
        .get_property_item = @ptrCast(w.GetProcAddress(gp, "GdipGetPropertyItem") orelse return null),
        .rotate_flip = @ptrCast(w.GetProcAddress(gp, "GdipImageRotateFlip") orelse return null),
    };
}

var gdiplus_mu: std.Thread.Mutex = .{};
const PixelFormat32bppPARGB: i32 = 0x000E200B;
const ImageLockModeRead: u32 = 1;

const GdipBitmap = struct {
    api: GdiPlusApi,
    token: usize,
    stream: *IStream,
    bitmap: *anyopaque,
    w: u32,
    h: u32,

    fn open(bytes: []const u8) MediaError!GdipBitmap {
        if (bytes.len == 0 or bytes.len > max_media_bytes) return MediaError.ImageDecodeFailed;
        const api = loadGdiPlus() orelse return MediaError.GdiPlusUnavailable;
        errdefer {
            _ = w.FreeLibrary(api.gp);
            _ = w.FreeLibrary(api.shl);
        }
        gdiplus_mu.lock();
        errdefer gdiplus_mu.unlock();

        var token: usize = 0;
        const input = GdiplusStartupInput{};
        if (api.startup(&token, &input, null) != 0) return MediaError.GdiPlusUnavailable;
        errdefer api.shutdown(token);

        const stream = api.create_mem_stream(bytes.ptr, @intCast(bytes.len)) orelse return MediaError.ImageDecodeFailed;
        errdefer _ = stream.vtable.Release(stream);

        var bitmap: ?*anyopaque = null;
        if (api.create_bitmap_from_stream(stream, &bitmap) != 0 or bitmap == null) {
            return MediaError.ImageDecodeFailed;
        }
        var self = GdipBitmap{ .api = api, .token = token, .stream = stream, .bitmap = bitmap.?, .w = 0, .h = 0 };
        errdefer _ = api.dispose_image(self.bitmap);
        try self.readSize();
        return self;
    }

    fn close(self: *GdipBitmap) void {
        _ = self.api.dispose_image(self.bitmap);
        _ = self.stream.vtable.Release(self.stream);
        self.api.shutdown(self.token);
        gdiplus_mu.unlock();
        _ = w.FreeLibrary(self.api.gp);
        _ = w.FreeLibrary(self.api.shl);
    }

    fn readSize(self: *GdipBitmap) MediaError!void {
        if (self.api.get_image_width(self.bitmap, &self.w) != 0 or self.api.get_image_height(self.bitmap, &self.h) != 0) {
            return MediaError.ImageDecodeFailed;
        }
        if (self.w == 0 or self.h == 0 or self.w > 16384 or self.h > 16384) return MediaError.ImageDecodeFailed;
    }

    fn applyExifOrientation(self: *GdipBitmap) MediaError!void {
        const tag_orientation: u32 = 0x0112;
        const tag_type_short: u16 = 3;
        var size: u32 = 0;
        if (self.api.get_property_item_size(self.bitmap, tag_orientation, &size) != 0) return;
        var buf: [64]u8 align(@alignOf(GpPropertyItem)) = undefined;
        if (size < @sizeOf(GpPropertyItem) + 2 or size > buf.len) return;
        const item: *GpPropertyItem = @ptrCast(&buf);
        if (self.api.get_property_item(self.bitmap, tag_orientation, size, item) != 0) return;
        if (item.type != tag_type_short or item.length < 2) return;
        const value_ptr = item.value orelse return;
        const orientation = @as(*align(1) const u16, @ptrCast(value_ptr)).*;
        const rotate_flip: i32 = switch (orientation) {
            2 => 4,
            3 => 2,
            4 => 6,
            5 => 5,
            6 => 1,
            7 => 7,
            8 => 3,
            else => return,
        };
        if (self.api.rotate_flip(self.bitmap, rotate_flip) != 0) return MediaError.ImageDecodeFailed;
        try self.readSize();
    }

    fn lock(self: *GdipBitmap, rect: GpRect, bd: *GpBitmapData) MediaError!void {
        bd.* = .{};
        if (self.api.lock_bits(self.bitmap, &rect, ImageLockModeRead, PixelFormat32bppPARGB, bd) != 0 or bd.Scan0 == null) {
            return MediaError.ImageDecodeFailed;
        }
    }

    fn unlock(self: *GdipBitmap, bd: *GpBitmapData) void {
        _ = self.api.unlock_bits(self.bitmap, bd);
    }
};

fn lockedRow(bd: *const GpBitmapData, rows: u32, y: usize) [*]const u8 {
    const scan0 = bd.Scan0.?;
    if (bd.Stride >= 0) return scan0 + y * @as(usize, @intCast(bd.Stride));
    return scan0 + (@as(usize, rows) - 1 - y) * @as(usize, @intCast(-bd.Stride));
}

pub fn decodeRasterImage(a: std.mem.Allocator, bytes: []const u8) !DecodedBitmap {
    var bitmap = try GdipBitmap.open(bytes);
    defer bitmap.close();

    const uw = bitmap.w;
    const uh = bitmap.h;
    var bd: GpBitmapData = undefined;
    try bitmap.lock(.{ .X = 0, .Y = 0, .Width = @intCast(uw), .Height = @intCast(uh) }, &bd);
    defer bitmap.unlock(&bd);

    const row_bytes: usize = @as(usize, uw) * 4;
    const out = try a.alloc(u8, row_bytes * @as(usize, uh));
    errdefer a.free(out);
    for (0..uh) |y| {
        @memcpy(out[y * row_bytes .. (y + 1) * row_bytes], lockedRow(&bd, uh, y)[0..row_bytes]);
    }
    return .{ .w = @intCast(uw), .h = @intCast(uh), .bgra = out };
}

pub fn decodeRasterThumbnail(a: std.mem.Allocator, bytes: []const u8, side: u32) !DecodedBitmap {
    if (side == 0) return MediaError.ImageDecodeFailed;
    var bitmap = try GdipBitmap.open(bytes);
    defer bitmap.close();
    try bitmap.applyExifOrientation();

    const crop = @min(bitmap.w, bitmap.h);
    const out_side = @min(side, crop);
    var bd: GpBitmapData = undefined;
    try bitmap.lock(.{
        .X = @intCast((bitmap.w - crop) / 2),
        .Y = @intCast((bitmap.h - crop) / 2),
        .Width = @intCast(crop),
        .Height = @intCast(crop),
    }, &bd);
    defer bitmap.unlock(&bd);

    const out = try a.alloc(u8, @as(usize, out_side) * out_side * 4);
    errdefer a.free(out);
    try boxDownscale(a, &bd, crop, crop, out, out_side, out_side);
    return .{ .w = @intCast(out_side), .h = @intCast(out_side), .bgra = out };
}

pub fn fitSize(sw: u32, sh: u32, max_side: u32) [2]u32 {
    const long = @max(sw, sh);
    if (long <= max_side) return .{ sw, sh };
    const k = @as(f64, @floatFromInt(max_side)) / @as(f64, @floatFromInt(long));
    const dw: u32 = @intFromFloat(@round(@as(f64, @floatFromInt(sw)) * k));
    const dh: u32 = @intFromFloat(@round(@as(f64, @floatFromInt(sh)) * k));
    return .{ @max(dw, 1), @max(dh, 1) };
}

pub fn decodeRasterFit(a: std.mem.Allocator, bytes: []const u8, max_side: u32) !DecodedBitmap {
    if (max_side == 0) return MediaError.ImageDecodeFailed;
    var bitmap = try GdipBitmap.open(bytes);
    defer bitmap.close();
    try bitmap.applyExifOrientation();

    const sw = bitmap.w;
    const sh = bitmap.h;
    const size = fitSize(sw, sh, max_side);
    var bd: GpBitmapData = undefined;
    try bitmap.lock(.{ .X = 0, .Y = 0, .Width = @intCast(sw), .Height = @intCast(sh) }, &bd);
    defer bitmap.unlock(&bd);

    const out = try a.alloc(u8, @as(usize, size[0]) * size[1] * 4);
    errdefer a.free(out);
    if (size[0] == sw and size[1] == sh) {
        const row_bytes: usize = @as(usize, sw) * 4;
        for (0..sh) |y| {
            @memcpy(out[y * row_bytes .. (y + 1) * row_bytes], lockedRow(&bd, sh, y)[0..row_bytes]);
        }
    } else {
        try boxDownscale(a, &bd, sw, sh, out, size[0], size[1]);
    }
    return .{ .w = @intCast(size[0]), .h = @intCast(size[1]), .bgra = out };
}

fn boxDownscale(a: std.mem.Allocator, bd: *const GpBitmapData, sw: u32, sh: u32, dst: []u8, dw: u32, dh: u32) !void {
    const V = @Vector(4, f32);
    const acc = try a.alloc(V, sw);
    defer a.free(acc);
    const step_x = @as(f32, @floatFromInt(sw)) / @as(f32, @floatFromInt(dw));
    const step_y = @as(f32, @floatFromInt(sh)) / @as(f32, @floatFromInt(dh));
    const inv_area: V = @splat(1.0 / (step_x * step_y));
    const last_x: f32 = @floatFromInt(sw);
    const last_y: f32 = @floatFromInt(sh);

    for (0..dh) |oy| {
        @memset(acc, @splat(0));
        const y_lo = @as(f32, @floatFromInt(oy)) * step_y;
        const y_hi = @min(y_lo + step_y, last_y);
        var sy: usize = @intFromFloat(@floor(y_lo));
        while (sy < sh and @as(f32, @floatFromInt(sy)) < y_hi) : (sy += 1) {
            const fy = @as(f32, @floatFromInt(sy));
            const weight: V = @splat(@min(fy + 1, y_hi) - @max(fy, y_lo));
            const row = lockedRow(bd, sh, sy);
            for (acc, 0..) |*sum, x| {
                const px: @Vector(4, u8) = row[x * 4 ..][0..4].*;
                sum.* += @as(V, @floatFromInt(px)) * weight;
            }
        }

        const out_row = dst[oy * dw * 4 ..][0 .. dw * 4];
        for (0..dw) |ox| {
            const x_lo = @as(f32, @floatFromInt(ox)) * step_x;
            const x_hi = @min(x_lo + step_x, last_x);
            var total: V = @splat(0);
            var sx: usize = @intFromFloat(@floor(x_lo));
            while (sx < sw and @as(f32, @floatFromInt(sx)) < x_hi) : (sx += 1) {
                const fx = @as(f32, @floatFromInt(sx));
                total += acc[sx] * @as(V, @splat(@min(fx + 1, x_hi) - @max(fx, x_lo)));
            }
            const mean = @min(@max(total * inv_area + @as(V, @splat(0.5)), @as(V, @splat(0))), @as(V, @splat(255)));
            out_row[ox * 4 ..][0..4].* = @as(@Vector(4, u8), @intFromFloat(mean));
        }
    }
}
