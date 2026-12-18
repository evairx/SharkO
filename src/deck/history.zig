const std = @import("std");
const model = @import("model.zig");

pub const Entry = struct {
    deck: model.Deck,
    current: usize,
    key: u64,
    at_ns: i64,
};

pub const History = struct {
    a: std.mem.Allocator = undefined,
    undo_stack: std.ArrayListUnmanaged(Entry) = .{},
    redo_stack: std.ArrayListUnmanaged(Entry) = .{},
    limit: usize = 80,
    coalesce_ns: i64 = 900 * std.time.ns_per_ms,

    pub fn init(a: std.mem.Allocator) History {
        return .{ .a = a };
    }

    pub fn deinit(self: *History) void {
        self.clear();
        self.undo_stack.deinit(self.a);
        self.redo_stack.deinit(self.a);
        self.* = undefined;
    }

    fn freeStack(stack: *std.ArrayListUnmanaged(Entry)) void {
        for (stack.items) |*e| e.deck.deinit();
        stack.clearRetainingCapacity();
    }

    pub fn clear(self: *History) void {
        freeStack(&self.undo_stack);
        freeStack(&self.redo_stack);
    }

    pub fn record(self: *History, deck: *const model.Deck, current: usize, key: u64, now_ns: i64) !void {
        if (key != 0 and self.redo_stack.items.len == 0 and self.undo_stack.items.len > 0) {
            const last = &self.undo_stack.items[self.undo_stack.items.len - 1];
            if (last.key == key and now_ns - last.at_ns < self.coalesce_ns) {
                last.at_ns = now_ns;
                return;
            }
        }
        try self.undo_stack.ensureUnusedCapacity(self.a, 1);
        const snapshot = try deck.clone(self.a);
        freeStack(&self.redo_stack);
        self.undo_stack.appendAssumeCapacity(.{ .deck = snapshot, .current = current, .key = key, .at_ns = now_ns });
        while (self.undo_stack.items.len > @max(self.limit, 1)) {
            var oldest = self.undo_stack.orderedRemove(0);
            oldest.deck.deinit();
        }
    }

    fn swap(self: *History, from: *std.ArrayListUnmanaged(Entry), to: *std.ArrayListUnmanaged(Entry), deck: *model.Deck, current: *usize) bool {
        if (from.items.len == 0) return false;
        to.ensureUnusedCapacity(self.a, 1) catch return false;
        const snapshot = deck.clone(self.a) catch return false;
        const entry = from.pop().?;
        to.appendAssumeCapacity(.{ .deck = snapshot, .current = current.*, .key = 0, .at_ns = entry.at_ns });
        var old = deck.*;
        deck.* = entry.deck;
        old.deinit();
        current.* = entry.current;
        return true;
    }

    pub fn undo(self: *History, deck: *model.Deck, current: *usize) bool {
        return self.swap(&self.undo_stack, &self.redo_stack, deck, current);
    }

    pub fn redo(self: *History, deck: *model.Deck, current: *usize) bool {
        return self.swap(&self.redo_stack, &self.undo_stack, deck, current);
    }

    pub fn canUndo(self: *const History) bool {
        return self.undo_stack.items.len > 0;
    }

    pub fn canRedo(self: *const History) bool {
        return self.redo_stack.items.len > 0;
    }
};
