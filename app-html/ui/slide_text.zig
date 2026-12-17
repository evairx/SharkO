//! Small text for slide thumbnails: one line (`run`) or wrapped (`wrapped`).
//! Everything is in device pixels.
//!
//! Below `smooth_below` px the usual stem-snapped glyphs on whole-pixel pens
//! smear and lose their word spaces, so tiny text is drawn differently:
//! unsnapped glyphs at quarter-pixel pen positions, the bold face, a little
//! letter spacing, a minimum width for spaces and a minimum size.

const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;

/// Sizes under this use the smooth path.
pub const smooth_below: f32 = 10;
/// Sizes under this switch to the bold face so strokes stay visible.
pub const bold_below: f32 = 9;
/// Smallest size drawn, so a far-zoomed thumbnail still reads.
pub const min_size: f32 = 6;
/// Extra space after each glyph on the smooth path, as a share of the size.
pub const tracking: f32 = 0.04;
/// Smallest width of a space on the smooth path, as a share of the size.
pub const space_min: f32 = 0.36;

fn shown(size: f32) f32 {
    return @max(size, min_size);
}

fn advance(ts: *ui.Typesetter, g: u16, cp: u21, size: f32, smooth: bool) f32 {
    const adv = ts.font.advance(g, size);
    if (!smooth) return adv;
    if (cp == ' ') return @max(adv, space_min * size);
    return adv + tracking * size;
}

fn width(ts: *ui.Typesetter, text: []const u8, size: f32, smooth: bool) f32 {
    var total: f32 = 0;
    var it = (std.unicode.Utf8View.init(text) catch return 0).iterator();
    while (it.nextCodepoint()) |cp| total += advance(ts, ts.glyphIndex(cp), cp, size, smooth);
    return total;
}

fn draw(rr: *gpu.Renderer, ts: *ui.Typesetter, text: []const u8, x: f32, baseline: f32, size: f32, smooth: bool, col: gpu.Color, clip: [4]f32) void {
    var pen = x;
    var it = (std.unicode.Utf8View.init(text) catch return).iterator();
    while (it.nextCodepoint()) |cp| {
        const g = ts.glyphIndex(cp);
        if (smooth) {
            const whole = @floor(pen);
            const step: u8 = @intFromFloat(@floor((pen - whole) * @as(f32, @floatFromInt(ui.Typesetter.smooth_steps))));
            const cg = ts.cachedSmooth(rr, g, size, step);
            if (cg.w > 0) rr.glyphClipped(whole + cg.left, baseline + cg.top, cg.region, col, clip[0], clip[1], clip[2], clip[3]);
        } else {
            const cg = ts.cachedStyled(rr, g, size, false);
            if (cg.w > 0) rr.glyphClipped(@round(pen - cg.shift) + cg.left, baseline + cg.top, cg.region, col, clip[0], clip[1], clip[2], clip[3]);
        }
        pen += advance(ts, g, cp, size, smooth);
    }
}

/// Draws one line of glyphs on `baseline`, cropped to `clip` (x0, y0, x1, y1), all in device px.
pub fn run(rr: *gpu.Renderer, ts: *ui.Typesetter, text: []const u8, x: f32, baseline: f32, size: f32, col: gpu.Color, clip: [4]f32) void {
    const sz = shown(size);
    const smooth = sz < smooth_below;
    const prev = ts.face;
    if (sz < bold_below and prev == .regular) _ = ts.useWeight(700);
    defer ts.restoreFace(prev);
    draw(rr, ts, text, x, @round(baseline), sz, smooth, col, clip);
}

/// Draws `text` wrapped to `max_w` (device px) from the top-left (x, y).
pub fn wrapped(rr: *gpu.Renderer, ts: *ui.Typesetter, text: []const u8, x: f32, y: f32, max_w: f32, size: f32, line_h: f32, col: gpu.Color, clip: [4]f32) void {
    const sz = shown(size);
    const smooth = sz < smooth_below;
    const step_y = line_h * sz / @max(size, 0.01);
    const prev = ts.face;
    if (sz < bold_below and prev == .regular) _ = ts.useWeight(700);
    defer ts.restoreFace(prev);
    const ascent = ts.font.metrics(sz).ascent;
    var baseline = y + ascent;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var rest = line;
        while (true) {
            if (baseline - ascent > clip[3]) return;
            var cut = rest.len;
            if (width(ts, rest, sz, smooth) > max_w) {
                var good: usize = 0;
                var last_space: ?usize = null;
                var used: f32 = 0;
                var i: usize = 0;
                while (i < rest.len) {
                    const n = std.unicode.utf8ByteSequenceLength(rest[i]) catch 1;
                    const next = @min(rest.len, i + n);
                    const cp = std.unicode.utf8Decode(rest[i..next]) catch ' ';
                    used += advance(ts, ts.glyphIndex(cp), cp, sz, smooth);
                    if (used > max_w) break;
                    if (rest[i] == ' ') last_space = i;
                    good = next;
                    i = next;
                }
                cut = if (last_space) |sp| (if (sp > 0) sp else good) else good;
                if (cut == 0) cut = @min(rest.len, std.unicode.utf8ByteSequenceLength(rest[0]) catch 1);
            }
            draw(rr, ts, rest[0..cut], x, @round(baseline), sz, smooth, col, clip);
            baseline += step_y;
            rest = std.mem.trimLeft(u8, rest[cut..], " ");
            if (rest.len == 0) break;
        }
    }
}
