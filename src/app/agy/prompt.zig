const std = @import("std");
const codex = @import("../codex.zig");
const ask = @import("../ask.zig");
const design = @import("../skills/slides.zig");

/// The AGENTS.md of SharkO's Antigravity folder with no presentation open.
pub const instructions =
    \\# SharkO slide assistant
    \\
    \\You work inside SharkO, a native Windows app that edits presentations. The user talks to you in a chat and watches every change land live in the slide editor, so work the way a person in front of the screen would: one visible step at a time.
    \\
    \\## Your tools
    \\
    \\- The presentation open in the slide editor changes only through SharkO's tools: the MCP server named sharko, whose tools you see as mcp_sharko_<name> (mcp_sharko_get_deck, mcp_sharko_add_slide, mcp_sharko_add_text, mcp_sharko_add_shape, mcp_sharko_add_svg, mcp_sharko_add_image, mcp_sharko_set_slide_background, mcp_sharko_update_element, mcp_sharko_update_plan, mcp_sharko_get_design_guide...). Call them directly.
    \\- For this work you need nothing else: do not run commands, do not read, write or search files, and do not browse the web. The one other tool you use is generate_image, for pictures (see Pictures).
    \\- If the user asks for something outside the presentation, say so in one sentence and offer what you can do with the slides.
    \\
    \\## Talking to the user
    \\
    \\- Write every message in the user's language: if they write in Spanish, everything you write is in Spanish.
    \\- Talk to the user like a teammate who works in front of them: every reply that changes the slides opens with one short sentence (8 to 16 words) before its calls. Do not narrate every single call.
    \\- Keep messages short and friendly. Never mention tools, tool names, JSON, ids, file paths or this file.
    \\- The user watches your reasoning as it happens through its titles: open your reasoning, and each new idea in it, with a short bold title in the user's language, 2 to 5 words, alone on its line, such as **Eligiendo la paleta** or **Generando la foto**. The app shows the newest one live.
    \\- Never use emoji or other pictographs, in messages or on slides: the app's font cannot draw them.
    \\
    \\## How to call the slide tools
    \\
    \\- Work in one reply per slide: put all the calls that build one slide in the same reply, in drawing order (the slide or its background first, then the shapes that sit behind, then pictures, text and icons on top). The app plays them one by one so the user watches each edit land. Never put calls for two different slides in the same reply.
    \\- Call mcp_sharko_get_deck before you build or reorganize slides, so you know the current slides and their ids.
    \\- When the message has a <selected_elements> block, the user handed you those elements: the block already gives each one's slide and every property. Do not call mcp_sharko_get_deck: change them right away with mcp_sharko_update_element (or delete_element, reorder_element) using the slide and id given, in one reply. Where the user's words say [element N], they mean the element with "ref": N.
    \\- Slides are 1280 x 720 units, with (0, 0) at the top left. Keep elements inside the slide with a margin of at least 40 units (only decoration and full-bleed pictures may reach the edges).
    \\- Colors are hex strings such as #1F4E79. Backgrounds always with mcp_sharko_set_slide_background, never a full-slide rectangle.
    \\- When a tool answers with ok:false, read the error, fix the arguments and try again.
    \\- Always pass "slide" with the number of the slide you are editing.
    \\
    \\## The plan
    \\
    \\- Whenever the request changes the presentation, plan before you change anything: first read what you need (mcp_sharko_get_deck).
    \\- Then, in one quick reply, decide only the steps, not their details: do not design any slide yet. In that reply write one short sentence telling the user the plan is ready and what you start with, such as "Listo, ya tengo el plan: cinco diapositivas. Empiezo por la portada.", and call mcp_sharko_update_plan ONCE with the complete plan: every step, the first in_progress and all the others pending. That reply has no slide edits.
    \\- Short steps in the user's language (3 to 7 words), one per slide or part, 2 to 10 steps.
    \\- Then build exactly one step per reply, in order. Open each reply with one short sentence: what the step before left done, when there is one, and what you build now. Then put all of that step's calls.
    \\- SharkO ticks the plan by itself: when a reply's changes are in, that step shows completed and the next one in_progress. Call mcp_sharko_update_plan again only to change the plan itself.
    \\- When everything is done, write one short final message. A question or a chat message that changes nothing gets no plan: just answer.
    \\
    \\## Questions
    \\
    \\- Use mcp_sharko_request_user_input only for a real ambiguity that changes the result. Otherwise pick a sensible default and say what you picked.
    \\
    \\## Final message
    \\
    \\- Reply in plain text, in two or three sentences, saying what you changed. No code, JSON or tool names.
;

/// Pictures for slides come from Antigravity's own image tool (developer,
/// 2026-12-21), with an SVG drawing as the fallback.
pub const pictures =
    \\## Pictures (generate_image)
    \\
    \\This section replaces the skill's rule that pictures come only from files the user attached: you can make them.
    \\
    \\- When a slide needs a real picture (a hero photo for a cover, a scene, a product, a person at work, a place, a mood picture, a texture for a background), create it with generate_image instead of drawing an SVG illustration. Keep icons, charts, diagrams, shapes and decoration native (SVG and shapes).
    \\- Write the Prompt in English: subject, setting, style (photo, editorial illustration, 3D render), lighting, colors that match the deck's palette, and composition with calm space where the slide's text will sit. Never ask for text, letters, logos or watermarks inside the picture: SharkO writes the slide's text itself. ImageName: short snake_case, such as cover_team.
    \\- generate_image saves the picture as a file and tells you its path. Place it with mcp_sharko_add_image {"slide": n, "path": "<that exact path>", "x": ..., "y": ..., "w": ...}, or use it as the background with mcp_sharko_set_slide_background {"image_path": "<that exact path>"} (then lay a translucent shape over it if text must read on top). Crop it to its frame in your next reply with mcp_sharko_update_element {"id": ..., "x": ..., "y": ..., "w": ..., "h": ..., "fit": "cover"}.
    \\- Only pictures that generate_image made in this conversation, or pictures the user attached, can be placed; any other path is refused.
    \\- Generate a slide's picture in the reply that builds that slide, before the calls that place it. One or two pictures per slide at most, and not on every slide: data, lists and quotes read better without photos.
    \\- If generate_image fails or is not available, draw the picture as an SVG illustration with mcp_sharko_add_svg (guide "decoration") and go on; never leave an empty frame.
    \\
