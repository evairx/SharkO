const std = @import("std");
const model = @import("../model.zig");

pub const W = std.ArrayList(u8).Writer;
pub const E = error{OutOfMemory};

pub const Obj = struct {
    w: W,
    first: bool = true,

    pub fn begin(w: W) E!Obj {
        try w.writeByte('{');
        return .{ .w = w };
    }

    pub fn key(self: *Obj, name: []const u8) E!void {
        if (!self.first) try self.w.writeByte(',');
        self.first = false;
        try self.w.writeByte('"');
        try self.w.writeAll(name);
        try self.w.writeAll("\":");
    }

    pub fn end(self: *Obj) E!void {
        try self.w.writeByte('}');
    }
};

pub const Arr = struct {
    w: W,
    first: bool = true,

    pub fn begin(w: W) E!Arr {
        try w.writeByte('[');
        return .{ .w = w };
    }

    pub fn next(self: *Arr) E!void {
        if (!self.first) try self.w.writeByte(',');
        self.first = false;
    }

    pub fn end(self: *Arr) E!void {
        try self.w.writeByte(']');
    }
};

pub fn str(w: W, s: []const u8) E!void {
    std.json.encodeJsonString(s, .{}, w) catch return error.OutOfMemory;
}

pub fn num(w: W, v: f32) E!void {
    if (!std.math.isFinite(v) or v == 0) return w.writeByte('0');
    try w.print("{d}", .{v});
}

pub fn int(w: W, v: anytype) E!void {
    try w.print("{d}", .{v});
}

pub fn boolean(w: W, v: bool) E!void {
    try w.writeAll(if (v) "true" else "false");
}

pub fn color(w: W, c: u32) E!void {
    const rgb = c & 0xFFFFFF;
    const alpha = c >> 24;
    if (alpha == 255) {
        try w.print("\"#{X:0>6}\"", .{rgb});
    } else {
        try w.print("\"#{X:0>6}{X:0>2}\"", .{ rgb, alpha });
    }
}

pub fn tag(w: W, value: anytype) E!void {
    try w.writeByte('"');
    try w.writeAll(@tagName(value));
    try w.writeByte('"');
}

pub fn lineEql(a: model.Line, b: model.Line) bool {
    return a.width == b.width and a.color == b.color and a.dash == b.dash;
}

pub fn line(w: W, l: model.Line) E!void {
    var o = try Obj.begin(w);
    try o.key("w");
    try num(w, l.width);
    try o.key("color");
    try color(w, l.color);
    try o.key("dash");
    try tag(w, l.dash);
    try o.end();
}

pub fn gradient(w: W, g: *const model.Gradient) E!void {
    var o = try Obj.begin(w);
    try o.key("kind");
    try tag(w, g.kind);
    try o.key("angle");
    try num(w, g.angle);
    try o.key("stops");
    var arr = try Arr.begin(w);
    for (g.used()) |s| {
        try arr.next();
        var so = try Obj.begin(w);
        try so.key("pos");
        try num(w, s.pos);
        try so.key("color");
        try color(w, s.color);
        try so.end();
    }
    try arr.end();
    try o.end();
}

pub fn fill(w: W, f: *const model.Fill) E!void {
    switch (f.*) {
        .none => try w.writeAll("null"),
        .solid => |c| try color(w, c),
        .gradient => |*g| {
            var o = try Obj.begin(w);
            try o.key("gradient");
            try gradient(w, g);
            try o.end();
        },
    }
}

pub fn background(w: W, b: *const model.Background) E!void {
    switch (b.*) {
        .theme => try w.writeAll("\"theme\""),
        .solid => |c| try color(w, c),
        .gradient => |*g| {
            var o = try Obj.begin(w);
            try o.key("gradient");
            try gradient(w, g);
            try o.end();
        },
        .image => |*name| {
            var o = try Obj.begin(w);
            try o.key("image");
            try str(w, name.slice());
            try o.end();
        },
    }
}

pub fn bordersDefault(b: *const model.Borders) bool {
    for (b.sides) |l| if (!lineEql(l, .{})) return false;
    return true;
}

pub fn borders(w: W, b: *const model.Borders) E!void {
    var same = true;
    for (b.sides[1..]) |l| if (!lineEql(l, b.sides[0])) {
        same = false;
    };
    if (same) return line(w, b.sides[0]);
    var arr = try Arr.begin(w);
    for (b.sides) |l| {
        try arr.next();
        try line(w, l);
    }
    try arr.end();
}

pub fn radiiZero(r: model.Radii) bool {
    return r.tl == 0 and r.tr == 0 and r.br == 0 and r.bl == 0;
}

pub fn radii(w: W, r: model.Radii) E!void {
    if (r.uniform()) |u| return num(w, u);
    var o = try Obj.begin(w);
    try o.key("tl");
    try num(w, r.tl);
    try o.key("tr");
    try num(w, r.tr);
    try o.key("br");
    try num(w, r.br);
    try o.key("bl");
    try num(w, r.bl);
    try o.end();
}

pub fn shadowZero(s: model.Shadow) bool {
    return s.x == 0 and s.y == 0 and s.blur == 0 and s.color == 0;
}

pub fn shadow(w: W, s: model.Shadow) E!void {
    var o = try Obj.begin(w);
    try o.key("x");
    try num(w, s.x);
    try o.key("y");
    try num(w, s.y);
    try o.key("blur");
    try num(w, s.blur);
    try o.key("color");
    try color(w, s.color);
    try o.end();
}

pub fn style(w: W, s: *const model.RunStyle) E!void {
    var o = try Obj.begin(w);
    try o.key("fontFamily");
    try str(w, s.font.slice());
    try o.key("fontSize");
    try num(w, s.size);
    try o.key("bold");
    try boolean(w, s.bold);
    try o.key("italic");
    try boolean(w, s.italic);
    try o.key("underline");
    try boolean(w, s.underline);
    try o.key("strike");
    try boolean(w, s.strike);
    try o.key("color");
    try color(w, s.color);
    try o.key("letterSpacing");
    try num(w, s.spacing);
    try o.end();
}
