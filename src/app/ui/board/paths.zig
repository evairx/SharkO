//! On-disk names of the Planificación boards and the one-time move from the
//! old Spanish names. Every file and folder the app writes under
//! %LOCALAPPDATA% is named in English; Spanish stays in the UI text only.
//!
//! Layout under %LOCALAPPDATA%\<app>\data:
//!
//!   boards\
//!     boards.json      index: file stem -> the name shown in the app
//!     board-1.board    one board, plain JSON
//!     last.txt         name of the board opened last
//!     migration.log    only written when the move from the old folder failed
//!     images\          imported images, named by their content hash
//!
//! A board's file is named "board-<n>" and never changes; its display name
//! ("Pizarra 1", whatever the user typed) lives in the index, so a rename
//! only rewrites boards.json.
//!
//! Versions up to dev-0.8.4 wrote data\planificacion\<name>.plano, an
//! "imagenes" folder and "ultima.txt". `migrateLegacy` moves all of it into
//! the new layout on start, then deletes the old folder only when it is
//! empty, so nothing the user made is lost.
const std = @import("std");

pub const folder_name = "boards";
pub const images_name = "images";
pub const extension = ".board";
pub const last_file = "last.txt";
pub const index_file = "boards.json";
pub const log_file = "migration.log";
pub const stem_prefix = "board-";
/// The "type" field inside a board file.
pub const format_name = "board";

/// Every name above, for the test that keeps them English.
pub const on_disk_names = [_][]const u8{
    folder_name, images_name, extension, last_file, index_file, log_file, stem_prefix, format_name,
};

/// Names written by versions up to dev-0.8.4. Read once, then removed.
pub const legacy = struct {
    pub const folders = [_][]const u8{ "planificacion", "planificación" };
    pub const images_name = "imagenes";
    pub const extension = ".plano";
    pub const last_file = "ultima.txt";
    pub const format_name = "planificacion";
};

/// True for the "type" of a board file this version can read.
pub fn knownFormat(t: []const u8) bool {
    return std.mem.eql(u8, t, format_name) or std.mem.eql(u8, t, legacy.format_name);
}

pub const Entry = struct {
    file: []const u8,
    name: []const u8,
};

const IndexJson = struct {
    version: u32 = 1,
    boards: []const Entry = &.{},
};

