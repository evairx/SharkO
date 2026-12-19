const std = @import("std");
const layout = @import("../../layout.zig");
const element = @import("../element.zig");
const text = @import("../text.zig");
const store_file = @import("../store.zig");
const Binding = store_file.Binding;
const Store = store_file.Store;

pub fn bindNativeGlowStore(a: std.mem.Allocator, elem: *element.Element, st: *Store(element.NativeGlow)) !void {
    try bindElementValueStore(element.NativeGlow, a, elem, st, applyNativeGlow);
}

pub fn bindMenuProgressStore(a: std.mem.Allocator, elem: *element.Element, st: *Store(f32)) !void {
    try bindElementValueStore(f32, a, elem, st, applyMenuProgress);
}

pub fn bindMotionStore(a: std.mem.Allocator, elem: *element.Element, st: *Store(element.Motion)) !void {
    try bindElementValueStore(element.Motion, a, elem, st, applyMotion);
}

pub fn bindScaleStore(a: std.mem.Allocator, elem: *element.Element, st: *Store(f32)) !void {
    try bindElementValueStore(f32, a, elem, st, applyScale);
}

pub fn bindPositionStore(a: std.mem.Allocator, elem: *element.Element, st: *Store([2]f32)) !void {
    try bindElementValueStore([2]f32, a, elem, st, applyPosition);
}

/// Binds the element's width (px) to a store. A width of 0 or less hides
/// the element (display none); anything above shows it as flex. Every change
/// is reported as a layout change so the frame relayouts the same frame.
pub fn bindHeightStore(a: std.mem.Allocator, elem: *element.Element, st: *Store(f32)) !void {
    try bindElementValueStore(f32, a, elem, st, applyHeight);
}

pub fn bindWidthStore(a: std.mem.Allocator, elem: *element.Element, st: *Store(f32)) !void {
    try bindElementValueStore(f32, a, elem, st, applyWidth);
}

/// Keeps a one-line input's text equal to the store, except while the
/// person is typing in it, so their caret and half-typed number stay put.
pub fn bindInputValueStore(a: std.mem.Allocator, elem: *element.Element, st: *Store([]const u8)) !void {
    try bindElementValueStore([]const u8, a, elem, st, applyInputValue);
}

fn bindElementValueStore(
    comptime T: type,
    a: std.mem.Allocator,
    elem: *element.Element,
    st: *Store(T),
    apply_value: *const fn (*element.Element, T) element.Change,
) !void {
    const Ctx = struct {
        a: std.mem.Allocator,
        elem: *element.Element,
        store: *Store(T),
        apply_value: *const fn (*element.Element, T) element.Change,
        sub_id: u64 = 0,
        binding: *Binding = undefined,

        fn onStoreChange(raw: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.binding.markDirty();
        }

        fn apply(raw: ?*anyopaque, _: *anyopaque) element.Change {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            return self.apply_value(self.elem, self.store.get());
        }

        fn unsub(raw: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.store.unsubscribe(self.sub_id);
            self.a.destroy(self);
        }
    };

    const DestroyHelper = struct {
        fn destroy(ptr: *anyopaque, al: std.mem.Allocator) void {
            const b: *Binding = @ptrCast(@alignCast(ptr));
            b.destroy();
            al.destroy(b);
        }
    };

    const ctx = try a.create(Ctx);
    errdefer a.destroy(ctx);
    var subscribed = false;
    errdefer if (subscribed) st.unsubscribe(ctx.sub_id);
    ctx.* = .{ .a = a, .elem = elem, .store = st, .apply_value = apply_value };

    const b = try a.create(Binding);
    errdefer a.destroy(b);
    b.* = .{
        .target = elem,
        .ctx = ctx,
        .apply = Ctx.apply,
        .unsub_ctx = ctx,
        .unsub = Ctx.unsub,
    };
    ctx.binding = b;
    ctx.sub_id = st.subscribe(ctx, Ctx.onStoreChange);
    subscribed = true;
    _ = apply_value(elem, st.get());
    try elem.attachBindingCleanup(.{ .ptr = b, .destroy = DestroyHelper.destroy });
}

