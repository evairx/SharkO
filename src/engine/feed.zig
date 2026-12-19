const std = @import("std");
const api = @import("engine_api");

pub const version_file = "version.json";
pub const exe_asset = "app-x86_64-windows.exe";
pub const max_json = 8 * 1024;

pub const Error = error{ BadAnswer, NoVersions, WrongChannel };

pub fn validRepo(text: []const u8) bool {
    const slash = std.mem.indexOfScalar(u8, text, '/') orelse return false;
    if (slash == 0 or slash + 1 == text.len or text.len > 140) return false;
    if (std.mem.indexOfScalarPos(u8, text, slash + 1, '/') != null) return false;
    for (text, 0..) |c, i| {
        if (i == slash) continue;
        const ok = std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.';
        if (!ok) return false;
    }
    return !std.mem.startsWith(u8, text[slash + 1 ..], ".");
}

pub fn validChannel(text: []const u8) bool {
    return std.mem.eql(u8, text, "canary") or std.mem.eql(u8, text, "rc") or std.mem.eql(u8, text, "production");
}

pub fn versionUrl(out: []u8, repo: []const u8, channel: []const u8) Error![]const u8 {
    if (!validRepo(repo) or !validChannel(channel)) return error.BadAnswer;
    return std.fmt.bufPrint(out, "https://raw.githubusercontent.com/{s}/{s}/" ++ version_file, .{ repo, channel }) catch error.BadAnswer;
}

pub fn assetName(file: []const u8) []const u8 {
    return if (std.mem.eql(u8, file, api.exe_file)) exe_asset else file;
}

pub fn assetUrl(out: []u8, repo: []const u8, version: []const u8, file: []const u8) Error![]const u8 {
    if (!validRepo(repo)) return error.BadAnswer;
    for (version) |c| if (!(std.ascii.isAlphanumeric(c) or c == '.' or c == '-')) return error.BadAnswer;
    return std.fmt.bufPrint(out, "https://github.com/{s}/releases/download/v{s}/{s}", .{ repo, version, assetName(file) }) catch error.BadAnswer;
}

fn fileOf(asset: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, asset, exe_asset)) return api.exe_file;
    for ([_][]const u8{ api.engine_file, api.core_file, api.pak_file }) |f| {
        if (std.mem.eql(u8, asset, f)) return f;
    }
    return null;
}

fn channelOf(version: []const u8) []const u8 {
    if (std.mem.indexOf(u8, version, "-canary.") != null) return "canary";
    if (std.mem.indexOf(u8, version, "-rc.") != null) return "rc";
    if (std.mem.indexOfScalar(u8, version, '-') != null) return "";
    return "production";
}

const Asset = struct {
    name: []const u8,
    size: u64,
    sha256: []const u8,
};

const Contracts = struct {
    exe_contract: u16 = 0,
    min_exe: u16 = 0,
    engine_contract: u16 = 0,
    min_engine: u16 = 0,
};

const Doc = struct {
    channel: []const u8,
    version: ?[]const u8 = null,
    contracts: Contracts = .{},
    assets: []const Asset = &.{},
};

pub fn toText(json: []const u8, channel: []const u8, out: []u8) Error![]const u8 {
    var arena_buf: [32 * 1024]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&arena_buf);
    const doc = std.json.parseFromSliceLeaky(Doc, fba.allocator(), json, .{ .ignore_unknown_fields = true }) catch return error.BadAnswer;
    if (!std.mem.eql(u8, doc.channel, channel)) return error.WrongChannel;
    const version = doc.version orelse return error.NoVersions;
    if (version.len == 0) return error.NoVersions;
    if (!std.mem.eql(u8, channelOf(version), channel)) return error.WrongChannel;
    var fbs = std.io.fixedBufferStream(out);
    const wr = fbs.writer();
    wr.print("version={s}\nenv={s}\n", .{ version, channel }) catch return error.BadAnswer;
    for (doc.assets) |a| {
        const file = fileOf(a.name) orelse continue;
        if (a.sha256.len != 64) return error.BadAnswer;
        for (a.sha256) |c| if (!std.ascii.isHex(c)) return error.BadAnswer;
        wr.print("{s}={d} {s}\n", .{ file, a.size, a.sha256 }) catch return error.BadAnswer;
    }
    const c = doc.contracts;
    wr.print("exe_contract={d}\nmin_exe={d}\nengine_contract={d}\nmin_engine={d}\n", .{ c.exe_contract, c.min_exe, c.engine_contract, c.min_engine }) catch return error.BadAnswer;
    return fbs.getWritten();
}

const sample =
    \\{
    \\  "schema": 1,
    \\  "channel": "canary",
    \\  "version": "0.1.0-canary.17",
    \\  "tag": "v0.1.0-canary.17",
    \\  "commit": "abc",
    \\  "contracts": { "exe_contract": 2, "min_exe": 1, "engine_contract": 2, "min_engine": 1 },
    \\  "assets": [
    \\    { "name": "app-x86_64-windows.exe", "size": 10, "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "url": "https://github.com/evairx/SharkO/releases/download/v0.1.0-canary.17/app-x86_64-windows.exe" },
    \\    { "name": "core.dll", "size": 20, "sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "url": "x" },
    \\    { "name": "engine.dll", "size": 30, "sha256": "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc", "url": "x" },
    \\    { "name": "assets.pak", "size": 40, "sha256": "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd", "url": "x" }
    \\  ]
    \\}
;

test "version.json becomes the manifest text" {
    var buf: [1024]u8 = undefined;
    const text = try toText(sample, "canary", &buf);
    try std.testing.expect(std.mem.indexOf(u8, text, "version=0.1.0-canary.17\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "app.exe=10 " ++ "a" ** 64 ++ "\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "assets.pak=40 " ++ "d" ** 64 ++ "\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "exe_contract=2\nmin_exe=1\nengine_contract=2\nmin_engine=1\n") != null);
}

test "a channel never reads another channel's version.json" {
    var buf: [1024]u8 = undefined;
    try std.testing.expectError(error.WrongChannel, toText(sample, "rc", &buf));
    const lying = "{\"channel\":\"production\",\"version\":\"0.1.0-canary.3\",\"assets\":[]}";
    try std.testing.expectError(error.WrongChannel, toText(lying, "production", &buf));
    try std.testing.expectError(error.NoVersions, toText("{\"channel\":\"rc\",\"version\":null,\"assets\":[]}", "rc", &buf));
    try std.testing.expectError(error.BadAnswer, toText("not json", "rc", &buf));
}

test "urls point at the branch and at the release" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("https://raw.githubusercontent.com/evairx/SharkO/rc/version.json", try versionUrl(&buf, "evairx/SharkO", "rc"));
    try std.testing.expectEqualStrings("https://github.com/evairx/SharkO/releases/download/v0.1.0-canary.17/app-x86_64-windows.exe", try assetUrl(&buf, "evairx/SharkO", "0.1.0-canary.17", api.exe_file));
    try std.testing.expectEqualStrings("https://github.com/evairx/SharkO/releases/download/v0.1.0/core.dll", try assetUrl(&buf, "evairx/SharkO", "0.1.0", api.core_file));
    try std.testing.expect(!validRepo("versiones.example.workers.dev"));
    try std.testing.expect(!validRepo("a/b/c"));
    try std.testing.expect(validRepo("evairx/SharkO"));
    try std.testing.expectError(error.BadAnswer, versionUrl(&buf, "evairx/SharkO", "dev"));
}
