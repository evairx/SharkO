const std = @import("std");
const build_options = @import("build_options");
const layout = @import("../layout.zig");
const gpu = @import("../renderer.zig");
const element = @import("element.zig");
const text = @import("text.zig");
const enabled = @import("profiler/enabled.zig");
const serialize = @import("profiler/serialize.zig");
const elementZigSource = serialize.elementZigSource;

pub const Phase = enum(usize) {
    layout = 0,
    paint = 1,
    overlay = 2,
    swapchain = 3,
    submit = 4,
    wait = 5,
    outside = 6,
};

pub const Profiler = if (!build_options.devtools) struct {
    visible: bool = false,
    pub fn init(_: std.mem.Allocator, _: *text.Typesetter, _: *element.Element) !Profiler {
        return .{};
    }
    pub fn initWithoutPanel(_: std.mem.Allocator, _: *text.Typesetter, _: *element.Element) !Profiler {
        return .{};
    }
    pub fn deinit(_: *Profiler) void {}
    pub fn toggle(_: *Profiler) void {}
    pub fn setVisible(_: *Profiler, _: bool) void {}
    pub fn setNotify(_: *Profiler, _: ?*const fn (?*anyopaque) void, _: ?*anyopaque) void {}
    pub fn setCloseWindow(_: *Profiler, _: ?*const fn (?*anyopaque) void, _: ?*anyopaque) void {}
    pub fn setStyleChange(_: *Profiler, _: ?*const fn (*element.Element, element.Change, ?*anyopaque) void, _: ?*anyopaque) void {}
    pub fn panelRoot(_: *const Profiler) ?*element.Element {
        return null;
    }
    pub fn copySelected(_: *Profiler) void {}
    pub fn begin(_: *Profiler, _: *const gpu.Renderer) void {}
    pub fn endFrame(_: *Profiler, _: bool) void {}
    pub fn recordLayout(_: *Profiler, _: i64, _: bool) void {}
    pub fn recordResize(_: *Profiler, _: i64) void {}
    pub fn paintedApp(_: *Profiler, _: i64) void {}
    pub fn setOverlayTime(_: *Profiler, _: i64) void {}
    pub fn markPartial(_: *Profiler) void {}
    pub fn sync(_: *Profiler, _: i64) bool {
        return false;
    }
    pub fn syncFallbackNeeded(_: *const Profiler, _: []const layout.Rect, _: i64) bool {
        return false;
    }
    pub fn animating(_: *const Profiler, _: i64) bool {
        return false;
    }
    pub fn needsRedraw(_: *const Profiler, _: i64) bool {
        return false;
    }
    pub fn box(_: *const Profiler) layout.Rect {
        return .{};
    }
    pub fn collectDirtyClips(_: *Profiler, _: *std.ArrayListUnmanaged(layout.Rect), _: std.mem.Allocator, _: bool, _: i64) void {}
    pub fn draw(_: *Profiler, _: *gpu.Renderer, _: *text.Typesetter, _: f32, _: f32, _: f32, _: i64) bool {
        return false;
    }
} else enabled.Profiler;

test "selected component serializes its styles and escaped child text" {
    const a = std.testing.allocator;
    const root = try element.Element.create(a, .div);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.bg(0x191919);
    _ = root.hover_of(&.{.{ .bg = element.hexColor(0xFFFFFF) }});
    const child = try element.Element.create(a, .text);
    child.text = "copied \"text\"\n";
    root.add(child);

    const source = try elementZigSource(a, root);
    defer a.free(source);

    try std.testing.expect(std.mem.indexOf(u8, source, "const element_0 = try ui.div(a);") != null);
    try std.testing.expect(std.mem.indexOf(u8, source, ".bg = .{ .r = ") != null);
    try std.testing.expect(std.mem.indexOf(u8, source, ".hover_of(&.{") != null);
    try std.testing.expect(std.mem.indexOf(u8, source, "copied \\\"text\\\"\\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, source, "element_0.add(element_1);") != null);
}
