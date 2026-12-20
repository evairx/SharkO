const std = @import("std");
const api = @import("engine_api");

pub const version_file = "version.json";
pub const product = "SharkO";
pub const exe_platform = "windows-x64";
pub const max_json = 8 * 1024;
pub const max_asset_name = 96;

pub const Error = error{ BadAnswer, NoVersions, WrongChannel };

/// Header GitHub's contents API needs to answer with the file itself instead of base64 JSON.
pub const api_headers = "Accept: application/vnd.github.raw+json\r\nX-GitHub-Api-Version: 2022-11-28\r\n";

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

pub fn versionKey(text: []const u8) ?u64 {
    const dash = std.mem.indexOfScalar(u8, text, '-');
    const core = text[0 .. dash orelse text.len];
    var parts = [3]u64{ 0, 0, 0 };
    var i: usize = 0;
    var digits = false;
    for (core) |ch| {
        if (ch == '.') {
            if (!digits or i == 2) return null;
            i += 1;
            digits = false;
        } else if (ch >= '0' and ch <= '9') {
            parts[i] = parts[i] * 10 + (ch - '0');
            if (parts[i] >= 1 << 16) return null;
            digits = true;
        } else return null;
    }
    if (i != 2 or !digits) return null;
    const pre: u64 = if (dash) |d| (preKey(text[d + 1 ..]) orelse return null) else 0xFFFF;
    return (parts[0] << 48) | (parts[1] << 32) | (parts[2] << 16) | pre;
}

fn preKey(text: []const u8) ?u64 {
    const dot = std.mem.indexOfScalar(u8, text, '.') orelse return null;
    const base: u64 = if (std.mem.eql(u8, text[0..dot], "canary")) 0 else if (std.mem.eql(u8, text[0..dot], "rc")) 0x8000 else return null;
    const digits = text[dot + 1 ..];
    if (digits.len == 0 or (digits.len > 1 and digits[0] == '0')) return null;
    const n = std.fmt.parseInt(u16, digits, 10) catch return null;
    if (n == 0 or n >= 0x7FFF) return null;
    return base + n;
}

pub fn versionUrl(out: []u8, repo: []const u8, channel: []const u8) Error![]const u8 {
    if (!validRepo(repo) or !validChannel(channel)) return error.BadAnswer;
    return std.fmt.bufPrint(out, "https://raw.githubusercontent.com/{s}/{s}/" ++ version_file, .{ repo, channel }) catch error.BadAnswer;
}

/// Second source for the same version.json: GitHub's contents API on another host
/// (api.github.com), for networks where raw.githubusercontent.com fails or is blocked.
pub fn apiVersionUrl(out: []u8, repo: []const u8, channel: []const u8) Error![]const u8 {
    if (!validRepo(repo) or !validChannel(channel)) return error.BadAnswer;
    return std.fmt.bufPrint(out, "https://api.github.com/repos/{s}/contents/" ++ version_file ++ "?ref={s}", .{ repo, channel }) catch error.BadAnswer;
}

/// True when `version` is a real release version older than `than`. Unknown or unreadable
/// versions count as older, so a file that cannot say its version never wins over a newer exe.
pub fn olderThan(version: ?[]const u8, than: []const u8) bool {
    const mine = versionKey(than) orelse return false;
    const theirs = versionKey(version orelse return true) orelse return true;
    return theirs < mine;
}

fn validVersion(version: []const u8) bool {
    if (version.len == 0 or version.len > 40) return false;
    for (version) |c| if (!(std.ascii.isAlphanumeric(c) or c == '.' or c == '-')) return false;
    return true;
}

pub fn exeAsset(out: []u8, version: []const u8) Error![]const u8 {
    if (!validVersion(version)) return error.BadAnswer;
    return std.fmt.bufPrint(out, product ++ "-{s}-" ++ exe_platform ++ ".exe", .{version}) catch error.BadAnswer;
}

pub fn assetName(out: []u8, version: []const u8, file: []const u8) Error![]const u8 {
    if (std.mem.eql(u8, file, api.exe_file)) return exeAsset(out, version);
    return file;
}

pub fn assetUrl(out: []u8, repo: []const u8, version: []const u8, file: []const u8) Error![]const u8 {
    if (!validRepo(repo) or !validVersion(version)) return error.BadAnswer;
    var nbuf: [max_asset_name]u8 = undefined;
    const name = try assetName(&nbuf, version, file);
    return std.fmt.bufPrint(out, "https://github.com/{s}/releases/download/v{s}/{s}", .{ repo, version, name }) catch error.BadAnswer;
}

fn setFile(name: []const u8) ?[]const u8 {
    for ([_][]const u8{ api.engine_file, api.core_file, api.pak_file, api.exe_file }) |f| {
        if (std.mem.eql(u8, name, f)) return f;
    }
    return null;
}

fn fileOf(a: Asset, version: []const u8) Error!?[]const u8 {
    var nbuf: [max_asset_name]u8 = undefined;
    const exe = try exeAsset(&nbuf, version);
    const by_name: ?[]const u8 = if (std.mem.eql(u8, a.name, exe)) api.exe_file else if (std.mem.eql(u8, a.name, api.exe_file)) null else setFile(a.name);
    const given = a.file orelse return by_name;
    const known = by_name orelse return null;
    if (!std.mem.eql(u8, known, given)) return error.BadAnswer;
    return known;
}

