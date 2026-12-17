const std = @import("std");
const motor = @import("motor");
const slide = @import("slide.zig");
const slide_image = @import("slide_image.zig");
const ui = motor.ui;
const gpu = motor.renderer;
const SlideState = slide.SlideState;
const Item = slide.Item;

pub const max_slides = 60;
pub const item_count = slide.image_slots + slide.shape_kinds * slide.shape_slots + slide.text_slots;

/// One item of a slide that is not the one in the editor, kept as fractions
/// of the slide so it survives a window resize.
pub const Saved = struct {
    shown: bool = false,
    fx: f32 = 0,
    fy: f32 = 0,
    fw: f32 = 0,
    fh: f32 = 0,
    z: i32 = 0,
};

pub const Page = struct {
    items: [item_count]Saved = [_]Saved{.{}} ** item_count,
    texts: [slide.text_slots]std.ArrayListUnmanaged(u8) = [_]std.ArrayListUnmanaged(u8){.{}} ** slide.text_slots,
    image_w: [slide.image_slots]f32 = [_]f32{0} ** slide.image_slots,
    /// Holds a picture while its slide is not in the editor. Made on first use.
    stash: [slide.image_slots]?*ui.Element = [_]?*ui.Element{null} ** slide.image_slots,
    top_z: i32 = 0,
    added: u32 = 0,
    colors_used: u32 = 0,
};

/// What a press on the strip started: a thumbnail (select or drag), one of
/// the buttons drawn on a thumbnail, or the "Nueva diapositiva" tile.
pub const PressKind = enum { row, duplicate, delete, add };

/// The small white icons drawn on the thumbnails' buttons.
pub const StripIcon = enum { duplicate, delete };

pub const Deck = struct {
    a: std.mem.Allocator = undefined,
    pages: []Page = &.{},
    used: [max_slides]bool = [_]bool{false} ** max_slides,
    /// order[position] is the page shown at that place in the strip.
    order: [max_slides]u8 = [_]u8{0} ** max_slides,
    count: usize = 0,
    current: usize = 0,
    can_delete: ui.Store(bool) = undefined,
    tip_shown: ui.Store(bool) = undefined,
    tip_label: ui.Store([]const u8) = undefined,
    count_store: ui.Store(u32) = undefined,
    press_kind: PressKind = .row,
    icons: [2]gpu.Image = [_]gpu.Image{.{}} ** 2,
    icon_px: [2][]u8 = [_][]u8{&.{}} ** 2,

    // Strip view state, owned by slide_strip.zig.
    scroll: f32 = 0,
    view_w: f32 = 0,
    view_h: f32 = 0,
    mouse: [2]f32 = .{ 0, 0 },
    mouse_in: bool = false,
    reveal: bool = true,
    press: ?usize = null,
    press_y: f32 = 0,
    dragging: bool = false,
    drag_y: f32 = 0,
    slide_w: f32 = 900,
    slide_h: f32 = 506,
    polygons: [slide.shape_kinds][slide.colors_count]gpu.Image = [_][slide.colors_count]gpu.Image{[_]gpu.Image{.{}} ** slide.colors_count} ** slide.shape_kinds,
    polygon_px: [slide.shape_kinds][slide.colors_count][]u8 = [_][slide.colors_count][]u8{[_][]u8{&.{}} ** slide.colors_count} ** slide.shape_kinds,

    pub fn init(self: *Deck, a: std.mem.Allocator) !void {
        self.a = a;
        self.pages = try a.alloc(Page, max_slides);
        for (self.pages) |*p| p.* = .{};
        self.used[0] = true;
        self.order[0] = 0;
        self.count = 1;
        self.current = 0;
        self.can_delete = ui.stores(bool, a, false);
        self.tip_shown = ui.stores(bool, a, false);
        self.tip_label = ui.stores([]const u8, a, "");
        self.count_store = ui.stores(u32, a, 1);
    }

    pub fn deinit(self: *Deck) void {
        if (self.pages.len == 0) return;
        for (self.pages) |*p| {
            for (&p.texts) |*t| t.deinit(self.a);
            for (&p.stash) |*st| {
                if (st.*) |e| {
                    e.deinit();
                    self.a.destroy(e);
                    st.* = null;
                }
            }
        }
        self.a.free(self.pages);
        self.pages = &.{};
        for (&self.polygon_px) |*row| {
            for (row) |*px| {
                if (px.len > 0) self.a.free(px.*);
                px.* = &.{};
            }
        }
        self.can_delete.deinit();
        self.tip_shown.deinit();
        self.tip_label.deinit();
        self.count_store.deinit();
        for (&self.icon_px) |*px| {
            if (px.len > 0) self.a.free(px.*);
            px.* = &.{};
        }
    }

    pub fn pageAt(self: *Deck, pos: usize) *Page {
        return &self.pages[self.order[pos]];
    }

    fn freePage(self: *Deck) ?u8 {
        for (&self.used, 0..) |*u, i| {
            if (!u.*) {
                u.* = true;
                return @intCast(i);
            }
        }
        return null;
    }

    fn clearPage(self: *Deck, index: u8) void {
        const p = &self.pages[index];
        p.items = [_]Saved{.{}} ** item_count;
        for (&p.texts) |*t| t.clearRetainingCapacity();
        p.image_w = [_]f32{0} ** slide.image_slots;
        for (p.stash) |st| {
            if (st) |e| e.setImageSource("") catch {};
        }
        p.top_z = 0;
        p.added = 0;
        p.colors_used = 0;
    }

    fn insertAt(self: *Deck, pos: usize, index: u8) void {
        var i = self.count;
        while (i > pos) : (i -= 1) self.order[i] = self.order[i - 1];
        self.order[pos] = index;
        self.count += 1;
    }

    fn removeAt(self: *Deck, pos: usize) void {
        var i = pos;
        while (i + 1 < self.count) : (i += 1) self.order[i] = self.order[i + 1];
        self.count -= 1;
    }

    pub fn syncStores(self: *Deck) void {
        self.can_delete.set(self.count > 1);
        self.count_store.set(@intCast(self.count));
    }
};

