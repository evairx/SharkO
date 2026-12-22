const std = @import("std");
const w = @import("../win32.zig");
const r = @import("../renderer.zig");
const tests = @import("tests.zig");
const d3d11_backend = @import("../d3d11_backend.zig");
const types = @import("types.zig");
const com = @import("com.zig");
const smokeWindowProc = tests.smokeWindowProc;
const dxgi_format_b8g8r8a8_unorm = d3d11_backend.dxgi_format_b8g8r8a8_unorm;
const Guid = types.Guid;
const Texture2DDesc = types.Texture2DDesc;
const SubresourceData = types.SubresourceData;
const Backend = d3d11_backend.Backend;
const method = com.method;
const release = com.release;

test "DX11 draws frosted glass card with backdrop blur" {
    const instance = w.GetModuleHandleW(null) orelse return error.ModuleUnavailable;
    const class_name = w.utf16z("GolayoutDx11GlassSmoke");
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
    renderer.clearColor(.{ .r = 0.02, .g = 0.12, .b = 0.24, .a = 1 });
    renderer.rect(0, 0, 64, 64, 0, 0, .{ .r = 0.1, .g = 0.85, .b = 1.0, .a = 1 }, .{});
    renderer.glassCard(
        24,
        12,
        80,
        40,
        .{ .tl = 10, .tr = 10, .br = 10, .bl = 10 },
        1.5,
        .{ .r = 0.02 * 0.6, .g = 0.10 * 0.6, .b = 0.20 * 0.6, .a = 0.6 },
        .{ .r = 0.35 * 0.8, .g = 0.70 * 0.8, .b = 0.95 * 0.8, .a = 0.8 },
        12,
        1.0,
    );
    try backend.drawFrame(&renderer);

    const pixels = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(pixels);
    const left_glass = pixels[(32 * 128 + 40) * 4 ..][0..4];
    const right_glass = pixels[(32 * 128 + 88) * 4 ..][0..4];
    try std.testing.expect(left_glass[0] > right_glass[0] + 25);
    try std.testing.expect(left_glass[1] > right_glass[1] + 25);
}

test "DX11 frosted glass blurs a hard edge smoothly from the backdrop's mips" {
    const instance = w.GetModuleHandleW(null) orelse return error.ModuleUnavailable;
    const class_name = w.utf16z("GolayoutDx11FrostSmoke");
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

    // A hard edge at x = 64 (bright left, dark right) under frosted glass
    // that covers it all, its tint at 20%.
    renderer.begin(128, 64, 1);
    renderer.clearColor(.{ .r = 0.02, .g = 0.08, .b = 0.14, .a = 1 });
    renderer.rect(0, 0, 64, 64, 0, 0, .{ .r = 0.9, .g = 0.9, .b = 0.9, .a = 1 }, .{});
    renderer.glassCardEx(0, 0, 128, 64, .{}, 0, .{ .r = 0.016 * 0.2, .g = 0.082 * 0.2, .b = 0.141 * 0.2, .a = 0.2 }, .{}, 24, 0, 1, 0);
    try backend.drawFrame(&renderer);

    const pixels = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(pixels);
    const green = struct {
        fn at(px: []const u8, x: usize) u8 {
            return px[(32 * 128 + x) * 4 + 1];
        }
    }.at;
    // The edge is soft: just left of it is darker than far left, just right
    // of it brighter than far right, and the middle sits between them.
    try std.testing.expect(green(pixels, 6) > green(pixels, 58) + 8);
    try std.testing.expect(green(pixels, 70) > green(pixels, 122) + 8);
    try std.testing.expect(green(pixels, 58) > green(pixels, 70));
}

test "DX11 glass fades as a whole with its element" {
    const instance = w.GetModuleHandleW(null) orelse return error.ModuleUnavailable;
    const class_name = w.utf16z("GolayoutDx11FadeSmoke");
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

    // A pane with a solid tint over a dark scene: half faded it is half as
    // strong, gone it leaves the scene untouched.
    const Shot = struct {
        fn take(b: *Backend, rr: *r.Renderer, alpha: f32) !u8 {
            rr.begin(128, 64, 1);
            rr.clearColor(.{ .r = 0.02, .g = 0.08, .b = 0.14, .a = 1 });
            rr.alpha_mul = alpha;
            rr.glassCard(24, 4, 80, 56, .{}, 0, .{ .r = 0.8, .g = 0.8, .b = 0.8, .a = 1 }, .{}, 8, 0);
            rr.alpha_mul = 1;
            try b.drawFrame(rr);
            const px = try readBackBuffer(b, std.testing.allocator, 128, 64);
            defer std.testing.allocator.free(px);
            return px[(32 * 128 + 64) * 4 + 1];
        }
    };
    const whole: f32 = @floatFromInt(try Shot.take(&backend, &renderer, 1));
    const half: f32 = @floatFromInt(try Shot.take(&backend, &renderer, 0.5));
    const gone: f32 = @floatFromInt(try Shot.take(&backend, &renderer, 0));
    try std.testing.expect(whole > 150);
    try std.testing.expectApproxEqAbs((whole + 0.08 * 255) / 2, half, 4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.08 * 255), gone, 2);
}

