//! Media state backing `ui.svg` and `ui.image` elements.
//!
//! Inline SVG, local files, and base64/data URIs load synchronously so they are
//! ready on frame 0. HTTP/HTTPS URLs fetch on a worker thread and signal the
//! existing `store.Binding` wake pipeline when ready, with clean cancellation
//! on `deinit`.
const std = @import("std");
const gpu = @import("../renderer.zig");
const media = @import("../media.zig");
const svg_mod = @import("../svg.zig");
const layout = @import("../layout.zig");
const color = @import("color.zig");
const element = @import("element.zig");
const store = @import("store.zig");

var next_image_id: std.atomic.Value(u64) = std.atomic.Value(u64).init(1);

fn allocImageId() u64 {
    return next_image_id.fetchAdd(1, .monotonic);
}

const AsyncFetch = struct {
    a: std.mem.Allocator,
    url: []u8,
    binding: *store.Binding,
    mu: std.Thread.Mutex = .{},
    cancelled: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    session: std.atomic.Value(?*anyopaque) = std.atomic.Value(?*anyopaque).init(null),
    thread: ?std.Thread = null,
    fetched: ?media.LoadedBytes = null,
    done: bool = false,

    fn worker(self: *AsyncFetch) void {
        if (self.cancelled.load(.acquire)) return;
        const res = media.loadBytes(self.a, self.url, &self.session) catch null;
        if (self.cancelled.load(.acquire)) {
            if (res) |r| self.a.free(r.data);
            return;
        }
        self.mu.lock();
        self.fetched = res;
        self.done = true;
        self.mu.unlock();
        self.binding.markDirty();
    }

    fn cancelAndDestroy(self: *AsyncFetch) void {
        self.cancelled.store(true, .release);
        media.cancelHttp(&self.session);
        if (self.thread) |t| {
            t.join();
            self.thread = null;
        }
        self.mu.lock();
        if (self.fetched) |f| {
            self.a.free(f.data);
            self.fetched = null;
        }
        self.mu.unlock();
        self.a.free(self.url);
        self.a.destroy(self);
    }
};

/// Decoded media: an SVG document, a premultiplied BGRA bitmap, or nothing when decoding failed.
const Decoded = struct {
    svg_doc: ?svg_mod.SvgDoc = null,
    bitmap: ?media.DecodedBitmap = null,
};

/// Decodes SVG or raster `bytes`. `thumb_side` > 0 keeps a raster image only as a square
/// thumbnail of that many pixels.
fn decodeBytes(a: std.mem.Allocator, bytes: []const u8, try_svg: bool, thumb_side: u32) Decoded {
    if (try_svg or media.looksLikeSvgBytes(bytes)) {
        if (svg_mod.parse(a, bytes)) |doc| return .{ .svg_doc = doc } else |_| {}
    }
    const bitmap = if (thumb_side > 0)
        media.decodeRasterThumbnail(a, bytes, thumb_side)
    else
        media.decodeRasterImage(a, bytes);
    return if (bitmap) |bmp| .{ .bitmap = bmp } else |_| .{};
}

/// A local source read and decoded without touching any element, so a worker thread can do the
/// slow part. `MediaState.adopt` shows it on the UI thread; until then it owns its memory.
pub const Prepared = struct {
    a: std.mem.Allocator,
    source: []u8 = &.{},
    content: Decoded = .{},

    /// Reads a file path, data URI or inline SVG and decodes it. `thumb_side` > 0 keeps a
    /// raster image only as a square thumbnail of that many pixels.
    pub fn load(a: std.mem.Allocator, source: []const u8, prefer_svg: bool, thumb_side: u32) !Prepared {
        if (media.classifySource(source) == .http_url) return error.DynamicHttpSourceUnsupported;
        const loaded = try media.loadBytes(a, source, null);
        defer a.free(loaded.data);
        const owned_source = try a.dupe(u8, source);
        return .{
            .a = a,
            .source = owned_source,
            .content = decodeBytes(a, loaded.data, loaded.is_svg or prefer_svg, thumb_side),
        };
    }

    /// True when the source decoded to an SVG document or a bitmap.
    pub fn decoded(self: *const Prepared) bool {
        return self.content.svg_doc != null or self.content.bitmap != null;
    }

    pub fn deinit(self: *Prepared) void {
        if (self.content.svg_doc) |*doc| doc.deinit();
        if (self.content.bitmap) |bmp| self.a.free(bmp.bgra);
        if (self.source.len > 0) self.a.free(self.source);
        self.* = .{ .a = self.a };
    }
};

