const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const layout = @import("layout.zig");
const anim_mod = @import("anim.zig");
const ui = motor.ui;
const Attr = model.Attr;
const Pos = model.Pos;

pub const sizes = [_]u8{ 8, 9, 10, 11, 12, 14, 16, 18, 20, 24, 28, 32, 36, 48, 60, 72 };

pub const size_names = blk: {
    @setEvalBranchQuota(100_000);
    var out: [256][]const u8 = undefined;
    for (0..256) |i| out[i] = std.fmt.comptimePrint("{d}", .{i});
    break :blk out;
};

pub const max_image_w: f32 = layout.content_w;
pub const max_image_h: f32 = 560;

pub const DocImage = struct {
    img: motor.renderer.Image,
    bgra: []u8,
    w: f32,
    h: f32,
};

pub const KindCtx = struct { state: *DocState, kind: model.Kind };
pub const AlignCtx = struct { state: *DocState, alignment: model.Align };

pub const DocState = struct {
    a: std.mem.Allocator = undefined,
    doc: model.Doc = undefined,
    lay: layout.Layout = undefined,
    inited: bool = false,
    ts: ?*ui.Typesetter = null,
    caret: Pos = .{},
    anchor: Pos = .{},
    goal_x: ?f32 = null,
    typing: ?Attr = null,
    scroll: f32 = 0,
    zoom: f32 = 1,
    view_w: f32 = 0,
    view_h: f32 = 0,
    focused: bool = false,
    blink_ns: i64 = 0,
    reveal: bool = false,
    selecting: bool = false,
    pending_kind: ?model.Kind = null,
    pending_align: ?model.Align = null,
    down_x: f32 = 0,
    down_y: f32 = 0,
    drag_armed: bool = false,
    images: std.ArrayListUnmanaged(*DocImage) = .{},
    picked_mutex: std.Thread.Mutex = .{},
    picked: ?ui.PreparedImage = null,
    picker_thread: ?std.Thread = null,
    picker_busy: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    bold_on: ui.Store(bool) = undefined,
    italic_on: ui.Store(bool) = undefined,
    underline_on: ui.Store(bool) = undefined,
    kind_on: [4]ui.Store(bool) = undefined,
    align_on: [3]ui.Store(bool) = undefined,
    size_label: ui.Store([]const u8) = undefined,
    remove_ok: ui.Store(bool) = undefined,
    /// `remove_ok` turned around, for the dimmed "Quitar hoja".
    remove_off: ui.Store(bool) = undefined,
    /// Page and caret motion.
    anim: anim_mod.Anim = .{},
    kind_ctx: [4]KindCtx = undefined,
    align_ctx: [3]AlignCtx = undefined,

    pub fn init(self: *DocState, a: std.mem.Allocator) !void {
        self.a = a;
        self.doc = try model.Doc.init(a);
        self.lay = .{ .a = a };
        self.bold_on = ui.stores(bool, a, false);
        self.italic_on = ui.stores(bool, a, false);
        self.underline_on = ui.stores(bool, a, false);
        for (&self.kind_on, 0..) |*st, i| st.* = ui.stores(bool, a, i == 0);
        for (&self.align_on, 0..) |*st, i| st.* = ui.stores(bool, a, i == 0);
        self.size_label = ui.stores([]const u8, a, size_names[16]);
        self.remove_ok = ui.stores(bool, a, false);
        self.remove_off = ui.stores(bool, a, true);
        for (&self.kind_ctx, 0..) |*c, i| c.* = .{ .state = self, .kind = @enumFromInt(i) };
        for (&self.align_ctx, 0..) |*c, i| c.* = .{ .state = self, .alignment = @enumFromInt(i) };
        self.inited = true;
    }

    pub fn deinit(self: *DocState) void {
        if (!self.inited) return;
        if (self.picker_thread) |t| t.join();
        self.picker_thread = null;
        self.doc.deinit();
        self.lay.deinit();
        for (self.images.items) |im| {
            self.a.free(im.bgra);
            self.a.destroy(im);
        }
        self.images.deinit(self.a);
        if (self.picked) |*p| p.deinit();
        self.picked = null;
        self.bold_on.deinit();
        self.italic_on.deinit();
        self.underline_on.deinit();
        for (&self.kind_on) |*st| st.deinit();
        for (&self.align_on) |*st| st.deinit();
        self.size_label.deinit();
        self.remove_ok.deinit();
        self.remove_off.deinit();
        self.inited = false;
    }

    pub fn ready(self: *DocState) bool {
        return self.inited and self.ts != null;
    }

    fn mAdvance(ctx: ?*anyopaque, cp: u21, attr: Attr) f32 {
        const s: *DocState = @ptrCast(@alignCast(ctx.?));
        const ts = s.ts.?;
        const prev = ts.useWeight(attr.weightValue());
        defer ts.restoreFace(prev);
        return ts.charAdvance(cp, @floatFromInt(attr.size));
    }

    fn mMetrics(ctx: ?*anyopaque, attr: Attr) layout.Metrics {
        const s: *DocState = @ptrCast(@alignCast(ctx.?));
        const ts = s.ts.?;
        const prev = ts.useWeight(attr.weightValue());
        defer ts.restoreFace(prev);
        const m = ts.font.metrics(@floatFromInt(attr.size));
        return .{ .ascent = m.ascent, .descent = m.descent };
    }

    fn mImage(ctx: ?*anyopaque, img: u16) [2]f32 {
        const s: *DocState = @ptrCast(@alignCast(ctx.?));
        return s.imageSize(img);
    }

    pub fn imageSize(self: *DocState, img: u16) [2]f32 {
        if (img == 0 or img > self.images.items.len) return .{ 16, 16 };
        const im = self.images.items[img - 1];
        return .{ im.w, im.h };
    }

    pub fn image(self: *DocState, img: u16) ?*DocImage {
        if (img == 0 or img > self.images.items.len) return null;
        return self.images.items[img - 1];
    }

    pub fn ensureLayout(self: *DocState) void {
        if (!self.ready()) return;
        if (self.lay.version == self.doc.version and self.lay.lines.items.len > 0) return;
        self.lay.build(&self.doc, .{ .ctx = self, .advance = mAdvance, .metrics = mMetrics, .image = mImage }) catch {};
    }

    pub fn hasSel(self: *DocState) bool {
        return !self.caret.eql(self.anchor);
    }

    pub fn sel(self: *DocState) [2]Pos {
        return model.ordered(self.anchor, self.caret);
    }

    pub fn moveTo(self: *DocState, pos: Pos, extend: bool) void {
        self.caret = pos;
        if (!extend) self.anchor = pos;
        self.typing = null;
        self.clearPending();
        self.touch();
    }

    pub fn touch(self: *DocState) void {
        self.blink_ns = motor.win32.clockNow();
        self.reveal = true;
    }

    pub fn currentAttr(self: *DocState) Attr {
        if (self.typing) |t| return t;
        var at = self.doc.attrAt(self.caret);
        at.img = 0;
        return at;
    }

    pub fn deleteSel(self: *DocState) bool {
        if (!self.hasSel()) return false;
        const r = self.sel();
        const p = self.doc.remove(r[0], r[1]) catch r[0];
        self.caret = p;
        self.anchor = p;
        return true;
    }

    pub fn clearPending(self: *DocState) void {
        self.pending_kind = null;
        self.pending_align = null;
    }

    pub fn hasPending(self: *DocState) bool {
        return self.pending_kind != null or self.pending_align != null;
    }

    pub fn takePending(self: *DocState, split_first: bool) void {
        if (!self.hasPending()) return;
        if (split_first and self.doc.block(self.caret.block).len() > 0) {
            const p = self.doc.split(self.caret) catch self.caret;
            self.caret = p;
            self.anchor = p;
        }
        const bi = self.caret.block;
        if (self.pending_kind) |k| {
            self.doc.setKind(bi, bi, k);
            self.typing = null;
        }
        if (self.pending_align) |al| self.doc.setAlign(bi, bi, al);
        self.clearPending();
    }

    pub fn insertText(self: *DocState, text: []const u8) void {
        _ = self.deleteSel();
        self.takePending(true);
        const attr = self.currentAttr();
        const p = self.doc.insertPlain(self.caret, text, attr) catch self.caret;
        self.caret = p;
        self.anchor = p;
        self.typing = attr;
        self.goal_x = null;
        self.touch();
    }

    pub fn blockRange(self: *DocState) [2]usize {
        const r = self.sel();
        return .{ r[0].block, r[1].block };
    }

    pub fn syncToolbar(self: *DocState) void {
        if (!self.inited) return;
        const at = self.currentAttr();
        self.bold_on.set(at.weight != .regular);
        self.italic_on.set(at.italic);
        self.underline_on.set(at.underline);
        const b = self.doc.block(self.caret.block);
        const kind = self.pending_kind orelse b.kind;
        const al = self.pending_align orelse b.alignment;
        for (&self.kind_on, 0..) |*st, i| st.set(@intFromEnum(kind) == i);
        for (&self.align_on, 0..) |*st, i| st.set(@intFromEnum(al) == i);
        self.size_label.set(size_names[at.size]);
    }

    pub fn toggle(self: *DocState, change: model.Change) void {
        if (self.hasSel()) {
            const r = self.sel();
            const all = self.doc.allHave(r[0], r[1], change);
            const flip: model.Change = switch (change) {
                .bold => .{ .bold = !all },
                .italic => .{ .italic = !all },
                .underline => .{ .underline = !all },
                .size => change,
            };
            self.doc.applyChange(r[0], r[1], flip);
        } else {
            const at = self.currentAttr();
            const flip: model.Change = switch (change) {
                .bold => .{ .bold = !model.hasFlag(at, change) },
                .italic => .{ .italic = !model.hasFlag(at, change) },
                .underline => .{ .underline = !model.hasFlag(at, change) },
                .size => change,
            };
            self.typing = model.applyTo(at, flip);
        }
        self.touch();
        self.syncToolbar();
    }

    pub fn stepSize(self: *DocState, up: bool) void {
        const cur = self.currentAttr().size;
        var next: u8 = cur;
        if (up) {
            for (sizes) |s| if (s > cur) {
                next = s;
                break;
            };
        } else {
            var i: usize = sizes.len;
            while (i > 0) {
                i -= 1;
                if (sizes[i] < cur) {
                    next = sizes[i];
                    break;
                }
            }
        }
        if (next == cur) return;
        if (self.hasSel()) {
            const r = self.sel();
            self.doc.applyChange(r[0], r[1], .{ .size = next });
            self.typing = null;
        } else {
            var at = self.currentAttr();
            at.size = next;
            self.typing = at;
        }
        self.touch();
        self.syncToolbar();
    }

    fn paragraphTarget(self: *DocState) ?[2]usize {
        if (self.hasSel()) return self.blockRange();
        if (self.doc.block(self.caret.block).len() == 0) return .{ self.caret.block, self.caret.block };
        return null;
    }

    pub fn setKind(self: *DocState, kind: model.Kind) void {
        if (self.paragraphTarget()) |r| {
            self.doc.setKind(r[0], r[1], kind);
            self.typing = null;
            self.pending_kind = null;
        } else {
            self.pending_kind = if (self.pending_kind == kind) null else kind;
        }
        self.touch();
        self.syncToolbar();
    }

    pub fn setAlign(self: *DocState, al: model.Align) void {
        if (self.paragraphTarget()) |r| {
            self.doc.setAlign(r[0], r[1], al);
            self.pending_align = null;
        } else {
            self.pending_align = if (self.pending_align == al) null else al;
        }
        self.touch();
        self.syncToolbar();
    }

    pub fn addPage(self: *DocState) void {
        const p = self.doc.appendPage() catch return;
        self.caret = p;
        self.anchor = p;
        self.typing = null;
        self.goal_x = null;
        self.touch();
        self.syncToolbar();
    }

    pub fn pageBreak(self: *DocState) void {
        _ = self.deleteSel();
        const p = self.doc.insertPageBreak(self.caret) catch return;
        self.caret = p;
        self.anchor = p;
        self.goal_x = null;
        self.touch();
    }

    fn emptyPage(self: *DocState) ?u32 {
        if (self.lay.pages < 2 or self.lay.lines.items.len == 0) return null;
        const mine = self.lay.lines.items[self.lay.lineOf(self.caret)].page;
        if (self.lay.pageEmpty(mine)) return mine;
        var p = self.lay.pages;
        while (p > 0) {
            p -= 1;
            if (self.lay.pageEmpty(p)) return p;
        }
        return null;
    }

    pub fn refreshPageButtons(self: *DocState) void {
        const ok = self.emptyPage() != null and self.anim.removing == null;
        self.remove_ok.set(ok);
        self.remove_off.set(!ok);
    }

    /// Starts taking out an empty page: it fades and shrinks first, then
    /// `paint` calls `removePageAt` and the pages below close the gap.
    pub fn removePage(self: *DocState) void {
        self.ensureLayout();
        if (self.anim.removing != null) return;
        const page = self.emptyPage() orelse return;
        self.anim.startRemove(page, self.doc.version);
    }

    /// Removes `page` now if it is still empty. True when it was removed.
    pub fn removePageAt(self: *DocState, page: u32) bool {
        self.ensureLayout();
        if (page >= self.lay.pages or !self.lay.pageEmpty(page)) return false;
        const r = self.lay.pageBlocks(page) orelse return false;
        self.doc.removeBlocks(r[0], r[1]);
        const p: Pos = if (r[0] > 0) .{ .block = r[0] - 1, .off = self.doc.block(r[0] - 1).len() } else .{};
        self.caret = p;
        self.anchor = p;
        self.typing = null;
        self.goal_x = null;
        self.touch();
        self.syncToolbar();
        return true;
    }

    pub fn addImage(self: *DocState, bmp: motor.media.DecodedBitmap) void {
        const im = self.a.create(DocImage) catch {
            self.a.free(bmp.bgra);
            return;
        };
        const bw: f32 = @floatFromInt(bmp.w);
        const bh: f32 = @floatFromInt(bmp.h);
        const fit = @min(1.0, @min(max_image_w / bw, max_image_h / bh));
        im.* = .{
            .img = .{ .id = ui.newImageId(), .w = bmp.w, .h = bmp.h, .bgra = bmp.bgra },
            .bgra = bmp.bgra,
            .w = @round(bw * fit),
            .h = @round(bh * fit),
        };
        self.images.append(self.a, im) catch {
            self.a.free(bmp.bgra);
            self.a.destroy(im);
            return;
        };
        const id: u16 = @intCast(self.images.items.len);
        _ = self.deleteSel();
        const p = self.doc.insertImage(self.caret, id) catch return;
        self.caret = p;
        self.anchor = p;
        self.touch();
    }
};
