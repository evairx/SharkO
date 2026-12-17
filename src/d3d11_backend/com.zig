const std = @import("std");
const w = @import("../win32.zig");
const devtrace = @import("../devtrace.zig");
const shaders = @import("d3d11_shaders");
const d3d11_backend = @import("../d3d11_backend.zig");
const types = @import("types.zig");
const dxgi_format_b8g8r8a8_unorm = d3d11_backend.dxgi_format_b8g8r8a8_unorm;
const dxgi_swap_effect_discard = d3d11_backend.dxgi_swap_effect_discard;
const dxgi_usage_render_target_output = d3d11_backend.dxgi_usage_render_target_output;
const Guid = types.Guid;
const SwapChainDesc = types.SwapChainDesc;
const ComObject = types.ComObject;
const CompileShader = types.CompileShader;

pub const iid_dxgi_device = Guid{
    .data1 = 0x77db970f,
    .data2 = 0x6276,
    .data3 = 0x48ba,
    .data4 = .{ 0xba, 0x28, 0x07, 0x01, 0x43, 0xb4, 0x39, 0x2c },
};

pub const iid_dxgi_factory = Guid{
    .data1 = 0x7b7166ec,
    .data2 = 0x21c7,
    .data3 = 0x44ae,
    .data4 = .{ 0xb2, 0x1a, 0xc9, 0xae, 0x32, 0x1a, 0xe3, 0x69 },
};

pub const iid_dxgi_swap_chain2 = Guid{
    .data1 = 0xa8be2ac4,
    .data2 = 0x199f,
    .data3 = 0x4946,
    .data4 = .{ 0xb3, 0x31, 0x79, 0x59, 0x9f, 0xb9, 0x8d, 0xe7 },
};

pub const iid_dxgi_factory2 = Guid{
    .data1 = 0x50c83a1c,
    .data2 = 0xe072,
    .data3 = 0x4c48,
    .data4 = .{ 0x87, 0xb0, 0x36, 0x30, 0xfa, 0x36, 0xa6, 0xd0 },
};

pub fn queryInterface(object: *anyopaque, iid: *const Guid) ?*anyopaque {
    const query = method(object, 0, *const fn (*anyopaque, *const Guid, *?*anyopaque) callconv(.winapi) i32);
    var out: ?*anyopaque = null;
    if (query(object, iid, &out) < 0) return null;
    return out;
}

pub fn makeSwapChainDesc(hwnd: w.HWND, width: i32, height: i32) SwapChainDesc {
    return .{
        .buffer_desc = .{
            .width = @intCast(width),
            .height = @intCast(height),
            .refresh_rate = .{ .numerator = 0, .denominator = 1 },
            .format = dxgi_format_b8g8r8a8_unorm,
            .scanline_ordering = 0,
            .scaling = 0,
        },
        .sample_desc = .{ .count = 1, .quality = 0 },
        .buffer_usage = dxgi_usage_render_target_output,
        .buffer_count = 2,
        .output_window = hwnd,
        .windowed = 1,
        .swap_effect = dxgi_swap_effect_discard,
        .flags = 0,
    };
}

pub fn compileShader(compile: CompileShader, source: *const anyopaque, source_len: usize, entry: [*:0]const u8, target: [*:0]const u8, flags: u32) !*anyopaque {
    var code: ?*anyopaque = null;
    var errors: ?*anyopaque = null;
    const t0 = w.clockNow();
    const hr = compile(source, source_len, null, null, null, entry, target, flags, 0, &code, &errors);
    devtrace.mark("DX11: shader {s} compilado en {d} ms.", .{ entry, devtrace.msSince(t0) });
    defer release(errors);
    if (hr < 0) {
        release(code);
        return error.D3DShaderCompilationFailed;
    }
    return code orelse error.D3DShaderCompilationFailed;
}

pub fn inflateShader(a: std.mem.Allocator, s: shaders.Shader) ![]u8 {
    const out = try a.alloc(u8, s.size);
    errdefer a.free(out);
    var in = std.io.fixedBufferStream(s.deflated);
    var sink = std.io.fixedBufferStream(out);
    std.compress.flate.decompress(in.reader(), sink.writer()) catch return error.D3D11ShaderBytecodeDamaged;
    if (sink.pos != s.size) return error.D3D11ShaderBytecodeDamaged;
    return out;
}

pub fn blobBytes(blob: *anyopaque) []const u8 {
    const get_pointer = method(blob, 3, *const fn (*anyopaque) callconv(.winapi) [*]const u8);
    const get_size = method(blob, 4, *const fn (*anyopaque) callconv(.winapi) usize);
    return get_pointer(blob)[0..get_size(blob)];
}

pub fn method(object: *anyopaque, index: usize, comptime Fn: type) Fn {
    const com: *const ComObject = @ptrCast(@alignCast(object));
    return @ptrCast(@alignCast(com.vtable[index]));
}

pub fn release(object: ?*anyopaque) void {
    if (object) |com| {
        const release_method = method(com, 2, *const fn (*anyopaque) callconv(.winapi) u32);
        _ = release_method(com);
    }
}

pub fn featureLevelName(level: u32) []const u8 {
    return switch (level) {
        0xb100 => "Direct3D 11.1",
        0xb000 => "Direct3D 11.0",
        0xa100 => "Direct3D 10.1",
        0xa000 => "Direct3D 10.0",
        else => "Direct3D 11",
    };
}
