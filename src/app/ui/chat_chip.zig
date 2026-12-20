//! A slide element shown inside a line of text, as a small rounded chip:
//! its icon (an SVG element shows its own drawing, small) and its label.
//! The message box draws it where the user put it, and the sent bubble
//! draws it in the same place, so the words read around it.

const std = @import("std");
const motor = @import("motor");
const chat_log = @import("chat_log.zig");
const chat_icons = @import("chat_icons.zig");
const ui = motor.ui;
const gpu = motor.renderer;

/// The character that stands for chip `i` in a text (Private Use Area).
pub fn atom(buf: *[4]u8, i: usize) []const u8 {
    const n = std.unicode.utf8Encode(ui.input_atom_first + @as(u21, @intCast(i)), buf) catch 0;
    return buf[0..n];
}

/// The chip number of a word that is one atom character, else null.
pub fn atomOf(word: []const u8) ?u8 {
    // U+E000..U+E0FF is EE 80 80 .. EE 83 BF in UTF-8.
    if (word.len != 3 or word[0] != 0xEE or word[1] & 0xC0 != 0x80 or word[2] & 0xC0 != 0x80) return null;
    const cp = std.unicode.utf8Decode(word) catch return null;
    return ui.inputAtomIndex(cp);
}

pub const Look = struct {
    kind: chat_log.RefKind,
    label: []const u8,
    /// The element's own SVG markup, for an SVG element.
    svg: []const u8 = "",
};

pub const Colors = struct {
    fill: u32,
    border: u32,
    text: u32,
};

const pad_l: f32 = 5;
const pad_r: f32 = 7;
const gap: f32 = 4;
const label_max_w: f32 = 120;

fn labelSize(size: f32) f32 {
    return size * 0.84;
}

fn iconSize(size: f32) f32 {
    return @round(size * 0.9);
}

/// The chip's height for text `size` (logical px).
pub fn height(size: f32) f32 {
    return @round(size * 1.3);
}

/// The chip's width for text `size` (logical px).
pub fn width(ts: *ui.Typesetter, label: []const u8, size: f32) f32 {
    const lw = @min(ts.width(label, labelSize(size)), label_max_w);
    return pad_l + iconSize(size) + gap + lw + pad_r;
}

fn premul(argb: u32, mul: f32) gpu.Color {
    const a = @as(f32, @floatFromInt((argb >> 24) & 0xFF)) / 255 * std.math.clamp(mul, 0, 1);
    return .{
        .r = @as(f32, @floatFromInt((argb >> 16) & 0xFF)) / 255 * a,
        .g = @as(f32, @floatFromInt((argb >> 8) & 0xFF)) / 255 * a,
        .b = @as(f32, @floatFromInt(argb & 0xFF)) / 255 * a,
        .a = a,
    };
}

/// Draws the chip in the box of one character `w` wide on a line: `x` and
/// `y` its top left, `line_h` the line's height, all device px; `size` is
/// the text size in logical px and `k` the scale.
pub fn paint(rr: *gpu.Renderer, ts: *ui.Typesetter, icons: *chat_icons.Cache, look: Look, x: f32, y: f32, w: f32, line_h: f32, size: f32, k: f32, clip: [4]f32, colors: Colors, mul: f32) void {
    const h = height(size) * k;
    const top = @round(y + (line_h - h) / 2);
    const cw = w - 2 * k;
    if (x >= clip[2] or x + cw <= clip[0] or top >= clip[3] or top + h <= clip[1]) return;
    const r = 6 * k;
    rr.rectRounded(x + k, top, cw, h, .{ .tl = r, .tr = r, .br = r, .bl = r }, k, premul(colors.fill, mul), premul(colors.border, mul));

    const ic = iconSize(size) * k;
    const ix = x + k + pad_l * k;
    const iy = @round(top + (h - ic) / 2);
    const img = if (look.kind == .svg and look.svg.len > 0)
        icons.getMarkup(rr, look.svg, ic, colors.text) orelse icons.get(rr, .vector, ic, colors.text)
    else
        icons.get(rr, chat_icons.forRef(look.kind), ic, colors.text);
    if (img) |im| rr.drawImageClippedAlpha(ix, iy, ic, ic, im, clip[0], clip[1], clip[2], clip[3], std.math.clamp(mul, 0, 1));

    const ls = labelSize(size) * k;
    const lx = ix + ic + gap * k;
    const fm = ts.font.metrics(ls);
    const nat = fm.ascent + fm.descent + fm.line_gap;
    const baseline = @round(top + (h - nat) / 2 + fm.ascent);
    const right = @min(clip[2], x + k + cw - pad_r * k + 2 * k);
    _ = ts.drawRunClipped(rr, look.label, ls, lx, baseline, premul(colors.text, mul), clip[0], clip[1], right, clip[3]);
}

test "atoms round trip" {
    var buf: [4]u8 = undefined;
    const s = atom(&buf, 3);
    try std.testing.expectEqual(@as(?u8, 3), atomOf(s));
    try std.testing.expectEqual(@as(?u8, null), atomOf("abc"));
    try std.testing.expectEqual(@as(?u8, null), atomOf("año"));
    try std.testing.expectEqual(@as(?u8, null), atomOf("€"));
}
