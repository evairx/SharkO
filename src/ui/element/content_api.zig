const color = @import("../color.zig");
const media_elem = @import("../media_elem.zig");
const text_input = @import("../text_input.zig");
const element = @import("../element.zig");
const Element = element.Element;
const hexColor = element.hexColor;

pub fn placeholder(self: *Element, s: []const u8) *Element {
    if (self.input_state) |is| {
        is.placeholder = s;
        self.invalidatePaint();
    }
    return self;
}

pub fn placeholderColorHex(self: *Element, hex: u32) *Element {
    return self.with(.{ .placeholder_color = hexColor(hex) });
}

pub fn placeholderColor(self: *Element, c: color.Rgba) *Element {
    return self.with(.{ .placeholder_color = c });
}

pub fn multiline(self: *Element, on: bool) *Element {
    if (self.input_state) |is| {
        is.multiline = on;
        self.markLayoutDirty();
        self.invalidatePaint();
    }
    return self;
}

pub fn rows(self: *Element, n: u16) *Element {
    if (self.input_state) |is| {
        is.min_rows = @max(1, n);
        self.markLayoutDirty();
        self.invalidatePaint();
    }
    return self;
}

pub fn submitOnEnter(self: *Element, on: bool) *Element {
    if (self.input_state) |is| {
        is.submit_on_enter = on;
    }
    return self;
}

pub fn value(self: *Element, s: []const u8) *Element {
    if (self.input_state) |is| {
        is.setValue(s);
        self.markLayoutDirty();
        self.invalidatePaint();
    }
    return self;
}

/// Lets the app draw inline atoms (Private Use characters) in the text.
pub fn atoms(self: *Element, at: ?text_input.Atoms) *Element {
    if (self.input_state) |is| {
        is.atoms = at;
        self.markLayoutDirty();
        self.invalidatePaint();
    }
    return self;
}

/// Types `s` at the caret as if the user had, replacing any selection,
/// and reports the change.
pub fn insertText(self: *Element, s: []const u8) void {
    const is = self.input_state orelse return;
    if (!is.insertSlice(s)) return;
    is.notifyChange();
    self.markLayoutDirty();
    self.invalidatePaint();
}

/// The caret's byte offset, or null for an element without text input.
pub fn caretOffset(self: *const Element) ?usize {
    const is = self.input_state orelse return null;
    return is.caret;
}

pub fn getValue(self: *const Element) []const u8 {
    if (self.input_state) |is| return is.getValue();
    return self.text;
}

pub fn setImageSource(self: *Element, source: []const u8) !void {
    const state = self.media_state orelse return error.NotMediaElement;
    const size_changed = try state.setSource(source);
    if (size_changed) self.markLayoutDirty();
    self.invalidatePaint();
}

pub fn setImageThumbnail(self: *Element, source: []const u8, side: u32) !void {
    const state = self.media_state orelse return error.NotMediaElement;
    const size_changed = try state.setThumbnail(source, side);
    if (size_changed) self.markLayoutDirty();
    self.invalidatePaint();
}

pub fn setImagePrepared(self: *Element, prepared: *media_elem.Prepared) !void {
    const state = self.media_state orelse return error.NotMediaElement;
    if (state.adopt(prepared)) self.markLayoutDirty();
    self.invalidatePaint();
}

pub fn moveImageFrom(self: *Element, src: *Element) !void {
    const state = self.media_state orelse return error.NotMediaElement;
    const from = src.media_state orelse return error.NotMediaElement;
    if (state == from) return;
    if (state.takeFrom(from)) self.markLayoutDirty();
    self.invalidatePaint();
    src.markLayoutDirty();
    src.invalidatePaint();
}

pub fn on_change_fn(self: *Element, f: text_input.TextCallback, ctx: ?*anyopaque) *Element {
    if (self.input_state) |is| {
        is.on_change = f;
        is.change_ctx = ctx;
    }
    return self;
}

pub fn on_paste_fn(self: *Element, f: text_input.PasteCallback, ctx: ?*anyopaque) *Element {
    if (self.input_state) |is| {
        is.on_paste = f;
        is.paste_ctx = ctx;
    }
    return self;
}

pub fn on_submit_fn(self: *Element, f: text_input.TextCallback, ctx: ?*anyopaque) *Element {
    if (self.input_state) |is| {
        is.on_submit = f;
        is.submit_ctx = ctx;
    }
    return self;
}
