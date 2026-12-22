const std = @import("std");
const design = @import("../skills/slides.zig");

pub const max_rounds: usize = 24;

pub const Def = struct {
    name: []const u8,
    description: []const u8,
    props: []const u8,
    required: []const u8 = "",
};

fn prop(comptime name: []const u8, comptime kind: []const u8, comptime description: []const u8) []const u8 {
    return "\"" ++ name ++ "\":{\"type\":\"" ++ kind ++ "\",\"description\":\"" ++ description ++ "\"}";
}

fn choice(comptime name: []const u8, comptime values: []const u8, comptime description: []const u8) []const u8 {
    return "\"" ++ name ++ "\":{\"type\":\"string\",\"enum\":[" ++ values ++ "],\"description\":\"" ++ description ++ "\"}";
}

const slide_p = prop("slide", "integer", "1-based slide number. Default: the current slide.");
const id_p = prop("id", "integer", "Element id from get_deck.");
const x_p = prop("x", "number", "Left edge in slide units (0 to 1280).");
const y_p = prop("y", "number", "Top edge in slide units (0 to 720).");
const w_p = prop("w", "number", "Width in slide units.");
const h_p = prop("h", "number", "Height in slide units.");
const fill_p = prop("fill", "string", "Background fill color as #RRGGBB, #RRGGBBAA or 'none'.");
const stroke_color_p = prop("stroke_color", "string", "Outline color as #RRGGBB.");
const stroke_width_p = prop("stroke_width", "number", "Outline width in slide units (0 removes the outline).");
const radius_p = prop("radius", "number", "Corner radius in slide units.");
const size_p = prop("size", "number", "Font size in slide units (1 to 500).");
const bold_p = prop("bold", "boolean", "Bold text.");
const italic_p = prop("italic", "boolean", "Italic text.");
const underline_p = prop("underline", "boolean", "Underlined text.");
const font_p = prop("font", "string", "Font family name. Default: Lato.");
const align_p = choice("align", "\"left\",\"center\",\"right\",\"justify\"", "Horizontal text alignment.");
const anchor_p = choice("anchor", "\"top\",\"middle\",\"bottom\"", "Vertical text alignment inside the box.");
const locked_p = prop("locked", "boolean", "Lock the element so the user cannot move, resize or edit it by accident (a locked element cannot be changed until it is unlocked). Lock scenery (effect layers, decorative shapes, glows, frames behind the content); leave titles, text and content unlocked.");
const new_opacity_p = prop("opacity", "number", "0 to 1, how visible the new element is (default 1).");
const svg_stroke_p = prop("svg_stroke_width", "number", "Line thickness of the SVG drawing itself, in its viewBox units (for a 24-unit icon 2 is regular, 1 thin, 3 bold), any value from 0 to 64; -1 goes back to the markup's own. A drawing with no lines gets an outline that thickens it. Not the box outline (that is stroke_width).");
const line_height_p = prop("line_height", "number", "Line height multiplier, for example 1.02 for a big title or 1.45 for body text. Default 1.25.");
const steps_p = prop("steps", "integer", "How many steps, 1 to 50. Default 1.");
const shapes_list = "\"rect\",\"ellipse\",\"triangle\",\"right_triangle\",\"diamond\",\"pentagon\",\"hexagon\",\"octagon\",\"star\",\"arrow_right\",\"chevron\",\"heart\",\"line\"";

