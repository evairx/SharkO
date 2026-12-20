const std = @import("std");
const motor = @import("motor");
const w = motor.win32;
const deck = motor.deck;
const model = deck.model;
const ops = deck.ops;
const store = deck.store;
const pptx = deck.pptx;
const pdf = deck.pdf;
const pdf_pages = @import("pdf_pages.zig");
const picker = @import("../../picker.zig");
const sysfonts = @import("../../doc/sysfonts.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

const save_idle_ns: i64 = 1200 * std.time.ns_per_ms;
const retry_ns: i64 = 5 * std.time.ns_per_s;
pub const untitled = "Presentación sin título";

pub const Job = enum(u8) { idle, running };

pub const Format = enum { pptx, pdf };

pub const Picked = struct {
    bytes: []u8,
    w: f32,
    h: f32,
    mime: []const u8,
    ext: []const u8,
};

const Export = struct {
    f: *Files,
    doc: model.Deck,
    arena: std.heap.ArenaAllocator,
    assets: std.StringHashMapUnmanaged([]const u8) = .{},
    path: []u8,
    reg: *sysfonts.Registry,
    format: Format = .pptx,
    compress: bool = true,
    pages: []const pdf.Page = &.{},
    title: []const u8 = "",
};

pub const Files = struct {
    a: std.mem.Allocator = undefined,
    started: bool = false,
    lato: [3]?[]const u8 = .{ null, null, null },
    job: std.atomic.Value(u8) = .init(0),
    job_thread: ?std.Thread = null,
    job_file: [96]u8 = undefined,
    job_file_len: usize = 0,
    pick_busy: std.atomic.Value(bool) = .init(false),
    pick_thread: ?std.Thread = null,
    pick_mutex: std.Thread.Mutex = .{},
    picked: ?Picked = null,
    /// The picked picture becomes the slide's background.
    pick_bg: bool = false,
    serial: u32 = 0,

    pub fn init(self: *Files, a: std.mem.Allocator) void {
        self.* = .{ .a = a };
    }

    pub fn deinit(self: *Files) void {
        if (self.job_thread) |t| t.join();
        if (self.pick_thread) |t| t.join();
        self.job_thread = null;
        self.pick_thread = null;
        if (self.picked) |p| self.a.free(p.bytes);
        self.picked = null;
    }

    pub fn jobState(self: *Files) Job {
        return @enumFromInt(self.job.load(.acquire));
    }

    pub fn jobFile(self: *const Files) []const u8 {
        return self.job_file[0..self.job_file_len];
    }
};

pub fn newId(f: *Files, buf: []u8) []const u8 {
    f.serial +%= 1;
    const ms: u64 = @intCast(@max(std.time.milliTimestamp(), 0));
    return std.fmt.bufPrint(buf, "d{x}{x:0>2}", .{ ms, f.serial & 0xFF }) catch "d0";
}

pub fn fresh(s: *SlidesState) bool {
    var buf: [40]u8 = undefined;
    const id = newId(&s.frame.files, &buf);
    var d = ops.newDeck(s.a, id, untitled) catch return false;
    _ = ops.addSlide(s.a, &d, null) catch {
        d.deinit();
        return false;
    };
    s.replaceDeck(d);
    s.dirty = true;
    s.changed_ns = w.clockNow();
    if (s.phase != .offline) s.phase = .idle;
    return true;
}

pub fn open(s: *SlidesState, id: []const u8) bool {
    if (!store.available()) return false;
    flush(s);
    const d = store.loadDeck(s.a, id) catch return false;
    if (d.slides.items.len == 0) {
        var dd = d;
        _ = ops.addSlide(s.a, &dd, null) catch {
            dd.deinit();
            return false;
        };
        s.replaceDeck(dd);
    } else s.replaceDeck(d);
    s.phase = .saved;
    return true;
}

pub fn remove(s: *SlidesState, id: []const u8) void {
    if (!store.available()) return;
    store.deleteDeck(id) catch return;
    if (std.mem.eql(u8, id, s.doc.id.slice())) {
        if (!openNewest(s)) _ = fresh(s);
    }
}

fn openNewest(s: *SlidesState) bool {
    const list = store.listDecks(s.a) catch return false;
    defer s.a.free(list);
    if (list.len == 0) return false;
    var best: usize = 0;
    for (list, 0..) |d, i| {
        if (d.updated_at > list[best].updated_at) best = i;
    }
    return open(s, list[best].id.slice());
}

pub fn start(s: *SlidesState) void {
    const f = &s.frame.files;
    if (f.started) return;
    f.started = true;
    if (!store.available()) {
        s.phase = .offline;
        _ = fresh(s);
        return;
    }
    if (openNewest(s)) return;
    _ = fresh(s);
}

pub fn autosave(s: *SlidesState, now: i64) bool {
    if (!s.dirty or s.phase == .offline or s.phase == .saving) return false;
    if (s.pointer.drag.mode != .none) return false;
    const wait = if (s.phase == .failed) retry_ns else save_idle_ns;
    if (now - s.changed_ns < wait) return false;
    save(s);
    return true;
}

pub fn flush(s: *SlidesState) void {
    if (!s.dirty or s.phase == .offline) return;
    save(s);
}

fn save(s: *SlidesState) void {
    if (!store.available()) return;
    s.phase = .saving;
    store.saveDeck(s.a, &s.doc) catch {
        s.phase = .failed;
        s.changed_ns = w.clockNow();
        return;
    };
    s.dirty = false;
    s.phase = .saved;
}

pub fn rename(s: *SlidesState, title: []const u8) void {
    const t = std.mem.trim(u8, title, " \t\r\n");
    const next = if (t.len == 0) untitled else t;
    if (std.mem.eql(u8, next, s.doc.title.items)) return;
    s.doc.setTitle(next) catch return;
    s.dirty = true;
    s.changed_ns = w.clockNow();
    if (s.phase != .offline) s.phase = .idle;
}

pub fn exportNow(s: *SlidesState, format: Format, compress: bool) void {
    const f = &s.frame.files;
    if (f.jobState() == .running) return;
    if (f.job_thread) |t| t.join();
    f.job_thread = null;
    flush(s);
    const job = prepare(s, format, compress) catch {
        failBox(picker.appWindow(), format);
        return;
    };
    f.job.store(@intFromEnum(Job.running), .release);
    f.job_thread = std.Thread.spawn(.{}, run, .{ job, picker.appWindow() }) catch {
        finish(job);
        return;
    };
}

fn prepare(s: *SlidesState, format: Format, compress: bool) !*Export {
    const f = &s.frame.files;
    const job = try f.a.create(Export);
    errdefer f.a.destroy(job);
    job.* = .{ .f = f, .doc = undefined, .arena = std.heap.ArenaAllocator.init(f.a), .path = &.{}, .reg = &s.fonts.reg, .format = format, .compress = compress };
    errdefer job.arena.deinit();
    const ar = job.arena.allocator();
    job.doc = try s.doc.clone(ar);
    job.title = try ar.dupe(u8, s.doc.title.items);
    var slug_buf: [80]u8 = undefined;
    var name = model.slugify(&slug_buf, s.doc.title.items);
    if (name.len == 0) name = "presentacion";
    const file = try std.fmt.bufPrint(&f.job_file, "{s}.{s}", .{ name, @tagName(format) });
    f.job_file_len = file.len;
    if (format == .pdf) {
        job.pages = try pdf_pages.render(ar, f.a, s);
        return job;
    }
    if (store.available()) {
        for (s.doc.slides.items) |*sl| {
            if (sl.bg == .image) try fetch(job, s.doc.id.slice(), sl.bg.image.slice());
            for (sl.elements.items) |*e| switch (e.body) {
                .image => |im| try fetch(job, s.doc.id.slice(), im.asset.slice()),
                else => {},
            };
        }
    }
    return job;
}

fn fetch(job: *Export, id: []const u8, name: []const u8) !void {
    if (name.len == 0 or job.assets.contains(name)) return;
    const ar = job.arena.allocator();
    const bytes = (store.getAsset(ar, id, name) catch return) orelse return;
    try job.assets.put(ar, try ar.dupe(u8, name), bytes);
}

fn assetOf(ctx: ?*anyopaque, name: []const u8) ?[]const u8 {
    const job: *Export = @ptrCast(@alignCast(ctx.?));
    return job.assets.get(name);
}

fn fontOf(ctx: ?*anyopaque, family: []const u8, bold: bool, italic: bool) ?[]const u8 {
    const job: *Export = @ptrCast(@alignCast(ctx.?));
    if (family.len == 0 or std.ascii.eqlIgnoreCase(family, "Lato")) {
        if (italic) return null;
        return if (bold) job.f.lato[1] else job.f.lato[0];
    }
    if (!job.reg.ready()) return null;
    const id = job.reg.find(family) orelse return null;
    return job.reg.variantFile(job.arena.allocator(), id, bold, italic);
}

fn run(job: *Export, owner: ?w.HWND) void {
    const com = w.Apartment.enter();
    const picked = saveDialog(job.arena.allocator(), owner, job.f.jobFile(), job.format);
    com.leave();
    job.path = picked orelse return finish(job);
    const format = job.format;
    const ok = switch (format) {
        .pptx => blk: {
            const opts: pptx.Options = .{
                .assets = .{ .ctx = job, .get = assetOf },
                .fonts = .{ .ctx = job, .get = fontOf },
                .embed_fonts = true,
                .compress = job.compress,
                .now_unix_s = std.time.timestamp(),
            };
            break :blk if (pptx.writeFile(job.arena.allocator(), &job.doc, opts, job.path)) true else |_| false;
        },
        .pdf => if (pdf.writeFile(job.f.a, job.pages, .{ .compress = job.compress, .title = job.title }, job.path)) true else |_| false,
    };
    finish(job);
    if (!ok) failBox(owner, format);
}

fn finish(job: *Export) void {
    const f = job.f;
    job.arena.deinit();
    f.a.destroy(job);
    f.job.store(@intFromEnum(Job.idle), .release);
    w.trimHeaps();
}

fn failBox(owner: ?w.HWND, format: Format) void {
    _ = w.MessageBoxW(
        owner,
        switch (format) {
            .pptx => std.unicode.utf8ToUtf16LeStringLiteral("No se pudo guardar el PPTX. Revisa que la carpeta exista y que el archivo no esté abierto en otro programa."),
            .pdf => std.unicode.utf8ToUtf16LeStringLiteral("No se pudo guardar el PDF. Revisa que la carpeta exista y que el archivo no esté abierto en otro programa."),
        },
        std.unicode.utf8ToUtf16LeStringLiteral("Exportar"),
        w.MB_OK | w.MB_ICONWARNING,
    );
}

const pptx_filter = std.unicode.utf8ToUtf16LeStringLiteral("Presentación de PowerPoint (*.pptx)\x00*.pptx\x00\x00");
const pdf_filter = std.unicode.utf8ToUtf16LeStringLiteral("Documento PDF (*.pdf)\x00*.pdf\x00\x00");

fn saveDialog(a: std.mem.Allocator, owner: ?w.HWND, suggested: []const u8, format: Format) ?[]u8 {
    var file_path = [_]u16{0} ** 4096;
    const n = std.unicode.utf8ToUtf16Le(file_path[0 .. file_path.len - 1], suggested) catch 0;
    file_path[n] = 0;
    var dialog = w.OPENFILENAMEW{
        .lStructSize = @sizeOf(w.OPENFILENAMEW),
        .hwndOwner = owner,
        .hInstance = null,
        .lpstrFilter = if (format == .pdf) pdf_filter else pptx_filter,
        .lpstrCustomFilter = null,
        .nMaxCustFilter = 0,
        .nFilterIndex = 1,
        .lpstrFile = file_path[0..].ptr,
        .nMaxFile = @intCast(file_path.len),
        .lpstrFileTitle = null,
        .nMaxFileTitle = 0,
        .lpstrInitialDir = null,
        .lpstrTitle = if (format == .pdf) w.utf16z("Exportar PDF") else w.utf16z("Exportar PPTX"),
        .Flags = w.OFN_OVERWRITEPROMPT | w.OFN_PATHMUSTEXIST | w.OFN_NOCHANGEDIR | w.OFN_EXPLORER,
        .nFileOffset = 0,
        .nFileExtension = 0,
        .lpstrDefExt = if (format == .pdf) w.utf16z("pdf") else w.utf16z("pptx"),
        .lCustData = 0,
        .lpfnHook = null,
        .lpTemplateName = null,
        .pvReserved = null,
        .dwReserved = 0,
        .FlagsEx = 0,
    };
    if (w.GetSaveFileNameW(&dialog) == 0) return null;
    const end = std.mem.indexOfScalar(u16, &file_path, 0) orelse return null;
    if (end == 0) return null;
    return std.unicode.utf16LeToUtf8Alloc(a, file_path[0..end]) catch null;
}

pub fn pickImage(s: *SlidesState) void {
    startPick(s, false);
}

/// Opens the picture dialog; the picture becomes the current slide's
/// background.
pub fn pickBackground(s: *SlidesState) void {
    startPick(s, true);
}

fn startPick(s: *SlidesState, as_bg: bool) void {
    const f = &s.frame.files;
    if (f.pick_busy.load(.acquire)) return;
    if (f.pick_thread) |t| t.join();
    f.pick_thread = null;
    f.pick_busy.store(true, .release);
    f.pick_thread = std.Thread.spawn(.{}, pickRun, .{ f, picker.appWindow(), as_bg }) catch {
        f.pick_busy.store(false, .release);
        return;
    };
}

fn pickRun(f: *Files, owner: ?w.HWND, as_bg: bool) void {
    defer f.pick_busy.store(false, .release);
    defer w.trimHeaps();
    const com = w.Apartment.enter();
    const picked = openDialog(f.a, owner);
    com.leave();
    const path = picked orelse return;
    defer f.a.free(path);
    const bytes = picker.readAttachment(f.a, path) catch return;
    deliver(f, bytes, as_bg);
}

pub fn takePicked(s: *SlidesState) bool {
    const f = &s.frame.files;
    if (!f.pick_mutex.tryLock()) return false;
    const p = f.picked orelse {
        f.pick_mutex.unlock();
        return false;
    };
    f.picked = null;
    const as_bg = f.pick_bg;
    f.pick_bg = false;
    f.pick_mutex.unlock();
    defer f.a.free(p.bytes);
    return if (as_bg) setBackgroundImage(s, p.bytes, p.mime, p.ext) else addImage(s, p.bytes, p.w, p.h, p.mime, p.ext);
}

/// Stores the picture in this presentation's assets; its name, or null.
fn storeImage(s: *SlidesState, bytes: []const u8, mime: []const u8, ext: []const u8, out: *[48]u8) ?[]const u8 {
    if (!store.available()) return null;
    var idb: [40]u8 = undefined;
    const id = newId(&s.frame.files, &idb);
    const name = std.fmt.bufPrint(out, "img-{s}.{s}", .{ id[1..], ext }) catch return null;
    store.putAsset(s.doc.id.slice(), name, mime, bytes) catch return null;
    return name;
}

fn addImage(s: *SlidesState, bytes: []const u8, iw: f32, ih: f32, mime: []const u8, ext: []const u8) bool {
    var buf: [48]u8 = undefined;
    const name = storeImage(s, bytes, mime, ext, &buf) orelse return false;
    const sl = s.slide() orelse return false;
    s.record(0);
    const el = ops.addImage(s.a, sl, name, iw, ih, s.doc.canvas_w, s.doc.canvas_h) catch return false;
    s.selectOnly(el);
    s.changed();
    return true;
}

fn setBackgroundImage(s: *SlidesState, bytes: []const u8, mime: []const u8, ext: []const u8) bool {
    var buf: [48]u8 = undefined;
    const name = storeImage(s, bytes, mime, ext, &buf) orelse return false;
    const sl = s.slide() orelse return false;
    s.record(0);
    sl.bg = .{ .image = model.AssetName.of(name) };
    s.changed();
    return true;
}

/// A picture as bytes the deck can hold (PNG, JPEG, GIF or BMP). Other
/// formats GDI+ reads (TIFF, ICO...) become PNG. Owned by `a`.
pub fn normalizeImage(a: std.mem.Allocator, bytes: []u8) ?[]u8 {
    if (pptx.raster.mimeOf(bytes) != .unknown and pptx.raster.imageSize(bytes) != null) return bytes;
    defer a.free(bytes);
    const bmp = motor.media.decodeRasterImage(a, bytes) catch return null;
    defer a.free(bmp.bgra);
    if (bmp.w <= 0 or bmp.h <= 0) return null;
    const px = bmp.bgra;
    // GDI+ hands premultiplied BGRA; PNG wants straight RGBA.
    var i: usize = 0;
    while (i + 3 < px.len) : (i += 4) {
        std.mem.swap(u8, &px[i], &px[i + 2]);
        const al: u32 = px[i + 3];
        if (al == 0 or al == 255) continue;
        for (px[i .. i + 3]) |*c| c.* = @intCast(@min(255, (@as(u32, c.*) * 255 + al / 2) / al));
    }
    return pptx.raster.encodePng(a, px, @intCast(bmp.w), @intCast(bmp.h)) catch null;
}

/// Adds a picture (pasted or dropped) to the current slide, centered and
/// selected. Takes the bytes in any format `normalizeImage` reads.
pub fn insertImageBytes(s: *SlidesState, bytes: []u8) bool {
    const owned = normalizeImage(s.a, bytes) orelse return false;
    defer s.a.free(owned);
    const size = pptx.raster.imageSize(owned) orelse return false;
    const m = pptx.raster.mimeOf(owned);
    return addImage(s, owned, @floatFromInt(size[0]), @floatFromInt(size[1]), pptx.raster.mimeText(m), pptx.raster.extOf(m));
}

/// Downloads a picture from the web (an <img> copied from a page) in the
/// background; it lands on the slide as if picked from the PC.
pub fn fetchImage(s: *SlidesState, url: []const u8) void {
    const f = &s.frame.files;
    if (f.pick_busy.load(.acquire)) return;
    if (f.pick_thread) |t| t.join();
    f.pick_thread = null;
    const copy = f.a.dupe(u8, url) catch return;
    f.pick_busy.store(true, .release);
    f.pick_thread = std.Thread.spawn(.{}, fetchRun, .{ f, copy }) catch {
        f.a.free(copy);
        f.pick_busy.store(false, .release);
        return;
    };
}

fn fetchRun(f: *Files, url: []u8) void {
    defer f.pick_busy.store(false, .release);
    defer f.a.free(url);
    const loaded = motor.media.loadBytes(f.a, url, null) catch return;
    if (loaded.is_svg) {
        f.a.free(loaded.data);
        return;
    }
    deliver(f, loaded.data, false);
}

fn deliver(f: *Files, raw: []u8, as_bg: bool) void {
    const bytes = normalizeImage(f.a, raw) orelse return;
    const size = pptx.raster.imageSize(bytes) orelse {
        f.a.free(bytes);
        return;
    };
    const m = pptx.raster.mimeOf(bytes);
    f.pick_mutex.lock();
    defer f.pick_mutex.unlock();
    if (f.picked) |old| f.a.free(old.bytes);
    f.pick_bg = as_bg;
    f.picked = .{
        .bytes = bytes,
        .w = @floatFromInt(size[0]),
        .h = @floatFromInt(size[1]),
        .mime = pptx.raster.mimeText(m),
        .ext = pptx.raster.extOf(m),
    };
}

const filter = std.unicode.utf8ToUtf16LeStringLiteral("Imágenes\x00*.png;*.jpg;*.jpeg;*.gif;*.bmp\x00\x00");

fn openDialog(a: std.mem.Allocator, owner: ?w.HWND) ?[]u8 {
    var file_path = [_]u16{0} ** 4096;
    var dialog = w.OPENFILENAMEW{
        .lStructSize = @sizeOf(w.OPENFILENAMEW),
        .hwndOwner = owner,
        .hInstance = null,
        .lpstrFilter = filter,
        .lpstrCustomFilter = null,
        .nMaxCustFilter = 0,
        .nFilterIndex = 1,
        .lpstrFile = file_path[0..].ptr,
        .nMaxFile = @intCast(file_path.len),
        .lpstrFileTitle = null,
        .nMaxFileTitle = 0,
        .lpstrInitialDir = null,
        .lpstrTitle = w.utf16z("Agregar imagen"),
        .Flags = w.OFN_FILEMUSTEXIST | w.OFN_PATHMUSTEXIST | w.OFN_NOCHANGEDIR | w.OFN_EXPLORER,
        .nFileOffset = 0,
        .nFileExtension = 0,
        .lpstrDefExt = null,
        .lCustData = 0,
        .lpfnHook = null,
        .lpTemplateName = null,
        .pvReserved = null,
        .dwReserved = 0,
        .FlagsEx = 0,
    };
    if (w.GetOpenFileNameW(&dialog) == 0) return null;
    const end = std.mem.indexOfScalar(u16, &file_path, 0) orelse return null;
    if (end == 0) return null;
    return std.unicode.utf16LeToUtf8Alloc(a, file_path[0..end]) catch null;
}
