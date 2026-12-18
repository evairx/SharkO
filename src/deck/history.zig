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

    pub fn clear(self: *History) void {
        _ = self;
    }

    pub fn record(self: *History, deck: *const model.Deck, current: usize, key: u64, now_ns: i64) !void {
        _ = self;
        _ = deck;
        _ = current;
        _ = key;
        _ = now_ns;
    }

    pub fn undo(self: *History, deck: *model.Deck, current: *usize) bool {
        _ = self;
        _ = deck;
        _ = current;
        return false;
    }

    pub fn redo(self: *History, deck: *model.Deck, current: *usize) bool {
        _ = self;
        _ = deck;
        _ = current;
        return false;
    }

    pub fn canUndo(self: *const History) bool {
        return self.undo_stack.items.len > 0;
    }

    pub fn canRedo(self: *const History) bool {
        return self.redo_stack.items.len > 0;
    }
};
