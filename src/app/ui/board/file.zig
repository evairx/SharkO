//! Saves and loads boards as plain JSON in %LOCALAPPDATA%\<app>\data\boards.
//! Each board is "board-<n>.board"; its name in the app lives in boards.json
//! (paths.zig has the layout and the move from the old Spanish folder).
//! Imported images are copied once into the "images" folder beside them,
//! named by their content hash, and the JSON refers to them by file name.
const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const paths = @import("paths.zig");
const w = motor.win32;
const ui = motor.ui;
const BoardState = state_mod.BoardState;

pub const extension = paths.extension;
pub const format_name = paths.format_name;
pub const format_version: u32 = 1;
const last_file = paths.last_file;

const ItemJson = struct {
    id: u32 = 0,
    kind: model.Kind = .rect,
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
    stroke: u32 = 0xFF1B2A3A,
    fill: u32 = 0,
    width: f32 = 2,
    stroke_style: model.StrokeStyle = .solid,
    round: bool = true,
    font_size: f32 = 20,
    arrow_end: bool = true,
    points: []const model.Vec = &.{},
    text: []const u8 = "",
    image: ?[]const u8 = null,
    rot: f32 = 0,
    opacity: f32 = 1,
    radius: f32 = -1,
    group: u32 = 0,
};

const ViewJson = struct { x: f32 = 0, y: f32 = 0, zoom: f32 = 1 };
const GridJson = struct { on: bool = false, size: f32 = 20 };

const FileJson = struct {
    type: []const u8 = format_name,
    version: u32 = format_version,
    /// The board's name in the app; boards.json is the source of truth, this
    /// copy only lets a lost index be rebuilt by hand.
    name: []const u8 = "",
    view: ViewJson = .{},
    grid: GridJson = .{},
    items: []const ItemJson = &.{},
};

/// The app's data folder, created on first use. Found from where this DLL
/// lives: %LOCALAPPDATA%\<app>\latest\core.dll gives %LOCALAPPDATA%\<app>\data.
fn dataFolder(a: std.mem.Allocator, create: bool) ![]u8 {
    var module: ?w.HINSTANCE = null;
    _ = w.GetModuleHandleExW(0x4 | 0x2, @ptrCast(&folder), &module);
    var buf: [1024]u16 = undefined;
    const n = w.GetModuleFileNameW(module, &buf, buf.len);
    if (n == 0 or n >= buf.len) return error.FolderUnknown;
    const path = try std.unicode.utf16LeToUtf8Alloc(a, buf[0..n]);
    defer a.free(path);
    var dir = std.fs.path.dirnameWindows(path) orelse return error.FolderUnknown;
    const leaf = std.fs.path.basenameWindows(dir);
    for ([_][]const u8{ "latest", "old", "update" }) |name| {
        if (std.ascii.eqlIgnoreCase(leaf, name)) {
            dir = std.fs.path.dirnameWindows(dir) orelse dir;
            break;
        }
    }
    const data = try std.fmt.allocPrint(a, "{s}\\data", .{dir});
    if (create) makeDir(a, data);
    return data;
}

/// Folder that holds the boards (and its images folder), created on first use.
pub fn folder(a: std.mem.Allocator) ![]u8 {
    const data = try dataFolder(a, true);
    defer a.free(data);
    const out = try std.fmt.allocPrint(a, "{s}\\" ++ paths.folder_name, .{data});
    makeDir(a, out);
    const images = try std.fmt.allocPrint(a, "{s}\\" ++ paths.images_name, .{out});
    defer a.free(images);
    makeDir(a, images);
    return out;
}

/// Runs once at start: moves boards saved under the old Spanish folder names
/// into the English layout, then removes the old folder (see paths.zig).
pub fn migrate(a: std.mem.Allocator) void {
    // Nothing is created here: no data folder means nothing to move.
    const data_path = dataFolder(a, false) catch return;
    defer a.free(data_path);
    var data = std.fs.openDirAbsolute(data_path, .{}) catch return;
    defer data.close();
    _ = paths.migrateLegacy(a, data);
}