pub const defs = [_]Def{
    .{
        .name = "get_deck",
        .description = "Read the presentation: the slide size and coordinate system, the fonts you can use (SharkO's own and the ones installed in Windows), the slides with their backgrounds and every element with its id, type, position, size, text and colors. Slides are 1280 x 720 units, origin top-left, x to the right and y down.",
        .props = prop("slide", "integer", "Only this 1-based slide. Default: all slides."),
    },
    .{
        .name = screenshot_tool,
        .description = "Take a picture of one slide exactly as the user sees it in the editor (PNG, one pixel per slide unit, 1280 x 720 for a standard slide). Use it after you build or change a slide to check it like an art director: text cut, overflowing or colliding, weak contrast, uneven gaps, elements off the slide, pictures with a visible box around them. Fix what is wrong and take another picture before you move on.",
        .props = prop("slide", "integer", "1-based slide number. Default: the current slide."),
    },
    .{
        .name = "add_slide",
        .description = "Add an empty slide and make it the current one.",
        .props = prop("after", "integer", "Insert after this 1-based slide number (0 = at the start). Default: at the end.") ++ "," ++
            prop("background", "string", "Background color as #RRGGBB."),
    },
    .{
        .name = "delete_slide",
        .description = "Delete a slide (the last remaining slide is only emptied).",
        .props = prop("slide", "integer", "1-based slide number."),
        .required = "\"slide\"",
    },
    .{
        .name = "duplicate_slide",
        .description = "Duplicate a slide; the copy goes right after it and becomes the current slide.",
        .props = prop("slide", "integer", "1-based slide number."),
        .required = "\"slide\"",
    },
    .{
        .name = "move_slide",
        .description = "Move a slide to another position in the order.",
        .props = prop("from", "integer", "1-based current position.") ++ "," ++ prop("to", "integer", "1-based new position."),
        .required = "\"from\",\"to\"",
    },
    .{
        .name = "select_slide",
        .description = "Show a slide in the editor (make it the current slide).",
        .props = prop("slide", "integer", "1-based slide number."),
        .required = "\"slide\"",
    },
    .{
        .name = "set_slide_background",
        .description = "Set a slide's background directly: a solid color, a two-color gradient or a picture. Never put a rectangle behind everything to fake a background.",
        .props = slide_p ++ "," ++ prop("color", "string", "#RRGGBB, or 'theme' to use the theme background.") ++ "," ++
            prop("color2", "string", "Second color as #RRGGBB: the background becomes a gradient from color to color2.") ++ "," ++
            prop("angle", "number", "Gradient angle in degrees (90 = left to right, 180 = top to bottom). Default 90.") ++ "," ++
            prop("image_path", "string", "Path of a picture (PNG, JPEG, GIF or BMP) the user attached in this chat, or one your own image tool generated in this chat, to use as the background, covering the slide. Other files are refused.") ++ "," ++
            prop("image_data_url", "string", "data:image/png;base64,... picture to use as the background (used when image_path is missing).") ++ "," ++
            prop("all_slides", "boolean", "Apply the same background to every slide (slide is then ignored)."),
    },
    .{
        .name = "add_text",
        .description = "Add a text box. The box hugs its text: its width is the longest line (up to w, where it wraps) and the height grows to fit. Separate paragraphs with a newline character.",
        .props = slide_p ++ "," ++ prop("text", "string", "The text.") ++ "," ++ x_p ++ "," ++ y_p ++ "," ++ w_p ++ "," ++
            size_p ++ "," ++ bold_p ++ "," ++ italic_p ++ "," ++ underline_p ++ "," ++ prop("color", "string", "Text color as #RRGGBB. Default: dark ink.") ++ "," ++
            font_p ++ "," ++ align_p ++ "," ++ anchor_p ++ "," ++ line_height_p ++ "," ++ fill_p ++ "," ++ locked_p,
        .required = "\"text\"",
    },
    .{
        .name = "add_shape",
        .description = "Add a basic shape with a solid fill and an optional outline.",
        .props = slide_p ++ "," ++ choice("kind", shapes_list, "Shape type.") ++ "," ++ x_p ++ "," ++ y_p ++ "," ++ w_p ++ "," ++ h_p ++ "," ++
            fill_p ++ "," ++ stroke_color_p ++ "," ++ stroke_width_p ++ "," ++ radius_p ++ "," ++ new_opacity_p ++ "," ++ locked_p,
        .required = "\"kind\"",
    },
    .{
        .name = "add_svg",
        .description = "Add an SVG icon or illustration from inline markup. Use currentColor for fill or stroke where the color field should apply.",
        .props = slide_p ++ "," ++ prop("svg", "string", "Complete <svg ...> markup with a viewBox.") ++ "," ++ x_p ++ "," ++ y_p ++ "," ++ w_p ++ "," ++ h_p ++ "," ++
            prop("color", "string", "Color used for currentColor, as #RRGGBB.") ++ "," ++ svg_stroke_p ++ "," ++ new_opacity_p ++ "," ++ locked_p,
        .required = "\"svg\"",
    },
    .{
        .name = "add_image",
        .description = "Add a picture (PNG, JPEG, GIF or BMP) the user attached in this chat or one your own image tool generated in this chat (by its path), or from a base64 data URL. It is centered unless x and y are given; give w or h to resize keeping the aspect ratio. A picture your image tool generated becomes a transparent layer (see layer); the reply gives its size and background_removed.",
        .props = slide_p ++ "," ++ prop("path", "string", "Path of a picture the user attached in this chat, or one your own image tool generated in this chat. Other files are refused.") ++ "," ++
            prop("data_url", "string", "data:image/png;base64,... URL (used when path is missing).") ++ "," ++ x_p ++ "," ++ y_p ++ "," ++ w_p ++ "," ++ h_p ++ "," ++ new_opacity_p ++ "," ++ locked_p ++ "," ++
            choice("layer", "\"subject\",\"effect\",\"whole\"", "Generated pictures only. subject (default): one subject on a flat backdrop; the backdrop and the empty margins go, so it sits on the slide like a sticker. effect: a full-slide layer of particles, light, haze or ink painted on pure black (light effects) or pure white (dark effects); the black or white turns transparent with every shade of its fade kept, and without x, y, w and h it covers the whole slide, locked unless locked is false. whole: kept as it is, backdrop included."),
    },
    .{
        .name = "update_element",
        .description = "Change an element. Only the given fields change. color is the text color of a text box, the color of an svg or the fill of a shape; fill is the box background. A locked element (locked true in get_deck) refuses every change unless locked is false in the same call; set locked true or false to lock or unlock it.",
        .props = slide_p ++ "," ++ id_p ++ "," ++ prop("text", "string", "Replace the text of a text box (keeps its first style).") ++ "," ++
            x_p ++ "," ++ y_p ++ "," ++ w_p ++ "," ++ h_p ++ "," ++ prop("rot", "number", "Rotation in degrees.") ++ "," ++
            prop("opacity", "number", "0 to 1.") ++ "," ++ fill_p ++ "," ++ prop("color", "string", "#RRGGBB.") ++ "," ++ stroke_color_p ++ "," ++ stroke_width_p ++ "," ++
            radius_p ++ "," ++ size_p ++ "," ++ bold_p ++ "," ++ italic_p ++ "," ++ underline_p ++ "," ++ font_p ++ "," ++ align_p ++ "," ++ anchor_p ++ "," ++
            line_height_p ++ "," ++
            prop("svg", "string", "New <svg ...> markup for an svg element.") ++ "," ++ svg_stroke_p ++ "," ++
            choice("fit", "\"cover\",\"contain\",\"stretch\"", "How an image fills its box.") ++ "," ++
            prop("locked", "boolean", "true locks the element (it cannot be moved, resized or edited until unlocked); false unlocks it. Unlock only when the user asks to unlock or change it.") ++ "," ++
            prop("hidden", "boolean", "true turns the layer off, like the eye in the layers panel: it stays in the slide but is drawn nowhere (editor, screenshot, presentation, exports); false shows it again. An element with hidden true in get_deck was turned off on purpose: leave it hidden unless the user asks, and never hide one instead of deleting it."),
        .required = "\"id\"",
    },
    .{
        .name = "copy_element",
        .description = "Copy an element that is already on a slide (a picture, an SVG, a shape, a text) to another place of the same slide or to another slide, with its own size, turn and opacity. Use it for everything that repeats or looks alike (bubbles, fish, leaves, stars, an effect layer): make the piece once, then copy it smaller, bigger, turned or fainter. A copy costs nothing, so never generate or draw the same thing twice. The copy sits right above its original, or on top when it goes to another slide.",
        .props = id_p ++ "," ++ prop("from_slide", "integer", "1-based slide where the original is. Default: slide.") ++ "," ++
            prop("slide", "integer", "1-based slide where the copy goes. Default: the current slide.") ++ "," ++ x_p ++ "," ++ y_p ++ "," ++
            prop("w", "number", "Width of the copy in slide units; with w or h alone it keeps its proportions. Default: the original's size.") ++ "," ++ h_p ++ "," ++
            prop("rot", "number", "Rotation in degrees. Default: the original's.") ++ "," ++
            prop("opacity", "number", "0 to 1. Default: the original's.") ++ "," ++
            prop("locked", "boolean", "Lock the copy. Default: as the original."),
        .required = "\"id\"",
    },
    .{
        .name = "delete_element",
        .description = "Delete an element from a slide.",
        .props = slide_p ++ "," ++ id_p,
        .required = "\"id\"",
    },
    .{
        .name = "reorder_element",
        .description = "Change the stacking order of an element.",
        .props = slide_p ++ "," ++ id_p ++ "," ++ choice("order", "\"front\",\"forward\",\"backward\",\"back\"", "Where to move it in the stack."),
        .required = "\"id\",\"order\"",
    },
    .{
        .name = "undo",
        .description = "Undo the last change in the presentation, exactly like the editor's undo button (Ctrl+Z): one step per edit, yours or the user's. Give steps to go back several edits one by one. Use it when the user asks to undo or go back, or to revert your own mistake.",
        .props = steps_p,
    },
    .{
        .name = "redo",
        .description = "Redo the last undone change, exactly like the editor's redo button (Ctrl+Y): one step per edit. Give steps to go forward several edits.",
        .props = steps_p,
    },
};

