//! Files and folders of the app's sets, shared by the launcher exe and engine.dll: UTF-16 paths
//! in fixed buffers, SHA-256 of a file, and the manifest that marks a set folder (latest\,
//! update\) complete. Win32 calls only: std.fs on Windows returns 64 KB path buffers by value.
const std = @import("std");
const w = @import("win32");
const api = @import("engine_api");

pub const max_path = 32768;
const Sha256 = std.crypto.hash.sha2.Sha256;

/// A UTF-16 path with room to append to it. Keep these in globals: each holds 64 KB.
pub const Path = struct {
    buf: [max_path:0]u16 = undefined,
    len: usize = 0,

    pub fn z(self: *const Path) [*:0]const u16 {
        return @ptrCast(&self.buf);
    }

    pub fn slice(self: *const Path) []const u16 {
        return self.buf[0..self.len];
    }

    pub fn set(self: *Path, base: []const u16) !void {
        self.len = 0;
        try self.appendUtf16(base);
    }

    pub fn append(self: *Path, comptime ascii: []const u8) !void {
        try self.appendUtf16(std.unicode.utf8ToUtf16LeStringLiteral(ascii));
    }

    /// Appends ASCII known only at run time (file names of a set).
    pub fn appendAscii(self: *Path, ascii: []const u8) !void {
        if (self.len + ascii.len >= max_path) return error.PathTooLong;
        for (ascii, 0..) |c, i| self.buf[self.len + i] = c;
        self.len += ascii.len;
        self.buf[self.len] = 0;
    }

    pub fn appendUtf16(self: *Path, s: []const u16) !void {
        if (self.len + s.len >= max_path) return error.PathTooLong;
        @memcpy(self.buf[self.len..][0..s.len], s);
        self.len += s.len;
        self.buf[self.len] = 0;
    }

    /// `dir\name` into self.
    pub fn join(self: *Path, dir: *const Path, name: []const u8) !void {
        try self.set(dir.slice());
        try self.append("\\");
        try self.appendAscii(name);
    }

    /// The path as UTF-8, for logs.
    pub fn show(self: *const Path, out: []u8) []const u8 {
        var n: usize = 0;
        var it = std.unicode.Wtf16LeIterator.init(self.buf[0..self.len]);
        while (it.nextCodepoint()) |cp| {
            const len = std.unicode.utf8CodepointSequenceLength(cp) catch break;
            if (n + len > out.len) break;
            _ = std.unicode.wtf8Encode(cp, out[n..]) catch break;
            n += len;
        }
        return out[0..n];
    }
};

/// Size and write time of a file. All zero when it is missing.
pub const Stamp = struct {
    exists: bool = false,
    size: u64 = 0,
    time: u64 = 0,

    pub fn of(path: [*:0]const u16) Stamp {
        var data: w.WIN32_FILE_ATTRIBUTE_DATA = undefined;
        if (w.GetFileAttributesExW(path, 0, &data) == 0) return .{};
        if (data.dwFileAttributes & w.FILE_ATTRIBUTE_DIRECTORY != 0) return .{};
        return .{
            .exists = true,
            .size = (@as(u64, data.nFileSizeHigh) << 32) | data.nFileSizeLow,
            .time = (@as(u64, data.ftLastWriteTime.dwHighDateTime) << 32) | data.ftLastWriteTime.dwLowDateTime,
        };
    }
};

pub fn exists(path: [*:0]const u16) bool {
    return w.GetFileAttributesW(path) != w.INVALID_FILE_ATTRIBUTES;
}

pub fn openRead(path: [*:0]const u16) ?w.HANDLE {
    const raw = w.CreateFileW(path, w.GENERIC_READ, w.FILE_SHARE_READ | 0x4, null, w.OPEN_EXISTING, w.FILE_ATTRIBUTE_NORMAL, null); // | FILE_SHARE_DELETE
    if (raw == w.INVALID_HANDLE_VALUE) return null;
    return @ptrFromInt(@as(usize, @bitCast(raw)));
}

