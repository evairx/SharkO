const std = @import("std");
const build_options = @import("build_options");
const w = @import("../win32.zig");
const r = @import("../renderer.zig");
const shaders = @import("d3d11_shaders");
const d3d11_backend = @import("../d3d11_backend.zig");
const types = @import("types.zig");
const com = @import("com.zig");
const shader_source = build_options.d3d11_shader_source;
const dxgi_format_b8g8r8a8_unorm = d3d11_backend.dxgi_format_b8g8r8a8_unorm;
const d3d11_compile_enable_strictness = d3d11_backend.d3d11_compile_enable_strictness;
const d3d11_compile_optimization_level3 = d3d11_backend.d3d11_compile_optimization_level3;
const Guid = types.Guid;
const Texture2DDesc = types.Texture2DDesc;
const SubresourceData = types.SubresourceData;
const CompileShader = types.CompileShader;
const Backend = d3d11_backend.Backend;
const compileShader = com.compileShader;
const inflateShader = com.inflateShader;
const blobBytes = com.blobBytes;
const method = com.method;
const release = com.release;

test "DX11 HLSL vertex and pixel shaders compile" {
    const compiler = w.LoadLibraryExW(w.utf16z("d3dcompiler_47.dll"), null, w.LOAD_LIBRARY_SEARCH_SYSTEM32) orelse return error.SkipZigTest;
    defer _ = w.FreeLibrary(compiler);
    const compile = @as(CompileShader, @ptrCast(w.GetProcAddress(compiler, "D3DCompile") orelse return error.SkipZigTest));
    const source: *const anyopaque = @ptrCast(shader_source.ptr);
    const flags = d3d11_compile_enable_strictness | d3d11_compile_optimization_level3;
    const vertex = try compileShader(compile, source, shader_source.len, "vsMain", "vs_5_0", flags);
    defer release(vertex);
    const pixel = try compileShader(compile, source, shader_source.len, "psMain", "ps_5_0", flags);
    defer release(pixel);
    const mesh_vertex = try compileShader(compile, source, shader_source.len, "vsMesh", "vs_5_0", flags);
    defer release(mesh_vertex);
    const mesh_pixel = try compileShader(compile, source, shader_source.len, "psMesh", "ps_5_0", flags);
    defer release(mesh_pixel);
    if (shaders.compiled) {
        const a = std.testing.allocator;
        inline for (.{ .{ vertex, shaders.vs_main }, .{ pixel, shaders.ps_main }, .{ mesh_vertex, shaders.vs_mesh }, .{ mesh_pixel, shaders.ps_mesh } }) |pair| {
            const embedded = try inflateShader(a, pair[1]);
            defer a.free(embedded);
            try std.testing.expectEqualSlices(u8, blobBytes(pair[0]), embedded);
        }
    }
}

pub fn smokeWindowProc(hwnd: w.HWND, message: u32, wparam: w.WPARAM, lparam: w.LPARAM) callconv(.winapi) w.LRESULT {
    return w.DefWindowProcW(hwnd, message, wparam, lparam);
}

