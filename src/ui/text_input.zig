const std = @import("std");
const color = @import("color.zig");
const element = @import("element.zig");
const text_mod = @import("text.zig");
const lines_impl = @import("text_input/lines.zig");
const paint = @import("text_input/paint.zig");
const pointer = @import("text_input/pointer.zig");
const editing = @import("text_input/editing.zig");

pub const TextCallback = *const fn ([]const u8, ?*anyopaque) void;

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
        const lines = @max(@as(usize, self.min_rows), countWrappedLines(ts, self.buf.items, font_sz, wrap_w, true));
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
