const std = @import("std");
const deck = @import("../../deck.zig");

test "pptx contract compiles" {
    std.testing.refAllDecls(deck.pptx);
}