fn applyNativeGlow(elem: *element.Element, glow: element.NativeGlow) element.Change {
    return .{ .paint = elem.setNativeGlow(glow) };
}

fn applyMenuProgress(elem: *element.Element, progress: f32) element.Change {
    const scale = 0.92 + 0.08 * progress;
    const style_change = elem.setBaseStyle(.{ .scale = scale }) catch return .{};
    const moved = elem.moveTo(0, 32 + 8 * progress);
    return .{
        .layout = style_change.layout,
        .paint = style_change.paint or moved,
        .moved = moved,
    };
}

fn applyMotion(elem: *element.Element, m: element.Motion) element.Change {
    var c = element.Change{};
    const s = if (m.scale > 0.001) m.scale else 0.001;
    c.merge(elem.setBaseStyle(.{ .scale = s }) catch .{});
    c.merge(elem.setBaseStyle(.{ .opacity = m.opacity }) catch .{});
    if (m.bg) |b| c.merge(elem.setBaseStyle(.{ .bg = b }) catch .{});
    if (m.color) |col| c.merge(elem.setBaseStyle(.{ .color = col }) catch .{});
    if (m.move) {
        const moved = elem.moveTo(m.x, m.y);
        c.paint = c.paint or moved;
        c.moved = c.moved or moved;
    }
    return c;
}

fn applyPosition(elem: *element.Element, pos: [2]f32) element.Change {
    const moved = elem.moveTo(pos[0], pos[1]);
    return .{ .paint = moved, .moved = moved };
}

fn applyWidth(elem: *element.Element, width: f32) element.Change {
    var c = element.Change{ .layout = true, .paint = true };
    if (width > 0) {
        c.merge(elem.setBaseStyle(.{ .width = .{ .unit = .px, .v = width } }) catch .{});
        c.merge(elem.setBaseStyle(.{ .display = .flex }) catch .{});
    } else {
        c.merge(elem.setBaseStyle(.{ .display = .none }) catch .{});
    }
    return c;
}

fn applyHeight(elem: *element.Element, height: f32) element.Change {
    var c = element.Change{ .layout = true, .paint = true };
    const h = if (height > 0) height else 0;
    c.merge(elem.setBaseStyle(.{ .height = .{ .unit = .px, .v = h } }) catch .{});
    return c;
}

fn applyInputValue(elem: *element.Element, v: []const u8) element.Change {
    const is = elem.input_state orelse return .{};
    if (is.focused) return .{};
    if (std.mem.eql(u8, is.getValue(), v)) return .{};
    is.setValue(v);
    return .{ .layout = true, .paint = true };
}

fn applyScale(elem: *element.Element, scale: f32) element.Change {
    const s = if (scale > 0.01) scale else 1.0;
    return elem.setBaseStyle(.{ .scale = s }) catch .{};
}

fn join3(a: std.mem.Allocator, p: []const u8, mid: []const u8, s: []const u8) ![]u8 {
    const out = try a.alloc(u8, p.len + mid.len + s.len);
    @memcpy(out[0..p.len], p);
    @memcpy(out[p.len .. p.len + mid.len], mid);
    @memcpy(out[p.len + mid.len ..], s);
    return out;
}

fn formatIntDec(buf: *[32]u8, comptime T: type, v: T) []const u8 {
    var pos: usize = buf.len;
    const neg = @typeInfo(T).int.signedness == .signed and v < 0;
    var mag: std.meta.Int(.unsigned, @typeInfo(T).int.bits) = if (neg) @abs(v) else @intCast(v);
    while (true) {
        pos -= 1;
        buf[pos] = @intCast('0' + (mag % 10));
        mag /= 10;
        if (mag == 0) break;
    }
    if (neg) {
        pos -= 1;
        buf[pos] = '-';
    }
    return buf[pos..];
}

