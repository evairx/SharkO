const std = @import("std");
const model = @import("../model.zig");
const value = @import("value.zig");

const V = value.V;
const Map = value.Map;
const Error = value.Error;

pub fn line(v: V) Error!model.Line {
    const o = try value.object(v);
    var l: model.Line = .{};
    l.width = try value.optFloat(o, "w", l.width);
    l.color = try value.optColor(o, "color", l.color);
    l.dash = try value.optEnum(model.Dash, o, "dash", l.dash);
    return l;
}

pub fn borders(v: V) Error!model.Borders {
    switch (v) {
        .object => return model.Borders.all(try line(v)),
        .array => |arr| {
            var b: model.Borders = .{};
            for (arr.items[0..@min(4, arr.items.len)], 0..) |x, i| b.sides[i] = try line(x);
            return b;
        },
        else => return error.BadJson,
    }
}

pub fn radii(v: V) Error!model.Radii {
    switch (v) {
        .object => |o| return .{
            .tl = try value.optFloat(o, "tl", 0),
            .tr = try value.optFloat(o, "tr", 0),
            .br = try value.optFloat(o, "br", 0),
            .bl = try value.optFloat(o, "bl", 0),
        },
        else => return model.Radii.all(try value.float(v)),
    }
}

pub fn shadow(v: V) Error!model.Shadow {
    const o = try value.object(v);
    return .{
        .x = try value.optFloat(o, "x", 0),
        .y = try value.optFloat(o, "y", 0),
        .blur = try value.optFloat(o, "blur", 0),
        .color = try value.optColor(o, "color", 0),
    };
}

pub fn gradient(v: V) Error!model.Gradient {
    const o = try value.object(v);
    var g: model.Gradient = .{};
    g.kind = try value.optEnum(model.GradientKind, o, "kind", .linear);
    g.angle = try value.optFloat(o, "angle", g.angle);
    if (value.get(o, "stops")) |sv| {
        const items = try value.array(sv);
        for (items[0..@min(items.len, model.max_stops)]) |sx| {
            const so = try value.object(sx);
            g.stops[g.count] = .{
                .pos = try value.optFloat(so, "pos", 0),
                .color = try value.optColor(so, "color", 0xFF000000),
            };
            g.count += 1;
        }
    }
    return g;
}

fn gradientOf(o: Map) Error!?model.Gradient {
    const gv = value.get(o, "gradient") orelse return null;
    return try gradient(gv);
}

pub fn fill(v: V) Error!model.Fill {
    switch (v) {
        .null => return .none,
        .string => return .{ .solid = try value.color(v) },
        .object => |o| {
            if (try gradientOf(o)) |g| return .{ .gradient = g };
            return error.BadJson;
        },
        else => return error.BadJson,
    }
}

pub fn background(v: V) Error!model.Background {
    switch (v) {
        .null => return .theme,
        .string => |s| {
            if (std.mem.eql(u8, s, "theme")) return .theme;
            return .{ .solid = try value.color(v) };
        },
        .object => |o| {
            if (try gradientOf(o)) |g| return .{ .gradient = g };
            if (value.get(o, "image")) |iv| return .{ .image = model.AssetName.of(try value.string(iv)) };
            return error.BadJson;
        },
        else => return error.BadJson,
    }
}

pub fn style(o: Map, base: model.RunStyle) Error!model.RunStyle {
    var s = base;
    if (try value.optStr(o, "fontFamily")) |f| s.font.set(f);
    s.size = try value.optFloat(o, "fontSize", s.size);
    s.bold = try value.optBool(o, "bold", s.bold);
    s.italic = try value.optBool(o, "italic", s.italic);
    s.underline = try value.optBool(o, "underline", s.underline);
    s.strike = try value.optBool(o, "strike", s.strike);
    s.color = try value.optColor(o, "color", s.color);
    s.spacing = try value.optFloat(o, "letterSpacing", s.spacing);
    return s;
}
