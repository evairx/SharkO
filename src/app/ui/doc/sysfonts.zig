const std = @import("std");
const builtin = @import("builtin");
const motor = @import("motor");
const font_mod = motor.font;
const w = motor.win32;

pub const Font = font_mod.Font;

pub const favorites = [_][]const u8{ "Arial", "Calibri", "Cambria", "Georgia", "Times New Roman", "Verdana", "Segoe UI", "Consolas", "Courier New", "Tahoma", "Trebuchet MS", "Comic Sans MS" };

const max_file: usize = 40 << 20;
const max_faces: u32 = 64;
const max_families: usize = 16000;
const pa = std.heap.page_allocator;

const Variant = struct {
    path: []const u8 = "",
    index: u32 = 0,
    weight: u16 = 0,
    ok: bool = false,
};

const Family = struct {
    name: []const u8,
    v: [4]Variant = .{ .{}, .{}, .{}, .{} },
};

const Loaded = struct {
    bytes: []const u8,
    mapped: bool,
    font: Font,

    fn release(self: *const Loaded) void {
        if (self.mapped) {
            _ = w.UnmapViewOfFile(@constCast(self.bytes.ptr));
        } else pa.free(self.bytes);
    }
};

pub const FaceRef = struct {
    font: *Font,
    font_id: u16,
    synthetic_bold: bool,
    synthetic_italic: bool,
};

const order = [4][4]u2{ .{ 0, 1, 2, 3 }, .{ 1, 0, 3, 2 }, .{ 2, 0, 3, 1 }, .{ 3, 1, 2, 0 } };

pub const Registry = struct {
    a: std.mem.Allocator = undefined,
    mutex: std.Thread.Mutex = .{},
    thread: ?std.Thread = null,
    arena: ?std.heap.ArenaAllocator = null,
    families: []const Family = &.{},
    done: std.atomic.Value(bool) = .init(false),
    cancel: std.atomic.Value(bool) = .init(false),
    loaded: std.AutoHashMapUnmanaged(u16, ?*Loaded) = .{},
    inited: bool = false,

    pub fn init(self: *Registry, a: std.mem.Allocator) void {
        self.* = .{ .a = a, .inited = true };
    }

    pub fn start(self: *Registry, a: std.mem.Allocator) void {
        if (!self.inited) self.init(a);
        if (self.thread != null or self.done.load(.acquire)) return;
        self.thread = std.Thread.spawn(.{}, scanSystem, .{self}) catch blk: {
            self.scanSystem();
            break :blk null;
        };
    }

    pub fn deinit(self: *Registry) void {
        self.cancel.store(true, .release);
        if (self.thread) |t| t.join();
        self.thread = null;
        var it = self.loaded.valueIterator();
        while (it.next()) |v| {
            if (v.*) |l| {
                l.release();
                self.a.destroy(l);
            }
        }
        if (self.inited) self.loaded.deinit(self.a);
        if (self.arena) |*ar| ar.deinit();
        self.* = .{};
    }

    pub fn ready(self: *Registry) bool {
        return self.done.load(.acquire);
    }

    pub fn count(self: *Registry) usize {
        if (!self.ready()) return 0;
        return self.families.len;
    }

    pub fn familyName(self: *Registry, i: usize) []const u8 {
        if (i >= self.count()) return "";
        return self.families[i].name;
    }

    pub fn idName(self: *Registry, id: u16) ?[]const u8 {
        if (id == 0 or id > self.count()) return null;
        return self.families[id - 1].name;
    }

    pub fn find(self: *Registry, name: []const u8) ?u16 {
        const fams = self.families[0..self.count()];
        var lo: usize = 0;
        var hi: usize = fams.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            switch (std.ascii.orderIgnoreCase(fams[mid].name, name)) {
                .eq => return @intCast(mid + 1),
                .lt => lo = mid + 1,
                .gt => hi = mid,
            }
        }
        return null;
    }

    pub fn filter(self: *Registry, query: []const u8, out: *std.ArrayListUnmanaged(u16)) void {
        out.clearRetainingCapacity();
        for (self.families[0..self.count()], 0..) |f, i| {
            if (query.len == 0 or std.ascii.indexOfIgnoreCase(f.name, query) != null) {
                out.append(self.a, @intCast(i + 1)) catch return;
            }
        }
    }

    pub fn face(self: *Registry, id: u16, bold: bool, italic: bool) ?FaceRef {
        if (id == 0 or id > self.count()) return null;
        const fam = &self.families[id - 1];
        const want: usize = @as(usize, @intFromBool(bold)) + @as(usize, @intFromBool(italic)) * 2;
        for (order[want]) |slot| {
            const v = fam.v[slot];
            if (!v.ok) continue;
            const fid: u16 = id * 4 + slot;
            const f = self.loadVariant(fid, v) orelse continue;
            return .{
                .font = f,
                .font_id = fid,
                .synthetic_bold = bold and (slot & 1) == 0,
                .synthetic_italic = italic and (slot & 2) == 0,
            };
        }
        return null;
    }

    pub fn variantFile(self: *Registry, a: std.mem.Allocator, id: u16, bold: bool, italic: bool) ?[]u8 {
        if (id == 0 or id > self.count()) return null;
        const v = self.families[id - 1].v[@as(usize, @intFromBool(bold)) + @as(usize, @intFromBool(italic)) * 2];
        if (!v.ok or v.index != 0) return null;
        return std.fs.cwd().readFileAlloc(a, v.path, max_file) catch null;
    }

    fn loadVariant(self: *Registry, fid: u16, v: Variant) ?*Font {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.loaded.get(fid)) |hit| return if (hit) |l| &l.font else null;
        const l = loadFile(self.a, v);
        self.loaded.put(self.a, fid, l) catch {
            if (l) |x| {
                x.release();
                self.a.destroy(x);
            }
            return null;
        };
        return if (l) |x| &x.font else null;
    }

    fn scanSystem(self: *Registry) void {
        var tmp = std.heap.ArenaAllocator.init(pa);
        defer tmp.deinit();
        var dirs: [2][]const u8 = undefined;
        var n: usize = 0;
        if (std.process.getEnvVarOwned(tmp.allocator(), "WINDIR")) |windir| {
            if (std.fs.path.join(tmp.allocator(), &.{ windir, "Fonts" })) |p| {
                dirs[n] = p;
                n += 1;
            } else |_| {}
        } else |_| {}
        if (std.process.getEnvVarOwned(tmp.allocator(), "LOCALAPPDATA")) |l| {
            if (std.fs.path.join(tmp.allocator(), &.{ l, "Microsoft", "Windows", "Fonts" })) |p| {
                dirs[n] = p;
                n += 1;
            } else |_| {}
        } else |_| {}
        self.scanPaths(dirs[0..n]);
    }

    pub fn scanPaths(self: *Registry, dirs: []const []const u8) void {
        var arena = std.heap.ArenaAllocator.init(pa);
        var list = std.ArrayListUnmanaged(Family){};
        for (dirs) |d| scanDir(arena.allocator(), &list, d, &self.cancel);
        std.mem.sort(Family, list.items, {}, lessFamily);
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.arena) |*old| old.deinit();
        self.arena = arena;
        self.families = list.items;
        self.done.store(true, .release);
    }
};

