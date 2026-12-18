const std = @import("std");
const deck = @import("../../deck.zig");

test "store contract compiles" {
    std.testing.refAllDecls(deck.store);
}