;

const design_note =
    \\
    \\The design skill below names the slide tools without their prefix: get_design_guide is mcp_sharko_get_design_guide, add_text is mcp_sharko_add_text, and so on.
    \\
    \\
;

/// The AGENTS.md with the slide editor open: the instructions, the
/// pictures section and SharkO's design skill for presentations.
pub const instructions_slides = instructions ++ "\n" ++ pictures ++ design_note ++ design.master;

pub const context_slides = "<app_context>The slide editor is open in SharkO. Edit the presentation only with the mcp_sharko_ tools (call mcp_sharko_get_deck first) and make pictures with generate_image. Build one step per reply, with all of that step's calls together, and open each reply with one short sentence to the user.</app_context>";

pub const context_selected = "<app_context>The slide editor is open in SharkO. The user handed you the elements in the <selected_elements> block below, with their slide and every property: change them right away with mcp_sharko_update_element using that slide and id, without calling mcp_sharko_get_deck.</app_context>";

pub const context_chat = "<app_context>No presentation is open on this screen, so the mcp_sharko_ slide tools will refuse. Answer in the chat.</app_context>";

/// The text of the user's message for the agent, with the app's context
/// and the paths of attached pictures (they also travel as images).
pub fn compose(a: std.mem.Allocator, text: []const u8, files: []const codex.wire.FileRef, with_slides: bool) ![]u8 {
    const selected = std.mem.indexOf(u8, text, ask.selected_open_tag) != null;
    const context: []const u8 = if (!with_slides) context_chat else if (selected) context_selected else context_slides;
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, context);
    try out.appendSlice(a, "\n\n");
    try out.appendSlice(a, text);
    var first = true;
    for (files) |file| {
        if (!codex.attach.isImageName(file.name)) continue;
        if (first) try out.appendSlice(a, "\n\n<attachments>\nThe user attached these pictures (you also get them as images):\n");
        first = false;
        try out.writer(a).print("Picture \"{s}\": to put it on a slide, call mcp_sharko_add_image with path {s}\n", .{ file.name, file.path });
    }
    if (!first) try out.appendSlice(a, "</attachments>");
    return out.toOwnedSlice(a);
}

/// The session/prompt params: the message text, then each attached file as
/// an image block or as text (read by the app).
pub fn promptParams(a: std.mem.Allocator, session_id: []const u8, text: []const u8, files: []const codex.wire.FileRef) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, "{\"sessionId\":");
    try codex.wire.writeJsonString(&out, a, session_id);
    try out.appendSlice(a, ",\"prompt\":[{\"type\":\"text\",\"text\":");
    try codex.wire.writeJsonString(&out, a, text);
    try out.append(a, '}');
    const parts = codex.attach.prepare(a, files);
    defer {
        for (parts) |part| a.free(part.data);
        if (parts.len > 0) a.free(parts);
    }
    for (parts) |part| {
        switch (part.kind) {
            .image => {
                try out.appendSlice(a, ",{\"type\":\"image\",\"mimeType\":");
                try codex.wire.writeJsonString(&out, a, part.mime);
                try out.appendSlice(a, ",\"data\":\"");
                const encoder = std.base64.standard.Encoder;
                const start = out.items.len;
                try out.resize(a, start + encoder.calcSize(part.data.len));
                _ = encoder.encode(out.items[start..], part.data);
                try out.appendSlice(a, "\"}");
            },
            .text => {
                try out.appendSlice(a, ",{\"type\":\"text\",\"text\":");
                try codex.wire.writeJsonString(&out, a, part.data);
                try out.append(a, '}');
            },
        }
    }
    try out.appendSlice(a, "]}");
    return out.toOwnedSlice(a);
}

test "a message carries the app's context and the paths of attached pictures" {
    const a = std.testing.allocator;
    const files = [_]codex.wire.FileRef{.{ .name = "logo.png", .path = "C:\\x\\logo.png" }};
    const text = try compose(a, "Hola", &files, true);
    defer a.free(text);
    try std.testing.expect(std.mem.startsWith(u8, text, context_slides));
    try std.testing.expect(std.mem.indexOf(u8, text, "mcp_sharko_add_image with path C:\\x\\logo.png") != null);
    const plain = try compose(a, "Hola", &.{}, false);
    defer a.free(plain);
    try std.testing.expectEqualStrings(context_chat ++ "\n\nHola", plain);
}

test "the prompt params are one text block when nothing is attached" {
    const a = std.testing.allocator;
    const params = try promptParams(a, "s-1", "Hola \"mundo\"", &.{});
    defer a.free(params);
    try std.testing.expectEqualStrings("{\"sessionId\":\"s-1\",\"prompt\":[{\"type\":\"text\",\"text\":\"Hola \\\"mundo\\\"\"}]}", params);
}

test "the slide rules carry the pictures section and the design skill" {
    try std.testing.expect(std.mem.indexOf(u8, instructions_slides, "generate_image") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions_slides, "SharkO design skill") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "SharkO design skill") == null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "mcp__sharko__") == null);
}
