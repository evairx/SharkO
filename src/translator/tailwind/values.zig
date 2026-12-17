const std = @import("std");
const tailwind = @import("../tailwind.zig");
const DimVal = tailwind.DimVal;
const LineHeightVal = tailwind.LineHeightVal;

pub const FontSizeInfo = struct { px: f32, arbitrary: bool };

pub fn parseFontSizeInfo(rest_in: []const u8) ?FontSizeInfo {
    const rest = if (std.mem.indexOfScalar(u8, rest_in, '/')) |slash|
        rest_in[0..slash]
    else
        rest_in;

    const sizes = [_]struct { name: []const u8, px: f32 }{
        .{ .name = "xs", .px = 12 },
        .{ .name = "sm", .px = 14 },
        .{ .name = "base", .px = 16 },
        .{ .name = "lg", .px = 18 },
        .{ .name = "xl", .px = 20 },
        .{ .name = "2xl", .px = 24 },
        .{ .name = "3xl", .px = 30 },
        .{ .name = "4xl", .px = 36 },
        .{ .name = "5xl", .px = 48 },
        .{ .name = "6xl", .px = 60 },
        .{ .name = "7xl", .px = 72 },
        .{ .name = "8xl", .px = 96 },
        .{ .name = "9xl", .px = 128 },
    };
    for (sizes) |s| {
        if (std.mem.eql(u8, rest, s.name)) return .{ .px = s.px, .arbitrary = false };
    }
    if (rest.len >= 4 and rest[0] == '[' and rest[1] != '#') {
        const px = parseBracketPx(rest) orelse return null;
        return .{ .px = px, .arbitrary = true };
    }
    return null;
}

pub fn parseLineHeight(rest: []const u8) ?LineHeightVal {
    const named = [_]struct { name: []const u8, mul: f32 }{
        .{ .name = "none", .mul = 1.0 },
        .{ .name = "tight", .mul = 1.25 },
        .{ .name = "snug", .mul = 1.375 },
        .{ .name = "normal", .mul = 1.5 },
        .{ .name = "relaxed", .mul = 1.625 },
        .{ .name = "loose", .mul = 2.0 },
    };
    for (named) |n| {
        if (std.mem.eql(u8, rest, n.name)) return .{ .mult = n.mul };
    }
    if (rest.len >= 3 and rest[0] == '[' and rest[rest.len - 1] == ']') {
        if (parseBracketPx(rest)) |px| return .{ .px = px };
        const inner = rest[1 .. rest.len - 1];
        if (std.fmt.parseFloat(f32, inner)) |m| {
            if (m > 0) return .{ .mult = m };
        } else |_| {}
        return null;
    }
    if (parseSpacing(rest)) |px| return .{ .px = px };
    return null;
}

pub fn parseSpacing(s: []const u8) ?f32 {
    if (std.mem.eql(u8, s, "px")) return 1;
    if (parseBracketPx(s)) |v| return v;
    const n = std.fmt.parseFloat(f32, s) catch return null;
    if (n < 0) return null;
    return n * 4.0;
}

pub fn parseBracketPx(s: []const u8) ?f32 {
    if (s.len < 3 or s[0] != '[' or s[s.len - 1] != ']') return null;
    const inner = s[1 .. s.len - 1];
    if (std.mem.endsWith(u8, inner, "px")) {
        return std.fmt.parseFloat(f32, inner[0 .. inner.len - 2]) catch null;
    }
    if (std.mem.endsWith(u8, inner, "rem")) {
        const v = std.fmt.parseFloat(f32, inner[0 .. inner.len - 3]) catch return null;
        return v * 16.0;
    }
    return null;
}

