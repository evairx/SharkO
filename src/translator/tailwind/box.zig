const std = @import("std");
const color_impl = @import("color.zig");
const values = @import("values.zig");
const tailwind = @import("../tailwind.zig");
const parseSpacing = values.parseSpacing;
const parseBracketPx = values.parseBracketPx;
const parseColor = color_impl.parseColor;
const ColorVal = tailwind.ColorVal;
const EdgesVal = tailwind.EdgesVal;
const RadiiVal = tailwind.RadiiVal;
const ParsedStyle = tailwind.ParsedStyle;

pub fn applyEdges(tok_in: []const u8, prefix: u8, edges: *EdgesVal, has: *bool) bool {
    var neg = false;
    var tok = tok_in;
    if (prefix == 'm' and tok.len > 1 and tok[0] == '-') {
        neg = true;
        tok = tok[1..];
    }
    if (tok.len < 3 or tok[0] != prefix) return false;

    const sign: f32 = if (neg) -1 else 1;
    if (tok[1] == '-') {
        const v = (parseSpacing(tok[2..]) orelse return false) * sign;
        edges.* = .{ .top = v, .right = v, .bottom = v, .left = v };
        has.* = true;
        return true;
    }
    if (tok.len >= 4 and tok[2] == '-') {
        const v = (parseSpacing(tok[3..]) orelse return false) * sign;
        switch (tok[1]) {
            'x' => {
                edges.left = v;
                edges.right = v;
            },
            'y' => {
                edges.top = v;
                edges.bottom = v;
            },
            't' => edges.top = v,
            'r' => edges.right = v,
            'b' => edges.bottom = v,
            'l' => edges.left = v,
            else => return false,
        }
        has.* = true;
        return true;
    }
    return false;
}

pub fn applyInset(ps: *ParsedStyle, tok_in: []const u8) bool {
    var neg = false;
    var tok = tok_in;
    if (tok.len > 1 and tok[0] == '-') {
        neg = true;
        tok = tok[1..];
    }
    const sign: f32 = if (neg) -1 else 1;

    if (std.mem.startsWith(u8, tok, "inset-x-")) {
        const v = (parseSpacing(tok[8..]) orelse return false) * sign;
        ps.left = v;
        ps.right = v;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "inset-y-")) {
        const v = (parseSpacing(tok[8..]) orelse return false) * sign;
        ps.top = v;
        ps.bottom = v;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "inset-")) {
        const v = (parseSpacing(tok[6..]) orelse return false) * sign;
        ps.top = v;
        ps.right = v;
        ps.bottom = v;
        ps.left = v;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "top-")) {
        ps.top = (parseSpacing(tok[4..]) orelse return false) * sign;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "right-")) {
        ps.right = (parseSpacing(tok[6..]) orelse return false) * sign;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "bottom-")) {
        ps.bottom = (parseSpacing(tok[7..]) orelse return false) * sign;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "left-")) {
        ps.left = (parseSpacing(tok[5..]) orelse return false) * sign;
        return true;
    }
    return false;
}

pub fn parseZToken(tok_in: []const u8) ??i32 {
    if (std.mem.eql(u8, tok_in, "z-auto")) return @as(?i32, null);
    var neg = false;
    var tok = tok_in;
    if (std.mem.startsWith(u8, tok, "-z-")) {
        neg = true;
        tok = tok[1..];
    }
    if (!std.mem.startsWith(u8, tok, "z-")) return null;
    const rest = tok[2..];
    if (rest.len >= 3 and rest[0] == '[' and rest[rest.len - 1] == ']') {
        const v = std.fmt.parseInt(i32, rest[1 .. rest.len - 1], 10) catch return null;
        return @as(?i32, if (neg) -v else v);
    }
    const v = std.fmt.parseInt(i32, rest, 10) catch return null;
    return @as(?i32, if (neg) -v else v);
}

pub fn parseScale(rest: []const u8) ?f32 {
    if (rest.len >= 3 and rest[0] == '[' and rest[rest.len - 1] == ']') {
        const inner = rest[1 .. rest.len - 1];
        if (std.mem.endsWith(u8, inner, "%")) {
            const p = std.fmt.parseFloat(f32, inner[0 .. inner.len - 1]) catch return null;
            return p / 100.0;
        }
        return std.fmt.parseFloat(f32, inner) catch null;
    }
    const pct = std.fmt.parseFloat(f32, rest) catch return null;
    return pct / 100.0;
}

