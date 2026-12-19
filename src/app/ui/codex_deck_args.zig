const std = @import("std");

pub const ArgError = error{ BadJson, BadArg, OutOfMemory };

pub const Color = union(enum) {
    none,
    argb: u32,
};

pub fn parseColor(text: []const u8) ?Color {
    const t = std.mem.trim(u8, text, " \t\r\n");
    if (t.len == 0) return null;
    if (std.ascii.eqlIgnoreCase(t, "none") or std.ascii.eqlIgnoreCase(t, "transparent")) return .none;
    const digits = if (t[0] == '#') t[1..] else t;
    const v = std.fmt.parseInt(u32, digits, 16) catch return null;
    return switch (digits.len) {
        3 => .{ .argb = 0xFF000000 | (((v >> 8) & 0xF) * 0x11) << 16 | (((v >> 4) & 0xF) * 0x11) << 8 | ((v & 0xF) * 0x11) },
        6 => .{ .argb = 0xFF000000 | v },
        8 => .{ .argb = ((v & 0xFF) << 24) | (v >> 8) },
        else => null,
    };
}

pub const Args = struct {
    parsed: std.json.Parsed(std.json.Value),
    bad: []const u8 = "",

    pub fn parse(a: std.mem.Allocator, text: []const u8) ArgError!Args {
        const src = std.mem.trim(u8, text, " \t\r\n");
        const parsed = std.json.parseFromSlice(std.json.Value, a, if (src.len == 0) "{}" else src, .{}) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            return error.BadJson;
        };
        if (parsed.value != .object) {
            parsed.deinit();
            return error.BadJson;
        }
        return .{ .parsed = parsed };
    }

    pub fn deinit(self: *Args) void {
        self.parsed.deinit();
    }

    fn raw(self: *const Args, name: []const u8) ?std.json.Value {
        const v = self.parsed.value.object.get(name) orelse return null;
        return if (v == .null) null else v;
    }

    fn reject(self: *Args, name: []const u8) ArgError {
        self.bad = name;
        return error.BadArg;
    }

    pub fn has(self: *const Args, name: []const u8) bool {
        return self.raw(name) != null;
    }

    pub fn str(self: *Args, name: []const u8) ArgError!?[]const u8 {
        const v = self.raw(name) orelse return null;
        switch (v) {
            .string => |s| return s,
            else => return self.reject(name),
        }
    }

    pub fn num(self: *Args, name: []const u8) ArgError!?f32 {
        const v = self.raw(name) orelse return null;
        const f: f64 = switch (v) {
            .integer => |i| @floatFromInt(i),
            .float => |x| x,
            .number_string => |s| std.fmt.parseFloat(f64, s) catch return self.reject(name),
            else => return self.reject(name),
        };
        if (!std.math.isFinite(f)) return self.reject(name);
        return @as(f32, @floatCast(std.math.clamp(f, -1.0e6, 1.0e6)));
    }

    pub fn int(self: *Args, name: []const u8) ArgError!?i64 {
        const v = self.raw(name) orelse return null;
        switch (v) {
            .integer => |i| return i,
            .float => |x| {
                if (x != @floor(x) or @abs(x) >= 1.0e9) return self.reject(name);
                return @as(i64, @intFromFloat(x));
            },
            else => return self.reject(name),
        }
    }

    pub fn flag(self: *Args, name: []const u8) ArgError!?bool {
        const v = self.raw(name) orelse return null;
        switch (v) {
            .bool => |b| return b,
            else => return self.reject(name),
        }
    }

    pub fn color(self: *Args, name: []const u8) ArgError!?Color {
        const text = (try self.str(name)) orelse return null;
        if (parseColor(text)) |c| return c;
        return self.reject(name);
    }

    pub fn choice(self: *Args, comptime E: type, name: []const u8) ArgError!?E {
        const text = (try self.str(name)) orelse return null;
        if (std.meta.stringToEnum(E, text)) |e| return e;
        return self.reject(name);
    }
};

const testing = std.testing;

test "colors accept short, long and alpha hex forms" {
    try testing.expectEqual(@as(u32, 0xFF1E88C8), parseColor("#1E88C8").?.argb);
    try testing.expectEqual(@as(u32, 0xFFFFAA00), parseColor("fa0").?.argb);
    try testing.expectEqual(@as(u32, 0x801E88C8), parseColor("#1E88C880").?.argb);
    try testing.expect(parseColor("transparent").? == .none);
    try testing.expect(parseColor("azul") == null);
    try testing.expect(parseColor("#12345") == null);
}

test "arguments are typed and a wrong type names the field" {
    const a = testing.allocator;
    var args = try Args.parse(a, "{\"x\":12,\"y\":3.5,\"text\":\"hola\",\"bold\":true,\"id\":4.0,\"color\":\"#FF0000\",\"bad\":\"x\"}");
    defer args.deinit();
    try testing.expectEqual(@as(f32, 12), (try args.num("x")).?);
    try testing.expectEqual(@as(f32, 3.5), (try args.num("y")).?);
    try testing.expectEqual(@as(i64, 4), (try args.int("id")).?);
    try testing.expectEqualStrings("hola", (try args.str("text")).?);
    try testing.expect((try args.flag("bold")).?);
    try testing.expectEqual(@as(u32, 0xFFFF0000), (try args.color("color")).?.argb);
    try testing.expect((try args.num("missing")) == null);
    try testing.expectError(error.BadArg, args.num("bad"));
    try testing.expectEqualStrings("bad", args.bad);
    try testing.expectError(error.BadJson, Args.parse(a, "[1]"));
    try testing.expectError(error.BadJson, Args.parse(a, "{oops"));
    var empty = try Args.parse(a, "");
    defer empty.deinit();
    try testing.expect(!empty.has("x"));
}
