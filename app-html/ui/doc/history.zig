const std = @import("std");
const model = @import("model.zig");
const Pos = model.Pos;

pub const Edit = enum { typing, delete, other, format };

const max_steps = 100;
const merge_ns: i64 = 1_200_000_000;

pub const Snap = struct {
    blocks: []model.Block,
    caret: Pos,
    anchor: Pos,

    fn free(self: Snap, a: std.mem.Allocator) void {
        for (self.blocks) |*b| b.deinit(a);
        a.free(self.blocks);
    }
};

fn take(a: std.mem.Allocator, doc: *model.Doc, caret: Pos, anchor: Pos) !Snap {
    const out = try a.alloc(model.Block, doc.blocks.items.len);
    var n: usize = 0;
    errdefer {
        for (out[0..n]) |*b| b.deinit(a);
        a.free(out);
    }
    for (doc.blocks.items) |*b| {
        out[n] = try b.clone(a);
        n += 1;
    }
    return .{ .blocks = out, .caret = caret, .anchor = anchor };
}

fn restore(doc: *model.Doc, snap: Snap) void {
    for (doc.blocks.items) |*b| b.deinit(doc.a);
    doc.blocks.clearRetainingCapacity();
    doc.blocks.appendSlice(doc.a, snap.blocks) catch {};
    doc.a.free(snap.blocks);
    doc.version += 1;
}

pub const History = struct {
    undos: std.ArrayListUnmanaged(Snap) = .{},
    redos: std.ArrayListUnmanaged(Snap) = .{},
    last: Edit = .other,
    last_ns: i64 = 0,

    pub fn deinit(self: *History, a: std.mem.Allocator) void {
        for (self.undos.items) |s| s.free(a);
        for (self.redos.items) |s| s.free(a);
        self.undos.deinit(a);
        self.redos.deinit(a);
    }

    fn clearRedo(self: *History, a: std.mem.Allocator) void {
        for (self.redos.items) |s| s.free(a);
        self.redos.clearRetainingCapacity();
    }

    pub fn record(self: *History, doc: *model.Doc, caret: Pos, anchor: Pos, kind: Edit, now: i64) void {
        const a = doc.a;
        const merge = (kind == .typing or kind == .delete) and kind == self.last and now - self.last_ns < merge_ns and self.undos.items.len > 0;
        self.last = kind;
        self.last_ns = now;
        if (merge) return;
        const snap = take(a, doc, caret, anchor) catch return;
        self.undos.append(a, snap) catch {
            snap.free(a);
            return;
        };
        if (self.undos.items.len > max_steps) {
            self.undos.items[0].free(a);
            _ = self.undos.orderedRemove(0);
        }
        self.clearRedo(a);
    }

    pub fn breakMerge(self: *History) void {
        self.last = .other;
    }

    pub fn canUndo(self: *const History) bool {
        return self.undos.items.len > 0;
    }

    pub fn canRedo(self: *const History) bool {
        return self.redos.items.len > 0;
    }

    fn swap(from: *std.ArrayListUnmanaged(Snap), to: *std.ArrayListUnmanaged(Snap), doc: *model.Doc, caret: Pos, anchor: Pos) ?[2]Pos {
        const snap = from.pop() orelse return null;
        const now = take(doc.a, doc, caret, anchor) catch {
            from.append(doc.a, snap) catch snap.free(doc.a);
            return null;
        };
        to.append(doc.a, now) catch now.free(doc.a);
        restore(doc, snap);
        return .{ snap.caret, snap.anchor };
    }

    pub fn undo(self: *History, doc: *model.Doc, caret: Pos, anchor: Pos) ?[2]Pos {
        self.last = .other;
        return swap(&self.undos, &self.redos, doc, caret, anchor);
    }

    pub fn redo(self: *History, doc: *model.Doc, caret: Pos, anchor: Pos) ?[2]Pos {
        self.last = .other;
        return swap(&self.redos, &self.undos, doc, caret, anchor);
    }
};

test "undo and redo restore text" {
    const a = std.testing.allocator;
    var d = try model.Doc.init(a);
    defer d.deinit();
    var h = History{};
    defer h.deinit(a);
    h.record(&d, .{}, .{}, .other, 0);
    _ = try d.insertPlain(.{}, "hola", .{});
    const back = h.undo(&d, d.endPos(), d.endPos()).?;
    try std.testing.expectEqual(@as(usize, 0), d.block(0).len());
    try std.testing.expectEqual(@as(usize, 0), back[0].off);
    _ = h.redo(&d, .{}, .{}).?;
    try std.testing.expectEqualStrings("hola", d.block(0).text.items);
}