pub const plan_tool = "update_plan";

/// The slide screenshot: its result carries a PNG (see `shot.zig`).
pub const screenshot_tool = "get_slide_screenshot";

/// The Codex CLI's plan tool (same name and schema): the chat shows the plan
/// and ticks its steps as the work goes (see `plan.zig`).
const plan_json = "{\"type\":\"function\",\"name\":\"" ++ plan_tool ++ "\",\"description\":\"Updates the task plan.\\nProvide an optional explanation and a list of plan items, each with a step and status.\\nAt most one step can be in_progress at a time.\\nEvery call carries the complete list, every step with its status: the user sees the whole list from the first call.\\n\"," ++
    "\"strict\":false,\"parameters\":{\"type\":\"object\",\"properties\":{\"explanation\":{\"type\":\"string\",\"description\":\"Optional explanation for this plan update.\"}," ++
    "\"plan\":{\"type\":\"array\",\"description\":\"The list of steps\",\"items\":{\"type\":\"object\",\"properties\":{\"step\":{\"type\":\"string\",\"description\":\"Task step text.\"}," ++
    "\"status\":{\"type\":\"string\",\"enum\":[\"pending\",\"in_progress\",\"completed\"],\"description\":\"Step status.\"}},\"required\":[\"step\",\"status\"],\"additionalProperties\":false}}}," ++
    "\"required\":[\"plan\"],\"additionalProperties\":false}}";

