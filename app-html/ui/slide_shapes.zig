const std = @import("std");
const motor = @import("motor");

pub const Shape = enum { octagon, pentagon, hexagon, circle, square };

pub const all = [_]Shape{ .octagon, .pentagon, .hexagon, .circle, .square };

pub const side: f32 = 140;

pub const icon_px: f32 = 20;

pub const chevron_px: f32 = 16;

pub const colors = [_]u32{ 0x3B82F6, 0x10B981, 0xF59E0B, 0xEF4444, 0x8B5CF6, 0x14B8A6 };

pub fn label(shape: Shape) []const u8 {
    return switch (shape) {
        .octagon => "Octágono",
        .pentagon => "Pentágono",
        .hexagon => "Hexágono",
        .circle => "Círculo",
        .square => "Cuadrado",
    };
}

pub fn menuIcon(shape: Shape) []const u8 {
    return switch (shape) {
        .octagon => octagon_icon_svg,
        .pentagon => pentagon_icon_svg,
        .hexagon => hexagon_icon_svg,
        .circle => circle_icon_svg,
        .square => square_icon_svg,
    };
}

pub fn polygon(shape: Shape) ?[]const u8 {
    return switch (shape) {
        .octagon => octagon_svg,
        .pentagon => pentagon_svg,
        .hexagon => hexagon_svg,
        .circle, .square => null,
    };
}

pub const text_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-text-size"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M3 7v-2h13v2" /><path d="M10 5v14" /><path d="M12 19h-4" /><path d="M15 13v-1h6v1" /><path d="M18 12v7" /><path d="M17 19h2" /></svg>
;

pub const image_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-photo-plus"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M15 8h.01" /><path d="M12.5 21h-6.5a3 3 0 0 1 -3 -3v-12a3 3 0 0 1 3 -3h12a3 3 0 0 1 3 3v6.5" /><path d="M3 16l5 -5c.928 -.893 2.072 -.893 3 0l4 4" /><path d="M14 14l1 -1c.67 -.644 1.45 -.824 2.182 -.54" /><path d="M16 19h6" /><path d="M19 16v6" /></svg>
;

pub const shapes_icon_svg = hexagon_icon_svg;

pub const chevron_up_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m6 15 6-6 6 6"/></svg>
;

pub const octagon_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-octagon"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M3 9.101v5.798c0 .53 .211 1.039 .586 1.415l4.1 4.1c.375 .375 .884 .586 1.415 .586h5.799c.53 0 1.039 -.211 1.414 -.586l4.1 -4.1c.375 -.375 .586 -.884 .586 -1.415v-5.798c0 -.53 -.211 -1.039 -.586 -1.415l-4.1 -4.1c-.375 -.375 -.884 -.586 -1.414 -.586l-5.799 0c-.53 0 -1.039 .211 -1.415 .586l-4.1 4.1c-.375 .375 -.586 .884 -.586 1.415" /></svg>
;

pub const pentagon_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-pentagon"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M13.163 2.168l8.021 5.828c.694 .504 .984 1.397 .719 2.212l-3.064 9.43a1.978 1.978 0 0 1 -1.881 1.367h-9.916a1.978 1.978 0 0 1 -1.881 -1.367l-3.064 -9.43a1.978 1.978 0 0 1 .719 -2.212l8.021 -5.828a1.978 1.978 0 0 1 2.326 0" /></svg>
;

pub const hexagon_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-hexagon"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M19.875 6.27a2.225 2.225 0 0 1 1.125 1.948v7.284c0 .809 -.443 1.555 -1.158 1.948l-6.75 4.27a2.269 2.269 0 0 1 -2.184 0l-6.75 -4.27a2.225 2.225 0 0 1 -1.158 -1.948v-7.285c0 -.809 .443 -1.554 1.158 -1.947l6.75 -3.98a2.33 2.33 0 0 1 2.25 0l6.75 3.98h-.033" /></svg>
;

pub const circle_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-circle"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0" /></svg>
;

pub const square_icon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="icon icon-tabler icons-tabler-outline icon-tabler-square"><path stroke="none" d="M0 0h24v24H0z" fill="none" /><path d="M3 5a2 2 0 0 1 2 -2h14a2 2 0 0 1 2 2v14a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-14" /></svg>
;

pub const octagon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100" viewBox="0 0 100 100"><path d="M30.95 4H69.05L96 30.95V69.05L69.05 96H30.95L4 69.05V30.95Z" fill="currentColor" stroke="currentColor" stroke-width="8" stroke-linejoin="round"/></svg>
;

pub const pentagon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100" viewBox="0 0 100 100"><path d="M50 6.25L96 39.67L78.43 93.75H21.57L4 39.67Z" fill="currentColor" stroke="currentColor" stroke-width="8" stroke-linejoin="round"/></svg>
;

pub const hexagon_svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100" viewBox="0 0 100 100"><path d="M50 4L89.84 27V73L50 96L10.16 73V27Z" fill="currentColor" stroke="currentColor" stroke-width="8" stroke-linejoin="round"/></svg>
;

fn expectDrawable(src: []const u8) !void {
    var doc = try motor.svg.parse(std.testing.allocator, src);
    defer doc.deinit();
    try std.testing.expect(doc.shapes.items.len > 0);
    try std.testing.expect(doc.uses_current_color);
}

test "slide toolbar, menu icons and shapes are SVG the engine can draw in the text color" {
    try expectDrawable(text_icon_svg);
    try expectDrawable(image_icon_svg);
    try expectDrawable(chevron_up_svg);
    for (all) |shape| {
        try expectDrawable(menuIcon(shape));
        try std.testing.expect(label(shape).len > 0);
        if (polygon(shape)) |src| {
            try expectDrawable(src);
            var doc = try motor.svg.parse(std.testing.allocator, src);
            defer doc.deinit();
            try std.testing.expectEqual(@as(f32, 100), doc.vb_w);
            try std.testing.expectEqual(@as(f32, 100), doc.vb_h);
        }
    }
}