/// Moves `order[from]` to position `to` (both in 0..count), shifting the rest.
pub fn moveInOrder(order: []u8, from: usize, to: usize) void {
    if (from == to) return;
    const v = order[from];
    if (from < to) {
        var i = from;
        while (i < to) : (i += 1) order[i] = order[i + 1];
    } else {
        var i = from;
        while (i > to) : (i -= 1) order[i] = order[i - 1];
    }
    order[to] = v;
}

pub fn slideSize(s: *SlideState) [2]f32 {
    if (s.elem) |el| {
        const r = el.node.getRect();
        if (r.w > 1 and r.h > 1) return .{ r.w, r.h };
    }
    if (s.last_w > 1 and s.last_h > 1) return .{ s.last_w, s.last_h };
    return .{ s.deck.slide_w, s.deck.slide_h };
}

/// Saves what the editor shows into the current page. Pictures move into
/// the page's stash, so call `open` right after.
fn commit(s: *SlideState) void {
    const d = &s.deck;
    const p = d.pageAt(d.current);
    const size = slideSize(s);
    var n: usize = 0;
    for (s.groups()) |group| {
        for (group) |*item| {
            const sv = &p.items[n];
            n += 1;
            sv.* = .{};
            if (!item.shown.get()) continue;
            const pos = item.pos.get();
            const ir = item.elem.node.getRect();
            sv.* = .{ .shown = true, .fx = pos[0] / size[0], .fy = pos[1] / size[1], .fw = ir.w / size[0], .fh = ir.h / size[1], .z = item.z };
        }
    }
    for (&s.texts, &p.texts) |*item, *t| {
        t.clearRetainingCapacity();
        if (!item.shown.get()) continue;
        const input = item.input orelse continue;
        t.appendSlice(d.a, input.getValue()) catch {};
    }
    for (&s.images, 0..) |*item, i| {
        if (!item.shown.get()) continue;
        const holder = stashFor(d, p, i) orelse continue;
        holder.moveImageFrom(item.elem) catch {};
        p.image_w[i] = item.elem.node.getRect().w;
    }
    p.top_z = s.top_z;
    p.added = s.added;
    p.colors_used = s.colors_used;
}

fn stashFor(d: *Deck, p: *Page, i: usize) ?*ui.Element {
    if (p.stash[i]) |e| return e;
    const e = ui.image(d.a, "") catch return null;
    p.stash[i] = e;
    return e;
}

/// Puts the page at `pos` into the editor without saving the one shown now.
fn open(s: *SlideState, pos: usize) void {
    const d = &s.deck;
    d.current = pos;
    d.reveal = true;
    const p = d.pageAt(pos);
    const size = slideSize(s);
    s.menu_open.set(false);
    var n: usize = 0;
    for (s.groups()) |group| {
        for (group) |*item| {
            const sv = p.items[n];
            n += 1;
            if (sv.shown) item.pos.set(.{ sv.fx * size[0], sv.fy * size[1] });
            item.z = sv.z;
            _ = item.elem.setBaseStyle(.{ .z = sv.z }) catch {};
            item.shown.set(sv.shown);
        }
    }
    for (&s.texts, &p.texts) |*item, *t| {
        const input = item.input orelse continue;
        _ = input.value(t.items);
    }
    for (&s.images, 0..) |*item, i| {
        const shown = p.items[i].shown;
        const holder = p.stash[i];
        if (shown and holder != null) {
            item.elem.moveImageFrom(holder.?) catch {};
            _ = item.elem.setBaseStyle(.{ .width = ui.px(p.image_w[i]) }) catch {};
        } else {
            item.elem.setImageSource("") catch {};
        }
    }
    s.top_z = p.top_z;
    s.added = p.added;
    s.colors_used = p.colors_used;
    s.last_w = size[0];
    s.last_h = size[1];
    d.syncStores();
}