/// boards.json: which board file holds which board. A missing or broken
/// index reads as empty; the boards then show under their file stem.
pub const Index = struct {
    arena: std.heap.ArenaAllocator,
    entries: std.ArrayListUnmanaged(Entry) = .{},

    pub fn load(gpa: std.mem.Allocator, dir: std.fs.Dir) Index {
        var self = Index{ .arena = std.heap.ArenaAllocator.init(gpa) };
        const a = self.arena.allocator();
        const bytes = dir.readFileAlloc(a, index_file, 4 << 20) catch return self;
        const doc = std.json.parseFromSliceLeaky(IndexJson, a, bytes, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch return self;
        for (doc.boards) |e| {
            if (!validStem(e.file) or e.name.len == 0) continue;
            if (self.stemOf(e.name) != null or self.nameOf(e.file) != null) continue;
            self.entries.append(a, e) catch return self;
        }
        return self;
    }

    pub fn deinit(self: *Index) void {
        self.arena.deinit();
    }

    pub fn nameOf(self: *const Index, stem: []const u8) ?[]const u8 {
        for (self.entries.items) |e| {
            if (std.ascii.eqlIgnoreCase(e.file, stem)) return e.name;
        }
        return null;
    }

    /// Board names compare like Windows file names did before: case aside.
    pub fn stemOf(self: *const Index, name: []const u8) ?[]const u8 {
        for (self.entries.items) |e| {
            if (std.ascii.eqlIgnoreCase(e.name, name)) return e.file;
        }
        return null;
    }

    pub fn add(self: *Index, stem: []const u8, name: []const u8) !void {
        const a = self.arena.allocator();
        try self.entries.append(a, .{ .file = try a.dupe(u8, stem), .name = try a.dupe(u8, name) });
    }

    pub fn rename(self: *Index, stem: []const u8, name: []const u8) !void {
        for (self.entries.items) |*e| {
            if (std.ascii.eqlIgnoreCase(e.file, stem)) {
                e.name = try self.arena.allocator().dupe(u8, name);
                return;
            }
        }
        try self.add(stem, name);
    }

    pub fn remove(self: *Index, stem: []const u8) void {
        for (self.entries.items, 0..) |e, i| {
            if (std.ascii.eqlIgnoreCase(e.file, stem)) {
                _ = self.entries.orderedRemove(i);
                return;
            }
        }
    }

    /// The file stem that holds the board shown as `name`. A board whose
    /// file the index does not know shows under its stem, so that works too.
    pub fn fileFor(self: *const Index, name: []const u8) ?[]const u8 {
        if (self.stemOf(name)) |stem| return stem;
        if (validStem(name) and self.nameOf(name) == null) return name;
        return null;
    }

    pub fn save(self: *const Index, dir: std.fs.Dir) !void {
        var af = try dir.atomicFile(index_file, .{});
        defer af.deinit();
        try std.json.stringify(IndexJson{ .boards = self.entries.items }, .{ .whitespace = .indent_1 }, af.file.writer());
        try af.finish();
    }

    /// The first "board-<n>" that neither the index nor a file uses.
    pub fn freshStem(self: *const Index, dir: std.fs.Dir, buf: []u8) ![]const u8 {
        var n: u32 = 1;
        while (n < 100_000) : (n += 1) {
            const stem = try std.fmt.bufPrint(buf, stem_prefix ++ "{d}", .{n});
            if (self.nameOf(stem) != null) continue;
            var path_buf: [64]u8 = undefined;
            const path = try std.fmt.bufPrint(&path_buf, "{s}" ++ extension, .{stem});
            if (dir.access(path, .{})) |_| continue else |_| {}
            return stem;
        }
        return error.TooManyBoards;
    }
};

/// A file stem the app made: "board-" and digits only.
pub fn validStem(stem: []const u8) bool {
    if (!std.mem.startsWith(u8, stem, stem_prefix) or stem.len == stem_prefix.len) return false;
    for (stem[stem_prefix.len..]) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

pub const Migration = struct {
    /// An old folder was there.
    found: bool = false,
    boards: u32 = 0,
    images: u32 = 0,
    /// Moves or deletes that did not work; the old folder then stays.
    failed: u32 = 0,
    /// Every old folder that was found is gone.
    removed: bool = false,
};

/// Moves data\planificacion into data\boards (see the file comment). Safe to
/// run on every start: it does nothing once the old folder is gone. `data`
/// is the app's data folder.
pub fn migrateLegacy(gpa: std.mem.Allocator, data: std.fs.Dir) Migration {
    var out = Migration{};
    var all_removed = true;
    for (legacy.folders) |old_name| {
        var old = data.openDir(old_name, .{ .iterate = true }) catch continue;
        defer old.close();
        out.found = true;
        moveFolder(gpa, data, old, &out);
        data.deleteDir(old_name) catch {
            all_removed = false;
            logLine(data, "Could not remove data\\{s}: it still holds files that were not moved. Nothing was deleted.", .{old_name});
        };
    }
    out.removed = out.found and all_removed;
    if (out.failed > 0) logLine(data, "{d} item(s) could not be moved from the old board folder; they were left in place.", .{out.failed});
    return out;
}

fn moveFolder(gpa: std.mem.Allocator, data: std.fs.Dir, old: std.fs.Dir, out: *Migration) void {
    data.makeDir(folder_name) catch |e| if (e != error.PathAlreadyExists) {
        out.failed += 1;
        return;
    };
    var new = data.openDir(folder_name, .{}) catch {
        out.failed += 1;
        return;
    };
    defer new.close();
    new.makeDir(images_name) catch |e| if (e != error.PathAlreadyExists) {
        out.failed += 1;
    };

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Images first: boards refer to them by file name, which stays the same.
    if (old.openDir(legacy.images_name, .{ .iterate = true })) |old_images_const| {
        var old_images = old_images_const;
        defer old_images.close();
        if (new.openDir(images_name, .{})) |new_images_const| {
            var new_images = new_images_const;
            defer new_images.close();
            const names = listFiles(arena, old_images) catch &.{};
            for (names) |name| {
                if (std.mem.endsWith(u8, name, ".tmp")) {
                    old_images.deleteFile(name) catch {};
                    continue;
                }
                if (new_images.access(name, .{})) |_| {
                    // Same content hash, same bytes: the copy is already there.
                    old_images.deleteFile(name) catch {
                        out.failed += 1;
                    };
                    continue;
                } else |_| {}
                std.fs.rename(old_images, name, new_images, name) catch {
                    out.failed += 1;
                    continue;
                };
                out.images += 1;
            }
        } else |_| out.failed += 1;
        old.deleteDir(legacy.images_name) catch {};
    } else |_| {}

    var index = Index.load(gpa, new);
    defer index.deinit();
    const names = listFiles(arena, old) catch {
        out.failed += 1;
        return;
    };
    for (names) |name| {
        if (std.mem.endsWith(u8, name, ".tmp")) {
            old.deleteFile(name) catch {};
            continue;
        }
        if (std.mem.eql(u8, name, legacy.last_file)) {
            if (new.access(last_file, .{})) |_| {
                old.deleteFile(name) catch {};
            } else |_| {
                std.fs.rename(old, name, new, last_file) catch {
                    out.failed += 1;
                };
            }
            continue;
        }
        if (!std.mem.endsWith(u8, name, legacy.extension)) continue;
        const shown = name[0 .. name.len - legacy.extension.len];
        var name_buf: [96]u8 = undefined;
        const display = freeName(&index, shown, &name_buf);
        var stem_buf: [32]u8 = undefined;
        const stem = index.freshStem(new, &stem_buf) catch {
            out.failed += 1;
            continue;
        };
        var file_buf: [48]u8 = undefined;
        const file = std.fmt.bufPrint(&file_buf, "{s}" ++ extension, .{stem}) catch unreachable;
        std.fs.rename(old, name, new, file) catch {
            out.failed += 1;
            continue;
        };
        index.add(stem, display) catch {};
        // Saved after every board, so a crash halfway keeps every name.
        index.save(new) catch {
            out.failed += 1;
        };
        out.boards += 1;
    }
}

/// `name`, or "name 2", "name 3"... when another board already has it.
fn freeName(index: *const Index, name: []const u8, buf: []u8) []const u8 {
    if (index.stemOf(name) == null) return name;
    var n: u32 = 2;
    while (n < 1000) : (n += 1) {
        const candidate = std.fmt.bufPrint(buf, "{s} {d}", .{ name, n }) catch return name;
        if (index.stemOf(candidate) == null) return candidate;
    }
    return name;
}

fn listFiles(a: std.mem.Allocator, dir: std.fs.Dir) ![][]const u8 {
    var names: std.ArrayListUnmanaged([]const u8) = .{};
    var it = dir.iterate();
    while (try it.next()) |e| {
        if (e.kind != .file) continue;
        try names.append(a, try a.dupe(u8, e.name));
    }
    return names.toOwnedSlice(a);
}

fn logLine(data: std.fs.Dir, comptime fmt: []const u8, args: anytype) void {
    data.makeDir(folder_name) catch |e| if (e != error.PathAlreadyExists) return;
    var dir = data.openDir(folder_name, .{}) catch return;
    defer dir.close();
    const file = dir.createFile(log_file, .{ .truncate = false }) catch return;
    defer file.close();
    file.seekFromEnd(0) catch return;
    var buf: [512]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, fmt ++ "\r\n", args) catch return;
    file.writeAll(line) catch {};
}

// ---------------------------------------------------------------- tests

test "every on-disk name is plain English ASCII" {
    const spanish = [_][]const u8{
        "planific",     "imagen",      "ultima", "plano",    "pizarra", "tablero", "pagina", "documento",
        "presentacion", "diapositiva", "datos",  "cache_es", "carpeta", "archivo",
    };
    for (on_disk_names) |name| {
        try std.testing.expect(name.len > 0);
        for (name) |c| {
            try std.testing.expect(c < 0x80);
            try std.testing.expect(c == '.' or c == '-' or c == '_' or std.ascii.isLower(c) or std.ascii.isDigit(c));
        }
        for (spanish) |word| try std.testing.expect(std.mem.indexOf(u8, name, word) == null);
    }
}

test "board stems are board- and a number" {
    try std.testing.expect(validStem("board-1"));
    try std.testing.expect(validStem("board-42"));
    try std.testing.expect(!validStem("board-"));
    try std.testing.expect(!validStem("Pizarra 1"));
    try std.testing.expect(!validStem("board-1\\..\\x"));
    try std.testing.expect(knownFormat("board"));
    try std.testing.expect(knownFormat("planificacion"));
    try std.testing.expect(!knownFormat("otro"));
}

test "index keeps names apart from files and survives a reload" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var index = Index.load(std.testing.allocator, tmp.dir);
    defer index.deinit();
    var buf: [32]u8 = undefined;
    const first = try index.freshStem(tmp.dir, &buf);
    try std.testing.expectEqualStrings("board-1", first);
    try index.add(first, "Pizarra 1");
    try tmp.dir.writeFile(.{ .sub_path = "board-2.board", .data = "{}" });
    const second = try index.freshStem(tmp.dir, &buf);
    try std.testing.expectEqualStrings("board-3", second);
    try index.add(second, "Mapa del colegio");
    try index.rename("board-1", "Ideas");
    try index.save(tmp.dir);

    var again = Index.load(std.testing.allocator, tmp.dir);
    defer again.deinit();
    try std.testing.expectEqualStrings("board-1", again.stemOf("ideas").?);
    try std.testing.expectEqualStrings("Mapa del colegio", again.nameOf("board-3").?);
    try std.testing.expect(again.stemOf("Pizarra 1") == null);
}