fn channelOf(version: []const u8) []const u8 {
    if (std.mem.indexOf(u8, version, "-canary.") != null) return "canary";
    if (std.mem.indexOf(u8, version, "-rc.") != null) return "rc";
    if (std.mem.indexOfScalar(u8, version, '-') != null) return "";
    return "production";
}

const Asset = struct {
    name: []const u8,
    file: ?[]const u8 = null,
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
        const file = try fileOf(a, version) orelse continue;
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
    \\    { "name": "SharkO-0.1.0-canary.17-windows-x64.exe", "file": "app.exe", "size": 10, "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "url": "https://github.com/evairx/SharkO/releases/download/v0.1.0-canary.17/SharkO-0.1.0-canary.17-windows-x64.exe" },
    \\    { "name": "core.dll", "file": "core.dll", "size": 20, "sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "url": "x" },
    \\    { "name": "engine.dll", "size": 30, "sha256": "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc", "url": "x" },
    \\    { "name": "assets.pak", "size": 40, "sha256": "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd", "url": "x" },
    \\    { "name": "SharkO-0.1.0-canary.17-windows-x64.msi", "size": 50, "sha256": "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee", "url": "x" }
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

test "the exe asset carries the version and the platform" {
    var buf: [1024]u8 = undefined;
    var nbuf: [max_asset_name]u8 = undefined;
    try std.testing.expectEqualStrings("SharkO-0.1.0-canary.17-windows-x64.exe", try exeAsset(&nbuf, "0.1.0-canary.17"));
    try std.testing.expectEqualStrings("SharkO-1.2.3-windows-x64.exe", try exeAsset(&nbuf, "1.2.3"));
    try std.testing.expectEqualStrings("core.dll", try assetName(&nbuf, "1.2.3", api.core_file));
    const old_name = "{\"channel\":\"canary\",\"version\":\"0.1.0-canary.18\",\"assets\":[{\"name\":\"app.exe\",\"size\":1,\"sha256\":\"" ++ "a" ** 64 ++ "\"}]}";
    try std.testing.expect(std.mem.indexOf(u8, try toText(old_name, "canary", &buf), "app.exe=") == null);
    const other_version = "{\"channel\":\"canary\",\"version\":\"0.1.0-canary.18\",\"assets\":[{\"name\":\"SharkO-0.1.0-canary.17-windows-x64.exe\",\"size\":1,\"sha256\":\"" ++ "a" ** 64 ++ "\"}]}";
    try std.testing.expect(std.mem.indexOf(u8, try toText(other_version, "canary", &buf), "app.exe=") == null);
    const wrong_file = "{\"channel\":\"canary\",\"version\":\"0.1.0-canary.18\",\"assets\":[{\"name\":\"core.dll\",\"file\":\"app.exe\",\"size\":1,\"sha256\":\"" ++ "a" ** 64 ++ "\"}]}";
    try std.testing.expectError(error.BadAnswer, toText(wrong_file, "canary", &buf));
    try std.testing.expectError(error.BadAnswer, exeAsset(&nbuf, "1.0/../x"));
}

test "urls point at the branch and at the release" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("https://raw.githubusercontent.com/evairx/SharkO/rc/version.json", try versionUrl(&buf, "evairx/SharkO", "rc"));
    try std.testing.expectEqualStrings("https://github.com/evairx/SharkO/releases/download/v0.1.0-canary.17/SharkO-0.1.0-canary.17-windows-x64.exe", try assetUrl(&buf, "evairx/SharkO", "0.1.0-canary.17", api.exe_file));
    try std.testing.expectEqualStrings("https://github.com/evairx/SharkO/releases/download/v0.1.0/core.dll", try assetUrl(&buf, "evairx/SharkO", "0.1.0", api.core_file));
    try std.testing.expect(!validRepo("versiones.example.workers.dev"));
    try std.testing.expect(!validRepo("a/b/c"));
    try std.testing.expect(validRepo("evairx/SharkO"));
    try std.testing.expectError(error.BadAnswer, versionUrl(&buf, "evairx/SharkO", "dev"));
    try std.testing.expectEqualStrings("https://api.github.com/repos/evairx/SharkO/contents/version.json?ref=canary", try apiVersionUrl(&buf, "evairx/SharkO", "canary"));
}

test "a file older than the exe, or with no version, never wins" {
    try std.testing.expect(olderThan("0.1.0-canary.16", "0.1.0-canary.31"));
    try std.testing.expect(olderThan(null, "0.1.0-canary.31"));
    try std.testing.expect(olderThan("basura", "0.1.0-canary.31"));
    try std.testing.expect(!olderThan("0.1.0-canary.31", "0.1.0-canary.31"));
    try std.testing.expect(!olderThan("0.1.0-rc.1", "0.1.0-canary.31"));
    try std.testing.expect(!olderThan(null, "0.0.0-local"));
    try std.testing.expect(versionKey("0.1.0-canary.9").? < versionKey("0.1.0-canary.10").?);
}
