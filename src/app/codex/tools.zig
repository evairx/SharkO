const std = @import("std");

pub const max_rounds: usize = 24;

pub const deck_prompt =
    \\You are connected to the user's slide editor (Presentaciones mode). With the tools you read and edit the open presentation exactly like a human editor; the user sees every change live and can undo it.
    \\- Call get_deck before the first edit and again whenever you are unsure what the deck contains. Element ids come from it.
    \\- Every slide is 1280 x 720 units. The origin is the top-left corner, x grows to the right and y grows down. Slide numbers are 1-based. Keep elements inside the slide with a margin of at least 40 units and do not overlap them unless that is intended.
    \\- Colors are hex strings such as #1E88C8.
    \\- Prefer several small, precise edits over one big change. A text box keeps its width and grows in height to fit its text, so choose w and size so the lines fit: titles 44 to 60, body 24 to 32, never below 18.
    \\- Keep text readable: strong contrast against the background (change it with set_slide_background).
    \\- For icons and illustrations use add_svg with simple inline SVG markup that has a viewBox and uses currentColor for fill or stroke, so the color field recolors it.
    \\- When a tool answers with ok:false, read the error, fix the arguments and try again.
    \\- When you finish, reply briefly in the user's language saying what you changed. Do not paste JSON or ids.
;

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
const shapes_list = "\"rect\",\"ellipse\",\"triangle\",\"right_triangle\",\"diamond\",\"pentagon\",\"hexagon\",\"octagon\",\"star\",\"arrow_right\",\"chevron\",\"heart\",\"line\"";

pub const defs = [_]Def{
    .{
        .name = "get_deck",
        .description = "Read the presentation: slides, background colors and every element with its id, type, position, size, text and colors. Slides are 1280 x 720 units, origin top-left.",
        .props = prop("slide", "integer", "Only this 1-based slide. Default: all slides."),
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
        .description = "Set the background color of a slide.",
        .props = slide_p ++ "," ++ prop("color", "string", "#RRGGBB, or 'theme' to use the theme background."),
        .required = "\"color\"",
    },
    .{
        .name = "add_text",
        .description = "Add a text box. The width is fixed and the height grows to fit the text. Separate paragraphs with a newline character.",
        .props = slide_p ++ "," ++ prop("text", "string", "The text.") ++ "," ++ x_p ++ "," ++ y_p ++ "," ++ w_p ++ "," ++
            size_p ++ "," ++ bold_p ++ "," ++ italic_p ++ "," ++ underline_p ++ "," ++ prop("color", "string", "Text color as #RRGGBB. Default: dark ink.") ++ "," ++
            font_p ++ "," ++ align_p ++ "," ++ anchor_p ++ "," ++ fill_p,
        .required = "\"text\"",
    },
    .{
        .name = "add_shape",
        .description = "Add a basic shape with a solid fill and an optional outline.",
        .props = slide_p ++ "," ++ choice("kind", shapes_list, "Shape type.") ++ "," ++ x_p ++ "," ++ y_p ++ "," ++ w_p ++ "," ++ h_p ++ "," ++
            fill_p ++ "," ++ stroke_color_p ++ "," ++ stroke_width_p ++ "," ++ radius_p,
        .required = "\"kind\"",
    },
    .{
        .name = "add_svg",
        .description = "Add an SVG icon or illustration from inline markup. Use currentColor for fill or stroke where the color field should apply.",
        .props = slide_p ++ "," ++ prop("svg", "string", "Complete <svg ...> markup with a viewBox.") ++ "," ++ x_p ++ "," ++ y_p ++ "," ++ w_p ++ "," ++ h_p ++ "," ++
            prop("color", "string", "Color used for currentColor, as #RRGGBB."),
        .required = "\"svg\"",
    },
    .{
        .name = "add_image",
        .description = "Add a picture (PNG, JPEG, GIF or BMP) from a local file path or a base64 data URL. It is centered unless x and y are given; give w or h to resize keeping the aspect ratio.",
        .props = slide_p ++ "," ++ prop("path", "string", "Absolute path of a local image file.") ++ "," ++
            prop("data_url", "string", "data:image/png;base64,... URL (used when path is missing).") ++ "," ++ x_p ++ "," ++ y_p ++ "," ++ w_p ++ "," ++ h_p,
    },
    .{
        .name = "update_element",
        .description = "Change an element. Only the given fields change. color is the text color of a text box, the color of an svg or the fill of a shape; fill is the box background.",
        .props = slide_p ++ "," ++ id_p ++ "," ++ prop("text", "string", "Replace the text of a text box (keeps its first style).") ++ "," ++
            x_p ++ "," ++ y_p ++ "," ++ w_p ++ "," ++ h_p ++ "," ++ prop("rot", "number", "Rotation in degrees.") ++ "," ++
            prop("opacity", "number", "0 to 1.") ++ "," ++ fill_p ++ "," ++ prop("color", "string", "#RRGGBB.") ++ "," ++ stroke_color_p ++ "," ++ stroke_width_p ++ "," ++
            radius_p ++ "," ++ size_p ++ "," ++ bold_p ++ "," ++ italic_p ++ "," ++ underline_p ++ "," ++ font_p ++ "," ++ align_p ++ "," ++ anchor_p ++ "," ++
            prop("line_height", "number", "Line height multiplier, for example 1.25.") ++ "," ++
            prop("svg", "string", "New <svg ...> markup for an svg element.") ++ "," ++
            choice("fit", "\"cover\",\"contain\",\"stretch\"", "How an image fills its box."),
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
};

pub const tools_json: []const u8 = blk: {
    @setEvalBranchQuota(200_000);
    var out: []const u8 = "[";
    for (defs, 0..) |d, i| {
        if (i > 0) out = out ++ ",";
        out = out ++ "{\"type\":\"function\",\"name\":\"" ++ d.name ++ "\",\"description\":\"" ++ d.description ++
            "\",\"strict\":false,\"parameters\":{\"type\":\"object\",\"properties\":{" ++ d.props ++ "},\"required\":[" ++ d.required ++ "],\"additionalProperties\":false}}";
    }
    break :blk out ++ "]";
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
    try std.testing.expectEqual(defs.len, list.len);
    for (list, 0..) |item, i| {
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
}