pub const guide_tool = design.tool;

/// SharkO's design guides for slides, read on demand (see
/// `../skills/slides.zig`); the reply is the guide's text.
const guide_json = "{\"type\":\"function\",\"name\":\"" ++ guide_tool ++ "\",\"description\":\"Read one of SharkO's slide design guides: exact layouts, palettes, type, decoration, icons and charts for native slides. Read the ones you need before designing, each at most once per conversation.\"," ++
    "\"strict\":false,\"parameters\":{\"type\":\"object\",\"properties\":{\"topic\":{\"type\":\"string\",\"enum\":[" ++ design.topics_json ++ "],\"description\":\"The guide to read. " ++ design.topics_about ++ ".\"}}," ++
    "\"required\":[\"topic\"],\"additionalProperties\":false}}";

/// The text of the design guide a get_design_guide call asks for.
pub const guideReply = design.reply;

pub const ask_tool = "request_user_input";

/// The Codex CLI's question tool (same name and schema; see `../ask.zig`):
/// the app shows the questions above the message box and the turn waits for
/// the answers. SharkO allows up to five options (pick one of many elements)
/// and only asks: never for permission.
const ask_json = "{\"type\":\"function\",\"name\":\"" ++ ask_tool ++ "\",\"description\":\"Ask the user one to three short questions and wait for the answers. Use it only for real ambiguity that changes what you do (for example which of several elements the user means). Never use it for permission.\"," ++
    "\"strict\":false,\"parameters\":{\"type\":\"object\",\"properties\":{\"questions\":{\"type\":\"array\",\"description\":\"Questions to show the user. Prefer 1 and do not exceed 3\",\"items\":{\"type\":\"object\",\"properties\":{" ++
    "\"id\":{\"type\":\"string\",\"description\":\"Stable identifier for mapping answers (snake_case).\"}," ++
    "\"header\":{\"type\":\"string\",\"description\":\"Short header label shown in the UI (12 or fewer chars), in the user's language.\"}," ++
    "\"question\":{\"type\":\"string\",\"description\":\"Single-sentence prompt shown to the user, in the user's language.\"}," ++
    "\"options\":{\"type\":\"array\",\"description\":\"Provide 2-5 mutually exclusive choices. Put the recommended option first and suffix its label with \\\"(Recommended)\\\". Do not include an \\\"Other\\\" option in this list; the user can always type their own answer.\",\"items\":{\"type\":\"object\",\"properties\":{" ++
    "\"label\":{\"type\":\"string\",\"description\":\"User-facing label (1-5 words).\"}," ++
    "\"description\":{\"type\":\"string\",\"description\":\"One short sentence explaining impact/tradeoff if selected.\"}},\"required\":[\"label\",\"description\"],\"additionalProperties\":false}}}," ++
    "\"required\":[\"id\",\"header\",\"question\",\"options\"],\"additionalProperties\":false}}},\"required\":[\"questions\"],\"additionalProperties\":false}}";

