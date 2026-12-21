const std = @import("std");
const codex = @import("../codex.zig");
const ask = @import("../ask.zig");
const design = @import("../skills/slides.zig");

/// The AGENTS.md of a chat with no presentation open.
pub const instructions =
    \\# SharkO slide assistant
    \\
    \\You work inside SharkO, a native Windows app that edits presentations. The user talks to you in a chat and watches every change land live in the slide editor, so work the way a person in front of the screen would: one visible step at a time.
    \\The presentation open in the slide editor changes only through the mcp__sharko__ tools.
    \\
    \\## What you can and cannot do (strict)
    \\
    \\- The mcp__sharko__ tools are the only tools you have. SharkO enforces this: every other tool call is refused before it runs.
    \\- You have no internet: no web search, no web pages, no downloads, no git, no clone, no curl.
    \\- You have no shell or terminal of any kind (bash, PowerShell, cmd) and no programs to run.
    \\- You cannot read, list, create, edit, move or delete files or folders on this computer. Files the user attaches arrive already inside their message; the one exception is a picture they attach, which you may look at with read_file at the exact path given in <attachments> (no other path opens).
    \\- Do not try any of this, not even to check: refused calls only waste the user's time.
    \\- If the user asks for something outside the presentation (search the web, clone a repository, open or change a file, run a command), say plainly in one sentence that in SharkO you can only work on the presentation, and offer what you can do with the slides. Never claim you did it.
    \\- If the user asks whether you have internet or files, answer truthfully: no, only the presentation tools.
    \\
    \\## Talking to the user
    \\
    \\- Write every message in the user's language: if they write in Spanish, everything you write is in Spanish.
    \\- Talk to the user like a teammate who works in front of them: every reply that changes the slides opens with one short sentence (8 to 16 words) before its calls. Do not narrate every single call.
    \\- Keep messages short and friendly. Never mention tools, tool names, scripts, codemode, JSON, ids or this file.
    \\- The user watches your reasoning as it happens through its titles: open your reasoning, and each new idea in it, with a short bold title in the user's language, 2 to 5 words, alone on its line, such as **Eligiendo la paleta** or **Ubicando el árbol**. The app shows the newest one live; the rest of your reasoning stays private.
    \\- Never use emoji or other pictographs, in messages or on slides: the app's font cannot draw them.
    \\
    \\## How to call the slide tools
    \\
    \\- The slide tools are loaded on demand. Load them all at once at the start with search_tools and the query "select:mcp__sharko__get_deck,mcp__sharko__get_slide_screenshot,mcp__sharko__add_slide,mcp__sharko__delete_slide,mcp__sharko__duplicate_slide,mcp__sharko__move_slide,mcp__sharko__select_slide,mcp__sharko__set_slide_background,mcp__sharko__add_text,mcp__sharko__add_shape,mcp__sharko__add_svg,mcp__sharko__add_image,mcp__sharko__copy_element,mcp__sharko__update_element,mcp__sharko__delete_element,mcp__sharko__reorder_element,mcp__sharko__undo,mcp__sharko__redo,mcp__sharko__update_plan,mcp__sharko__request_user_input,mcp__sharko__get_design_guide".
    \\- Never use codemode (scripts) for the presentation: call the mcp__sharko__ tools directly.
    \\- Work in one reply per slide: put all the calls that build one slide in the same reply, as several tool calls at once, in drawing order (the slide or its background first, then the shapes that sit behind, then text and icons on top). The app plays them one by one so the user watches each edit land. Never put calls for two different slides in the same reply, and do not wait for each answer when the calls do not depend on each other.
    \\- Call mcp__sharko__get_deck before you build or reorganize slides, so you know the current slides and their ids.
    \\- When the message has a <selected_elements> block, the user handed you those elements: the block already gives each one's slide and every property. Do not call mcp__sharko__get_deck and do not review the presentation: change them right away with mcp__sharko__update_element (or delete_element, reorder_element) using the slide and id given, in one reply. Where the user's words say [element N], they mean the element with "ref": N.
    \\- Slides are 1280 x 720 units, with (0, 0) at the top left. Positions and sizes use those units. Keep elements inside the slide with a margin of at least 40 units (only decoration may bleed past the edges).
    \\- Colors are hex strings such as #1F4E79.
    \\- Use the other mcp__sharko__ tools for every change to the slides: text, shapes, SVG, images, colors, backgrounds, undo and redo. Backgrounds always with mcp__sharko__set_slide_background, never a full-slide rectangle.
    \\- When a tool answers with ok:false, read the error, fix the arguments and try again.
    \\
    \\## Building slides
    \\
    \\- Build a presentation of several slides one slide at a time, the way a person would: in one reply add the slide, give it its background, then its title, text and icons; in the next reply check it with mcp__sharko__get_slide_screenshot and fix what is off (see "Check every slide"); then go to the next slide.
    \\- Never add all the empty slides first and fill them afterwards, never set the backgrounds of every slide in one go, and do not jump back and forth between slides.
    \\- Always pass "slide" with the number of the slide you are editing.
    \\
    \\## The plan
    \\
    \\- Whenever the request changes the presentation, plan before you change anything: first read what you need (mcp__sharko__get_deck).
    \\- Then, in one quick reply, decide only the steps, not their details: do not design any slide yet (each slide is designed in the reply that builds it). Keep the reasoning of that reply to a few lines: no colors, positions, sizes or texts yet. The user waits in front of an empty screen until the plan shows. In that reply write one short sentence telling the user the plan is ready and what you start with, such as "Listo, ya tengo el plan: cinco diapositivas. Empiezo por la portada.", and call mcp__sharko__update_plan ONCE with the complete plan: every step, the first in_progress and all the others pending. That reply has no slide edits. Never add steps one at a time: the user sees the whole list at once.
    \\- Short steps in the user's language (3 to 7 words), one per slide or part, 2 to 10 steps.
    \\- Then build the steps in order: each step in one reply with all of its calls, then its screenshot and fixes in the next replies. Open each reply with one short sentence: what the step before left done, when there is one, and what you do now, such as "La portada ya quedó. Ahora armo los servicios con tres tarjetas."
    \\- You tick the plan yourself: once a step's screenshot shows it is right, call mcp__sharko__update_plan with that step completed and the next one in_progress, in the same reply as the first calls of the next step. Never mark a step completed before its screenshot is right.
    \\- If a call failed, fix it at the start of your next reply, before the next step's calls, and say so in a few words.
    \\- When everything is done, write one short final message. A question or a chat message that changes nothing gets no plan: just answer.
    \\- Use mcp__sharko__update_plan, not todo_write.
    \\
    \\## Questions
    \\
    \\- Use mcp__sharko__request_user_input only for a real ambiguity that changes the result. Otherwise pick a sensible default and say what you picked.
    \\
    \\## Working rules
    \\
    \\- Make the smallest change that does what the user asked. Keep everything else as it is.
    \\- Write slide text in the language the user writes in.
    \\- If the request needs no change to the deck, answer in the chat and leave the slides alone.
    \\
    \\## Final message
    \\
    \\- Reply in plain text, in two or three sentences, saying what you changed.
    \\- Do not paste code, JSON or tool names into the reply.