fn openFolder(a: std.mem.Allocator) !std.fs.Dir {
    const dir_path = try folder(a);
    defer a.free(dir_path);
    return std.fs.openDirAbsolute(dir_path, .{ .iterate = true });
}

fn makeDir(a: std.mem.Allocator, path: []const u8) void {
    const p = std.unicode.utf8ToUtf16LeAllocZ(a, path) catch return;
    defer a.free(p);
    _ = w.CreateDirectoryW(p, null);
}

fn writeFile(a: std.mem.Allocator, path: []const u8, bytes: []const u8) !void {
    const tmp = try std.fmt.allocPrint(a, "{s}.tmp", .{path});
    defer a.free(tmp);
    const tmp_w = try std.unicode.utf8ToUtf16LeAllocZ(a, tmp);
    defer a.free(tmp_w);
    const path_w = try std.unicode.utf8ToUtf16LeAllocZ(a, path);
    defer a.free(path_w);
    {
        const h = w.createFileWriteW(tmp_w) orelse return error.WriteFailed;
        defer _ = w.CloseHandle(h);
        w.writeAllHandle(h, bytes);
    }
    if (w.MoveFileExW(tmp_w, path_w, 0x1 | 0x8) == 0) return error.WriteFailed;
}

fn readFile(a: std.mem.Allocator, path: []const u8) ![]u8 {
    const path_w = try std.unicode.utf8ToUtf16LeAllocZ(a, path);
    defer a.free(path_w);
    const raw = w.CreateFileW(path_w, w.GENERIC_READ, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, w.FILE_ATTRIBUTE_NORMAL, null);
    if (raw == w.INVALID_HANDLE_VALUE) return error.NotFound;
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    defer _ = w.CloseHandle(h);
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    var chunk: [64 * 1024]u8 = undefined;
    while (true) {
        var got: u32 = 0;
        if (w.ReadFile(h, &chunk, chunk.len, &got, null) == 0) return error.ReadFailed;
        if (got == 0) break;
        try out.appendSlice(a, chunk[0..got]);
        if (out.items.len > 64 << 20) return error.TooLarge;
    }
    return out.toOwnedSlice(a);
}

/// Copies an imported image into the board's image folder (once per content)
/// and returns its file name there.
pub fn storeImage(a: std.mem.Allocator, bytes: []const u8, src_name: []const u8) ![]u8 {
    const dir = try folder(a);
    defer a.free(dir);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const ext_raw = std.fs.path.extension(src_name);
    var ext_buf: [8]u8 = undefined;
    const ext_len = @min(ext_raw.len, ext_buf.len);
    const ext = std.ascii.lowerString(ext_buf[0..ext_len], ext_raw[0..ext_len]);
    const name = try std.fmt.allocPrint(a, "{s}{s}", .{ std.fmt.fmtSliceHexLower(digest[0..12]), ext });
    errdefer a.free(name);
    const path = try std.fmt.allocPrint(a, "{s}\\" ++ paths.images_name ++ "\\{s}", .{ dir, name });
    defer a.free(path);
    const exists = blk: {
        const p = std.unicode.utf8ToUtf16LeAllocZ(a, path) catch break :blk false;
        defer a.free(p);
        break :blk w.GetFileAttributesW(p) != 0xFFFFFFFF;
    };
    if (!exists) try writeFile(a, path, bytes);
    return name;
}

pub fn imagePath(a: std.mem.Allocator, name: []const u8) ![]u8 {
    const dir = try folder(a);
    defer a.free(dir);
    return std.fmt.allocPrint(a, "{s}\\" ++ paths.images_name ++ "\\{s}", .{ dir, name });
}

