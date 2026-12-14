//! Text typesetting: measure, wrap and draw with one font family in up to three weights
//! (400, 700, 900), caching glyph bitmaps in the renderer's atlas and quads per element.
const std = @import("std");
const font_mod = @import("../font.zig");
const gpu = @import("../renderer.zig");
const layout = @import("../layout.zig");
const element = @import("element.zig");
const color = @import("color.zig");
const interact = @import("interact.zig");

pub const Span = struct { start: usize, end: usize, w: f32 };

const GlyphKey = struct { g: u16, size_bits: u32, bin: u8, face: u8 };

fn glyphKey(g: u16, size: f32, bin: u8, face: u8) GlyphKey {
    return .{ .g = g, .size_bits = @bitCast(size), .bin = bin, .face = face };
}

/// Glyphs are rasterized at this many horizontal sub-pixel offsets, so letters keep the font's
/// spacing instead of each snapping to a whole pixel.
const subpixel_bins = 4;

/// Splits a pen position into the whole pixel a glyph is drawn at and its sub-pixel bin.
fn penSplit(pen: f32) struct { x: f32, bin: u8 } {
    const whole = @floor(pen);
    const b: i32 = @intFromFloat(@round((pen - whole) * subpixel_bins));
    if (b >= subpixel_bins) return .{ .x = whole + 1, .bin = 0 };
    return .{ .x = whole, .bin = @intCast(b) };
}

/// Coverage curve applied to glyph bitmaps: a mild gamma lift keeps thin strokes of small text
/// solid instead of washed out.
const coverage_gamma: f32 = 1.25;
const coverage_lut: [256]u8 = blk: {
    @setEvalBranchQuota(100_000);
    var t: [256]u8 = undefined;
    for (0..256) |i| {
        const v = @as(f32, @floatFromInt(i)) / 255.0;
        t[i] = @intFromFloat(@round(std.math.pow(f32, v, 1.0 / coverage_gamma) * 255.0));
    }
    break :blk t;
};

const CachedGlyph = struct {
    region: gpu.AtlasRegion = .{},
    left: f32 = 0,
    top: f32 = 0,
    w: i32 = 0,
    h: i32 = 0,
    atlas_version: i32 = 0,
};

/// Faces of the family by weight; a missing weight falls back to the regular face.
pub const Face = enum(u8) { regular = 0, bold = 1, black = 2 };

pub fn faceForWeight(weight: u16) Face {
    if (weight >= 800) return .black;
    if (weight >= 600) return .bold;
    return .regular;
}