pub fn applyRadius(r: *RadiiVal, tok: []const u8) bool {
    if (std.mem.eql(u8, tok, "rounded")) {
        r.* = .{ .tl = 4, .tr = 4, .br = 4, .bl = 4 };
        return true;
    }
    if (!std.mem.startsWith(u8, tok, "rounded-")) return false;
    const rest = tok["rounded-".len..];

    const corners = [_]struct { prefix: []const u8, tl: bool, tr: bool, br: bool, bl: bool }{
        .{ .prefix = "tl", .tl = true, .tr = false, .br = false, .bl = false },
        .{ .prefix = "tr", .tl = false, .tr = true, .br = false, .bl = false },
        .{ .prefix = "br", .tl = false, .tr = false, .br = true, .bl = false },
        .{ .prefix = "bl", .tl = false, .tr = false, .br = false, .bl = true },
        .{ .prefix = "t", .tl = true, .tr = true, .br = false, .bl = false },
        .{ .prefix = "r", .tl = false, .tr = true, .br = true, .bl = false },
        .{ .prefix = "b", .tl = false, .tr = false, .br = true, .bl = true },
        .{ .prefix = "l", .tl = true, .tr = false, .br = false, .bl = true },
    };

    for (corners) |c| {
        if (std.mem.eql(u8, rest, c.prefix)) {
            setRadiiMask(r, c.tl, c.tr, c.br, c.bl, 4);
            return true;
        }
        if (rest.len > c.prefix.len + 1 and std.mem.startsWith(u8, rest, c.prefix) and rest[c.prefix.len] == '-') {
            const val = parseRadiusValue(rest[c.prefix.len + 1 ..]) orelse return false;
            setRadiiMask(r, c.tl, c.tr, c.br, c.bl, val);
            return true;
        }
    }

    const val = parseRadiusValue(rest) orelse return false;
    r.* = .{ .tl = val, .tr = val, .br = val, .bl = val };
    return true;
}

pub fn setRadiiMask(r: *RadiiVal, tl: bool, tr: bool, br: bool, bl: bool, v: f32) void {
    if (tl) r.tl = v;
    if (tr) r.tr = v;
    if (br) r.br = v;
    if (bl) r.bl = v;
}

pub fn parseRadiusValue(s: []const u8) ?f32 {
    if (std.mem.eql(u8, s, "none")) return 0;
    if (std.mem.eql(u8, s, "xs") or std.mem.eql(u8, s, "sm")) return 2;
    if (std.mem.eql(u8, s, "md")) return 6;
    if (std.mem.eql(u8, s, "lg")) return 8;
    if (std.mem.eql(u8, s, "xl")) return 12;
    if (std.mem.eql(u8, s, "2xl")) return 16;
    if (std.mem.eql(u8, s, "3xl")) return 24;
    if (std.mem.eql(u8, s, "full")) return 9999;
    return parseBracketPx(s);
}

pub fn parseBorderToken(tok: []const u8, width_out: *?f32, color_out: *?ColorVal) bool {
    if (std.mem.eql(u8, tok, "border")) {
        width_out.* = 1;
        return true;
    }
    if (!std.mem.startsWith(u8, tok, "border-")) return false;
    const rest = tok["border-".len..];
    if (std.mem.eql(u8, rest, "none")) {
        width_out.* = 0;
        return true;
    }
    if (parseBracketPx(rest)) |w| {
        width_out.* = w;
        return true;
    }
    if (std.fmt.parseFloat(f32, rest)) |w| {
        width_out.* = w;
        return true;
    } else |_| {}
    if (parseColor(rest)) |c| {
        color_out.* = c;
        return true;
    }
    return false;
}

pub fn parseBorderLeftToken(tok: []const u8, width_out: *?f32) bool {
    if (std.mem.eql(u8, tok, "border-l")) {
        width_out.* = 1;
        return true;
    }
    if (!std.mem.startsWith(u8, tok, "border-l-")) return false;
    const rest = tok["border-l-".len..];
    if (std.mem.eql(u8, rest, "none")) {
        width_out.* = 0;
        return true;
    }
    if (parseBracketPx(rest)) |w| {
        width_out.* = w;
        return true;
    }
    if (std.fmt.parseFloat(f32, rest)) |w| {
        width_out.* = w;
        return true;
    } else |_| {}
    return false;
}

pub fn parseAspectRatio(tok: []const u8) ?f32 {
    if (std.mem.eql(u8, tok, "aspect-video")) return 16.0 / 9.0;
    if (std.mem.eql(u8, tok, "aspect-square")) return 1;
    if (!std.mem.startsWith(u8, tok, "aspect-[")) return null;
    if (tok.len < 10 or tok[tok.len - 1] != ']') return null;
    const inner = tok[8 .. tok.len - 1];
    const slash = std.mem.indexOfScalar(u8, inner, '/') orelse return null;
    const width = std.fmt.parseFloat(f32, inner[0..slash]) catch return null;
    const height = std.fmt.parseFloat(f32, inner[slash + 1 ..]) catch return null;
    if (!(width > 0 and height > 0)) return null;
    return width / height;
}

pub fn parseOutlineToken(tok: []const u8, width_out: *?f32, color_out: *?ColorVal) bool {
    if (std.mem.eql(u8, tok, "outline") or std.mem.eql(u8, tok, "ring")) {
        width_out.* = 1;
        return true;
    }
    const prefixes = [_][]const u8{ "outline-", "ring-" };
    for (prefixes) |pref| {
        if (std.mem.startsWith(u8, tok, pref)) {
            const rest = tok[pref.len..];
            if (std.mem.eql(u8, rest, "none")) {
                width_out.* = 0;
                return true;
            }
            if (parseBracketPx(rest)) |w| {
                width_out.* = w;
                return true;
            }
            if (std.fmt.parseFloat(f32, rest)) |w| {
                width_out.* = w;
                return true;
            } else |_| {}
            if (parseColor(rest)) |c| {
                color_out.* = c;
                return true;
            }
            return false;
        }
    }
    return false;
}
