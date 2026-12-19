const std = @import("std");
const motor = @import("motor");
const oauth = @import("oauth.zig");
const wire = @import("wire.zig");
const w = motor.win32;

pub const file_name = "codex_auth.bin";
const ui_forbidden: u32 = 0x1;

const Blob = extern struct {
    size: u32 = 0,
    data: ?[*]u8 = null,
};

const Crypt = struct {
    protect: *const fn (*const Blob, ?[*:0]const u16, ?*const Blob, ?*anyopaque, ?*anyopaque, u32, *Blob) callconv(.winapi) i32,
    unprotect: *const fn (*const Blob, ?*?[*:0]u16, ?*const Blob, ?*anyopaque, ?*anyopaque, u32, *Blob) callconv(.winapi) i32,
};

extern "kernel32" fn LocalFree(?*anyopaque) callconv(.winapi) ?*anyopaque;

fn loadCrypt() ?Crypt {
    const dll = w.LoadLibraryW(w.utf16z("crypt32.dll")) orelse return null;
    return .{
        .protect = @ptrCast(w.GetProcAddress(dll, "CryptProtectData") orelse return null),
        .unprotect = @ptrCast(w.GetProcAddress(dll, "CryptUnprotectData") orelse return null),
    };
}

pub const Error = error{ Unavailable, Corrupt, OutOfMemory, Io };

fn transform(a: std.mem.Allocator, bytes: []const u8, encrypt: bool) Error![]u8 {
    const crypt = loadCrypt() orelse return error.Unavailable;
    const input = Blob{ .size = @intCast(bytes.len), .data = @constCast(bytes.ptr) };
    var output = Blob{};
    const ok = if (encrypt)
        crypt.protect(&input, w.utf16z("app-html codex"), null, null, null, ui_forbidden, &output)
    else
        crypt.unprotect(&input, null, null, null, null, ui_forbidden, &output);
    if (ok == 0 or output.data == null) return if (encrypt) error.Unavailable else error.Corrupt;
    defer _ = LocalFree(output.data);
    const plain = output.data.?[0..output.size];
    defer if (!encrypt) std.crypto.secureZero(u8, plain);
    return a.dupe(u8, plain) catch error.OutOfMemory;
}

pub fn protect(a: std.mem.Allocator, bytes: []const u8) Error![]u8 {
    return transform(a, bytes, true);
}

pub fn unprotect(a: std.mem.Allocator, bytes: []const u8) Error![]u8 {
    return transform(a, bytes, false);
}

pub fn serialize(a: std.mem.Allocator, tokens: *const oauth.Tokens) Error![]u8 {
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    serializeInto(&out, a, tokens) catch return error.OutOfMemory;
    return out.toOwnedSlice(a) catch error.OutOfMemory;
}

fn serializeInto(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, tokens: *const oauth.Tokens) !void {
    try out.appendSlice(a, "{\"access_token\":");
    try wire.writeJsonString(out, a, tokens.access_token);
    try out.appendSlice(a, ",\"refresh_token\":");
    try wire.writeJsonString(out, a, tokens.refresh_token);
    try out.appendSlice(a, ",\"id_token\":");
    try wire.writeJsonString(out, a, tokens.id_token);
    try out.appendSlice(a, ",\"account_id\":");
    try wire.writeJsonString(out, a, tokens.account_id);
    var num: [24]u8 = undefined;
    try out.appendSlice(a, ",\"expires_at\":");
    try out.appendSlice(a, std.fmt.bufPrint(&num, "{d}", .{tokens.expires_at}) catch unreachable);
    try out.append(a, '}');
}