test "DX11 draws quad and image ops from separate ranges" {
    const instance = w.GetModuleHandleW(null) orelse return error.ModuleUnavailable;
    const class_name = w.utf16z("GolayoutDx11DrawSmoke");
    const wnd_class = w.WNDCLASSEXW{
        .cbSize = @sizeOf(w.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = smokeWindowProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = instance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = class_name,
        .hIconSm = null,
    };
    if (w.RegisterClassExW(&wnd_class) == 0) return error.WindowClassRegistrationFailed;
    defer _ = w.UnregisterClassW(class_name, instance);

    const hwnd = w.CreateWindowExW(0, class_name, class_name, 0, 0, 0, 128, 64, null, null, instance, null) orelse return error.WindowCreationFailed;
    defer _ = w.DestroyWindow(hwnd);

    var backend = try Backend.init(std.testing.allocator, hwnd, 128, 64);
    defer backend.deinit();
    var renderer = r.Renderer.init(std.testing.allocator);
    defer renderer.deinit();

    renderer.begin(128, 64, 1);
    renderer.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });
    renderer.rect(8, 8, 32, 32, 0, 0, .{ .r = 1, .g = 0, .b = 0, .a = 1 }, .{});
    renderer.flush();
    var image = r.Image{ .w = 1, .h = 1, .bgra = &.{ 0, 255, 0, 255 } };
    renderer.drawImage(48, 8, 16, 16, &image);
    renderer.rect(80, 8, 32, 32, 0, 0, .{ .r = 0, .g = 0, .b = 1, .a = 1 }, .{});
    try backend.drawFrame(&renderer);

    const get_buffer = method(backend.swap_chain.?, 9, *const fn (*anyopaque, u32, *const Guid, *?*anyopaque) callconv(.winapi) i32);
    const texture_iid = Guid{
        .data1 = 0x6f15aaf2,
        .data2 = 0xd208,
        .data3 = 0x4e89,
        .data4 = .{ 0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c },
    };
    var back_buffer: ?*anyopaque = null;
    if (get_buffer(backend.swap_chain.?, 0, &texture_iid, &back_buffer) < 0) return error.D3D11BackBufferUnavailable;
    defer release(back_buffer);

    const staging_desc = Texture2DDesc{
        .width = 128,
        .height = 64,
        .mip_levels = 1,
        .array_size = 1,
        .format = dxgi_format_b8g8r8a8_unorm,
        .sample_desc = .{ .count = 1, .quality = 0 },
        .usage = 3,
        .bind_flags = 0,
        .cpu_access_flags = 0x20000,
        .misc_flags = 0,
    };
    const create_texture = method(backend.device.?, 5, *const fn (*anyopaque, *const Texture2DDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
    var staging: ?*anyopaque = null;
    if (create_texture(backend.device.?, &staging_desc, null, &staging) < 0) return error.D3D11ReadbackTextureFailed;
    defer release(staging);

    const unbind_targets = method(backend.context.?, 33, *const fn (*anyopaque, u32, ?*const ?*anyopaque, ?*anyopaque) callconv(.winapi) void);
    unbind_targets(backend.context.?, 0, null, null);
    const copy = method(backend.context.?, 47, *const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.winapi) void);
    copy(backend.context.?, staging.?, back_buffer.?);

    const MappedSubresource = extern struct {
        data: ?*anyopaque,
        row_pitch: u32,
        depth_pitch: u32,
    };
    var mapped: MappedSubresource = undefined;
    const map = method(backend.context.?, 14, *const fn (*anyopaque, *anyopaque, u32, u32, u32, *MappedSubresource) callconv(.winapi) i32);
    if (map(backend.context.?, staging.?, 0, 1, 0, &mapped) < 0) return error.D3D11ReadbackMapFailed;
    defer {
        const unmap = method(backend.context.?, 15, *const fn (*anyopaque, *anyopaque, u32) callconv(.winapi) void);
        unmap(backend.context.?, staging.?, 0);
    }

    const pixels: [*]const u8 = @ptrCast(mapped.data orelse return error.D3D11ReadbackEmpty);
    const red = pixels[16 * mapped.row_pitch + 16 * 4 ..][0..4];
    const green = pixels[16 * mapped.row_pitch + 56 * 4 ..][0..4];
    const blue = pixels[16 * mapped.row_pitch + 96 * 4 ..][0..4];
    try std.testing.expect(red[2] > 200 and red[1] < 40 and red[0] < 40);
    try std.testing.expect(green[1] > 200 and green[2] < 40 and green[0] < 40);
    try std.testing.expect(blue[0] > 200 and blue[1] < 40 and blue[2] < 40);
}

