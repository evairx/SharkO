const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;

/// What the user did to the presentation since the assistant last looked:
/// both work on the same slides at any time (developer, 2026-12-21), so the
/// assistant is told which slides to read again.
pub const UserEdits = struct {
    ids: [max]model.SlideId = undefined,
    n: usize = 0,
    /// More slides changed than `ids` holds.
    many: bool = false,
    /// The slides in order as the assistant last left or saw them.
    order: u64 = 0,
    /// The user added, removed or moved slides.
    moved: bool = false,

    pub const max = 32;

    pub fn add(self: *UserEdits, id: model.SlideId) void {
        for (self.ids[0..self.n]) |known| {
            if (std.mem.eql(u8, known.slice(), id.slice())) return;
        }
        if (self.n == max) {
            self.many = true;
            return;
        }
        self.ids[self.n] = id;
        self.n += 1;
    }

    pub fn renumbered(self: *const UserEdits, deck: *const model.Deck) bool {
        return self.moved or self.order != orderOf(deck);
    }

    /// The assistant is about to edit: a new order so far is the user's.
    pub fn beforeAssistant(self: *UserEdits, deck: *const model.Deck) void {
        self.moved = self.renumbered(deck);
    }

    /// The assistant edited: the order it left is not news to it.
    pub fn afterAssistant(self: *UserEdits, deck: *const model.Deck) void {
        self.order = orderOf(deck);
    }

    pub fn isEmpty(self: *const UserEdits, deck: *const model.Deck) bool {
        return self.n == 0 and !self.many and !self.renumbered(deck);
    }

    /// The assistant knows the presentation as it is now.
    pub fn seen(self: *UserEdits, deck: *const model.Deck) void {
        self.n = 0;
        self.many = false;
        self.moved = false;
        self.order = orderOf(deck);
    }

    /// The numbers (1-based) of the changed slides that still exist.
    pub fn numbers(self: *const UserEdits, deck: *const model.Deck, out: *[max]usize) []const usize {
        var count: usize = 0;
        for (self.ids[0..self.n]) |id| {
            const index = deck.slideIndex(id.slice()) orelse continue;
            out[count] = index + 1;
            count += 1;
        }
        std.mem.sort(usize, out[0..count], {}, std.sort.asc(usize));
        return out[0..count];
    }
};

pub fn orderOf(deck: *const model.Deck) u64 {
    var hash = std.hash.Wyhash.init(0);
    for (deck.slides.items) |*sl| {
        hash.update(sl.id.slice());
        hash.update("|");
    }
    return hash.final();
}

test "each changed slide is told once, by its number now" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    for (0..3) |_| try deck.slides.append(a, .{ .id = deck.newSlideId() });
    var edits = UserEdits{};
    edits.seen(&deck);
    try std.testing.expect(edits.isEmpty(&deck));
    edits.add(deck.slides.items[2].id);
    edits.add(deck.slides.items[0].id);
    edits.add(deck.slides.items[2].id);
    var buf: [UserEdits.max]usize = undefined;
    try std.testing.expectEqualSlices(usize, &.{ 1, 3 }, edits.numbers(&deck, &buf));
    try std.testing.expect(!edits.renumbered(&deck));
    var gone = deck.slides.orderedRemove(0);
    gone.deinit(a);
    try std.testing.expect(edits.renumbered(&deck));
    try std.testing.expectEqualSlices(usize, &.{2}, edits.numbers(&deck, &buf));
    edits.seen(&deck);
    try std.testing.expect(edits.isEmpty(&deck));
}

test "slides the assistant adds are not the user's, and the user's stay told" {
    const a = std.testing.allocator;
    var deck = model.Deck.init(a);
    defer deck.deinit();
    try deck.slides.append(a, .{ .id = deck.newSlideId() });
    var edits = UserEdits{};
    edits.seen(&deck);
    edits.beforeAssistant(&deck);
    try deck.slides.append(a, .{ .id = deck.newSlideId() });
    edits.afterAssistant(&deck);
    try std.testing.expect(edits.isEmpty(&deck));
    try deck.slides.append(a, .{ .id = deck.newSlideId() });
    edits.beforeAssistant(&deck);
    try deck.slides.append(a, .{ .id = deck.newSlideId() });
    edits.afterAssistant(&deck);
    try std.testing.expect(edits.renumbered(&deck));
    edits.seen(&deck);
    try std.testing.expect(edits.isEmpty(&deck));
}
