const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const layout = @import("layout.zig");
const format = @import("format.zig");
const pages = @import("pages.zig");
const history = @import("history.zig");
const anim_mod = @import("anim.zig");
const fontpick = @import("fontpick.zig");
const find_mod = @import("find.zig");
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
    pending_list: ?model.List = null,
    history: history.History = .{},
    down_x: f32 = 0,
    down_y: f32 = 0,
    drag_armed: bool = false,
    /// Click count of the last press outside the pages (0 when none counts).
    click_base: u8 = 0,
    images: std.ArrayListUnmanaged(*DocImage) = .{},
    picked_mutex: std.Thread.Mutex = .{},
    picked: ?ui.PreparedImage = null,
    picker_thread: ?std.Thread = null,
    picker_busy: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    bold_on: ui.Store(bool) = undefined,
    italic_on: ui.Store(bool) = undefined,
    underline_on: ui.Store(bool) = undefined,
    kind_on: [4]ui.Store(bool) = undefined,
    strike_on: ui.Store(bool) = undefined,
    list_on: [2]ui.Store(bool) = undefined,
    spacing_label: ui.Store([]const u8) = undefined,
    color_open: ui.Store(bool) = undefined,
    align_on: [4]ui.Store(bool) = undefined,
    size_label: ui.Store([]const u8) = undefined,
    remove_ok: ui.Store(bool) = undefined,
    /// `remove_ok` turned around, for the dimmed "Quitar hoja".
    remove_off: ui.Store(bool) = undefined,
    /// Page and caret motion.
    anim: anim_mod.Anim = .{},
    kind_ctx: [4]KindCtx = undefined,
    align_ctx: [4]AlignCtx = undefined,
    fonts: fontpick.Fonts = .{},
    find: find_mod.Find = .{},

    pub fn init(self: *DocState, a: std.mem.Allocator) !void {
        self.a = a;
        self.doc = try model.Doc.init(a);
        self.lay = .{ .a = a };
        self.bold_on = ui.stores(bool, a, false);
        self.italic_on = ui.stores(bool, a, false);
        self.underline_on = ui.stores(bool, a, false);
        self.strike_on = ui.stores(bool, a, false);
        for (&self.list_on) |*st| st.* = ui.stores(bool, a, false);
        self.spacing_label = ui.stores([]const u8, a, model.spacing_names[1]);
        self.color_open = ui.stores(bool, a, false);
        for (&self.kind_on, 0..) |*st, i| st.* = ui.stores(bool, a, i == 0);
        for (&self.align_on, 0..) |*st, i| st.* = ui.stores(bool, a, i == 0);
        self.size_label = ui.stores([]const u8, a, size_names[16]);
        self.remove_ok = ui.stores(bool, a, false);
        self.remove_off = ui.stores(bool, a, true);
        for (&self.kind_ctx, 0..) |*c, i| c.* = .{ .state = self, .kind = @enumFromInt(i) };
        for (&self.align_ctx, 0..) |*c, i| c.* = .{ .state = self, .alignment = @enumFromInt(i) };
        self.fonts.init(a);
        self.find.init(a);
        self.inited = true;
    }

    pub fn deinit(self: *DocState) void {
        if (!self.inited) return;
        if (self.picker_thread) |t| t.join();
        self.picker_thread = null;
        self.history.deinit(self.a);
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
        self.strike_on.deinit();
        for (&self.list_on) |*st| st.deinit();
        self.spacing_label.deinit();
        self.color_open.deinit();
        for (&self.kind_on) |*st| st.deinit();
        for (&self.align_on) |*st| st.deinit();
        self.size_label.deinit();
        self.remove_ok.deinit();
        self.remove_off.deinit();
        self.fonts.deinit();
        self.find.deinit();
        self.inited = false;
    }

    pub fn ready(self: *DocState) bool {
        return self.inited and self.ts != null;
    }

    fn mAdvance(ctx: ?*anyopaque, cp: u21, attr: Attr) f32 {
        const s: *DocState = @ptrCast(@alignCast(ctx.?));
        return fontpick.advance(&s.fonts, s.ts.?, cp, attr);
    }

    fn mMetrics(ctx: ?*anyopaque, attr: Attr) layout.Metrics {
        const s: *DocState = @ptrCast(@alignCast(ctx.?));
        return fontpick.metrics(&s.fonts, s.ts.?, attr);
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

    pub const clearPending = format.clearPending;
    pub const hasPending = format.hasPending;
    pub const takePending = format.takePending;
    pub const toggle = format.toggle;
    pub const setInline = format.setInline;
    pub const stepSize = format.stepSize;
    pub const setKind = format.setKind;
    pub const setAlign = format.setAlign;
    pub const setList = format.setList;
    pub const changeIndent = format.changeIndent;
    pub const cycleSpacing = format.cycleSpacing;
    pub const addPage = pages.addPage;
    pub const pageBreak = pages.pageBreak;
    pub const emptyPage = pages.emptyPage;
    pub const refreshPageButtons = pages.refreshPageButtons;
    pub const removePage = pages.removePage;
    pub const removePageAt = pages.removePageAt;

    pub fn record(self: *DocState, kind: history.Edit) void {
        self.history.record(&self.doc, self.caret, self.anchor, kind, motor.win32.clockNow());
    }

    pub fn undo(self: *DocState, again: bool) void {
        const r = (if (again) self.history.redo(&self.doc, self.caret, self.anchor) else self.history.undo(&self.doc, self.caret, self.anchor)) orelse return;
        self.caret = self.doc.clamp(r[0]);
        self.anchor = self.doc.clamp(r[1]);
        self.typing = null;
        self.clearPending();
        self.goal_x = null;
        self.touch();
        self.syncToolbar();
    }

    pub fn insertText(self: *DocState, text: []const u8) void {
        self.record(if (text.len == 1 and text[0] != ' ' and !self.hasSel()) .typing else .other);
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
        self.strike_on.set(at.strike);
        const b = self.doc.block(self.caret.block);
        const kind = self.pending_kind orelse b.kind;
        const al = self.pending_align orelse b.alignment;
        for (&self.kind_on, 0..) |*st, i| st.set(@intFromEnum(kind) == i);
        for (&self.align_on, 0..) |*st, i| st.set(@intFromEnum(al) == i);
        const list = self.pending_list orelse b.list;
        self.list_on[0].set(list == .bullet);
        self.list_on[1].set(list == .number);
        self.spacing_label.set(model.spacing_names[b.spacing]);
        self.size_label.set(size_names[at.size]);
        self.fonts.sync(self.currentAttr());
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
        self.record(.other);
        _ = self.deleteSel();
        const p = self.doc.insertImage(self.caret, id) catch return;
        self.caret = p;
        self.anchor = p;
        self.touch();
    }
};
