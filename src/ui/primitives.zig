const std = @import("std");
const layout = @import("../layout.zig");
const element = @import("element.zig");
const color = @import("color.zig");
const style = @import("style.zig");
const store_mod = @import("store.zig");
const text_input = @import("text_input.zig");

pub const Element = element.Element;
pub const Store = store_mod.Store;

pub fn px(value: f32) style.Dim {
    return .{ .unit = .px, .v = value };
}

pub fn rgb(hex: u32) color.Rgba {
    return element.hexColor(hex);
}

pub fn stores(comptime T: type, a: std.mem.Allocator, initial: T) Store(T) {
    return Store(T).init(a, initial);
}

pub fn div(a: std.mem.Allocator) !*Element {
    return Element.create(a, .div);
}

pub fn textNode(a: std.mem.Allocator, value: []const u8) !*Element {
    const e = try Element.create(a, .text);
    e.text = value;
    return e;
}

pub fn textStore(comptime T: type, a: std.mem.Allocator, state: *Store(T), prefix: []const u8, suffix: []const u8) !*Element {
    const e = try Element.create(a, .text);
    errdefer {
        e.deinit();
        a.destroy(e);
    }
    try store_mod.bindTextStore(T, a, e, state, prefix, suffix);
    return e;
}

pub fn displayStore(a: std.mem.Allocator, e: *Element, state: *Store(bool), when_true: layout.Display, when_false: layout.Display) !void {
    try store_mod.bindDisplayStore(a, e, state, when_true, when_false);
}

pub fn nativeGlowStore(a: std.mem.Allocator, e: *Element, state: *Store(element.NativeGlow)) !void {
    try store_mod.bindNativeGlowStore(a, e, state);
}

pub fn menuProgressStore(a: std.mem.Allocator, e: *Element, state: *Store(f32)) !void {
    try store_mod.bindMenuProgressStore(a, e, state);
}

pub fn motionStore(a: std.mem.Allocator, e: *Element, state: *Store(element.Motion)) !void {
    try store_mod.bindMotionStore(a, e, state);
}

pub fn scaleStore(a: std.mem.Allocator, e: *Element, state: *Store(f32)) !void {
    try store_mod.bindScaleStore(a, e, state);
}

pub fn positionStore(a: std.mem.Allocator, e: *Element, state: *Store([2]f32)) !void {
    try store_mod.bindPositionStore(a, e, state);
}

pub fn heightStore(a: std.mem.Allocator, e: *Element, state: *Store(f32)) !void {
    try store_mod.bindHeightStore(a, e, state);
}

pub fn widthStore(a: std.mem.Allocator, e: *Element, state: *Store(f32)) !void {
    try store_mod.bindWidthStore(a, e, state);
}

pub fn inputValueStore(a: std.mem.Allocator, e: *Element, state: *Store([]const u8)) !void {
    try store_mod.bindInputValueStore(a, e, state);
}

pub fn button(a: std.mem.Allocator, label: []const u8) !*Element {
    const e = try Element.create(a, .button);
    errdefer {
        e.deinit();
        a.destroy(e);
    }
    _ = e.with(.{ .display = .flex })
        .with(.{ .align_items = .center })
        .with(.{ .justify = .center })
        .with(.{ .pointer = true });
    if (label.len > 0) {
        const t = try Element.create(a, .text);
        t.text = label;
        e.add(t);
    }
    return e;
}

pub fn canvas(a: std.mem.Allocator) !*Element {
    return Element.create(a, .canvas);
}

pub fn inputText(a: std.mem.Allocator) !*Element {
    const e = try Element.create(a, .input_text);
    errdefer {
        e.deinit();
        a.destroy(e);
    }
    e.has_image_subtree = true;
    e.input_state = try text_input.InputState.create(a);
    _ = e.with(.{ .cursor = .ibeam });
    return e;
}
