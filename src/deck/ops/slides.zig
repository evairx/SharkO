const std = @import("std");
const model = @import("../model.zig");

const A = std.mem.Allocator;

pub fn newDeck(a: A, id: []const u8, title: []const u8) !model.Deck {
    var d = model.Deck.init(a);
    errdefer d.deinit();
    d.id.set(id);
    try d.setTitle(title);
    return d;
}

pub fn addSlide(a: A, deck: *model.Deck, after: ?usize) !usize {
    const at = if (after) |i| @min(i + 1, deck.slides.items.len) else deck.slides.items.len;
    try deck.slides.ensureUnusedCapacity(a, 1);
    deck.slides.insertAssumeCapacity(at, .{ .id = deck.newSlideId() });
    return at;
}

pub fn duplicateSlide(a: A, deck: *model.Deck, index: usize) !usize {
    if (index >= deck.slides.items.len) return index;
    try deck.slides.ensureUnusedCapacity(a, 1);
    var copy = try deck.slides.items[index].clone(a);
    copy.id = deck.newSlideId();
    deck.slides.insertAssumeCapacity(index + 1, copy);
    return index + 1;
}

pub fn deleteSlide(a: A, deck: *model.Deck, index: usize) void {
    if (index >= deck.slides.items.len) return;
    if (deck.slides.items.len == 1) {
        const s = &deck.slides.items[0];
        for (s.elements.items) |*e| e.deinit(a);
        s.elements.clearRetainingCapacity();
        return;
    }
    var s = deck.slides.orderedRemove(index);
    s.deinit(a);
}

pub fn moveSlide(deck: *model.Deck, from: usize, to: usize) void {
    const n = deck.slides.items.len;
    if (from >= n or to >= n or from == to) return;
    if (from < to) {
        std.mem.rotate(model.Slide, deck.slides.items[from .. to + 1], 1);
    } else {
        std.mem.rotate(model.Slide, deck.slides.items[to .. from + 1], from - to);
    }
}