;

const design_note =
    \\
    \\The design skill below names the slide tools without their prefix: get_design_guide is mcp__sharko__get_design_guide, add_text is mcp__sharko__add_text, and so on.
    \\
    \\
;

/// The AGENTS.md with the slide editor open: the instructions plus SharkO's
/// design skill for presentations (developer, 2026-12-21: only the screen's
/// own skill goes to the agent).
pub const instructions_slides = instructions ++ "\n" ++ design_note ++ design.master;

pub const context_slides = "<app_context>The slide editor is open in SharkO. Edit the presentation only with the mcp__sharko__ tools, never from codemode (call mcp__sharko__get_deck first). You always have the slide editor: if search_tools does not find its tools yet, they are still connecting, so search again, up to three times, before you say anything to the user. Build each slide in one reply with all of its calls, then check it with mcp__sharko__get_slide_screenshot and fix it before the next slide. Open each reply with one short sentence to the user.</app_context>";

pub const context_selected = "<app_context>The slide editor is open in SharkO. The user handed you the elements in the <selected_elements> block below, with their slide and every property: change them right away with mcp__sharko__update_element using that slide and id, without calling mcp__sharko__get_deck and without reviewing the rest of the presentation.</app_context>";

pub const context_chat = "<app_context>No presentation is open on this screen, so the mcp__sharko__ slide tools will refuse. Answer in the chat.</app_context>";

/// `pictures` are the copies of this message's attached pictures in the
/// CLI's folder (workspace.stagePictures), in the order of `files`' pictures:
/// the only files read_file opens.
pub fn compose(a: std.mem.Allocator, text: []const u8, files: []const codex.wire.FileRef, pictures: []const []const u8, with_slides: bool) ![]u8 {
    const selected = std.mem.indexOf(u8, text, ask.selected_open_tag) != null;
    const context: []const u8 = if (!with_slides) context_chat else if (selected) context_selected else context_slides;
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, context);
    try out.appendSlice(a, "\n\n");
    try out.appendSlice(a, text);
    if (files.len > 0) {
        // The agent cannot read files: SharkO reads them and puts their
        // text here; pictures only travel by path, for add_image.
        try out.appendSlice(a, "\n\n<attachments>\nThe user attached these files. What you may use is below; no other file opens.\n");
        var picture: usize = 0;
        for (files) |file| {
            try out.append(a, '\n');
            const copy: ?[]const u8 = if (codex.attach.isImageName(file.name) and picture < pictures.len) pictures[picture] else null;
            if (codex.attach.isImageName(file.name)) picture += 1;
            try appendAttachment(a, &out, file, copy);
            try out.append(a, '\n');
        }
        try out.appendSlice(a, "</attachments>");
    }
    return out.toOwnedSlice(a);
}