pub fn parseDim(s: []const u8, is_height: bool) ?DimVal {
    if (std.mem.eql(u8, s, "auto")) return .auto;
    if (std.mem.eql(u8, s, "full")) return .{ .pct = 100 };
    if (std.mem.eql(u8, s, "px")) return .{ .px = 1 };

    if (is_height) {
        if (std.mem.eql(u8, s, "screen") or std.mem.eql(u8, s, "dvh") or std.mem.eql(u8, s, "svh") or std.mem.eql(u8, s, "lvh")) {
            return .{ .vh = 100 };
        }
    } else {
        if (std.mem.eql(u8, s, "screen") or std.mem.eql(u8, s, "dvw") or std.mem.eql(u8, s, "svw") or std.mem.eql(u8, s, "lvw")) {
            return .{ .vw = 100 };
        }
        const named_w = [_]struct { name: []const u8, px: f32 }{
            .{ .name = "3xs", .px = 256 },
            .{ .name = "2xs", .px = 288 },
            .{ .name = "xs", .px = 320 },
            .{ .name = "sm", .px = 384 },
            .{ .name = "md", .px = 448 },
            .{ .name = "lg", .px = 512 },
            .{ .name = "xl", .px = 576 },
            .{ .name = "2xl", .px = 672 },
            .{ .name = "3xl", .px = 768 },
            .{ .name = "4xl", .px = 896 },
            .{ .name = "5xl", .px = 1024 },
            .{ .name = "6xl", .px = 1152 },
            .{ .name = "7xl", .px = 1280 },
        };
        for (named_w) |nw| {
            if (std.mem.eql(u8, s, nw.name)) return .{ .px = nw.px };
        }
    }

    if (s.len >= 3 and s[0] == '[' and s[s.len - 1] == ']') {
        const inner = s[1 .. s.len - 1];
        if (parseViewportCalc(inner)) |d| return d;
        if (std.mem.endsWith(u8, inner, "px")) {
            const v = std.fmt.parseFloat(f32, inner[0 .. inner.len - 2]) catch return null;
            return .{ .px = v };
        }
        if (std.mem.endsWith(u8, inner, "rem")) {
            const v = std.fmt.parseFloat(f32, inner[0 .. inner.len - 3]) catch return null;
            return .{ .rem = v };
        }
        if (std.mem.endsWith(u8, inner, "%")) {
            const v = std.fmt.parseFloat(f32, inner[0 .. inner.len - 1]) catch return null;
            return .{ .pct = v };
        }
        const vh_suffixes = [_][]const u8{ "dvh", "svh", "lvh", "vh" };
        for (vh_suffixes) |suf| {
            if (std.mem.endsWith(u8, inner, suf)) {
                const v = std.fmt.parseFloat(f32, inner[0 .. inner.len - suf.len]) catch return null;
                return .{ .vh = v };
            }
        }
        const vw_suffixes = [_][]const u8{ "dvw", "svw", "lvw", "vw" };
        for (vw_suffixes) |suf| {
            if (std.mem.endsWith(u8, inner, suf)) {
                const v = std.fmt.parseFloat(f32, inner[0 .. inner.len - suf.len]) catch return null;
                return .{ .vw = v };
            }
        }
        return null;
    }

    if (std.mem.indexOfScalar(u8, s, '/')) |slash| {
        const num = std.fmt.parseFloat(f32, s[0..slash]) catch return null;
        const den = std.fmt.parseFloat(f32, s[slash + 1 ..]) catch return null;
        if (den <= 0 or num < 0) return null;
        return .{ .pct = (num * 100.0) / den };
    }

    const n = std.fmt.parseFloat(f32, s) catch return null;
    if (n < 0) return null;
    return .{ .px = n * 4.0 };
}

pub fn parseViewportCalc(inner: []const u8) ?DimVal {
    if (!std.mem.startsWith(u8, inner, "calc(") or inner.len < 7 or inner[inner.len - 1] != ')') return null;
    const expr = inner[5 .. inner.len - 1];
    const op_rel = std.mem.indexOfAny(u8, expr[1..], "+-") orelse return null;
    const split = op_rel + 1;
    const op = expr[split];
    const viewport = expr[0..split];
    const offset = expr[split + 1 ..];

    const viewport_suffixes = [_][]const u8{ "dvh", "svh", "lvh", "vh" };
    var percent: ?f32 = null;
    for (viewport_suffixes) |suffix| {
        if (std.mem.endsWith(u8, viewport, suffix)) {
            percent = std.fmt.parseFloat(f32, viewport[0 .. viewport.len - suffix.len]) catch return null;
            break;
        }
    }
    const p = percent orelse return null;
    var px: f32 = undefined;
    if (std.mem.endsWith(u8, offset, "rem")) {
        const rem = std.fmt.parseFloat(f32, offset[0 .. offset.len - 3]) catch return null;
        px = rem * 16;
    } else if (std.mem.endsWith(u8, offset, "px")) {
        px = std.fmt.parseFloat(f32, offset[0 .. offset.len - 2]) catch return null;
    } else {
        return null;
    }
    if (op == '-') px = -px;
    return .{ .vh_offset = .{ .percent = p, .px = px } };
}