pub const Typesetter = struct {
    a: std.mem.Allocator,
    /// The face measuring and drawing use now: the regular one, except while an element in
    /// another weight is measured or drawn.
    font: *font_mod.Font,
    faces: [3]?*font_mod.Font = .{ null, null, null },
    face: Face = .regular,
    ascii: [3][128]u16 = [_][128]u16{[_]u16{0} ** 128} ** 3,
    ascii_ok: [3][128]bool = [_][128]bool{[_]bool{false} ** 128} ** 3,
    glyphs: std.AutoHashMapUnmanaged(GlyphKey, CachedGlyph) = .{},
    lines: std.ArrayListUnmanaged(Span) = .{},
    scratch: std.ArrayListUnmanaged(usize) = .{},

    wraps: i32 = 0,
    rasterized: i32 = 0,

    pub fn init(a: std.mem.Allocator, f: *font_mod.Font) Typesetter {
        return .{ .a = a, .font = f, .faces = .{ f, null, null } };
    }

    /// Adds the bold (700) or black (900) face of the family.
    pub fn setFace(self: *Typesetter, face: Face, f: *font_mod.Font) void {
        self.faces[@intFromEnum(face)] = f;
    }

    /// Switches to the face of `weight` and returns the face to restore afterwards.
    pub fn useWeight(self: *Typesetter, weight: u16) Face {
        const prev = self.face;
        var face = faceForWeight(weight);
        if (self.faces[@intFromEnum(face)] == null) face = .regular;
        self.face = face;
        self.font = self.faces[@intFromEnum(face)].?;
        return prev;
    }

    pub fn restoreFace(self: *Typesetter, face: Face) void {
        self.face = face;
        self.font = self.faces[@intFromEnum(face)].?;
    }
    pub fn deinit(self: *Typesetter) void {
        self.glyphs.deinit(self.a);
        self.lines.deinit(self.a);
        self.scratch.deinit(self.a);
    }

    fn glyphIndex(self: *Typesetter, r: u21) u16 {
        if (r < 128) {
            const i: usize = @intCast(r);
            const f = @intFromEnum(self.face);
            if (self.ascii_ok[f][i]) return self.ascii[f][i];
            const g = self.font.glyphIndex(r);
            self.ascii[f][i] = g;
            self.ascii_ok[f][i] = true;
            return g;
        }
        return self.font.glyphIndex(r);
    }

    pub fn charAdvance(self: *Typesetter, cp: u21, size: f32) f32 {
        return self.font.advance(self.glyphIndex(cp), size);
    }

    pub fn width(self: *Typesetter, s: []const u8, size: f32) f32 {
        var w: f32 = 0;
        var view = std.unicode.Utf8View.init(s) catch return 0;
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            w += self.font.advance(self.glyphIndex(cp), size);
        }
        return w;
    }

    pub fn lineHeight(self: *Typesetter, size: f32) f32 {
        const m = self.font.metrics(size);
        return m.ascent + m.descent + m.line_gap;
    }

    /// Splits the element's text into measured words. Collapses runs of
    /// spaces and starts a new line at '\n'.
    pub fn prepare(self: *Typesetter, e: *element.Element) void {
        const prev = self.useWeight(e.used_weight);
        defer self.restoreFace(prev);
        e.text_cache.invalidate();
        e.measured = false;
        const a = self.a;
        for (e.words.items) |w| a.free(w.s);
        e.words.clearRetainingCapacity();

        const size = e.used_size;
        var para_index: usize = 0;
        var start: usize = 0;
        const text = e.text;
        var i: usize = 0;
        while (i <= text.len) : (i += 1) {
            const at_end = i == text.len;
            if (at_end or text[i] == '\n') {
                const para = text[start..i];
                var fields = std.mem.tokenizeAny(u8, para, " \t\r");
                var first = true;
                while (fields.next()) |f| {
                    const owned = a.dupe(u8, f) catch continue;
                    e.words.append(a, .{ .s = owned, .w = self.width(f, size), .para = para_index > 0 and first }) catch {
                        a.free(owned);
                        continue;
                    };
                    first = false;
                }
                if (first and para_index > 0) {
                    const owned = a.dupe(u8, "") catch continue;
                    e.words.append(a, .{ .s = owned, .w = 0, .para = true }) catch {
                        a.free(owned);
                        continue;
                    };
                }
                para_index += 1;
                start = i + 1;
            }
        }

        const space = self.width(" ", size);
        var widest: f32 = 0;
        var line_w: f32 = 0;
        var longest_word: f32 = 0;
        var lines: i32 = 0;
        for (e.words.items, 0..) |wd, k| {
            longest_word = @max(longest_word, wd.w);
            if (k == 0 or wd.para) {
                if (k > 0) {
                    widest = @max(widest, line_w);
                    line_w = 0;
                }
                lines += 1;
            }
            if (line_w > 0) line_w += space;
            line_w += wd.w;
        }
        e.space_w = space;
        e.min_w = longest_word;
        e.has_break = std.mem.indexOfScalar(u8, text, '\n') != null;
        e.nat_w = @max(widest, line_w);
        e.nat_h = @as(f32, @floatFromInt(lines)) * self.lineHeight(size);
        e.single_word = e.words.items.len == 1;
        e.measured = true;
    }

    pub fn updateTextOwned(self: *Typesetter, e: *element.Element, new_owned: []u8) element.Change {
        if (std.mem.eql(u8, e.text, new_owned)) {
            e.a.free(new_owned);
            return .{};
        }
        const old_nat_w = e.nat_w;
        const old_nat_h = e.nat_h;
        const old_single = e.single_word;
        e.prev_nat_w = old_nat_w;
        e.replaceTextSlice(new_owned);
        e.invalidatePaint();
        self.prepare(e);

        const st = &e.node.style;
        if (st.width.unit != .auto and st.height.unit != .auto) {
            return .{ .paint = true };
        }
        if (e.node.hasLayout()) {
            if (old_single and e.single_word and e.nat_w == old_nat_w) {
                return .{ .paint = true };
            }
            const sz = e.node.getSize();
            if (sz.w > 0 and sz.h > 0) {
                const pb_w = st.padding.sum(0) + st.border.sum(0);
                const pb_h = st.padding.sum(1) + st.border.sum(1);
                const old_cw = @max(0, sz.w - pb_w);
                if (self.sameTextSize(e, st, sz.w, sz.h, old_cw, pb_w, pb_h, old_nat_w, old_nat_h)) {
                    return .{ .paint = true };
                }
            }
        }
        e.markLayoutDirty();
        return .{ .layout = true };
    }

    pub fn updateTextSlice(self: *Typesetter, e: *element.Element, new_text: []const u8) element.Change {
        if (std.mem.eql(u8, e.text, new_text)) return .{};
        const duped = e.a.dupe(u8, new_text) catch return .{};
        return self.updateTextOwned(e, duped);
    }

    fn sameTextSize(self: *Typesetter, e: *element.Element, st: *const layout.Style, old_w: f32, old_h: f32, old_cw: f32, pb_w: f32, pb_h: f32, old_nat_w: f32, old_nat_h: f32) bool {
        const fixed_w = st.width.unit != .auto;
        const in_block = e.parent != null and e.parent.?.node.style.display == .block and st.display != .@"inline" and st.width.unit == .auto;
        const in_stretch_flex_col = e.parent != null and
            e.parent.?.node.style.display == .flex and
            e.parent.?.node.style.direction == .column and
            st.width.unit == .auto and
            (st.align_self == .stretch or
                (st.align_self == .default and
                    (e.parent.?.node.style.align_items == .default or e.parent.?.node.style.align_items == .stretch)));

        if (fixed_w or (in_block and e.parent.?.hasDefiniteWidth()) or (in_stretch_flex_col and e.parent.?.hasDefiniteWidth())) {
            const sz = self.measureElem(e, layout.Opt.some(old_cw), .{}, layout.Space.definite(old_cw));
            return sz.h + pb_h == old_h;
        }
        if (in_block) {
            if (e.nat_w == old_nat_w or (old_nat_w < old_cw and e.nat_w <= old_cw)) {
                const sz = self.measureElem(e, layout.Opt.some(old_cw), .{}, layout.Space.definite(old_cw));
                return sz.h + pb_h == old_h;
            }
            return false;
        }
        const sz = self.measureElem(e, .{}, .{}, .{ .kind = .max_content });
        if (sz.w + pb_w != old_w) return false;
        if (sz.h + pb_h == old_h) return true;
        const in_stretch_flex_row = e.parent != null and
            e.parent.?.node.style.display == .flex and
            e.parent.?.node.style.direction == .row and
            st.height.unit == .auto and
            (st.align_self == .stretch or
                (st.align_self == .default and
                    (e.parent.?.node.style.align_items == .default or e.parent.?.node.style.align_items == .stretch)));
        return in_stretch_flex_row and sz.h == old_nat_h and sz.h + pb_h <= old_h;
    }

    pub fn wrapInto(self: *Typesetter, dst: *std.ArrayListUnmanaged(Span), words: []const element.Element.Word, space: f32, max_w: f32) void {
        dst.clearRetainingCapacity();
        if (words.len == 0) return;
        var cur = Span{ .start = 0, .end = 0, .w = 0 };
        for (words, 0..) |wd, i| {
            if (i > cur.start and (wd.para or cur.w + space + wd.w > max_w)) {
                dst.append(self.a, cur) catch {};
                cur = .{ .start = i, .end = i, .w = 0 };
            }
            if (cur.end > cur.start) cur.w += space;
            cur.w += wd.w;
            cur.end = i + 1;
        }
        dst.append(self.a, cur) catch {};
    }

    pub fn countLines(self: *Typesetter, words: []const element.Element.Word, space: f32, max_w: f32) i32 {
        _ = self;
        if (words.len == 0) return 0;
        var lines: i32 = 1;
        var start: usize = 0;
        var end: usize = 0;
        var line_w: f32 = 0;
        for (words, 0..) |wd, i| {
            if (i > start and (wd.para or line_w + space + wd.w > max_w)) {
                lines += 1;
                start = i;
                end = i;
                line_w = 0;
            }
            if (end > start) line_w += space;
            line_w += wd.w;
            end = i + 1;
        }
        return lines;
    }

    pub fn measureElem(self: *Typesetter, e_opt: ?*element.Element, known_w: layout.Opt, known_h: layout.Opt, avail_w: layout.Space) layout.Size {
        const e = e_opt orelse return .{ .w = known_w.v, .h = known_h.v };
        const prev = self.useWeight(e.used_weight);
        defer self.restoreFace(prev);
        var w = known_w.v;
        if (!known_w.ok) {
            switch (avail_w.kind) {
                .min_content => w = e.min_w,
                .max_content => w = e.nat_w,
                .definite => w = @min(avail_w.v, e.nat_w),
            }
            w = @max(w, e.min_w);
        }
        var h = known_h.v;
        if (!known_h.ok) {
            if (e.words.items.len <= 1 or (!e.has_break and w >= e.nat_w)) {
                h = e.nat_h;
            } else {
                self.wraps += 1;
                h = @as(f32, @floatFromInt(self.countLines(e.words.items, e.space_w, w))) * self.lineHeight(e.used_size);
            }
        }
        return .{ .w = w, .h = h };
    }

    /// Draws a text element's lines inside its box, caching quads per element.
    pub fn draw(self: *Typesetter, rr: *gpu.Renderer, e: *element.Element, s: f32, xf: interact.Xform) void {
        const prev = self.useWeight(e.used_weight);
        defer self.restoreFace(prev);
        const key = element.TextKey{
            .box = e.node.getRect(),
            .scale = s,
            .xf_k = xf.k,
            .xf_tx = xf.tx,
            .xf_ty = xf.ty,
            .atlas = rr.atlasGeneration(),
            .col = e.used_color.premul(),
            .alpha = rr.alpha_mul,
        };
        if (e.text_cache.hit(key)) {
            rr.replay(e.text_cache.quads.items);
            return;
        }
        const m = rr.mark();
        e.paint_runs += 1;
        self.drawLines(rr, e, s, xf);
        if (rr.atlasGeneration() == key.atlas) {
            rr.since(m, &e.text_cache.quads);
            e.text_cache.key = key;
            e.text_cache.ok = true;
        } else {
            e.text_cache.invalidate();
        }
    }

    fn drawLines(self: *Typesetter, rr: *gpu.Renderer, e: *element.Element, s: f32, xf: interact.Xform) void {
        const box = e.node.getRect();
        const st = &e.node.style;
        const pad_l = st.padding.left + st.border.left;
        const pad_t = st.padding.top + st.border.top;
        const pb_w = pad_l + st.padding.right + st.border.right;
        self.wrapInto(&self.lines, e.words.items, e.space_w, @max(0, box.w - pb_w) + 1);

        const k = xf.k * s;
        const x0 = (xf.k * (box.x + pad_l) + xf.tx) * s;
        const y0 = (xf.k * (box.y + pad_t) + xf.ty) * s;
        const size = e.used_size * k;
        const ascent = self.font.metrics(size).ascent;
        const line_h = self.lineHeight(e.used_size) * k;
        const space = self.width(" ", size);
        const col = e.used_color.premul();

        for (self.lines.items, 0..) |l, li| {
            const baseline = roundf(y0 + @as(f32, @floatFromInt(li)) * line_h + ascent);
            var pen = x0;
            var wi = l.start;
            while (wi < l.end) : (wi += 1) {
                if (wi > l.start) pen += space;
                pen = self.drawRun(rr, pen, baseline, size, col, e.words.items[wi].s);
            }
        }
    }

    /// Draws a single UTF-8 line at device position `(x, y)` (top-left of line box).
    pub fn drawLine(self: *Typesetter, rr: *gpu.Renderer, s: []const u8, font_sz: f32, x: f32, y: f32, k: f32, col: gpu.Color) void {
        if (s.len == 0) return;
        const size = font_sz * k;
        const ascent = self.font.metrics(size).ascent;
        const baseline = roundf(y + ascent);
        _ = self.drawRun(rr, x, baseline, size, col, s);
    }

    /// Draws a single UTF-8 line inside a CSS line box of logical height `line_h_log`
    /// with half-leading, clipped to device rect `[cx0, cy0, cx1, cy1]`.
    pub fn drawLineClipped(
        self: *Typesetter,
        rr: *gpu.Renderer,
        s: []const u8,
        font_sz: f32,
        line_h_log: f32,
        x: f32,
        y: f32,
        k: f32,
        col: gpu.Color,
        cx0: f32,
        cy0: f32,
        cx1: f32,
        cy1: f32,
    ) void {
        if (s.len == 0) return;
        const size = font_sz * k;
        const m = self.font.metrics(size);
        const nat_lh = m.ascent + m.descent + m.line_gap;
        const half_lead = @max(0, (line_h_log * k - nat_lh) * 0.5);
        const baseline = roundf(y + half_lead + m.ascent);
        var pen = x;
        var view = std.unicode.Utf8View.init(s) catch return;
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            const g = self.glyphIndex(cp);
            const at = penSplit(pen);
            const cg = self.cached(rr, g, size, at.bin);
            if (cg.w > 0) rr.glyphClipped(at.x + cg.left, baseline + cg.top, cg.region, col, cx0, cy0, cx1, cy1);
            pen += self.font.advance(g, size);
        }
    }

    fn drawRun(self: *Typesetter, rr: *gpu.Renderer, pen_in: f32, baseline: f32, size: f32, col: gpu.Color, s: []const u8) f32 {
        var pen = pen_in;
        var view = std.unicode.Utf8View.init(s) catch return pen;
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            const g = self.glyphIndex(cp);
            const at = penSplit(pen);
            const cg = self.cached(rr, g, size, at.bin);
            if (cg.w > 0) rr.glyph(at.x + cg.left, baseline + cg.top, cg.region, col);
            pen += self.font.advance(g, size);
        }
        return pen;
    }

    fn cached(self: *Typesetter, rr: *gpu.Renderer, g: u16, size: f32, bin: u8) CachedGlyph {
        const k = glyphKey(g, size, bin, @intFromEnum(self.face));
        if (self.glyphs.get(k)) |c| {
            if (c.w == 0 or c.atlas_version == rr.atlasGeneration()) return c;
        }
        const dx = @as(f32, @floatFromInt(bin)) / subpixel_bins;
        const bm = self.font.rasterizeShifted(self.a, g, size, dx) catch font_mod.Glyph{};
        for (bm.alpha) |*v| v.* = coverage_lut[v.*];
        defer if (bm.alpha.len > 0) self.a.free(bm.alpha);
        self.rasterized += 1;
        var c = CachedGlyph{ .left = @floatFromInt(bm.left), .top = @floatFromInt(bm.top) };
        if (bm.w > 0 and bm.h > 0) {
            if (rr.upload(@intCast(bm.w), @intCast(bm.h), bm.alpha)) |region| {
                c.region = region;
                c.w = @intCast(bm.w);
                c.h = @intCast(bm.h);
            }
            c.atlas_version = rr.atlasGeneration();
        }
        self.glyphs.put(self.a, k, c) catch {};
        return c;
    }
};

fn roundf(v: f32) f32 {
    return if (v < 0) -@trunc(-v + 0.5) else @trunc(v + 0.5);
}
