const std = @import("std");
const deck = @import("../../deck.zig");

test "pptx contract compiles" {
    std.testing.refAllDecls(deck.pptx);
}

test "pptx font and raster contracts compile" {
    std.testing.refAllDecls(deck.pptx.font);
    std.testing.refAllDecls(deck.pptx.raster);
}
