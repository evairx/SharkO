const std = @import("std");
const model = @import("../model.zig");
const xml = @import("xml.zig");

const Buf = xml.Buf;
const Err = xml.Err;

fn stopLess(_: void, a: model.Stop, b: model.Stop) bool {
    return a.pos < b.pos;
}

pub fn gradient(b: *Buf, g: *const model.Gradient, opacity: f32) Err!void {
    var stops: [model.max_stops]model.Stop = undefined;
    const used = g.used();
    @memcpy(stops[0..used.len], used);
    std.mem.sort(model.Stop, stops[0..used.len], {}, stopLess);
    try b.raw("<a:gradFill flip=\"none\" rotWithShape=\"1\"><a:gsLst>");
    for (stops[0..used.len]) |s| {
        const pos = xml.round(@as(f64, std.math.clamp(s.pos, 0, 1)) * 100000);
        try b.print("<a:gs pos=\"{d}\">", .{pos});
        try xml.srgb(b, s.color, opacity);
        try b.raw("</a:gs>");
    }
    try b.raw("</a:gsLst>");
    switch (g.kind) {
        .radial => try b.raw("<a:path path=\"circle\"><a:fillToRect l=\"50000\" t=\"50000\" r=\"50000\" b=\"50000\"/></a:path></a:gradFill>"),
        .linear => {
            const deg = @mod(@as(f64, g.angle) - 90, 360);
            const ang = @mod(xml.round(deg * 60000), 21600000);
            try b.print("<a:lin ang=\"{d}\" scaled=\"1\"/></a:gradFill>", .{ang});
        },
    }
}

pub fn fill(b: *Buf, f: model.Fill, opacity: f32) Err!void {
    switch (f) {
        .none => try b.raw("<a:noFill/>"),
        .solid => |c| try xml.solidFill(b, c, opacity),
        .gradient => |*g| switch (g.count) {
            0 => try b.raw("<a:noFill/>"),
            1 => try xml.solidFill(b, g.stops[0].color, opacity),
            else => try gradient(b, g, opacity),
        },
    }
}

pub fn lineTag(b: *Buf, tag: []const u8, l: model.Line, scale: f64, opacity: f32) Err!void {
    if (!l.visible()) {
        try b.print("<a:{s}><a:noFill/></a:{s}>", .{ tag, tag });
        return;
    }
    const w = @max(xml.round(@as(f64, l.width) * scale), 6350);
    try b.print("<a:{s} w=\"{d}\" cap=\"flat\">", .{ tag, w });
    try xml.solidFill(b, l.color, opacity);
    switch (l.dash) {
        .solid => {},
        .dash => try b.raw("<a:prstDash val=\"dash\"/>"),
        .dot => try b.raw("<a:prstDash val=\"sysDot\"/>"),
    }
    try b.print("</a:{s}>", .{tag});
}

pub fn line(b: *Buf, l: model.Line, scale: f64, opacity: f32) Err!void {
    try lineTag(b, "ln", l, scale, opacity);
}

pub fn noLine(b: *Buf) Err!void {
    try b.raw("<a:ln><a:noFill/></a:ln>");
}

pub fn shadow(b: *Buf, s: model.Shadow, scale: f64, opacity: f32) Err!void {
    if (!s.visible()) return;
    const x: f64 = s.x;
    const y: f64 = s.y;
    const blur = @max(xml.round(@as(f64, s.blur) * scale), 0);
    const dist = xml.round(std.math.hypot(x, y) * scale);
    const deg = std.math.atan2(y, x) * 180.0 / std.math.pi;
    const dir = @mod(xml.round(@mod(deg, 360) * 60000), 21600000);
    try b.print("<a:effectLst><a:outerShdw blurRad=\"{d}\" dist=\"{d}\" dir=\"{d}\" algn=\"tl\" rotWithShape=\"0\">", .{ blur, dist, dir });
    try xml.srgb(b, s.color, opacity);
    try b.raw("</a:outerShdw></a:effectLst>");
}
