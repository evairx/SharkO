//! Reactive Store(T) and element bindings for zero-overhead targeted UI updates.
const std = @import("std");
const w = @import("../win32.zig");
const layout = @import("../layout.zig");
const element = @import("element.zig");
const text = @import("text.zig");

pub const Binding = struct {
    target: *element.Element,
    ctx: ?*anyopaque,
    apply: *const fn (?*anyopaque, *anyopaque) element.Change,
    queue: ?*BindingQueue = null,
    queue_mutex: std.Thread.Mutex = .{},
    unsub_ctx: ?*anyopaque = null,
    unsub: ?*const fn (?*anyopaque) void = null,
    dirty: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    destroyed: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    pub fn markDirty(self: *Binding) void {
        self.queue_mutex.lock();
        defer self.queue_mutex.unlock();
        if (self.destroyed.load(.acquire)) return;
        if (self.dirty.swap(true, .acq_rel)) return;
        (self.queue orelse &dirty_queue).push(self);
    }

    pub fn destroy(self: *Binding) void {
        self.queue_mutex.lock();
        defer self.queue_mutex.unlock();
        self.destroyed.store(true, .release);
        if (self.unsub) |f| f(self.unsub_ctx);
        (self.queue orelse &dirty_queue).remove(self);
    }
};

pub const DirtyItem = struct {
    el: *element.Element,
    ch: element.Change,
};

pub const BindingQueue = struct {
    mu: std.Thread.Mutex = .{},
    list: std.ArrayListUnmanaged(*Binding) = .{},
    in_frame: bool = false,
    wake_fn: ?*const fn (?*anyopaque) void = null,
    wake_ctx: ?*anyopaque = null,

    pub fn setWake(self: *BindingQueue, f: ?*const fn (?*anyopaque) void, ctx: ?*anyopaque) void {
        self.mu.lock();
        self.wake_fn = f;
        self.wake_ctx = ctx;
        self.mu.unlock();
    }

    pub fn beginFrame(self: *BindingQueue) void {
        self.mu.lock();
        self.in_frame = true;
        self.mu.unlock();
    }

    pub fn endFrame(self: *BindingQueue) void {
        self.mu.lock();
        self.in_frame = false;
        const pending = self.list.items.len > 0;
        const wf = self.wake_fn;
        const wc = self.wake_ctx;
        self.mu.unlock();
        if (pending) {
            if (wf) |f| f(wc);
        }
    }

    pub fn push(self: *BindingQueue, b: *Binding) void {
        self.mu.lock();
        self.list.append(w.heap_allocator, b) catch {};
        const wake = !self.in_frame;
        const wf = self.wake_fn;
        const wc = self.wake_ctx;
        self.mu.unlock();
        if (wake) {
            if (wf) |f| f(wc);
        }
    }

    pub fn remove(self: *BindingQueue, b: *Binding) void {
        self.mu.lock();
        defer self.mu.unlock();
        var i: usize = 0;
        while (i < self.list.items.len) {
            if (self.list.items[i] == b) {
                _ = self.list.swapRemove(i);
            } else {
                i += 1;
            }
        }
    }

    pub fn drain(self: *BindingQueue, a: std.mem.Allocator, dst: *std.ArrayListUnmanaged(*Binding)) void {
        dst.clearRetainingCapacity();
        self.mu.lock();
        defer self.mu.unlock();
        if (self.list.items.len == 0) return;
        dst.appendSlice(a, self.list.items) catch {};
        self.list.clearRetainingCapacity();
    }

    pub fn reset(self: *BindingQueue) void {
        self.mu.lock();
        self.list.deinit(w.heap_allocator);
        self.list = .{};
        self.in_frame = false;
        self.wake_fn = null;
        self.wake_ctx = null;
        self.mu.unlock();
    }
};

pub var dirty_queue: BindingQueue = .{};

pub fn flushBindingsInto(
    a: std.mem.Allocator,
    ts_ptr: *anyopaque,
    scratch: *std.ArrayListUnmanaged(*Binding),
    out: *std.ArrayListUnmanaged(DirtyItem),
) element.Change {
    return flushBindingsFrom(&dirty_queue, a, ts_ptr, scratch, out);
}

