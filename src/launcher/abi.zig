const std = @import("std");

pub const host_contract: u16 = 2;
pub const min_host_contract: u16 = 1;
pub const pak_contract: u16 = 2;
pub const engine_contract: u16 = 2;
pub const min_engine_contract: u16 = 1;

pub const SemVer = extern struct {
    major: u16,
    minor: u16,
    patch: u32,
};

pub fn parse(comptime text: []const u8) SemVer {
    comptime {
        var parts: [3]u32 = .{ 0, 0, 0 };
        var i: usize = 0;
        const core = if (std.mem.indexOfScalar(u8, text, '-')) |d| text[0..d] else text;
        for (core) |c| {
            if (c == '.') {
                i += 1;
                if (i == 3) @compileError("version must be major.minor.patch: " ++ text);
            } else if (c >= '0' and c <= '9') {
                parts[i] = parts[i] * 10 + (c - '0');
            } else @compileError("version must be major.minor.patch: " ++ text);
        }
        if (i != 2) @compileError("version must be major.minor.patch: " ++ text);
        return .{ .major = @intCast(parts[0]), .minor = @intCast(parts[1]), .patch = parts[2] };
    }
}

pub const version_symbol = "app_semver";
pub const VersionFn = *const fn (out: *SemVer) callconv(.c) void;

pub const run_symbol = "app_run";
pub const RunFn = *const fn (host: *const Host) callconv(.c) i32;

pub const exit_bad_pak: i32 = 20;
pub const exit_bad_host: i32 = 21;
pub const exit_needs_restart: i32 = 22;

pub const EngineHead = extern struct {
    size: u32,
    contract: u16,
};

pub const Host = extern struct {
    size: u32 = @sizeOf(Host),
    host_contract: u16 = host_contract,
    launcher_version: SemVer,
    pak_path: [*:0]const u16,
    window: ?*anyopaque,
    release_window: ?*const fn () callconv(.c) void,
    sea_sharks: ?*const fn (out: [*]SeaShark, max: u32) callconv(.c) u32 = null,
    engine: ?*const EngineHead = null,

    pub const v1_size: u32 = @offsetOf(Host, "sea_sharks");

    pub fn hasEngine(self: *const Host) bool {
        return self.size >= @offsetOf(Host, "engine") + @sizeOf(?*const EngineHead);
    }

    pub fn hasSeaSharks(self: *const Host) bool {
        return self.size >= @offsetOf(Host, "sea_sharks") + @sizeOf(?*const fn ([*]SeaShark, u32) callconv(.c) u32);
    }
};

pub const SeaShark = extern struct {
    kind: u8 = 0,
    active: u8 = 0,
    _pad: [2]u8 = .{ 0, 0 },
    x: f32 = 0,
    y: f32 = 0,
    yaw: f32 = 0,
    pitch: f32 = 0,
    size: f32 = 1,
    speed: f32 = 0,
};
