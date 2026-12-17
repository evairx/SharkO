const std = @import("std");
const color_mod = @import("../ui/color.zig");
const svg = @import("../svg.zig");
const xml = @import("xml.zig");
const path = @import("path.zig");
const Paint = svg.Paint;
const LineCap = svg.LineCap;
const LineJoin = svg.LineJoin;
const FillRule = svg.FillRule;
const Transform = svg.Transform;
const Attr = xml.Attr;
const PathLexer = path.PathLexer;

pub const InheritedStyle = struct {
    fill: Paint = .{ .rgba = .{ .r = 0, .g = 0, .b = 0, .a = 1 } },
    stroke: Paint = .none,
    stroke_width: f32 = 1,
    line_cap: LineCap = .butt,
    line_join: LineJoin = .miter,
    fill_rule: FillRule = .nonzero,
    fill_opacity: f32 = 1,
    stroke_opacity: f32 = 1,
    opacity: f32 = 1,
    xf: Transform = .{},
};

pub fn applyPresentationAttrs(attrs: []const Attr, st: *InheritedStyle) void {
    for (attrs) |at| {
        if (std.ascii.eqlIgnoreCase(at.name, "style")) {
            var it = std.mem.splitScalar(u8, at.val, ';');
            while (it.next()) |decl| {
                const colon = std.mem.indexOfScalar(u8, decl, ':') orelse continue;
                const k = std.mem.trim(u8, decl[0..colon], " \t\r\n");
                const v = std.mem.trim(u8, decl[colon + 1 ..], " \t\r\n");
                applyOneStyleProp(k, v, st);
            }
        } else {
            applyOneStyleProp(at.name, at.val, st);
        }
    }
}

pub fn applyOneStyleProp(name: []const u8, val_in: []const u8, st: *InheritedStyle) void {
    const val = std.mem.trim(u8, val_in, " \t\r\n");
    if (std.ascii.eqlIgnoreCase(name, "fill")) {
        if (parsePaint(val)) |p| st.fill = p;
    } else if (std.ascii.eqlIgnoreCase(name, "stroke")) {
        if (parsePaint(val)) |p| st.stroke = p;
    } else if (std.ascii.eqlIgnoreCase(name, "stroke-width")) {
        if (parseSvgLen(val)) |w| st.stroke_width = w;
    } else if (std.ascii.eqlIgnoreCase(name, "stroke-linecap")) {
        if (std.ascii.eqlIgnoreCase(val, "round")) st.line_cap = .round else if (std.ascii.eqlIgnoreCase(val, "square")) st.line_cap = .square else if (std.ascii.eqlIgnoreCase(val, "butt")) st.line_cap = .butt;
    } else if (std.ascii.eqlIgnoreCase(name, "stroke-linejoin")) {
        if (std.ascii.eqlIgnoreCase(val, "round")) st.line_join = .round else if (std.ascii.eqlIgnoreCase(val, "bevel")) st.line_join = .bevel else if (std.ascii.eqlIgnoreCase(val, "miter")) st.line_join = .miter;
    } else if (std.ascii.eqlIgnoreCase(name, "fill-rule")) {
        if (std.ascii.eqlIgnoreCase(val, "evenodd")) st.fill_rule = .evenodd else if (std.ascii.eqlIgnoreCase(val, "nonzero")) st.fill_rule = .nonzero;
    } else if (std.ascii.eqlIgnoreCase(name, "opacity")) {
        if (parseSimpleFloat(val)) |o| st.opacity *= std.math.clamp(o, 0, 1);
    } else if (std.ascii.eqlIgnoreCase(name, "fill-opacity")) {
        if (parseSimpleFloat(val)) |o| st.fill_opacity = std.math.clamp(o, 0, 1);
    } else if (std.ascii.eqlIgnoreCase(name, "stroke-opacity")) {
        if (parseSimpleFloat(val)) |o| st.stroke_opacity = std.math.clamp(o, 0, 1);
    } else if (std.ascii.eqlIgnoreCase(name, "transform")) {
        if (parseTransform(val)) |xf| st.xf = st.xf.mul(xf);
    }
}

pub fn parsePaint(s: []const u8) ?Paint {
    if (std.ascii.eqlIgnoreCase(s, "none") or std.ascii.eqlIgnoreCase(s, "transparent")) return .none;
    if (std.ascii.eqlIgnoreCase(s, "currentColor")) return .current_color;
    if (color_mod.parse(s)) |c| return .{ .rgba = c } else |_| {}

    const named = [_]struct { n: []const u8, hex: u24 }{
        .{ .n = "black", .hex = 0x000000 },
        .{ .n = "white", .hex = 0xFFFFFF },
        .{ .n = "red", .hex = 0xFF0000 },
        .{ .n = "green", .hex = 0x008000 },
        .{ .n = "lime", .hex = 0x00FF00 },
        .{ .n = "blue", .hex = 0x0000FF },
        .{ .n = "yellow", .hex = 0xFFFF00 },
        .{ .n = "cyan", .hex = 0x00FFFF },
        .{ .n = "magenta", .hex = 0xFF00FF },
        .{ .n = "orange", .hex = 0xFFA500 },
        .{ .n = "purple", .hex = 0x800080 },
        .{ .n = "gray", .hex = 0x808080 },
        .{ .n = "grey", .hex = 0x808080 },
        .{ .n = "silver", .hex = 0xC0C0C0 },
    };
    for (named) |c| {
        if (std.ascii.eqlIgnoreCase(s, c.n)) {
            return .{ .rgba = .{
                .r = @as(f32, @floatFromInt((c.hex >> 16) & 0xFF)) / 255.0,
                .g = @as(f32, @floatFromInt((c.hex >> 8) & 0xFF)) / 255.0,
                .b = @as(f32, @floatFromInt(c.hex & 0xFF)) / 255.0,
                .a = 1,
            } };
        }
    }
    return null;
}