fn lessFamily(_: void, x: Family, y: Family) bool {
    return std.ascii.lessThanIgnoreCase(x.name, y.name);
}

fn mapFile(path: []const u8) ?[]const u8 {
    if (builtin.os.tag != .windows) return null;
    var wbuf: [1024]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(wbuf[0 .. wbuf.len - 1], path) catch return null;
    wbuf[n] = 0;
    const raw = w.CreateFileW(wbuf[0..n :0], w.GENERIC_READ, w.FILE_SHARE_READ, null, w.OPEN_EXISTING, w.FILE_ATTRIBUTE_NORMAL, null);
    if (raw == w.INVALID_HANDLE_VALUE) return null;
    const h: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    defer _ = w.CloseHandle(h);
    var sz: w.LARGE_INTEGER = undefined;
    if (w.GetFileSizeEx(h, &sz) == 0 or sz.QuadPart < 12 or sz.QuadPart > max_file) return null;
    const mapping = w.CreateFileMappingW(h, null, w.PAGE_READONLY, 0, 0, null) orelse return null;
    defer _ = w.CloseHandle(mapping);
    const view = w.MapViewOfFile(mapping, w.FILE_MAP_READ, 0, 0, 0) orelse return null;
    const ptr: [*]const u8 = @ptrCast(view);
    return ptr[0..@intCast(sz.QuadPart)];
}

fn loadFile(a: std.mem.Allocator, v: Variant) ?*Loaded {
    var l: Loaded = undefined;
    if (mapFile(v.path)) |m| {
        l = .{ .bytes = m, .mapped = true, .font = undefined };
    } else {
        const bytes = std.fs.cwd().readFileAlloc(pa, v.path, max_file) catch return null;
        l = .{ .bytes = bytes, .mapped = false, .font = undefined };
    }
    l.font = Font.parseIndex(l.bytes, v.index) catch {
        l.release();
        return null;
    };
    const out = a.create(Loaded) catch {
        l.release();
        return null;
    };
    out.* = l;
    return out;
}

