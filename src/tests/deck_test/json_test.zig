const std = @import("std");
const deck = @import("../../deck.zig");

test "json contract compiles" {
    std.testing.refAllDecls(deck.json);
}
