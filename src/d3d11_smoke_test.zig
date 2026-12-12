const std = @import("std");
const w = @import("win32.zig");
const r = @import("renderer.zig");
const d3d11 = @import("d3d11_backend.zig");

fn testWindowProc(hwnd: w.HWND, message: u32, wparam: w.WPARAM, lparam: w.LPARAM) callconv(.winapi) w.LRESULT {
    return w.DefWindowProcW(hwnd, message, wparam, lparam);
}

test "DX11 initializes, draws and resizes against a hidden window" {
    const instance = w.GetModuleHandleW(null) orelse return error.ModuleUnavailable;
    const class_name = w.utf16z("GolayoutDx11Smoke");
    const wnd_class = w.WNDCLASSEXW{
        .cbSize = @sizeOf(w.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = testWindowProc,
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

    const hwnd = w.CreateWindowExW(0, class_name, class_name, 0, 0, 0, 64, 64, null, null, instance, null) orelse return error.WindowCreationFailed;
    defer _ = w.DestroyWindow(hwnd);

    var backend = try d3d11.Backend.init(std.testing.allocator, hwnd, 64, 64);
    defer backend.deinit();
    // The F1 HUD shows the feature level as the API and the graphics card by name.
    const info = backend.info();
    try std.testing.expect(std.mem.startsWith(u8, info.api, "Direct3D"));
    try std.testing.expect(info.device.len > 0 and !std.mem.eql(u8, info.device, "GPU"));
    try std.testing.expect(std.unicode.utf8ValidateSlice(info.device));
    // It also reads the RAM Task Manager shows and counts start times from the process start.
    // That RAM is the private working set: the part of the working set no other process shares,
    // read at its documented place in PROCESS_MEMORY_COUNTERS_EX2 (96 bytes on x64).
    try std.testing.expectEqual(@as(usize, 96), @sizeOf(w.PROCESS_MEMORY_COUNTERS_EX2));
    try std.testing.expectEqual(@as(usize, 80), @offsetOf(w.PROCESS_MEMORY_COUNTERS_EX2, "PrivateWorkingSetSize"));
    var counters = w.PROCESS_MEMORY_COUNTERS_EX2{ .cb = @sizeOf(w.PROCESS_MEMORY_COUNTERS_EX2) };
    try std.testing.expect(w.K32GetProcessMemoryInfo(w.GetCurrentProcess(), &counters, counters.cb) != 0);
    const private_ws = w.privateWorkingSetBytes() orelse 0;
    try std.testing.expect(private_ws > 0 and private_ws <= counters.WorkingSetSize);
    try std.testing.expect(w.processStartClockNs() < w.clockNow());
    var renderer = r.Renderer.init(std.testing.allocator);
    defer renderer.deinit();

    renderer.begin(64, 64, 1);
    renderer.clearColor(.{ .r = 0.1, .g = 0.2, .b = 0.3, .a = 1 });
    renderer.rectRounded(8, 8, 40, 32, .{ .tl = 6, .tr = 4, .br = 8, .bl = 2 }, 1, .{ .r = 0.8, .g = 0.2, .b = 0.1, .a = 1 }, .{ .r = 0.1, .g = 0.2, .b = 0.8, .a = 1 });
    const glyph = renderer.upload(2, 2, &.{ 0, 255, 255, 0 }) orelse return error.GlyphUploadFailed;
    renderer.glyph(16, 16, glyph, .{ .r = 1, .g = 1, .b = 1, .a = 1 });
    try backend.present(&renderer);

    try std.testing.expect(try backend.prepare(128, 96));
    renderer.begin(128, 96, 1);
    renderer.clearColor(.{ .r = 0.2, .g = 0.1, .b = 0.3, .a = 1 });
    try backend.present(&renderer);
}
