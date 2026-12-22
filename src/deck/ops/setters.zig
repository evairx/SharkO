const std = @import("std");
const model = @import("../model.zig");
const types = @import("types.zig");
const text = @import("text.zig");

const A = std.mem.Allocator;
const Element = model.Element;
const Slide = model.Slide;
const Ids = types.Ids;
const inIds = types.inIds;

pub fn setFill(slide: *Slide, ids: Ids, fill: model.Fill) void {
    for (slide.elements.items) |*e| {
        if (inIds(ids, e.id)) e.fill = fill;
    }
}

pub fn setBorder(slide: *Slide, ids: Ids, side: ?model.Side, line: model.Line) void {
    for (slide.elements.items) |*e| {
        if (!inIds(ids, e.id)) continue;
        if (side) |s| {
            e.borders.sides[@intFromEnum(s)] = line;
        } else e.borders = model.Borders.all(line);
    }
}

pub fn setRadii(slide: *Slide, ids: Ids, radii: model.Radii) void {
    for (slide.elements.items) |*e| {
        if (inIds(ids, e.id)) e.radii = radii;
    }
}

pub fn setShadow(slide: *Slide, ids: Ids, shadow: model.Shadow) void {
    for (slide.elements.items) |*e| {
        if (inIds(ids, e.id)) e.shadow = shadow;
    }
}

pub fn setOpacity(slide: *Slide, ids: Ids, opacity: f32) void {
    const v = std.math.clamp(opacity, 0, 1);
    for (slide.elements.items) |*e| {
        if (inIds(ids, e.id)) e.opacity = v;
    }
}

pub fn setLocked(slide: *Slide, ids: Ids, locked: bool) void {
    for (slide.elements.items) |*e| {
        if (inIds(ids, e.id)) e.locked = locked;
    }
}

pub fn setHidden(slide: *Slide, ids: Ids, hidden: bool) void {
    for (slide.elements.items) |*e| {
        if (inIds(ids, e.id)) e.hidden = hidden;
    }
}

pub fn normalizeAngle(deg: f32) f32 {
    var r = @mod(deg, 360);
    if (r > 180) r -= 360;
    return r;
}

pub fn setRotation(slide: *Slide, ids: Ids, deg: f32) void {
    const v = normalizeAngle(deg);
    for (slide.elements.items) |*e| {
        if (inIds(ids, e.id)) e.rot = v;
    }
}

pub fn applyTextStyle(a: A, slide: *Slide, ids: Ids, change: types.StyleChange) !void {
    for (slide.elements.items) |*e| {
        if (!inIds(ids, e.id)) continue;
        switch (e.body) {
            .text => |*t| try text.applyStyle(a, t, 0, @intCast(t.text.items.len), change),
            .table => |*tb| for (tb.cells.items) |*c| try text.applyStyle(a, &c.text, 0, @intCast(c.text.text.items.len), change),
            else => {},
        }
    }
}

pub fn textSummary(slide: *const Slide, ids: Ids) types.StyleSummary {
    var acc: ?types.StyleSummary = null;
    for (slide.elements.items) |*e| {
        if (!inIds(ids, e.id)) continue;
        switch (e.body) {
            .text => |*t| acc = text.mergeSummary(acc, text.summary(t, 0, @intCast(t.text.items.len))),
            .table => |*tb| for (tb.cells.items) |*c| {
                acc = text.mergeSummary(acc, text.summary(&c.text, 0, @intCast(c.text.text.items.len)));
            },
            else => {},
        }
    }
    return acc orelse .{};
}

fn eachText(e: *Element, comptime field: []const u8, value: anytype) void {
    switch (e.body) {
        .text => |*t| @field(t, field) = value,
        .table => |*tb| for (tb.cells.items) |*c| {
            @field(c.text, field) = value;
        },
        else => {},
    }
}

pub fn setAlign(slide: *Slide, ids: Ids, value: model.Align) void {
    for (slide.elements.items) |*e| {
        if (inIds(ids, e.id)) eachText(e, "align", value);
    }
}

pub fn setAnchor(slide: *Slide, ids: Ids, value: model.Anchor) void {
    for (slide.elements.items) |*e| {
        if (!inIds(ids, e.id)) continue;
        switch (e.body) {
            .text => |*t| t.anchor = value,
            .table => |*tb| for (tb.cells.items) |*c| {
                c.valign = value;
                c.text.anchor = value;
            },
            else => {},
        }
    }
}

pub fn setLineHeight(slide: *Slide, ids: Ids, value: f32) void {
    for (slide.elements.items) |*e| {
        if (inIds(ids, e.id)) eachText(e, "line_height", value);
    }
}

pub fn setList(slide: *Slide, ids: Ids, value: model.ListKind) void {
    for (slide.elements.items) |*e| {
        if (inIds(ids, e.id)) eachText(e, "list", value);
    }
}

pub fn setSvgColor(slide: *Slide, ids: Ids, color: u32) void {
    for (slide.elements.items) |*e| {
        if (!inIds(ids, e.id)) continue;
        switch (e.body) {
            .svg => |*s| s.color = color,
            else => {},
        }
    }
}

/// Max line thickness an SVG takes, in its viewBox units.
pub const max_svg_stroke: f32 = 64;

/// The SVG drawings' own line thickness (viewBox units, 0 or more); a
/// negative value goes back to what the markup says.
pub fn setSvgStrokeWidth(slide: *Slide, ids: Ids, width: f32) void {
    const v: f32 = if (width < 0) -1 else @min(width, max_svg_stroke);
    for (slide.elements.items) |*e| {
        if (!inIds(ids, e.id)) continue;
        switch (e.body) {
            .svg => |*s| s.stroke_width = v,
            else => {},
        }
    }
}

pub fn setImageFit(slide: *Slide, ids: Ids, fit: model.Fit) void {
    for (slide.elements.items) |*e| {
        if (!inIds(ids, e.id)) continue;
        switch (e.body) {
            .image => |*i| i.fit = fit,
            else => {},
        }
    }
}
