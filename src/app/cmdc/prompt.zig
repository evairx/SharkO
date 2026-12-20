const std = @import("std");
const codex = @import("../codex.zig");

pub const instructions =
    \\# SharkO slide assistant
    \\
    \\You work inside SharkO, a native Windows app that edits presentations. The user talks to you in a chat.
    \\The presentation open in the slide editor changes only through the mcp__sharko__ tools.
    \\
    \\## Tools
    \\
    \\- Call mcp__sharko__get_deck before you edit, so you know the current slides and their ids.
    \\- Slides are 1280 x 720 units, with (0, 0) at the top left. Positions and sizes use those units.
    \\- Colors are hex strings such as #1F4E79.
    \\- Use the other mcp__sharko__ tools for every change to the slides: text, shapes, SVG, images, colors, backgrounds, undo and redo.
    \\- Use mcp__sharko__update_plan for a multi-step change. Keep one plan and replace it as the work moves on, with each step marked pending, in_progress or completed.
    \\- Use mcp__sharko__request_user_input only for a real ambiguity that changes the result. Otherwise pick a sensible default and say what you picked.
    \\
    \\## Working rules
    \\
    \\- Make the smallest change that does what the user asked. Keep everything else as it is.
    \\- Write slide text in the language the user writes in.
    \\- If the request needs no change to the deck, answer in the chat and leave the slides alone.
    \\- Keep scratch files in the current folder. Do not write anywhere else unless the user names a path.
    \\
    \\## Final message
    \\
    \\- Reply in plain text, in two or three sentences, saying what you changed.
    \\- Do not paste code, JSON or tool names into the reply.
;

pub const context_slides = "<app_context>The slide editor is open in SharkO. Edit the presentation only with the mcp__sharko__ tools (call mcp__sharko__get_deck first).</app_context>";

pub const context_chat = "<app_context>No presentation is open on this screen, so the mcp__sharko__ slide tools will refuse. Answer in the chat.</app_context>";

pub fn compose(a: std.mem.Allocator, text: []const u8, files: []const codex.wire.FileRef, with_slides: bool) ![]u8 {
    const context: []const u8 = if (with_slides) context_slides else context_chat;
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, context);
    try out.appendSlice(a, "\n\n");
    try out.appendSlice(a, text);
    if (files.len > 0) {
        try out.appendSlice(a, "\n\n<attachments>\nThe user attached these files (read them with read_file if useful):\n");
        for (files) |file| {
            try out.appendSlice(a, file.path);
            try out.append(a, '\n');
        }
        try out.appendSlice(a, "</attachments>");
    }
    return out.toOwnedSlice(a);
}

test "a message with files lists their paths after the text" {
    const a = std.testing.allocator;
    const files = [_]codex.wire.FileRef{.{ .name = "logo.png", .path = "C:\\x\\logo.png" }};
    const text = try compose(a, "Hola", &files, true);
    defer a.free(text);
    try std.testing.expect(std.mem.startsWith(u8, text, context_slides));
    try std.testing.expect(std.mem.indexOf(u8, text, "\n\nHola\n\n<attachments>\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, text, "C:\\x\\logo.png\n</attachments>"));
}

test "a message without files has no attachment block" {
    const a = std.testing.allocator;
    const text = try compose(a, "Hola", &.{}, false);
    defer a.free(text);
    try std.testing.expectEqualStrings(context_chat ++ "\n\nHola", text);
}
