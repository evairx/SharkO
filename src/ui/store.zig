const std = @import("std");
const w = @import("../win32.zig");
const element = @import("element.zig");
const bindings = @import("store/bindings.zig");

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
        defer self.mu.unlock();
        self.in_frame = false;
        if (self.list.items.len > 0) {
            if (self.wake_fn) |f| f(self.wake_ctx);
        }
    }

    pub fn push(self: *BindingQueue, b: *Binding) void {
        self.mu.lock();
        defer self.mu.unlock();
        self.list.append(w.heap_allocator, b) catch {};
        if (!self.in_frame) {
            if (self.wake_fn) |f| f(self.wake_ctx);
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

pub const bindNativeGlowStore = bindings.bindNativeGlowStore;
pub const bindMenuProgressStore = bindings.bindMenuProgressStore;
pub const bindMotionStore = bindings.bindMotionStore;
pub const bindScaleStore = bindings.bindScaleStore;
pub const bindPositionStore = bindings.bindPositionStore;
pub const bindHeightStore = bindings.bindHeightStore;
pub const bindWidthStore = bindings.bindWidthStore;
pub const bindInputValueStore = bindings.bindInputValueStore;
pub const bindTextStore = bindings.bindTextStore;
pub const bindDisplayStore = bindings.bindDisplayStore;
