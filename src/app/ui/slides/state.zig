const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const w = motor.win32;
const deck = motor.deck;
const model = deck.model;
const ops = deck.ops;
const fontpick = @import("../doc/fontpick.zig");
const paint = @import("paint.zig");
const input = @import("input.zig");
const toolbar = @import("toolbar.zig");
const shell = @import("shell.zig");
const appear_mod = @import("appear.zig");
const UserEdits = @import("user_edits.zig").UserEdits;

pub const Phase = enum { idle, saving, saved, failed, offline };

pub const View = struct {
    w: f32 = 0,
    h: f32 = 0,
    k: f32 = 1,
    zoom: f32 = 1,
    ox: f32 = 0,
    oy: f32 = 0,
    left: f32 = 16,
    right: f32 = 16,
    top: f32 = 60,
    bottom: f32 = 10,

    pub fn fit(self: *View, cw: f32, ch: f32) void {
        const aw = @max(self.w - self.left - self.right, 32);
        const ah = @max(self.h - self.top - self.bottom, 32);
        self.zoom = @max(@min(aw / cw, ah / ch), 0.05);
        self.ox = @round(self.left + (aw - cw * self.zoom) / 2);
        self.oy = @round(self.top + (ah - ch * self.zoom) / 2);
    }

    pub fn toSlide(self: *const View, lx: f32, ly: f32) [2]f32 {
        return .{ (lx - self.ox) / self.zoom, (ly - self.oy) / self.zoom };
    }

    pub fn toLocal(self: *const View, sx: f32, sy: f32) [2]f32 {
        return .{ self.ox + sx * self.zoom, self.oy + sy * self.zoom };
    }
};

pub const TextFocus = struct {
    id: u32 = 0,
    cell: ?ops.CellRef = null,
    caret: u32 = 0,
    anchor: u32 = 0,
    pending: ?model.RunStyle = null,

    pub fn range(self: *const TextFocus) [2]u32 {
        return .{ @min(self.caret, self.anchor), @max(self.caret, self.anchor) };
    }
};