test "the old Spanish folder moves to boards and is removed" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const data = tmp.dir;
    try data.makePath("planificacion/imagenes");
    var old = try data.openDir("planificacion", .{});
    defer old.close();
    try old.writeFile(.{ .sub_path = "Pizarra 1.plano", .data = "{\"type\":\"planificacion\",\"items\":[]}" });
    try old.writeFile(.{ .sub_path = "Mapa del colegio.plano", .data = "{\"type\":\"planificacion\"}" });
    try old.writeFile(.{ .sub_path = "ultima.txt", .data = "Mapa del colegio" });
    try old.writeFile(.{ .sub_path = "Pizarra 1.plano.tmp", .data = "x" });
    try old.writeFile(.{ .sub_path = "imagenes/abc123.png", .data = "png" });

    const r = migrateLegacy(std.testing.allocator, data);
    try std.testing.expect(r.found);
    try std.testing.expect(r.removed);
    try std.testing.expectEqual(@as(u32, 0), r.failed);
    try std.testing.expectEqual(@as(u32, 2), r.boards);
    try std.testing.expectEqual(@as(u32, 1), r.images);

    // The Spanish folder is gone, nothing else in data uses Spanish.
    try std.testing.expectError(error.FileNotFound, data.access("planificacion", .{}));
    var it = data.iterate();
    while (try it.next()) |e| try std.testing.expectEqualStrings(folder_name, e.name);

    var boards = try data.openDir(folder_name, .{});
    defer boards.close();
    const png = try boards.readFileAlloc(std.testing.allocator, "images/abc123.png", 64);
    defer std.testing.allocator.free(png);
    try std.testing.expectEqualStrings("png", png);
    const last = try boards.readFileAlloc(std.testing.allocator, last_file, 64);
    defer std.testing.allocator.free(last);
    try std.testing.expectEqualStrings("Mapa del colegio", last);

    var index = Index.load(std.testing.allocator, boards);
    defer index.deinit();
    const stem = index.stemOf("Mapa del colegio").?;
    try std.testing.expect(validStem(stem));
    try std.testing.expect(index.stemOf("Pizarra 1") != null);
    var path_buf: [48]u8 = undefined;
    const body = try boards.readFileAlloc(std.testing.allocator, try std.fmt.bufPrint(&path_buf, "{s}" ++ extension, .{stem}), 256);
    defer std.testing.allocator.free(body);
    try std.testing.expectEqualStrings("{\"type\":\"planificacion\"}", body);

    // A second start finds nothing to do.
    const again = migrateLegacy(std.testing.allocator, data);
    try std.testing.expect(!again.found);
}