pub fn save(s: *BoardState) !void {
    // Never write over a board that was not read first.
    if (!s.loaded) return;
    const a = s.a;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const items = try arena.alloc(ItemJson, s.scene.items.items.len);
    for (s.scene.items.items, items) |*it, *o| {
        const st = it.style;
        o.* = .{
            .id = it.id,
            .kind = it.kind,
            .x = it.x,
            .y = it.y,
            .w = it.w,
            .h = it.h,
            .stroke = st.stroke,
            .fill = st.fill,
            .width = st.width,
            .stroke_style = st.stroke_style,
            .round = st.round,
            .font_size = st.font_size,
            .arrow_end = st.arrow_end,
            .rot = it.rot,
            .opacity = st.opacity,
            .radius = st.radius,
            .group = it.group,
            .points = it.points.items,
            .text = it.text.items,
            .image = if (s.image(it.image)) |im| (if (im.file.len > 0) im.file else null) else null,
        };
    }
    const doc = FileJson{
        .name = s.boardName(),
        .view = .{ .x = s.scroll_x, .y = s.scroll_y, .zoom = s.zoom },
        .grid = .{ .on = s.grid_on, .size = s.grid },
        .items = items,
    };
    var out = std.ArrayList(u8).init(arena);
    try std.json.stringify(doc, .{ .whitespace = .indent_1, .emit_null_optional_fields = false }, out.writer());
    const dir_path = try folder(a);
    defer a.free(dir_path);
    var dir = try std.fs.openDirAbsolute(dir_path, .{});
    defer dir.close();
    var index = paths.Index.load(a, dir);
    defer index.deinit();
    var stem_buf: [32]u8 = undefined;
    const stem = index.fileFor(s.boardName()) orelse blk: {
        // A new board: it gets the next free "board-<n>" for good.
        const fresh = try index.freshStem(dir, &stem_buf);
        try index.add(fresh, s.boardName());
        try index.save(dir);
        break :blk fresh;
    };
    const path = try std.fmt.allocPrint(arena, "{s}\\{s}" ++ extension, .{ dir_path, stem });
    try writeFile(a, path, out.items);
}

/// Names (without the extension) of the boards in the folder, newest first.
pub fn listBoards(a: std.mem.Allocator) ![][]u8 {
    var dir = try openFolder(a);
    defer dir.close();
    var index = paths.Index.load(a, dir);
    defer index.deinit();
    const Entry = struct { name: []u8, mtime: i128 };
    var found: std.ArrayListUnmanaged(Entry) = .{};
    defer found.deinit(a);
    errdefer for (found.items) |e| a.free(e.name);
    var it = dir.iterate();
    while (try it.next()) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.name, extension)) continue;
        const st = dir.statFile(e.name) catch continue;
        const stem = e.name[0 .. e.name.len - extension.len];
        const name = try a.dupe(u8, index.nameOf(stem) orelse stem);
        try found.append(a, .{ .name = name, .mtime = st.mtime });
    }
    std.mem.sort(Entry, found.items, {}, struct {
        fn newer(_: void, x: Entry, y: Entry) bool {
            return x.mtime > y.mtime;
        }
    }.newer);
    const out = try a.alloc([]u8, found.items.len);
    for (found.items, out) |e, *o| o.* = e.name;
    found.clearRetainingCapacity();
    return out;
}

/// Renames a board. Only boards.json changes: the file keeps its English
/// "board-<n>" name. Fails when the name is empty, has characters a file
/// name can't hold (kept from when the name was the file name), or another
/// board already uses it.
pub fn renameBoard(a: std.mem.Allocator, old: []const u8, new: []const u8) !void {
    if (new.len == 0 or new.len > 80) return error.BadName;
    for (new) |c| {
        if (c < 0x20 or std.mem.indexOfScalar(u8, "\\/:*?\"<>|", c) != null) return error.BadName;
    }
    if (new[new.len - 1] == '.' or new[new.len - 1] == ' ') return error.BadName;
    var dir = try openFolder(a);
    defer dir.close();
    var index = paths.Index.load(a, dir);
    defer index.deinit();
    var stem_buf: [32]u8 = undefined;
    const found = index.fileFor(old) orelse return error.NotFound;
    const stem = stem_buf[0..@min(found.len, stem_buf.len)];
    @memcpy(stem, found[0..stem.len]);
    if (!std.ascii.eqlIgnoreCase(old, new)) {
        if (index.fileFor(new)) |other_found| {
            var other_buf: [48]u8 = undefined;
            const other = try std.fmt.bufPrint(&other_buf, "{s}" ++ extension, .{other_found});
            if (dir.access(other, .{})) |_| return error.NameTaken else |_| {}
            // Left over from a board whose file is gone: the name is free.
            index.remove(other_found);
        }
    }
    try index.rename(stem, new);
    try index.save(dir);
}