pub const MediaState = struct {
    a: std.mem.Allocator,
    prefer_svg: bool,
    source: []u8 = &.{},
    svg_doc: ?svg_mod.SvgDoc = null,
    img: gpu.Image = .{},
    owned_bgra: []u8 = &.{},
    nat_w: f32 = 0,
    nat_h: f32 = 0,

    cached_w: i32 = 0,
    cached_h: i32 = 0,
    cached_color: color.Rgba = .{ .r = -1, .g = -1, .b = -1, .a = -1 },

    async_fetch: ?*AsyncFetch = null,
    binding: ?*store.Binding = null,

    pub fn create(a: std.mem.Allocator, elem: *element.Element, source: []const u8, prefer_svg: bool) !*MediaState {
        const ms = try a.create(MediaState);
        ms.* = .{
            .a = a,
            .prefer_svg = prefer_svg,
        };
        errdefer {
            ms.deinit();
            a.destroy(ms);
        }
        ms.source = try a.dupe(u8, source);

        const kind = media.classifySource(source);
        if (kind == .http_url) {
            try ms.startAsyncFetch(elem, source);
        } else {
            if (media.loadBytes(a, source, null)) |loaded| {
                defer a.free(loaded.data);
                _ = ms.show(decodeBytes(a, loaded.data, loaded.is_svg or prefer_svg, 0));
            } else |_| {
                // Invalid/missing media degrades gracefully without panicking.
            }
        }
        return ms;
    }

    pub fn deinit(self: *MediaState) void {
        if (self.binding) |b| {
            b.destroy();
            self.a.destroy(b);
            self.binding = null;
        }
        if (self.async_fetch) |af| {
            af.cancelAndDestroy();
            self.async_fetch = null;
        }
        if (self.svg_doc) |*doc| {
            doc.deinit();
            self.svg_doc = null;
        }
        if (self.owned_bgra.len > 0) {
            self.a.free(self.owned_bgra);
            self.owned_bgra = &.{};
        }
        if (self.source.len > 0) {
            self.a.free(self.source);
            self.source = &.{};
        }
        self.img = .{};
    }

    pub fn setSource(self: *MediaState, source: []const u8) !bool {
        return self.load(source, 0);
    }

    /// Like `setSource`, but a raster image is kept only as a `side` pixel square
    /// thumbnail (centre crop, box-filtered). SVG sources stay vector.
    pub fn setThumbnail(self: *MediaState, source: []const u8, side: u32) !bool {
        return self.load(source, @max(side, 1));
    }

    fn load(self: *MediaState, source: []const u8, thumb_side: u32) !bool {
        if (source.len == 0) {
            if (self.source.len > 0) self.a.free(self.source);
            self.source = &.{};
            return self.show(.{});
        }
        var prepared = try Prepared.load(self.a, source, self.prefer_svg, thumb_side);
        return self.adopt(&prepared);
    }

    /// Shows `prepared`, taking over its memory, which must come from this state's allocator.
    /// Returns true when the natural size changed.
    pub fn adopt(self: *MediaState, prepared: *Prepared) bool {
        std.debug.assert(prepared.a.ptr == self.a.ptr and prepared.a.vtable == self.a.vtable);
        if (self.source.len > 0) self.a.free(self.source);
        self.source = prepared.source;
        const size_changed = self.show(prepared.content);
        prepared.source = &.{};
        prepared.content = .{};
        return size_changed;
    }

    /// Shows what `other` shows and leaves `other` empty: the decoded pixels change hands
    /// without a copy. Both states must share an allocator. Returns true when the natural size
    /// changed.
    pub fn takeFrom(self: *MediaState, other: *MediaState) bool {
        var content: Decoded = .{};
        if (other.svg_doc) |doc| {
            content.svg_doc = doc;
            // An SVG's pixels are only its raster cache, redrawn by the new owner.
            if (other.owned_bgra.len > 0) other.a.free(other.owned_bgra);
        } else if (other.owned_bgra.len > 0) {
            content.bitmap = .{ .w = other.img.w, .h = other.img.h, .bgra = other.owned_bgra };
        }
        var prepared: Prepared = .{ .a = other.a, .source = other.source, .content = content };
        other.source = &.{};
        other.svg_doc = null;
        other.owned_bgra = &.{};
        other.img = .{};
        other.nat_w = 0;
        other.nat_h = 0;
        other.cached_w = 0;
        other.cached_h = 0;
        return self.adopt(&prepared);
    }

    /// Replaces what is shown by `content`, taking over its memory. Returns true when the
    /// natural size changed.
    fn show(self: *MediaState, content: Decoded) bool {
        const old_w = self.nat_w;
        const old_h = self.nat_h;
        if (self.svg_doc) |*doc| doc.deinit();
        self.svg_doc = null;
        if (self.owned_bgra.len > 0) self.a.free(self.owned_bgra);
        self.owned_bgra = &.{};
        self.img = .{};
        self.cached_w = 0;
        self.cached_h = 0;
        self.nat_w = 0;
        self.nat_h = 0;
        if (content.svg_doc) |doc| {
            self.svg_doc = doc;
            self.nat_w = doc.width;
            self.nat_h = doc.height;
        } else if (content.bitmap) |bmp| {
            self.owned_bgra = bmp.bgra;
            self.img = .{
                .id = allocImageId(),
                .w = bmp.w,
                .h = bmp.h,
                .bgra = bmp.bgra,
            };
            self.nat_w = @floatFromInt(bmp.w);
            self.nat_h = @floatFromInt(bmp.h);
        }
        return old_w != self.nat_w or old_h != self.nat_h;
    }

    fn startAsyncFetch(self: *MediaState, elem: *element.Element, url: []const u8) !void {
        const b = try self.a.create(store.Binding);
        errdefer self.a.destroy(b);
        b.* = .{
            .target = elem,
            .ctx = self,
            .apply = applyAsyncThunk,
        };
        self.binding = b;

        const af = try self.a.create(AsyncFetch);
        errdefer self.a.destroy(af);
        const dup_url = try self.a.dupe(u8, url);
        errdefer self.a.free(dup_url);
        af.* = .{
            .a = self.a,
            .url = dup_url,
            .binding = b,
        };
        self.async_fetch = af;
        af.thread = std.Thread.spawn(.{}, AsyncFetch.worker, .{af}) catch {
            af.cancelAndDestroy();
            self.async_fetch = null;
            return;
        };
    }

    fn applyAsyncThunk(ctx: ?*anyopaque, _: *anyopaque) element.Change {
        const self: *MediaState = @ptrCast(@alignCast(ctx.?));
        const af = self.async_fetch orelse return .{};
        af.mu.lock();
        if (!af.done) {
            af.mu.unlock();
            return .{};
        }
        const loaded = af.fetched;
        af.fetched = null;
        af.mu.unlock();

        var size_changed = false;
        if (loaded) |l| {
            defer self.a.free(l.data);
            const content = decodeBytes(self.a, l.data, l.is_svg or self.prefer_svg, 0);
            if (content.svg_doc != null or content.bitmap != null) size_changed = self.show(content);
        }
        if (size_changed) {
            if (self.binding) |b| b.target.markLayoutDirty();
        }
        return .{ .paint = true, .layout = size_changed };
    }

    /// Returns a ready-to-draw `gpu.Image` for `(pixel_w, pixel_h)` and `current_color`.
    /// Reuses the BGRA buffer in place when dimensions match (zero allocations on hover).
    pub fn ensureImage(self: *MediaState, pixel_w: i32, pixel_h: i32, current_color: color.Rgba) ?*gpu.Image {
        if (self.svg_doc) |*doc| {
            const w = @max(1, @min(pixel_w, 4096));
            const h = @max(1, @min(pixel_h, 4096));
            const color_ok = !doc.uses_current_color or color.eql(self.cached_color, current_color);
            if (self.owned_bgra.len > 0 and self.cached_w == w and self.cached_h == h and color_ok) {
                return &self.img;
            }
            const need: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4;
            if (self.owned_bgra.len != need) {
                if (self.owned_bgra.len > 0) self.a.free(self.owned_bgra);
                self.owned_bgra = self.a.alloc(u8, need) catch {
                    self.owned_bgra = &.{};
                    return null;
                };
            }
            svg_mod.rasterizeInto(doc, self.owned_bgra, w, h, current_color);
            self.cached_w = w;
            self.cached_h = h;
            self.cached_color = current_color;
            self.img = .{
                .id = allocImageId(),
                .w = w,
                .h = h,
                .bgra = self.owned_bgra,
            };
            return &self.img;
        }
        if (self.img.w > 0 and self.img.h > 0 and self.img.bgra.len > 0) {
            return &self.img;
        }
        return null;
    }

    pub fn measure(self: *const MediaState, known_w: layout.Opt, known_h: layout.Opt, avail_w: layout.Space) layout.Size {
        var w = known_w.v;
        var h = known_h.v;
        if (known_w.ok and known_h.ok) return .{ .w = w, .h = h };
        if (known_w.ok) {
            h = if (self.nat_w > 0) w * (self.nat_h / self.nat_w) else self.nat_h;
            return .{ .w = w, .h = h };
        }
        if (known_h.ok) {
            w = if (self.nat_h > 0) h * (self.nat_w / self.nat_h) else self.nat_w;
            return .{ .w = w, .h = h };
        }
        w = self.nat_w;
        h = self.nat_h;
        if (avail_w.kind == .definite and w > avail_w.v and w > 0 and avail_w.v > 0) {
            const ratio = avail_w.v / w;
            w = avail_w.v;
            h *= ratio;
        }
        return .{ .w = w, .h = h };
    }
};