pub const SlidesState = struct {
    a: std.mem.Allocator = undefined,
    inited: bool = false,
    doc: model.Deck = undefined,
    current: usize = 0,
    sel: std.ArrayListUnmanaged(u32) = .{},
    editing: ?TextFocus = null,
    /// The slide's background is the subject (a click on the empty slide or
    /// the Fondo button): the floating bar shows the background controls.
    bg_open: bool = false,
    hist: deck.history.History = undefined,
    revision: u64 = 0,
    dirty: bool = false,
    changed_ns: i64 = 0,
    phase: Phase = .idle,
    view: View = .{},
    ts: ?*ui.Typesetter = null,
    fonts: fontpick.Fonts = .{},
    canvas: ?*ui.Element = null,
    focused: bool = false,
    clipboard: std.ArrayListUnmanaged(model.Element) = .{},
    scratch: std.ArrayListUnmanaged(u32) = .{},
    painter: paint.PaintState = .{},
    pointer: input.InputState = .{},
    bar: toolbar.BarState = .{},
    /// The slide background's color picker, which drops down from the Fondo
    /// button in the top bar (its own hits, fields and picker).
    bgbar: toolbar.BarState = .{},
    /// The QR menu's color picker (its own hits, fields and picker).
    qrbar: toolbar.BarState = .{},
    frame: shell.ShellState = .{},
    /// Elements the assistant just added, fading in.
    appear: appear_mod.Appear = .{},
    /// The slide the assistant is working on, apart from `current` (the one
    /// the user looks at): the user may edit other slides while it works.
    agent: usize = 0,
    /// The user goes along with the assistant: the view, the selection and
    /// text editing follow its edits. Off once the user moves to another
    /// slide, on again when they come back to the assistant's.
    agent_follow: bool = true,
    /// `current` as the assistant's side last saw it: a different value
    /// means the user moved.
    agent_seen: usize = 0,
    /// The id of slide `agent`: it stays the assistant's when the user adds,
    /// moves or deletes slides before it.
    agent_id: model.SlideId = .{},
    /// A change being made now is the assistant's, not the user's.
    agent_acting: bool = false,
    /// What the user changed since the assistant last looked.
    user_edits: UserEdits = .{},

    pub fn init(self: *SlidesState, a: std.mem.Allocator) !void {
        self.* = .{ .a = a };
        self.doc = model.Deck.init(a);
        self.hist = deck.history.History.init(a);
        self.fonts.init(a);
        try self.painter.init(a);
        try self.pointer.init(a);
        try self.bar.init(a);
        try self.bgbar.init(a);
        try self.qrbar.init(a);
        try self.frame.init(a);
        self.user_edits.seen(&self.doc);
        self.inited = true;
    }

    pub fn deinit(self: *SlidesState) void {
        if (!self.inited) return;
        self.frame.deinit();
        self.qrbar.deinit();
        self.bgbar.deinit();
        self.bar.deinit();
        self.pointer.deinit();
        self.painter.deinit();
        self.fonts.deinit();
        self.clearClipboard();
        self.clipboard.deinit(self.a);
        self.scratch.deinit(self.a);
        self.sel.deinit(self.a);
        self.hist.deinit();
        self.doc.deinit();
        self.inited = false;
    }

    pub fn replaceDeck(self: *SlidesState, next: model.Deck) void {
        self.doc.deinit();
        self.doc = next;
        self.current = 0;
        self.agent = 0;
        self.agent_seen = 0;
        self.agent_follow = true;
        self.agent_id = .{};
        self.user_edits.seen(&self.doc);
        self.sel.clearRetainingCapacity();
        self.editing = null;
        self.bg_open = false;
        self.hist.clear();
        self.dirty = false;
        self.revision +%= 1;
        self.painter.forget(self);
        self.touch();
    }

    pub fn slide(self: *SlidesState) ?*model.Slide {
        if (self.current >= self.doc.slides.items.len) return null;
        return &self.doc.slides.items[self.current];
    }

    pub fn selected(self: *const SlidesState) []const u32 {
        return self.sel.items;
    }

    pub fn isSelected(self: *const SlidesState, id: u32) bool {
        return std.mem.indexOfScalar(u32, self.sel.items, id) != null;
    }

    pub fn first(self: *SlidesState) ?*model.Element {
        const sl = self.slide() orelse return null;
        if (self.sel.items.len == 0) return null;
        return sl.find(self.sel.items[0]);
    }

    pub fn selectOnly(self: *SlidesState, id: u32) void {
        self.sel.clearRetainingCapacity();
        self.sel.append(self.a, id) catch {};
        self.selectionChanged();
    }

    pub fn selectMany(self: *SlidesState, ids: []const u32) void {
        self.sel.clearRetainingCapacity();
        self.sel.appendSlice(self.a, ids) catch {};
        self.selectionChanged();
    }

    pub fn toggle(self: *SlidesState, id: u32) void {
        if (std.mem.indexOfScalar(u32, self.sel.items, id)) |i| {
            _ = self.sel.orderedRemove(i);
        } else self.sel.append(self.a, id) catch {};
        self.selectionChanged();
    }

    pub fn clearSelection(self: *SlidesState) void {
        if (self.sel.items.len == 0 and self.editing == null) return;
        self.sel.clearRetainingCapacity();
        self.stopEditing();
        self.selectionChanged();
    }

    pub fn pruneSelection(self: *SlidesState) void {
        const sl = self.slide() orelse {
            self.sel.clearRetainingCapacity();
            return;
        };
        var i: usize = 0;
        while (i < self.sel.items.len) {
            if (sl.find(self.sel.items[i]) == null) {
                _ = self.sel.orderedRemove(i);
            } else i += 1;
        }
        if (self.editing) |f| {
            if (sl.find(f.id) == null) self.editing = null;
        }
    }

    pub fn startEditing(self: *SlidesState, id: u32, cell: ?ops.CellRef, caret: u32) void {
        self.editing = .{ .id = id, .cell = cell, .caret = caret, .anchor = caret };
        if (!self.isSelected(id)) {
            self.sel.clearRetainingCapacity();
            self.sel.append(self.a, id) catch {};
        }
        self.selectionChanged();
    }

    pub fn stopEditing(self: *SlidesState) void {
        if (self.editing == null) return;
        self.editing = null;
        self.selectionChanged();
    }

    pub fn editingText(self: *SlidesState) ?*model.Text {
        const f = self.editing orelse return null;
        const sl = self.slide() orelse return null;
        const e = sl.find(f.id) orelse return null;
        return switch (e.body) {
            .text => |*t| t,
            .table => |*t| blk: {
                const c = f.cell orelse break :blk null;
                if (c.r >= t.rows or c.c >= t.cols) break :blk null;
                break :blk &t.cell(c.r, c.c).text;
            },
            else => null,
        };
    }

    pub fn goTo(self: *SlidesState, index: usize) void {
        if (self.doc.slides.items.len == 0) return;
        const next = @min(index, self.doc.slides.items.len - 1);
        if (next == self.current) return;
        self.current = next;
        self.sel.clearRetainingCapacity();
        self.editing = null;
        self.bg_open = false;
        self.selectionChanged();
    }

    pub fn record(self: *SlidesState, merge: u64) void {
        self.hist.record(&self.doc, self.current, merge, w.clockNow()) catch {};
    }

    pub fn changed(self: *SlidesState) void {
        self.revision +%= 1;
        self.dirty = true;
        self.changed_ns = w.clockNow();
        if (!self.agent_acting) {
            if (self.slide()) |sl| self.user_edits.add(sl.id);
        }
        if (self.phase != .offline) self.phase = .idle;
        self.pruneSelection();
        toolbar.sync(self);
        shell.onChange(self);
        self.touch();
    }

    pub fn undo(self: *SlidesState) void {
        _ = self.historyStep(false, &self.current);
    }

    pub fn redo(self: *SlidesState) void {
        _ = self.historyStep(true, &self.current);
    }

    /// One step of the history; `at` receives the slide the step happened
    /// on (the user's view, or the assistant's slide for its own undo).
    pub fn historyStep(self: *SlidesState, forward: bool, at: *usize) bool {
        const recent = self.doc.recent_colors;
        const ok = if (forward) self.hist.redo(&self.doc, at) else self.hist.undo(&self.doc, at);
        if (!ok) return false;
        self.doc.recent_colors = recent;
        self.editing = null;
        self.changed();
        return true;
    }

    /// Keeps the user on the slide with this id after the assistant added,
    /// moved or deleted slides; a deleted one gives way to its neighbour.
    pub fn keepView(self: *SlidesState, id: model.SlideId) void {
        const len = self.doc.slides.items.len;
        if (len == 0) return;
        if (self.doc.slideIndex(id.slice())) |i| {
            self.current = i;
            return;
        }
        self.current = @min(self.current, len - 1);
        self.sel.clearRetainingCapacity();
        self.editing = null;
        self.bg_open = false;
        self.selectionChanged();
    }

    /// Adds a color to this presentation's recent colors (saved with the deck).
    pub fn rememberColor(self: *SlidesState, c: u32) void {
        if ((c >> 24) == 0) return;
        if (!self.doc.recent_colors.remember(c)) return;
        self.dirty = true;
        self.changed_ns = w.clockNow();
        if (self.phase != .offline) self.phase = .idle;
        self.touch();
    }

    pub fn selectionChanged(self: *SlidesState) void {
        if (self.sel.items.len > 0) self.bg_open = false;
        toolbar.sync(self);
        self.touch();
    }

    pub fn clearClipboard(self: *SlidesState) void {
        for (self.clipboard.items) |*e| e.deinit(self.a);
        self.clipboard.clearRetainingCapacity();
    }

    pub fn touch(self: *SlidesState) void {
        if (self.canvas) |c| c.invalidatePaint();
    }
};

pub fn editKey(comptime tag: []const u8, id: u32) u64 {
    return (@as(u64, std.hash.Crc32.hash(tag)) << 32) | id;
}

test {
    _ = @import("kit.zig");
    _ = @import("input.zig");
    _ = @import("text_edit.zig");
    _ = @import("overlay.zig");
    _ = @import("paint.zig");
    _ = @import("toolbar.zig");
    _ = @import("shell.zig");
}