fn fontExt(name: []const u8) bool {
    const ext = std.fs.path.extension(name);
    return std.ascii.eqlIgnoreCase(ext, ".ttf") or std.ascii.eqlIgnoreCase(ext, ".ttc") or std.ascii.eqlIgnoreCase(ext, ".otf");
}

fn scanDir(a: std.mem.Allocator, list: *std.ArrayListUnmanaged(Family), path: []const u8, cancel: *std.atomic.Value(bool)) void {
    var dir = std.fs.cwd().openDir(path, .{ .iterate = true }) catch return;
    defer dir.close();
    var it = dir.iterate();
    while (it.next() catch null) |entry| {
        if (cancel.load(.acquire)) return;
        if (entry.kind != .file and entry.kind != .sym_link) continue;
        if (!fontExt(entry.name)) continue;
        const file = dir.openFile(entry.name, .{}) catch continue;
        defer file.close();
        const size = file.getEndPos() catch continue;
        if (size < 12 or size > max_file) continue;
        const bytes = file.readToEndAlloc(pa, max_file) catch continue;
        defer pa.free(bytes);
        const full = std.fs.path.join(a, &.{ path, entry.name }) catch continue;
        addFaces(a, list, bytes, full);
    }
}

fn addFaces(a: std.mem.Allocator, list: *std.ArrayListUnmanaged(Family), bytes: []const u8, path: []const u8) void {
    var fb: [256]u8 = undefined;
    var sb: [256]u8 = undefined;
    const n = @min(font_mod.collectionCount(bytes), max_faces);
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const names = font_mod.readNames(bytes, i, &fb, &sb) orelse continue;
        if (names.family.len == 0 or names.family[0] == '@') continue;
        _ = Font.parseIndex(bytes, i) catch continue;
        const fam = familyFor(a, list, names.family) orelse continue;
        const bold = names.weight >= 600;
        const slot: usize = @as(usize, @intFromBool(bold)) + @as(usize, @intFromBool(names.italic)) * 2;
        const target: i32 = if (bold) 700 else 400;
        const cur = &fam.v[slot];
        const dist = @abs(@as(i32, names.weight) - target);
        if (cur.ok and @abs(@as(i32, cur.weight) - target) <= dist) continue;
        cur.* = .{ .path = path, .index = i, .weight = names.weight, .ok = true };
    }
}

fn familyFor(a: std.mem.Allocator, list: *std.ArrayListUnmanaged(Family), name: []const u8) ?*Family {
    for (list.items) |*f| {
        if (std.ascii.eqlIgnoreCase(f.name, name)) return f;
    }
    if (list.items.len >= max_families) return null;
    const owned = a.dupe(u8, name) catch return null;
    list.append(a, .{ .name = owned }) catch return null;
    return &list.items[list.items.len - 1];
}

test "registry groups the Liberation fonts into families with four variants" {
    const dir = "/usr/share/fonts/truetype/liberation";
    std.fs.cwd().access(dir, .{}) catch return error.SkipZigTest;
    var r = Registry{};
    r.init(std.testing.allocator);
    defer r.deinit();
    r.scanPaths(&.{dir});
    try std.testing.expect(r.ready());
    const id = r.find("liberation sans") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("Liberation Sans", r.idName(id).?);
    var i: usize = 1;
    while (i < r.count()) : (i += 1) try std.testing.expect(!lessFamily({}, r.families[i], r.families[i - 1]));
    const bi = r.face(id, true, true) orelse return error.TestUnexpectedResult;
    try std.testing.expect(!bi.synthetic_bold and !bi.synthetic_italic);
    try std.testing.expectEqual(id * 4 + 3, bi.font_id);
    try std.testing.expect(bi.font.glyphIndex('A') != 0);
    const again = r.face(id, true, true).?;
    try std.testing.expectEqual(bi.font, again.font);
    var out = std.ArrayListUnmanaged(u16){};
    defer out.deinit(std.testing.allocator);
    r.filter("MONO", &out);
    try std.testing.expectEqual(@as(usize, 1), out.items.len);
    try std.testing.expectEqualStrings("Liberation Mono", r.idName(out.items[0]).?);
    try std.testing.expect(r.face(0, false, false) == null);
}

test "background scan finishes and deinit joins it" {
    var r = Registry{};
    r.start(std.testing.allocator);
    defer r.deinit();
    if (r.thread) |t| {
        t.join();
        r.thread = null;
    }
    try std.testing.expect(r.ready());
}