test "a board name already used gets a number instead of overwriting" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data = tmp.dir;
    try data.makePath("boards");
    {
        var boards = try data.openDir("boards", .{});
        defer boards.close();
        var index = Index.load(std.testing.allocator, boards);
        defer index.deinit();
        try index.add("board-1", "Pizarra 1");
        try index.save(boards);
        try boards.writeFile(.{ .sub_path = "board-1.board", .data = "new" });
    }
    try data.makePath("planificacion");
    try data.writeFile(.{ .sub_path = "planificacion/Pizarra 1.plano", .data = "old" });

    const r = migrateLegacy(std.testing.allocator, data);
    try std.testing.expect(r.removed);
    var boards = try data.openDir("boards", .{});
    defer boards.close();
    var index = Index.load(std.testing.allocator, boards);
    defer index.deinit();
    try std.testing.expectEqualStrings("board-1", index.stemOf("Pizarra 1").?);
    try std.testing.expectEqualStrings("board-2", index.stemOf("Pizarra 1 2").?);
    const kept = try boards.readFileAlloc(std.testing.allocator, "board-1.board", 16);
    defer std.testing.allocator.free(kept);
    try std.testing.expectEqualStrings("new", kept);
}

test "files the move does not know keep the old folder and get logged" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data = tmp.dir;
    try data.makePath("planificacion");
    try data.writeFile(.{ .sub_path = "planificacion/notas.docx", .data = "keep" });
    try data.writeFile(.{ .sub_path = "planificacion/Pizarra 1.plano", .data = "{}" });

    const r = migrateLegacy(std.testing.allocator, data);
    try std.testing.expect(r.found);
    try std.testing.expect(!r.removed);
    try std.testing.expectEqual(@as(u32, 1), r.boards);
    const kept = try data.readFileAlloc(std.testing.allocator, "planificacion/notas.docx", 16);
    defer std.testing.allocator.free(kept);
    try std.testing.expectEqualStrings("keep", kept);
    const log = try data.readFileAlloc(std.testing.allocator, "boards/" ++ log_file, 1024);
    defer std.testing.allocator.free(log);
    try std.testing.expect(std.mem.indexOf(u8, log, "planificacion") != null);
}

test "the accented folder name moves too" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data = tmp.dir;
    try data.makePath("planificación/imagenes");
    try data.writeFile(.{ .sub_path = "planificación/Pizarra 1.plano", .data = "{}" });
    const r = migrateLegacy(std.testing.allocator, data);
    try std.testing.expect(r.removed);
    try std.testing.expectEqual(@as(u32, 1), r.boards);
    try std.testing.expectError(error.FileNotFound, data.access("planificación", .{}));
}