pub fn createWrite(path: [*:0]const u16) ?w.HANDLE {
    const raw = w.CreateFileW(path, w.GENERIC_WRITE, 0, null, w.CREATE_ALWAYS, w.FILE_ATTRIBUTE_NORMAL, null);
    if (raw == w.INVALID_HANDLE_VALUE) return null;
    return @ptrFromInt(@as(usize, @bitCast(raw)));
}

var read_buf: [64 * 1024]u8 = undefined;
var read_lock: std.Thread.Mutex = .{};

pub const Hashed = struct { size: u64, sha: [32]u8 };

/// Size and SHA-256 of the file at `path`; null when it can't be read. Thread-safe.
pub fn hash(path: [*:0]const u16) ?Hashed {
    const h = openRead(path) orelse return null;
    defer _ = w.CloseHandle(h);
    read_lock.lock();
    defer read_lock.unlock();
    var hasher = Sha256.init(.{});
    var total: u64 = 0;
    while (true) {
        var got: u32 = 0;
        if (w.ReadFile(h, &read_buf, read_buf.len, &got, null) == 0) return null;
        if (got == 0) break;
        total += got;
        hasher.update(read_buf[0..got]);
    }
    var out: Hashed = .{ .size = total, .sha = undefined };
    hasher.final(&out.sha);
    return out;
}

pub fn matches(path: [*:0]const u16, e: api.Entry) bool {
    if (!e.present) return false;
    const st = Stamp.of(path);
    if (!st.exists or st.size != e.size) return false;
    const got = hash(path) orelse return false;
    return got.size == e.size and std.mem.eql(u8, &got.sha, &e.sha);
}

pub fn writeAll(h: w.HANDLE, bytes: []const u8) bool {
    var off: usize = 0;
    while (off < bytes.len) {
        var n: u32 = 0;
        const want: u32 = @intCast(@min(bytes.len - off, 1 << 20));
        if (w.WriteFile(h, bytes.ptr + off, want, &n, null) == 0 or n == 0) return false;
        off += n;
    }
    return true;
}

const MOVEFILE_REPLACE_EXISTING: u32 = 0x1;
const MOVEFILE_WRITE_THROUGH: u32 = 0x8;