pub fn select(s: *SlideState, pos: usize) void {
    const d = &s.deck;
    if (pos >= d.count) return;
    if (pos == d.current) {
        d.reveal = true;
        return;
    }
    commit(s);
    open(s, pos);
}

pub fn addSlide(s: *SlideState) void {
    const d = &s.deck;
    const index = d.freePage() orelse return;
    d.clearPage(index);
    commit(s);
    d.insertAt(d.current + 1, index);
    open(s, d.current + 1);
}

/// Adds an empty slide at `pos` (0..count) and opens it.
pub fn addSlideAt(s: *SlideState, pos: usize) void {
    const d = &s.deck;
    if (pos > d.count) return;
    const index = d.freePage() orelse return;
    d.clearPage(index);
    commit(s);
    const at = pos;
    if (at <= d.current) d.current += 1;
    d.insertAt(at, index);
    open(s, at);
}

pub fn duplicateSlideAt(s: *SlideState, pos: usize) void {
    select(s, pos);
    if (s.deck.current == pos) duplicateSlide(s);
}

pub fn deleteSlideAt(s: *SlideState, pos: usize) void {
    select(s, pos);
    if (s.deck.current == pos) deleteSlide(s);
}

pub fn duplicateSlide(s: *SlideState) void {
    const d = &s.deck;
    const index = d.freePage() orelse return;
    d.clearPage(index);
    commit(s);
    const src = d.pageAt(d.current);
    const dst = &d.pages[index];
    dst.items = src.items;
    dst.image_w = src.image_w;
    dst.top_z = src.top_z;
    dst.added = src.added;
    dst.colors_used = src.colors_used;
    for (&src.texts, &dst.texts) |*from, *to| to.appendSlice(d.a, from.items) catch {};
    for (src.stash, 0..) |from, i| {
        if (!src.items[i].shown) continue;
        const holder = from orelse continue;
        const copy = stashFor(d, dst, i) orelse {
            dst.items[i].shown = false;
            continue;
        };
        if (!cloneImage(d.a, copy, holder)) dst.items[i].shown = false;
    }
    d.insertAt(d.current + 1, index);
    open(s, d.current + 1);
}

fn cloneImage(a: std.mem.Allocator, dst: *ui.Element, src: *ui.Element) bool {
    const ms = src.media_state orelse return false;
    if (ms.svg_doc == null and ms.owned_bgra.len > 0 and ms.img.w > 0 and ms.img.h > 0) {
        const bgra = a.dupe(u8, ms.owned_bgra) catch return false;
        const source = a.dupe(u8, ms.source) catch {
            a.free(bgra);
            return false;
        };
        var prepared = ui.PreparedImage{ .a = a, .source = source, .content = .{ .bitmap = .{ .w = ms.img.w, .h = ms.img.h, .bgra = bgra } } };
        defer prepared.deinit();
        dst.setImagePrepared(&prepared) catch return false;
        return true;
    }
    if (ms.source.len == 0) return false;
    var prepared = ui.prepareImageFit(a, ms.source, slide_image.image_decode_px) catch return false;
    defer prepared.deinit();
    if (!prepared.decoded()) return false;
    dst.setImagePrepared(&prepared) catch return false;
    return true;
}

pub fn deleteSlide(s: *SlideState) void {
    const d = &s.deck;
    if (d.count <= 1) return;
    const index = d.order[d.current];
    d.clearPage(index);
    d.used[index] = false;
    d.removeAt(d.current);
    open(s, @min(d.current, d.count - 1));
}

/// Moves the current slide to `to`; the editor keeps showing it.
pub fn moveCurrent(s: *SlideState, to: usize) void {
    const d = &s.deck;
    if (to >= d.count or to == d.current) return;
    moveInOrder(d.order[0..d.count], d.current, to);
    d.current = to;
    d.reveal = true;
}

/// Moves the slide at `from` so it lands before the gap `gap` (0..count).
pub fn moveToGap(s: *SlideState, from: usize, gap: usize) void {
    const d = &s.deck;
    if (from >= d.count) return;
    const to = if (gap > from) gap - 1 else gap;
    if (to == from) return;
    const was = d.order[d.current];
    moveInOrder(d.order[0..d.count], from, to);
    for (d.order[0..d.count], 0..) |v, i| {
        if (v == was) d.current = i;
    }
    d.reveal = true;
}

test "moving a slide shifts the others and keeps every page once" {
    var order = [_]u8{ 0, 1, 2, 3, 4 };
    moveInOrder(&order, 0, 3);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 0, 4 }, &order);
    moveInOrder(&order, 4, 0);
    try std.testing.expectEqualSlices(u8, &.{ 4, 1, 2, 3, 0 }, &order);
    moveInOrder(&order, 2, 2);
    try std.testing.expectEqualSlices(u8, &.{ 4, 1, 2, 3, 0 }, &order);
}