test "DX11 draws 3D mesh with depth buffer and restores 2D pipeline" {
    const instance = w.GetModuleHandleW(null) orelse return error.ModuleUnavailable;
    const class_name = w.utf16z("GolayoutDx11MeshSmoke");
    const wnd_class = w.WNDCLASSEXW{
        .cbSize = @sizeOf(w.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = smokeWindowProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = instance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = class_name,
        .hIconSm = null,
    };
    if (w.RegisterClassExW(&wnd_class) == 0) return error.WindowClassRegistrationFailed;
    defer _ = w.UnregisterClassW(class_name, instance);

    const hwnd = w.CreateWindowExW(0, class_name, class_name, 0, 0, 0, 128, 64, null, null, instance, null) orelse return error.WindowCreationFailed;
    defer _ = w.DestroyWindow(hwnd);

    var backend = try Backend.init(std.testing.allocator, hwnd, 128, 64);
    defer backend.deinit();
    var renderer = r.Renderer.init(std.testing.allocator);
    defer renderer.deinit();

    const verts = [_]r.MeshVertex{
        .{ .pos = .{ -0.6, -0.6, 0.5 }, .joints = 0, .nrm = .{ 0, 0, 1 }, .weights = 255, .uv = .{ 0, 0 } },
        .{ .pos = .{ 0.6, -0.6, 0.5 }, .joints = 0, .nrm = .{ 0, 0, 1 }, .weights = 255, .uv = .{ 1, 0 } },
        .{ .pos = .{ 0.0, 0.6, 0.5 }, .joints = 0, .nrm = .{ 0, 0, 1 }, .weights = 255, .uv = .{ 0.5, 1 } },
    };
    const idxs = [_]u32{ 0, 1, 2 };
    const prims = [_]r.MeshPrimitive{.{ .index_start = 0, .index_count = 3, .material = 0 }};
    const mats = [_]r.MeshMaterial{.{ .base_color = .{ 0.1, 0.85, 0.95, 1.0 }, .emissive = .{ 0.1, 0.4, 0.5, 1 } }};
    const mesh_data = r.MeshData{
        .id = 42,
        .vertices = &verts,
        .indices = &idxs,
        .primitives = &prims,
        .materials = &mats,
    };
    const ident = [16]f32{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };

    renderer.begin(128, 64, 1);
    renderer.clearColor(.{ .r = 0, .g = 0, .b = 0, .a = 1 });
    renderer.drawMesh(.{
        .mesh = &mesh_data,
        .model_mat = ident,
        .view_proj = ident,
        .cam_pos = .{ 0, 0, 2 },
        .light_dir = .{ 0, 0, 1 },
        .clear_depth = true,
    }, &.{});
    renderer.rect(4, 4, 16, 16, 0, 0, .{ .r = 1, .g = 0, .b = 0, .a = 1 }, .{});
    try backend.drawFrame(&renderer);

    const get_buffer = method(backend.swap_chain.?, 9, *const fn (*anyopaque, u32, *const Guid, *?*anyopaque) callconv(.winapi) i32);
    const texture_iid = Guid{
        .data1 = 0x6f15aaf2,
        .data2 = 0xd208,
        .data3 = 0x4e89,
        .data4 = .{ 0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c },
    };
    var back_buffer: ?*anyopaque = null;
    if (get_buffer(backend.swap_chain.?, 0, &texture_iid, &back_buffer) < 0) return error.D3D11BackBufferUnavailable;
    defer release(back_buffer);

    const staging_desc = Texture2DDesc{
        .width = 128,
        .height = 64,
        .mip_levels = 1,
        .array_size = 1,
        .format = dxgi_format_b8g8r8a8_unorm,
        .sample_desc = .{ .count = 1, .quality = 0 },
        .usage = 3,
        .bind_flags = 0,
        .cpu_access_flags = 0x20000,
        .misc_flags = 0,
    };
    const create_texture = method(backend.device.?, 5, *const fn (*anyopaque, *const Texture2DDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
    var staging: ?*anyopaque = null;
    if (create_texture(backend.device.?, &staging_desc, null, &staging) < 0) return error.D3D11ReadbackTextureFailed;
    defer release(staging);

    const unbind_targets = method(backend.context.?, 33, *const fn (*anyopaque, u32, ?*const ?*anyopaque, ?*anyopaque) callconv(.winapi) void);
    unbind_targets(backend.context.?, 0, null, null);
    const copy = method(backend.context.?, 47, *const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.winapi) void);
    copy(backend.context.?, staging.?, back_buffer.?);

    const MappedSubresource = extern struct {
        data: ?*anyopaque,
        row_pitch: u32,
        depth_pitch: u32,
    };
    var mapped: MappedSubresource = undefined;
    const map = method(backend.context.?, 14, *const fn (*anyopaque, *anyopaque, u32, u32, u32, *MappedSubresource) callconv(.winapi) i32);
    if (map(backend.context.?, staging.?, 0, 1, 0, &mapped) < 0) return error.D3D11ReadbackMapFailed;
    defer {
        const unmap = method(backend.context.?, 15, *const fn (*anyopaque, *anyopaque, u32) callconv(.winapi) void);
        unmap(backend.context.?, staging.?, 0);
    }

    const pixels: [*]const u8 = @ptrCast(mapped.data orelse return error.D3D11ReadbackEmpty);
    const tri_center = pixels[32 * mapped.row_pitch + 64 * 4 ..][0..4];
    const red_2d = pixels[10 * mapped.row_pitch + 10 * 4 ..][0..4];
    try std.testing.expect(tri_center[0] > 120 and tri_center[1] > 100);
    try std.testing.expect(red_2d[2] > 200 and red_2d[1] < 40 and red_2d[0] < 40);
}
