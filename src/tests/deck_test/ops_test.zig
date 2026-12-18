const std = @import("std");
const deck = @import("../../deck.zig");

test "ops contract compiles" {
    std.testing.refAllDecls(deck.ops);
}