pub fn parseTransform(s: []const u8) ?Transform {
    var out = Transform{};
    var found = false;
    var i: usize = 0;
    while (i < s.len) {
        while (i < s.len and (isSpace(s[i]) or s[i] == ',')) : (i += 1) {}
        const start = i;
        while (i < s.len and std.ascii.isAlphabetic(s[i])) : (i += 1) {}
        const name = s[start..i];
        while (i < s.len and isSpace(s[i])) : (i += 1) {}
        if (i >= s.len or s[i] != '(') break;
        const close = std.mem.indexOfScalarPos(u8, s, i + 1, ')') orelse break;
        var nums: [6]f32 = undefined;
        const count = parseFloatList(s[i + 1 .. close], &nums);
        i = close + 1;

        var m = Transform{};
        if (std.ascii.eqlIgnoreCase(name, "translate") and count >= 1) {
            m.e = nums[0];
            m.f = if (count >= 2) nums[1] else 0;
            found = true;
        } else if (std.ascii.eqlIgnoreCase(name, "scale") and count >= 1) {
            m.a = nums[0];
            m.d = if (count >= 2) nums[1] else nums[0];
            found = true;
        } else if (std.ascii.eqlIgnoreCase(name, "rotate") and count >= 1) {
            const rad = nums[0] * std.math.pi / 180.0;
            const cs = @cos(rad);
            const sn = @sin(rad);
            if (count >= 3) {
                const cx = nums[1];
                const cy = nums[2];
                m = (Transform{ .e = cx, .f = cy }).mul(.{ .a = cs, .b = sn, .c = -sn, .d = cs }).mul(.{ .e = -cx, .f = -cy });
            } else {
                m = .{ .a = cs, .b = sn, .c = -sn, .d = cs };
            }
            found = true;
        } else if (std.ascii.eqlIgnoreCase(name, "matrix") and count == 6) {
            m = .{ .a = nums[0], .b = nums[1], .c = nums[2], .d = nums[3], .e = nums[4], .f = nums[5] };
            found = true;
        }
        out = out.mul(m);
    }
    return if (found) out else null;
}

pub fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n';
}

pub fn findAttr(attrs: []const Attr, name: []const u8) ?[]const u8 {
    for (attrs) |at| {
        if (std.ascii.eqlIgnoreCase(at.name, name)) return at.val;
    }
    return null;
}

pub fn parseAttrFloat(attrs: []const Attr, name: []const u8) ?f32 {
    const v = findAttr(attrs, name) orelse return null;
    return parseSvgLen(v);
}

pub fn parseSvgLen(s_in: []const u8) ?f32 {
    const s = std.mem.trim(u8, s_in, " \t\r\n");
    if (s.len == 0) return null;
    if (std.mem.endsWith(u8, s, "px")) {
        return parseSimpleFloat(s[0 .. s.len - 2]);
    }
    if (std.mem.endsWith(u8, s, "rem") or std.mem.endsWith(u8, s, "em")) {
        const cut: usize = if (std.mem.endsWith(u8, s, "rem")) 3 else 2;
        const v = parseSimpleFloat(s[0 .. s.len - cut]) orelse return null;
        return v * 16.0;
    }
    if (std.mem.endsWith(u8, s, "%")) return null;
    return parseSimpleFloat(s);
}

pub fn parseSimpleFloat(s_in: []const u8) ?f32 {
    const s = std.mem.trim(u8, s_in, " \t\r\n");
    if (s.len == 0) return null;
    var i: usize = 0;
    var neg = false;
    if (s[i] == '-') {
        neg = true;
        i += 1;
    } else if (s[i] == '+') {
        i += 1;
    }
    var val: f64 = 0;
    var has_digit = false;
    while (i < s.len and s[i] >= '0' and s[i] <= '9') : (i += 1) {
        val = val * 10.0 + @as(f64, @floatFromInt(s[i] - '0'));
        has_digit = true;
    }
    if (i < s.len and s[i] == '.') {
        i += 1;
        var scale: f64 = 0.1;
        while (i < s.len and s[i] >= '0' and s[i] <= '9') : (i += 1) {
            val += @as(f64, @floatFromInt(s[i] - '0')) * scale;
            scale *= 0.1;
            has_digit = true;
        }
    }
    if (!has_digit) return null;
    if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
        i += 1;
        var exp_neg = false;
        if (i < s.len and s[i] == '-') {
            exp_neg = true;
            i += 1;
        } else if (i < s.len and s[i] == '+') {
            i += 1;
        }
        var exp: i32 = 0;
        var has_exp = false;
        while (i < s.len and s[i] >= '0' and s[i] <= '9') : (i += 1) {
            if (exp < 100) exp = exp * 10 + @as(i32, s[i] - '0');
            has_exp = true;
        }
        if (!has_exp) return null;
        const p = std.math.pow(f64, 10.0, @floatFromInt(if (exp_neg) -exp else exp));
        val *= p;
    }
    if (i != s.len) return null;
    if (neg) val = -val;
    return @floatCast(val);
}

pub fn parseFloatList(s: []const u8, out: []f32) usize {
    var lex = PathLexer{ .s = s };
    var n: usize = 0;
    while (n < out.len) {
        out[n] = lex.nextFloat() orelse break;
        n += 1;
    }
    return n;
}
