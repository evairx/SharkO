const std = @import("std");
const color = @import("color.zig");
const element = @import("element.zig");
const text_mod = @import("text.zig");
const lines_impl = @import("text_input/lines.zig");
const paint = @import("text_input/paint.zig");
const pointer = @import("text_input/pointer.zig");
const editing = @import("text_input/editing.zig");
const gpu = @import("../renderer.zig");

pub const TextCallback = *const fn ([]const u8, ?*anyopaque) void;
/// Runs on Ctrl+V before the clipboard's text is pasted; true when it took
/// the paste itself (a picture or files), so no text is inserted.
pub const PasteCallback = *const fn (?*anyopaque) bool;

/// Inline atoms: a character of the Private Use Area from U+E000 to U+E0FF
/// stands for something the app draws in the text, such as a chip. The
/// input lays it out as one character `width` wide (caret, selection,
/// Backspace and arrows treat it as one letter) and `paint` draws it.
pub const atom_first: u21 = 0xE000;
pub const atom_last: u21 = 0xE0FF;

pub fn atomIndex(cp: u21) ?u8 {
    if (cp < atom_first or cp > atom_last) return null;
    return @intCast(cp - atom_first);
}

pub const Atoms = struct {
    ctx: ?*anyopaque = null,
    /// The atom's width in logical px at `font_sz`.
    width: *const fn (ctx: ?*anyopaque, ts: *text_mod.Typesetter, index: u8, font_sz: f32) f32,
    /// Draws the atom: its box in device px (x, top of the line, width,
    /// line height), the text size (logical px), the scale and the clip
    /// rectangle.
    paint: *const fn (ctx: ?*anyopaque, rr: *gpu.Renderer, ts: *text_mod.Typesetter, index: u8, x: f32, y: f32, w: f32, h: f32, font_sz: f32, k: f32, clip: [4]f32) void,
};

pub const LineSpan = struct {
    start: usize,
    end: usize,
    width: f32,
};

pub const max_water_ripples = 16;
pub const water_ripple_duration_ns: i64 = 750 * std.time.ns_per_ms;

const LetterRipple = struct {
    byte_idx: usize = 0,
    spawn_ns: i64 = 0,
    seed: f32 = 0,
    active: bool = false,
};

pub const default_scrollbar_color = color.Rgba{ .r = 58.0 / 255.0, .g = 58.0 / 255.0, .b = 58.0 / 255.0, .a = 1.0 };
const scrollbar_gutter: f32 = 6.0;
pub const scrollbar_width: f32 = 4.0;
pub const scroll_eps: f32 = 0.75;