test "DX11 frosted pane and a drop next to it join like slime" {
    const instance = w.GetModuleHandleW(null) orelse return error.ModuleUnavailable;
    const class_name = w.utf16z("GolayoutDx11SlimeSmoke");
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

    // 6 px apart: the neck fills the gap, and only while there is a drop.
    const Shot = struct {
        fn take(b: *Backend, rr: *r.Renderer, radius: f32) ![2]u8 {
            rr.begin(128, 64, 1);
            rr.clearColor(.{ .r = 0.02, .g = 0.08, .b = 0.14, .a = 1 });
            rr.frostedSlime(60, 16, 50, 32, 8, .{ .x = 44, .y = 32, .r = radius }, 0, .{ .r = 0.8, .g = 0.8, .b = 0.8, .a = 1 }, .{}, 8);
            try b.drawFrame(rr);
            const px = try readBackBuffer(b, std.testing.allocator, 128, 64);
            defer std.testing.allocator.free(px);
            return .{ px[(32 * 128 + 57) * 4 + 1], px[(32 * 128 + 37) * 4 + 1] };
        }
    };
    const joined = try Shot.take(&backend, &renderer, 10);
    try std.testing.expect(joined[0] > 150 and joined[1] > 150);
    const alone = try Shot.take(&backend, &renderer, 0);
    try std.testing.expect(alone[0] < 40 and alone[1] < 40);
}

test "DX11 typed-letter ripple shows a ring, fades at the cut edge and ends clean" {
    const instance = w.GetModuleHandleW(null) orelse return error.ModuleUnavailable;
    const class_name = w.utf16z("GolayoutDx11RippleSmoke");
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
    renderer.gpu_active = true;

    const background = r.Color{ .r = 0.02, .g = 0.12, .b = 0.24, .a = 1 };
    const blue = 0;
    const at = struct {
        fn px(pixels: []const u8, x: usize, y: usize) u8 {
            return pixels[(y * 128 + x) * 4 + blue];
        }
    }.px;

    renderer.begin(128, 64, 1);
    renderer.clearColor(background);
    try backend.drawFrame(&renderer);
    const bare = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(bare);

    renderer.begin(128, 64, 1);
    renderer.clearColor(background);
    renderer.waterLetterPulse(64, 32, 24, 0.35, 1.3, 54, 0, 128, 64);
    try backend.drawFrame(&renderer);
    const mid = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(mid);

    var ring: u8 = 0;
    for (74..86) |x| ring = @max(ring, at(mid, x, 32));
    try std.testing.expect(ring > at(bare, 80, 32) + 15);
    for (0..64) |y| try std.testing.expect(at(mid, 54, y) <= at(bare, 54, y) + 3);

    renderer.begin(128, 64, 1);
    renderer.clearColor(background);
    renderer.waterLetterPulse(64, 32, 24, 1.0, 1.3, 54, 0, 128, 64);
    try backend.drawFrame(&renderer);
    const done = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(done);
    for (0..64) |y| {
        for (40..90) |x| try std.testing.expect(at(done, x, y) <= at(bare, x, y) + 1);
    }
}

test "DX11 pan swipe smears the picture drawn before it along the pan" {
    const instance = w.GetModuleHandleW(null) orelse return error.ModuleUnavailable;
    const class_name = w.utf16z("GolayoutDx11SwipeSmoke");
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
    renderer.gpu_active = true;

    const background = r.Color{ .r = 0.02, .g = 0.12, .b = 0.24, .a = 1 };
    const stripe = r.Color{ .r = 0.1, .g = 0.85, .b = 1.0, .a = 1 };
    renderer.begin(128, 64, 1);
    renderer.clearColor(background);
    renderer.rect(60, 0, 8, 64, 0, 0, stripe, .{});
    renderer.panSwipe(0, 0, 128, 64, 32, 0, 0, 0);
    try backend.drawFrame(&renderer);
    const still = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(still);

    renderer.begin(128, 64, 1);
    renderer.clearColor(background);
    renderer.rect(60, 0, 8, 64, 0, 0, stripe, .{});
    renderer.panSwipe(0, 0, 128, 64, 32, 1, 0, 0);
    try backend.drawFrame(&renderer);
    const moving = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(moving);

    const green = 1;
    const at = struct {
        fn px(pixels: []const u8, x: usize) u8 {
            return pixels[(32 * 128 + x) * 4 + green];
        }
    }.px;
    try std.testing.expect(at(still, 74) < 40);
    try std.testing.expect(at(moving, 74) > at(still, 74) + 25);
    try std.testing.expect(at(moving, 54) > at(still, 54) + 25);
    try std.testing.expect(at(moving, 64) < at(still, 64));
    try std.testing.expect(at(moving, 20) < 50);

    renderer.begin(128, 64, 1);
    renderer.clearColor(background);
    renderer.panSwipeLight(0, 0, 128, 64, 32, 1, 0.5, 0);
    try backend.drawFrame(&renderer);
    const lit = try readBackBuffer(&backend, std.testing.allocator, 128, 64);
    defer std.testing.allocator.free(lit);
    try std.testing.expect(at(lit, 64) > at(still, 20) + 40);
    try std.testing.expect(at(lit, 10) < at(still, 20) + 15);
}

pub fn readBackBuffer(backend: *Backend, a: std.mem.Allocator, width: u32, height: u32) ![]u8 {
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
        .width = width,
        .height = height,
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

    const src: [*]const u8 = @ptrCast(mapped.data orelse return error.D3D11ReadbackEmpty);
    const row_bytes = @as(usize, width) * 4;
    const out = try a.alloc(u8, row_bytes * height);
    for (0..height) |y| @memcpy(out[y * row_bytes ..][0..row_bytes], src[y * mapped.row_pitch ..][0..row_bytes]);
    return out;
}