/// Moves `from` onto `to`, replacing it, through to the disk.
pub fn moveReplace(from: [*:0]const u16, to: [*:0]const u16) bool {
    return w.MoveFileExW(from, to, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
}

/// Renames a file or folder that `to` doesn't name yet.
pub fn rename(from: [*:0]const u16, to: [*:0]const u16) bool {
    return w.MoveFileExW(from, to, MOVEFILE_WRITE_THROUGH) != 0;
}

/// Writes `bytes` to `path` through `<path>.part`, so the file is either whole or absent.
pub fn writeWhole(path: *const Path, part: *Path, bytes: []const u8) bool {
    part.set(path.slice()) catch return false;
    part.append(".part") catch return false;
    const h = createWrite(part.z()) orelse return false;
    const ok = writeAll(h, bytes) and w.FlushFileBuffers(h) != 0;
    _ = w.CloseHandle(h);
    if (!ok or !moveReplace(part.z(), path.z())) {
        _ = w.DeleteFileW(part.z());
        return false;
    }
    return true;
}

pub fn makeDir(path: [*:0]const u16) bool {
    return w.CreateDirectoryW(path, null) != 0 or w.GetLastError() == 183; // ERROR_ALREADY_EXISTS
}

/// Deletes every file in `dir` (one level; sets have no subfolders) and then `dir` itself when
/// `remove` is set. False when something stayed (a file in use).
pub fn clearDir(dir: *const Path, scratch: *Path, remove: bool) bool {
    scratch.set(dir.slice()) catch return false;
    scratch.append("\\*") catch return false;
    var fd: w.WIN32_FIND_DATAW = undefined;
    const find = w.FindFirstFileW(scratch.z(), &fd);
    var ok = true;
    if (find != w.INVALID_HANDLE_VALUE) {
        defer _ = w.FindClose(find);
        while (true) {
            const name = std.mem.sliceTo(&fd.cFileName, 0);
            const dot = (name.len == 1 and name[0] == '.') or (name.len == 2 and name[0] == '.' and name[1] == '.');
            if (!dot and fd.dwFileAttributes & w.FILE_ATTRIBUTE_DIRECTORY == 0) {
                scratch.set(dir.slice()) catch return false;
                scratch.append("\\") catch return false;
                scratch.appendUtf16(name) catch return false;
                _ = w.SetFileAttributesW(scratch.z(), w.FILE_ATTRIBUTE_NORMAL);
                if (w.DeleteFileW(scratch.z()) == 0) ok = false;
            }
            if (w.FindNextFileW(find, &fd) == 0) break;
        }
    }
    if (remove and exists(dir.z())) {
        _ = w.SetFileAttributesW(dir.z(), w.FILE_ATTRIBUTE_NORMAL);
        if (w.RemoveDirectoryW(dir.z()) == 0) ok = false;
    }
    return ok;
}

// --- Manifests.

pub const max_entries = 4;
pub const set_files = [_][]const u8{ api.engine_file, api.core_file, api.pak_file, api.exe_file };

pub const Manifest = struct {
    version: [24]u8 = [_]u8{0} ** 24,
    entries: [max_entries]api.Entry = [_]api.Entry{.{}} ** max_entries,

    pub fn ver(self: *const Manifest) []const u8 {
        return std.mem.sliceTo(&self.version, 0);
    }

    pub fn setVersion(self: *Manifest, v: []const u8) void {
        const n = @min(v.len, self.version.len - 1);
        @memset(&self.version, 0);
        @memcpy(self.version[0..n], v[0..n]);
    }

    pub fn format(self: *const Manifest, out: []u8) []const u8 {
        var fbs = std.io.fixedBufferStream(out);
        const wr = fbs.writer();
        wr.print("version={s}\n", .{self.ver()}) catch return "";
        for (set_files, self.entries) |name, e| {
            if (!e.present) continue;
            wr.print("{s}={d} {s}\n", .{ name, e.size, std.fmt.fmtSliceHexLower(&e.sha) }) catch return "";
        }
        return fbs.getWritten();
    }

    pub fn parse(text: []const u8) ?Manifest {
        var m: Manifest = .{};
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            const key = line[0..eq];
            const value = line[eq + 1 ..];
            if (std.mem.eql(u8, key, "version")) {
                m.setVersion(value);
                continue;
            }
            for (set_files, 0..) |name, i| {
                if (std.mem.eql(u8, key, name)) m.entries[i] = api.parseEntry(value) orelse return null;
            }
        }
        if (m.ver().len == 0) return null;
        return m;
    }
};

/// Reads `dir\manifest`. Null when it is missing or can't be read.
pub fn readManifest(dir: *const Path, scratch: *Path) ?Manifest {
    scratch.join(dir, api.manifest_file) catch return null;
    const h = openRead(scratch.z()) orelse return null;
    defer _ = w.CloseHandle(h);
    var buf: [2048]u8 = undefined;
    var got: u32 = 0;
    if (w.ReadFile(h, &buf, buf.len, &got, null) == 0) return null;
    return Manifest.parse(buf[0..got]);
}

/// True when every file `m` lists is in `dir` with its size and SHA-256.
pub fn verifySet(dir: *const Path, m: *const Manifest, scratch: *Path) bool {
    for (set_files, m.entries) |name, e| {
        if (!e.present) continue;
        scratch.join(dir, name) catch return false;
        if (!matches(scratch.z(), e)) return false;
    }
    return true;
}

test "manifest round trip" {
    var m: Manifest = .{};
    m.setVersion("0.0.12");
    m.entries[1] = .{ .present = true, .size = 5, .sha = [_]u8{0xab} ** 32 };
    var buf: [512]u8 = undefined;
    const text = m.format(&buf);
    const back = Manifest.parse(text).?;
    try std.testing.expectEqualStrings("0.0.12", back.ver());
    try std.testing.expect(back.entries[1].present and back.entries[1].size == 5 and !back.entries[0].present);
}
