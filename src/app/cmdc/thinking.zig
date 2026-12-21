const std = @import("std");

/// The longest reasoning title taken, in bytes (a longer bold run is
/// emphasis, not a title).
const max_title = 64;

/// The newest finished title in the reasoning `text` (a short **bold** line
/// that the prompt asks for, in the user's language): the chat shows it live
/// in place of "Pensando". The search starts at `from` and moves it past
/// every pair it reads, so a long reasoning is read once; a title still
/// being written is left for the next call.
pub fn nextTitle(text: []const u8, from: *usize) ?[]const u8 {
    var found: ?[]const u8 = null;
    while (true) {
        const open = std.mem.indexOfPos(u8, text, from.*, "**") orelse break;
        const close = std.mem.indexOfPos(u8, text, open + 2, "**") orelse break;
        const run = text[open + 2 .. close];
        if (std.mem.indexOfScalar(u8, run, '\n') != null) {
            from.* = open + 2;
            continue;
        }
        from.* = close + 2;
        const inner = std.mem.trim(u8, run, " \t\r");
        if (inner.len == 0 or inner.len > max_title) continue;
        found = inner;
    }
    return found;
}

const testing = std.testing;

test "the newest short bold line is the title, read as it streams" {
    var from: usize = 0;
    var text: []const u8 = "**Eligiendo la paleta**\nVerde y dorado. **Acomodando el ár";
    try testing.expectEqualStrings("Eligiendo la paleta", nextTitle(text, &from).?);
    try testing.expectEqual(@as(?[]const u8, null), nextTitle(text, &from));
    text = "**Eligiendo la paleta**\nVerde y dorado. **Acomodando el árbol**\nA la derecha.";
    try testing.expectEqualStrings("Acomodando el árbol", nextTitle(text, &from).?);
}

test "a bold run across lines or too long is not a title" {
    var from: usize = 0;
    const text = "a ** b\n**Paleta**, then **" ++ "x" ** 80 ++ "**";
    try testing.expectEqualStrings("Paleta", nextTitle(text, &from).?);
    try testing.expectEqual(@as(?[]const u8, null), nextTitle(text, &from));
}