pub fn flushBindingsFrom(
    queue: *BindingQueue,
    a: std.mem.Allocator,
    ts_ptr: *anyopaque,
    scratch: *std.ArrayListUnmanaged(*Binding),
    out: *std.ArrayListUnmanaged(DirtyItem),
) element.Change {
    queue.drain(a, scratch);
    if (scratch.items.len == 0) return .{};
    var combined = element.Change{};
    for (scratch.items) |b| {
        if (b.destroyed.load(.acquire)) continue;
        if (b.dirty.swap(false, .acq_rel)) {
            const bc = b.apply(b.ctx, ts_ptr);
            if (bc.any()) {
                combined.merge(bc);
                b.target.invalidatePaint();
                out.append(a, .{ .el = b.target, .ch = bc }) catch {};
            }
        }
    }
    scratch.clearRetainingCapacity();
    return combined;
}

pub fn attachBindings(root: *element.Element, queue: *BindingQueue) void {
    for (root.bindings.items) |cleanup| {
        const binding: *Binding = @ptrCast(@alignCast(cleanup.ptr));
        binding.queue_mutex.lock();
        defer binding.queue_mutex.unlock();
        const previous = binding.queue orelse &dirty_queue;
        if (previous == queue) continue;
        previous.remove(binding);
        binding.queue = queue;
        if (binding.dirty.load(.acquire)) queue.push(binding);
    }
    for (root.kids.items) |child| attachBindings(child, queue);
}

/// Thread-safe reactive Store(T) supporting targeted component updates.
pub fn Store(comptime T: type) type {
    return struct {
        const Self = @This();
        const Sub = struct {
            id: u64,
            ctx: ?*anyopaque,
            cb: *const fn (?*anyopaque) void,
        };

        a: std.mem.Allocator,
        mu: std.Thread.RwLock = .{},
        val: T,
        subs: std.ArrayListUnmanaged(Sub) = .{},
        next_id: u64 = 1,

        pub fn init(a: std.mem.Allocator, initial: T) Self {
            return .{ .a = a, .val = initial };
        }

        pub fn deinit(self: *Self) void {
            self.mu.lock();
            self.subs.deinit(self.a);
            self.mu.unlock();
        }

        pub fn get(self: *Self) T {
            self.mu.lockShared();
            defer self.mu.unlockShared();
            return self.val;
        }

        pub fn set(self: *Self, v: T) void {
            self.mu.lock();
            if (eql(self.val, v)) {
                self.mu.unlock();
                return;
            }
            self.val = v;
            var small: [8]Sub = undefined;
            var heap_list: ?[]Sub = null;
            const n = self.subs.items.len;
            const list: []Sub = if (n <= small.len) blk: {
                @memcpy(small[0..n], self.subs.items);
                break :blk small[0..n];
            } else blk: {
                const s = self.a.alloc(Sub, n) catch {
                    self.mu.unlock();
                    return;
                };
                @memcpy(s, self.subs.items);
                heap_list = s;
                break :blk s;
            };
            self.mu.unlock();
            defer if (heap_list) |hl| self.a.free(hl);
            for (list) |sub| sub.cb(sub.ctx);
        }

        pub fn update(self: *Self, f: *const fn (T) T) void {
            self.mu.lock();
            const next = f(self.val);
            if (eql(self.val, next)) {
                self.mu.unlock();
                return;
            }
            self.val = next;
            var small: [8]Sub = undefined;
            var heap_list: ?[]Sub = null;
            const n = self.subs.items.len;
            const list: []Sub = if (n <= small.len) blk: {
                @memcpy(small[0..n], self.subs.items);
                break :blk small[0..n];
            } else blk: {
                const s = self.a.alloc(Sub, n) catch {
                    self.mu.unlock();
                    return;
                };
                @memcpy(s, self.subs.items);
                heap_list = s;
                break :blk s;
            };
            self.mu.unlock();
            defer if (heap_list) |hl| self.a.free(hl);
            for (list) |sub| sub.cb(sub.ctx);
        }

        pub fn subscribe(self: *Self, ctx: ?*anyopaque, cb: *const fn (?*anyopaque) void) u64 {
            self.mu.lock();
            defer self.mu.unlock();
            const id = self.next_id;
            self.next_id += 1;
            self.subs.append(self.a, .{ .id = id, .ctx = ctx, .cb = cb }) catch {};
            return id;
        }

        pub fn unsubscribe(self: *Self, id: u64) void {
            self.mu.lock();
            defer self.mu.unlock();
            for (self.subs.items, 0..) |sub, i| {
                if (sub.id == id) {
                    _ = self.subs.swapRemove(i);
                    return;
                }
            }
        }

        fn eql(a: T, b: T) bool {
            if (T == []const u8) return std.mem.eql(u8, a, b);
            return std.meta.eql(a, b);
        }
    };
}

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

/// Binds a text element to a Store(T) using a formatter or default formatting.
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