pub const InputState = struct {
    a: std.mem.Allocator,
    buf: std.ArrayListUnmanaged(u8) = .{},
    caret: usize = 0,
    anchor: usize = 0,
    caret_eol: bool = false,
    placeholder: []const u8 = "",
    multiline: bool = true,
    min_rows: u16 = 1,
    atoms: ?Atoms = null,
    submit_on_enter: bool = true,
    focused: bool = false,
    underwater_effect: bool = false,
    ripples: [max_water_ripples]LetterRipple = [_]LetterRipple{.{}} ** max_water_ripples,
    ripple_head: usize = 0,
    ripple_seq: u32 = 0,
    last_ripple_ns: i64 = 0,

    scroll_y: f32 = 0,
    scrollbar_dragging: bool = false,
    scrollbar_drag_offset: f32 = 0,

    on_change: ?TextCallback = null,
    change_ctx: ?*anyopaque = null,
    on_submit: ?TextCallback = null,
    submit_ctx: ?*anyopaque = null,
    on_paste: ?PasteCallback = null,
    paste_ctx: ?*anyopaque = null,

    lines: std.ArrayListUnmanaged(LineSpan) = .{},

    pub fn create(a: std.mem.Allocator) !*InputState {
        const st = try a.create(InputState);
        st.* = .{ .a = a };
        return st;
    }

    pub fn deinit(self: *InputState) void {
        self.buf.deinit(self.a);
        self.lines.deinit(self.a);
    }

    pub fn getValue(self: *const InputState) []const u8 {
        return self.buf.items;
    }

    pub fn setValue(self: *InputState, s: []const u8) void {
        self.buf.clearRetainingCapacity();
        self.buf.appendSlice(self.a, s) catch {};
        self.caret = self.buf.items.len;
        self.anchor = self.caret;
        self.caret_eol = false;
        self.scroll_y = 0;
        for (&self.ripples) |*rp| rp.active = false;
    }

    pub fn hasSelection(self: *const InputState) bool {
        return self.caret != self.anchor;
    }

    pub fn selStart(self: *const InputState) usize {
        return @min(self.caret, self.anchor);
    }

    pub fn selEnd(self: *const InputState) usize {
        return @max(self.caret, self.anchor);
    }

    pub const deleteSelection = editing.deleteSelection;
    pub const insertSlice = editing.insertSlice;
    pub const spawnRipple = editing.spawnRipple;
    pub const notifyChange = editing.notifyChange;
    pub const handleEvent = editing.handleEvent;
    pub const moveVertical = editing.moveVertical;

    /// The advance of one character, an atom's width for an atom.
    pub fn advance(self: *const InputState, ts: *text_mod.Typesetter, cp: u21, font_sz: f32) f32 {
        if (self.atoms) |at| {
            if (atomIndex(cp)) |i| return at.width(at.ctx, ts, i, font_sz);
        }
        return ts.charAdvance(cp, font_sz);
    }

    /// The width of a piece of the text, atoms included.
    pub fn textWidth(self: *const InputState, ts: *text_mod.Typesetter, s: []const u8, font_sz: f32) f32 {
        const at = self.atoms orelse return ts.width(s, font_sz);
        var total: f32 = 0;
        var run: usize = 0;
        var i: usize = 0;
        while (i < s.len) {
            const len = @min(std.unicode.utf8ByteSequenceLength(s[i]) catch 1, s.len - i);
            const cp = std.unicode.utf8Decode(s[i .. i + len]) catch 0xFFFD;
            if (atomIndex(cp)) |idx| {
                if (i > run) total += ts.width(s[run..i], font_sz);
                total += at.width(at.ctx, ts, idx, font_sz);
                run = i + len;
            }
            i += len;
        }
        if (run < s.len) total += ts.width(s[run..], font_sz);
        return total;
    }

    pub fn wrapWidth(self: *const InputState, inner_w: f32) f32 {
        return if (self.multiline) @max(1, inner_w - scrollbar_gutter) else @max(1, inner_w);
    }

    pub fn lineHeightFor(ts: *text_mod.Typesetter, e: *const element.Element) f32 {
        const font_sz = if (e.used_size > 0) e.used_size else 16;
        return switch (e.line_height.kind) {
            .normal => safeLineHeight(ts, font_sz),
            .mult => @max(1, font_sz * e.line_height.v),
            .px => @max(1, e.line_height.v),
        };
    }

    pub fn currentInnerMetrics(self: *const InputState, e: *const element.Element) struct {
        origin_x: f32,
        origin_y: f32,
        inner_w: f32,
        inner_h: f32,
        wrap_w: f32,
    } {
        const box = e.node.getRect();
        const st = &e.node.style;
        const pad_l = st.padding.left + st.border.left;
        const pad_t = st.padding.top + st.border.top;
        const inner_w = @max(1, box.w - pad_l - st.padding.right - st.border.right);
        const inner_h = @max(1, box.h - pad_t - st.padding.bottom - st.border.bottom);
        return .{
            .origin_x = box.x + pad_l,
            .origin_y = box.y + pad_t,
            .inner_w = inner_w,
            .inner_h = inner_h,
            .wrap_w = self.wrapWidth(inner_w),
        };
    }

    pub fn autoGrowHeight(self: *const InputState, ts: *text_mod.Typesetter, e: *const element.Element, wrap_w: f32) f32 {
        const font_sz = if (e.used_size > 0) e.used_size else 16;
        const lh = lineHeightFor(ts, e);
        const lines = @max(@as(usize, self.min_rows), countWrappedLines(self, ts, self.buf.items, font_sz, wrap_w, true));
        const st = &e.node.style;
        var h = @as(f32, @floatFromInt(lines)) * lh + st.padding.sum(1) + st.border.sum(1);
        if (st.min_height.unit == .px) h = @max(h, st.min_height.v);
        if (st.max_height.unit == .px) h = @min(h, st.max_height.v);
        return h;
    }

    pub fn ensureCaretVisible(self: *InputState, ts: *text_mod.Typesetter, e: *const element.Element) void {
        const m = self.currentInnerMetrics(e);
        const font_sz = if (e.used_size > 0) e.used_size else 16;
        const lh = lineHeightFor(ts, e);
        self.buildLines(ts, self.buf.items, font_sz, m.wrap_w);

        const total_h = @as(f32, @floatFromInt(@max(@as(usize, 1), self.lines.items.len))) * lh;
        const max_scroll = @max(0, total_h - m.inner_h);
        if (max_scroll <= scroll_eps) {
            self.scroll_y = 0;
            return;
        }
        const line_idx: usize = if (self.buf.items.len == 0) 0 else self.caretToLine(self.caret).line;
        const caret_top = @as(f32, @floatFromInt(line_idx)) * lh;
        const caret_bot = caret_top + lh;
        if (caret_top < self.scroll_y) {
            self.scroll_y = caret_top;
        } else if (caret_bot > self.scroll_y + m.inner_h) {
            self.scroll_y = caret_bot - m.inner_h;
        }
        self.scroll_y = std.math.clamp(self.scroll_y, 0, max_scroll);
    }

    pub const safeLineHeight = pointer.safeLineHeight;
    pub const PointHit = pointer.PointHit;
    pub const pointToOffset = pointer.pointToOffset;
    pub const handlePointerDown = pointer.handlePointerDown;
    pub const handlePointerDrag = pointer.handlePointerDrag;
    pub const handlePointerUp = pointer.handlePointerUp;
    pub const handleWheel = pointer.handleWheel;
    pub const handleClick = pointer.handleClick;

    pub const measure = paint.measure;
    pub const draw = paint.draw;

    pub const buildLines = lines_impl.buildLines;
    pub const caretToLine = lines_impl.caretToLine;
    pub const offsetFromX = lines_impl.offsetFromX;
};

const countWrappedLines = lines_impl.countWrappedLines;