pub fn bindTextStore(comptime T: type, a: std.mem.Allocator, elem: *element.Element, st: *Store(T), prefix: []const u8, suffix: []const u8) !void {
    const Ctx = struct {
        a: std.mem.Allocator,
        elem: *element.Element,
        store: *Store(T),
        prefix: []const u8,
        suffix: []const u8,
        sub_id: u64 = 0,
        binding: *Binding = undefined,

        fn format(self: *@This()) ![]u8 {
            const v = self.store.get();
            if (T == []const u8) {
                return join3(self.a, self.prefix, v, self.suffix);
            } else if (@typeInfo(T) == .bool) {
                return join3(self.a, self.prefix, if (v) "true" else "false", self.suffix);
            } else if (@typeInfo(T) == .int) {
                var num_buf: [32]u8 = undefined;
                return join3(self.a, self.prefix, formatIntDec(&num_buf, T, v), self.suffix);
            } else {
                return std.fmt.allocPrint(self.a, "{s}{d}{s}", .{ self.prefix, v, self.suffix });
            }
        }

        fn onStoreChange(raw: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.binding.markDirty();
        }

        fn apply(raw: ?*anyopaque, ts_ptr: *anyopaque) element.Change {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            const ts: *text.Typesetter = @ptrCast(@alignCast(ts_ptr));
            const formatted = self.format() catch return .{};
            return ts.updateTextOwned(self.elem, formatted);
        }

        fn unsub(raw: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.store.unsubscribe(self.sub_id);
            self.a.destroy(self);
        }
    };

    const DestroyHelper = struct {
        fn destroy(ptr: *anyopaque, al: std.mem.Allocator) void {
            const b: *Binding = @ptrCast(@alignCast(ptr));
            b.destroy();
            al.destroy(b);
        }
    };

    const ctx = try a.create(Ctx);
    errdefer a.destroy(ctx);
    ctx.* = .{ .a = a, .elem = elem, .store = st, .prefix = prefix, .suffix = suffix };

    const b = try a.create(Binding);
    errdefer a.destroy(b);
    b.* = .{
        .target = elem,
        .ctx = ctx,
        .apply = Ctx.apply,
        .unsub_ctx = ctx,
        .unsub = Ctx.unsub,
    };
    ctx.binding = b;
    ctx.sub_id = st.subscribe(ctx, Ctx.onStoreChange);

    const initial = try ctx.format();
    elem.setInitialOwnedText(initial);
    try elem.attachBindingCleanup(.{ .ptr = b, .destroy = DestroyHelper.destroy });
}

pub fn bindDisplayStore(
    a: std.mem.Allocator,
    elem: *element.Element,
    st: *Store(bool),
    when_true: layout.Display,
    when_false: layout.Display,
) !void {
    const Ctx = struct {
        a: std.mem.Allocator,
        elem: *element.Element,
        store: *Store(bool),
        when_true: layout.Display,
        when_false: layout.Display,
        sub_id: u64 = 0,
        binding: *Binding = undefined,

        fn onStoreChange(raw: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.binding.markDirty();
        }

        fn apply(raw: ?*anyopaque, _: *anyopaque) element.Change {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            const next = if (self.store.get()) self.when_true else self.when_false;
            if (self.elem.node.style.display == next) return .{};
            _ = self.elem.display(next);
            return .{ .paint = true, .layout = true };
        }

        fn unsub(raw: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.store.unsubscribe(self.sub_id);
            self.a.destroy(self);
        }
    };

    const DestroyHelper = struct {
        fn destroy(ptr: *anyopaque, al: std.mem.Allocator) void {
            const b: *Binding = @ptrCast(@alignCast(ptr));
            b.destroy();
            al.destroy(b);
        }
    };

    const ctx = try a.create(Ctx);
    errdefer a.destroy(ctx);
    var subscribed = false;
    errdefer if (subscribed) st.unsubscribe(ctx.sub_id);
    ctx.* = .{
        .a = a,
        .elem = elem,
        .store = st,
        .when_true = when_true,
        .when_false = when_false,
    };

    const b = try a.create(Binding);
    errdefer a.destroy(b);
    b.* = .{
        .target = elem,
        .ctx = ctx,
        .apply = Ctx.apply,
        .unsub_ctx = ctx,
        .unsub = Ctx.unsub,
    };
    ctx.binding = b;
    ctx.sub_id = st.subscribe(ctx, Ctx.onStoreChange);
    subscribed = true;

    _ = elem.display(if (st.get()) when_true else when_false);
    try elem.attachBindingCleanup(.{ .ptr = b, .destroy = DestroyHelper.destroy });
}
