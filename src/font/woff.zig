const std = @import("std");
const win32 = @import("../win32.zig");
const font = @import("../font.zig");
const Error = font.Error;

const ComObj = extern struct { vtable: [*]const *const anyopaque };
pub const Guid = extern struct { data1: u32, data2: u16, data3: u16, data4: [8]u8 };

const iid_dwrite_factory5 = Guid{
    .data1 = 0x958db99a,
    .data2 = 0xbe2a,
    .data3 = 0x4f09,
    .data4 = .{ 0xaf, 0x7d, 0x65, 0x18, 0x98, 0x03, 0xd1, 0xd3 },
};

fn comMethod(obj: *anyopaque, idx: usize, comptime Fn: type) Fn {
    const c: *const ComObj = @ptrCast(@alignCast(obj));
    return @ptrCast(@alignCast(c.vtable[idx]));
}

fn comRelease(obj: ?*anyopaque) void {
    if (obj) |o| {
        const rel = comMethod(o, 2, *const fn (*anyopaque) callconv(.winapi) u32);
        _ = rel(o);
    }
}

pub fn isWoffContainer(data: []const u8) bool {
    if (data.len < 4) return false;
    return std.mem.eql(u8, data[0..4], "wOF2") or std.mem.eql(u8, data[0..4], "wOFF");
}

pub fn unpackWoff(a: std.mem.Allocator, data: []const u8) Error![]u8 {
    if (data.len < 4 or data.len > std.math.maxInt(u32)) return Error.Malformed;
    const container_type: u32 = if (std.mem.eql(u8, data[0..4], "wOF2"))
        2
    else if (std.mem.eql(u8, data[0..4], "wOFF"))
        1
    else
        return Error.Unsupported;

    const dll = win32.LoadLibraryExW(win32.utf16z("dwrite.dll"), null, win32.LOAD_LIBRARY_SEARCH_SYSTEM32) orelse return Error.Unsupported;
    defer _ = win32.FreeLibrary(dll);

    const CreateFactory = *const fn (u32, *const Guid, *?*anyopaque) callconv(.winapi) i32;
    const create_fn: CreateFactory = @ptrCast(win32.GetProcAddress(dll, "DWriteCreateFactory") orelse return Error.Unsupported);
    var factory: ?*anyopaque = null;
    if (create_fn(0, &iid_dwrite_factory5, &factory) < 0 or factory == null) return Error.Unsupported;
    defer comRelease(factory);

    const UnpackFn = *const fn (*anyopaque, u32, *const anyopaque, u32, *?*anyopaque) callconv(.winapi) i32;
    const unpack_fn = comMethod(factory.?, 47, UnpackFn);
    var stream: ?*anyopaque = null;
    if (unpack_fn(factory.?, container_type, data.ptr, @intCast(data.len), &stream) < 0 or stream == null) {
        return Error.Malformed;
    }
    defer comRelease(stream);

    const GetSizeFn = *const fn (*anyopaque, *u64) callconv(.winapi) i32;
    var file_size: u64 = 0;
    if (comMethod(stream.?, 5, GetSizeFn)(stream.?, &file_size) < 0) return Error.Malformed;
    if (file_size < 12 or file_size > (32 << 20)) return Error.Malformed;

    const ReadFragFn = *const fn (*anyopaque, *?*const anyopaque, u64, u64, *?*anyopaque) callconv(.winapi) i32;
    const ReleaseFragFn = *const fn (*anyopaque, ?*anyopaque) callconv(.winapi) void;
    var frag_ptr: ?*const anyopaque = null;
    var frag_ctx: ?*anyopaque = null;
    if (comMethod(stream.?, 3, ReadFragFn)(stream.?, &frag_ptr, 0, file_size, &frag_ctx) < 0 or frag_ptr == null) {
        return Error.Malformed;
    }
    defer comMethod(stream.?, 4, ReleaseFragFn)(stream.?, frag_ctx);

    const out = a.alloc(u8, @intCast(file_size)) catch return Error.OutOfMemory;
    const src: [*]const u8 = @ptrCast(frag_ptr.?);
    @memcpy(out, src[0..out.len]);
    return out;
}
