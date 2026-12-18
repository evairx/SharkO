const std = @import("std");

pub const V = std.json.Value;
pub const Map = std.json.ObjectMap;
pub const Error = error{ BadJson, OutOfMemory };

pub fn parse(arena: std.mem.Allocator, bytes: []const u8, empty: []const u8) Error!V {
    const src = if (std.mem.trim(u8, bytes, " \t\r\n").len == 0) empty else bytes;
    return std.json.parseFromSliceLeaky(V, arena, src, .{}) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.BadJson,
    };
}

pub fn object(v: V) Error!Map {
    return switch (v) {
        .object => |o| o,
        else => error.BadJson,
    };
}

pub fn array(v: V) Error![]const V {
    return switch (v) {
        .array => |a| a.items,
        else => error.BadJson,
    };
}

pub fn get(o: Map, k: []const u8) ?V {
    const v = o.get(k) orelse return null;
    return if (v == .null) null else v;
}

pub fn float(v: V) Error!f32 {
    const f: f64 = switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |x| x,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch return error.BadJson,
        else => return error.BadJson,
    };
    const r: f32 = @floatCast(f);
    if (!std.math.isFinite(r)) return error.BadJson;
    return r;
}

pub fn int(v: V, lo: i64, hi: i64) Error!i64 {
    switch (v) {
        .integer => |i| return std.math.clamp(i, lo, hi),
        .float, .number_string => {
            const f = try float(v);
            const lof: f32 = @floatFromInt(lo);
            const hif: f32 = @floatFromInt(hi);
            const c = std.math.clamp(@floor(f), lof, hif);
            return std.math.clamp(@as(i64, @intFromFloat(c)), lo, hi);
        },
        else => return error.BadJson,
    }
}

pub fn string(v: V) Error![]const u8 {
    return switch (v) {
        .string => |s| s,
        else => error.BadJson,
    };
}

pub fn boolean(v: V) Error!bool {
    return switch (v) {
        .bool => |b| b,
        else => error.BadJson,
    };
}

fn hexDigit(c: u8) Error!u32 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => error.BadJson,
    };
}

pub fn color(v: V) Error!u32 {
    const s = try string(v);
    if (s.len == 0 or s[0] != '#') return error.BadJson;
    const h = s[1..];
    var rgb: u32 = 0;
    var alpha: u32 = 255;
    switch (h.len) {
        3 => for (h) |c| {
            const d = try hexDigit(c);
            rgb = (rgb << 8) | (d * 17);
        },
        6, 8 => {
            for (h[0..6]) |c| rgb = (rgb << 4) | try hexDigit(c);
            if (h.len == 8) alpha = (try hexDigit(h[6])) * 16 + try hexDigit(h[7]);
        },
        else => return error.BadJson,
    }
    return (alpha << 24) | rgb;
}

pub fn enumOf(comptime T: type, v: V, default: T) Error!T {
    const s = try string(v);
    return std.meta.stringToEnum(T, s) orelse default;
}

pub fn optFloat(o: Map, k: []const u8, default: f32) Error!f32 {
    const v = get(o, k) orelse return default;
    return float(v);
}

pub fn optInt(o: Map, k: []const u8, lo: i64, hi: i64, default: i64) Error!i64 {
    const v = get(o, k) orelse return default;
    return int(v, lo, hi);
}

pub fn optBool(o: Map, k: []const u8, default: bool) Error!bool {
    const v = get(o, k) orelse return default;
    return boolean(v);
}

pub fn optStr(o: Map, k: []const u8) Error!?[]const u8 {
    const v = get(o, k) orelse return null;
    return try string(v);
}

pub fn optColor(o: Map, k: []const u8, default: u32) Error!u32 {
    const v = get(o, k) orelse return default;
    return color(v);
}

pub fn optEnum(comptime T: type, o: Map, k: []const u8, default: T) Error!T {
    const v = get(o, k) orelse return default;
    return enumOf(T, v, default);
}