pub fn parse(a: std.mem.Allocator, json: []const u8) Error!oauth.Tokens {
    const Raw = struct { access_token: []const u8, refresh_token: []const u8, id_token: []const u8 = "", account_id: []const u8, expires_at: i64 = 0 };
    const parsed = std.json.parseFromSlice(Raw, a, json, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.Corrupt,
    };
    defer parsed.deinit();
    const r = parsed.value;
    if (r.access_token.len == 0 or r.refresh_token.len == 0 or r.account_id.len == 0) return error.Corrupt;
    const access = a.dupe(u8, r.access_token) catch return error.OutOfMemory;
    errdefer a.free(access);
    const refresh = a.dupe(u8, r.refresh_token) catch return error.OutOfMemory;
    errdefer a.free(refresh);
    const id = a.dupe(u8, r.id_token) catch return error.OutOfMemory;
    errdefer a.free(id);
    const account = a.dupe(u8, r.account_id) catch return error.OutOfMemory;
    return .{ .access_token = access, .refresh_token = refresh, .id_token = id, .account_id = account, .expires_at = r.expires_at };
}

fn path(a: std.mem.Allocator, suffix: []const u8) Error![]u8 {
    const dir = motor.deck.store.dataDir(a) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.Io;
    defer a.free(dir);
    return std.mem.concat(a, u8, &.{ dir, "\\", file_name, suffix }) catch error.OutOfMemory;
}

pub fn load(a: std.mem.Allocator) Error!?oauth.Tokens {
    const full = try path(a, "");
    defer a.free(full);
    const file = std.fs.openFileAbsolute(full, .{}) catch |err| return if (err == error.FileNotFound) null else error.Io;
    defer file.close();
    const sealed = file.readToEndAlloc(a, 1024 * 1024) catch return error.Io;
    defer a.free(sealed);
    const json = try unprotect(a, sealed);
    defer {
        std.crypto.secureZero(u8, json);
        a.free(json);
    }
    return try parse(a, json);
}

pub fn save(a: std.mem.Allocator, tokens: *const oauth.Tokens) Error!void {
    const json = try serialize(a, tokens);
    defer {
        std.crypto.secureZero(u8, json);
        a.free(json);
    }
    const sealed = try protect(a, json);
    defer a.free(sealed);
    const full = try path(a, "");
    defer a.free(full);
    const temp = try path(a, ".tmp");
    defer a.free(temp);
    {
        const file = std.fs.createFileAbsolute(temp, .{ .truncate = true }) catch return error.Io;
        defer file.close();
        file.writeAll(sealed) catch return error.Io;
        file.sync() catch return error.Io;
    }
    std.fs.renameAbsolute(temp, full) catch return error.Io;
}

pub fn forget(a: std.mem.Allocator) void {
    const full = path(a, "") catch return;
    defer a.free(full);
    std.fs.deleteFileAbsolute(full) catch {};
}

const testing = std.testing;

test "credentials survive a serialize and parse round trip" {
    const a = testing.allocator;
    var access = "acc\"ess".*;
    var refresh = "refresh".*;
    var id = "".*;
    var account = "acct".*;
    const tokens = oauth.Tokens{ .access_token = &access, .refresh_token = &refresh, .id_token = &id, .account_id = &account, .expires_at = 1234567890 };
    const json = try serialize(a, &tokens);
    defer a.free(json);
    var back = try parse(a, json);
    defer back.deinit(a);
    try testing.expectEqualStrings("acc\"ess", back.access_token);
    try testing.expectEqualStrings("acct", back.account_id);
    try testing.expectEqual(@as(i64, 1234567890), back.expires_at);
    try testing.expectError(error.Corrupt, parse(a, "{\"access_token\":\"\",\"refresh_token\":\"r\",\"account_id\":\"x\"}"));
}

test "dpapi seals and opens the same bytes" {
    const a = testing.allocator;
    const sealed = protect(a, "secreto") catch |err| switch (err) {
        error.Unavailable => return error.SkipZigTest,
        else => return err,
    };
    defer a.free(sealed);
    try testing.expect(std.mem.indexOf(u8, sealed, "secreto") == null);
    const opened = try unprotect(a, sealed);
    defer a.free(opened);
    try testing.expectEqualStrings("secreto", opened);
    try testing.expectError(error.Corrupt, unprotect(a, "garbage"));
}