/// Plain conversation (no editor open): only the question tool.
pub const chat_tools_json: []const u8 = "[" ++ ask_json ++ "]";

pub const tools_json: []const u8 = blk: {
    @setEvalBranchQuota(200_000);
    var out: []const u8 = "[";
    for (defs) |d| {
        out = out ++ "{\"type\":\"function\",\"name\":\"" ++ d.name ++ "\",\"description\":\"" ++ d.description ++
            "\",\"strict\":false,\"parameters\":{\"type\":\"object\",\"properties\":{" ++ d.props ++ "},\"required\":[" ++ d.required ++ "],\"additionalProperties\":false}},";
    }
    break :blk out ++ plan_json ++ "," ++ ask_json ++ "," ++ guide_json ++ "]";
};

pub fn isDeckTool(name: []const u8) bool {
    for (defs) |d| if (std.mem.eql(u8, d.name, name)) return true;
    return false;
}

test "the tool list is valid json and every tool is a function with an object schema" {
    const a = std.testing.allocator;
    const parsed = try std.json.parseFromSlice(std.json.Value, a, tools_json, .{});
    defer parsed.deinit();
    const list = parsed.value.array.items;
    try std.testing.expectEqual(defs.len + 3, list.len);
    try std.testing.expectEqualStrings(plan_tool, list[defs.len].object.get("name").?.string);
    try std.testing.expectEqualStrings(ask_tool, list[defs.len + 1].object.get("name").?.string);
    try std.testing.expectEqualStrings(guide_tool, list[defs.len + 2].object.get("name").?.string);
    const chat_list = try std.json.parseFromSlice(std.json.Value, a, chat_tools_json, .{});
    defer chat_list.deinit();
    const ask_params = chat_list.value.array.items[0].object.get("parameters").?.object;
    const q_items = ask_params.get("properties").?.object.get("questions").?.object.get("items").?.object;
    try std.testing.expect(q_items.get("properties").?.object.get("options") != null);
    for (list[0..defs.len], 0..) |item, i| {
        const obj = item.object;
        try std.testing.expectEqualStrings("function", obj.get("type").?.string);
        try std.testing.expectEqualStrings(defs[i].name, obj.get("name").?.string);
        try std.testing.expect(obj.get("description").?.string.len > 10);
        try std.testing.expect(!obj.get("strict").?.bool);
        const params = obj.get("parameters").?.object;
        try std.testing.expectEqualStrings("object", params.get("type").?.string);
        const props = params.get("properties").?.object;
        for (params.get("required").?.array.items) |req| try std.testing.expect(props.get(req.string) != null);
    }
    try std.testing.expect(isDeckTool("add_text"));
    try std.testing.expect(!isDeckTool("rm_rf"));
    try std.testing.expect(isDeckTool(screenshot_tool));
}

test {
    _ = design;
}