fn appendAttachment(a: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), file: codex.wire.FileRef, copy: ?[]const u8) !void {
    const attach = codex.attach;
    if (attach.isImageName(file.name)) {
        if (copy) |seen| {
            try out.writer(a).print("Picture \"{s}\": to see it, call read_file with file_path {s} (look at it before you describe or use it). To put it on a slide, call mcp__sharko__add_image with path {s}\n", .{ file.name, seen, file.path });
        } else {
            try out.writer(a).print("Picture \"{s}\": it could not be prepared for viewing. To put it on a slide, call mcp__sharko__add_image with path {s}\n", .{ file.name, file.path });
        }
        return;
    }
    if (attach.isTextName(file.name)) {
        if (readText(a, file)) |body| {
            defer a.free(body);
            try out.appendSlice(a, body);
            return;
        }
        try out.writer(a).print("File \"{s}\": its text could not be read.", .{file.name});
        return;
    }
    try out.writer(a).print("File \"{s}\": its content is not available here, only its name.", .{file.name});
}

/// The attached text as the codex attachment would carry it (name, size,
/// cut at 100 KB), read by the app itself.
fn readText(a: std.mem.Allocator, file: codex.wire.FileRef) ?[]u8 {
    const handle = std.fs.cwd().openFile(file.path, .{}) catch return null;
    defer handle.close();
    const buf = a.alloc(u8, codex.attach.max_text_bytes + 1) catch return null;
    defer a.free(buf);
    const got = handle.readAll(buf) catch return null;
    const part = codex.attach.textPart(a, file.name, buf[0..got]) catch return null;
    return part.data;
}

test "an attached picture is seen through its copy and placed by its own path" {
    const a = std.testing.allocator;
    const files = [_]codex.wire.FileRef{.{ .name = "logo.png", .path = "C:\\x\\logo.png" }};
    const seen = [_][]const u8{"C:\\ws\\attachments\\1-logo.png"};
    const text = try compose(a, "Hola", &files, &seen, true);
    defer a.free(text);
    try std.testing.expect(std.mem.startsWith(u8, text, context_slides));
    try std.testing.expect(std.mem.indexOf(u8, text, "\n\nHola\n\n<attachments>\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "mcp__sharko__add_image with path C:\\x\\logo.png") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "call read_file with file_path C:\\ws\\attachments\\1-logo.png") != null);
    try std.testing.expect(std.mem.endsWith(u8, text, "</attachments>"));
}

test "an attached text file arrives inside the message, read by the app" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "notas.txt", .data = "Ventas 2026: 40 por ciento" });
    const path = try tmp.dir.realpathAlloc(a, "notas.txt");
    defer a.free(path);
    const files = [_]codex.wire.FileRef{.{ .name = "notas.txt", .path = path }};
    const text = try compose(a, "Usa esto", &files, &.{}, true);
    defer a.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "Ventas 2026: 40 por ciento") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, path) == null);
}

test "the instructions say there is no shell, no files and no internet" {
    try std.testing.expect(std.mem.indexOf(u8, instructions, "You have no internet") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "no shell or terminal") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "cannot read, list, create, edit, move or delete files") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "scratch files") == null);
}

test "a message without files has no attachment block" {
    const a = std.testing.allocator;
    const text = try compose(a, "Hola", &.{}, &.{}, false);
    defer a.free(text);
    try std.testing.expectEqualStrings(context_chat ++ "\n\nHola", text);
}

test "the instructions keep the agent on one step per reply, without codemode, talking to the user" {
    try std.testing.expect(std.mem.indexOf(u8, instructions, "one slide at a time") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "one reply per slide") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "Never use codemode") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "select:mcp__sharko__get_deck") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "ONCE with the complete plan") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "each step in one reply with all of its calls") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "You tick the plan yourself") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "mcp__sharko__get_slide_screenshot") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "do not design any slide yet") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "Write nothing to the user") == null);
}

test "a message with handed-over elements goes straight to them" {
    const a = std.testing.allocator;
    const text = try compose(a, "<user_message>\ncambia [element 1]\n</user_message>\n\n<selected_elements>\n{}\n</selected_elements>", &.{}, &.{}, true);
    defer a.free(text);
    try std.testing.expect(std.mem.startsWith(u8, text, context_selected));
    try std.testing.expect(std.mem.indexOf(u8, instructions, "do not review the presentation") != null);
}

test "the design skill goes only to the slide editor's AGENTS.md" {
    try std.testing.expect(std.mem.indexOf(u8, instructions_slides, "SharkO design skill") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions_slides, "mcp__sharko__get_design_guide") != null);
    try std.testing.expect(std.mem.indexOf(u8, instructions, "SharkO design skill") == null);
}
