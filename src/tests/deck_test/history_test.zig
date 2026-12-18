const std = @import("std");
const deck = @import("../../deck.zig");

test "history contract compiles" {
    std.testing.refAllDecls(deck.history);
}