pub fn freeList(a: std.mem.Allocator, list: [][]u8) void {
    for (list) |n| a.free(n);
    a.free(list);
}

/// The board opened last time, if it was recorded.
pub fn lastBoard(a: std.mem.Allocator) ?[]u8 {
    const dir = folder(a) catch return null;
    defer a.free(dir);
    const path = std.fmt.allocPrint(a, "{s}\\" ++ last_file, .{dir}) catch return null;
    defer a.free(path);
    const bytes = readFile(a, path) catch return null;
    const name = std.mem.trim(u8, bytes, " \r\n\t");
    if (name.len == 0 or name.len > 80) {
        a.free(bytes);
        return null;
    }
    const out = a.dupe(u8, name) catch null;
    a.free(bytes);
    return out;
}

pub fn rememberBoard(a: std.mem.Allocator, name: []const u8) void {
    const dir = folder(a) catch return;
    defer a.free(dir);
    const path = std.fmt.allocPrint(a, "{s}\\" ++ last_file, .{dir}) catch return;
    defer a.free(path);
    writeFile(a, path, name) catch {};
}

/// A board name that no file uses yet: "Pizarra 2", "Pizarra 3", ...
pub fn freshName(a: std.mem.Allocator, buf: []u8) []const u8 {
    const list = listBoards(a) catch return std.fmt.bufPrint(buf, "Pizarra nueva", .{}) catch "Pizarra nueva";
    defer freeList(a, list);
    var n: usize = 1;
    while (n < 1000) : (n += 1) {
        const name = std.fmt.bufPrint(buf, "Pizarra {d}", .{n}) catch return "Pizarra nueva";
        var used = false;
        for (list) |l| {
            if (std.ascii.eqlIgnoreCase(l, name)) used = true;
        }
        if (!used) return name;
    }
    return "Pizarra nueva";
}

/// Reads the saved board, if any, into an empty scene. Returns false when
/// there was nothing to load.
pub fn load(s: *BoardState) !bool {
    const a = s.a;
    const dir = try folder(a);
    defer a.free(dir);
    const path = blk: {
        var d = try std.fs.openDirAbsolute(dir, .{});
        defer d.close();
        var index = paths.Index.load(a, d);
        defer index.deinit();
        const stem = index.fileFor(s.boardName()) orelse return false;
        break :blk try std.fmt.allocPrint(a, "{s}\\{s}" ++ extension, .{ dir, stem });
    };
    defer a.free(path);
    const bytes = readFile(a, path) catch |e| switch (e) {
        error.NotFound => return false,
        else => return e,
    };
    defer a.free(bytes);
    const parsed = try std.json.parseFromSlice(FileJson, a, bytes, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
    defer parsed.deinit();
    const doc = parsed.value;
    if (!paths.knownFormat(doc.type)) return error.NotABoard;

    if (doc.view.zoom > 0.05 and doc.view.zoom < 20) {
        s.zoom = doc.view.zoom;
        s.scroll_x = doc.view.x;
        s.scroll_y = doc.view.y;
    }
    s.grid_on = doc.grid.on;
    if (doc.grid.size >= 4 and doc.grid.size <= 256) s.grid = doc.grid.size;

    for (doc.items) |o| {
        var it = model.Item{
            .kind = o.kind,
            .x = o.x,
            .y = o.y,
            .w = o.w,
            .h = o.h,
            .rot = if (std.math.isFinite(o.rot)) o.rot else 0,
            .group = o.group,
            .style = .{
                .opacity = std.math.clamp(o.opacity, 0, 1),
                .radius = o.radius,
                .stroke = o.stroke,
                .fill = o.fill,
                .width = o.width,
                .stroke_style = o.stroke_style,
                .round = o.round,
                .font_size = o.font_size,
                .arrow_end = o.arrow_end,
            },
        };
        errdefer it.deinit(a);
        try it.points.appendSlice(a, o.points);
        try it.text.appendSlice(a, o.text);
        if (o.image) |name| it.image = s.imageForFile(name);
        _ = try s.scene.add(a, it);
    }
    return true;
}
