const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const model = motor.deck.model;
const sysfonts = @import("../doc/sysfonts.zig");
const fontpick = @import("../doc/fontpick.zig");
const state = @import("state.zig");
const SlidesState = state.SlidesState;

pub const Glyph = fontpick.Glyph;

pub const Face = struct {
    sys: ?sysfonts.FaceRef = null,
    weight: u16 = 400,
    italic: bool = false,
};

pub const Metrics = struct { ascent: f32, descent: f32 };

pub fn builtin(name: []const u8) bool {
    return name.len == 0 or std.ascii.eqlIgnoreCase(name, "Lato");
}

pub fn resolve(s: *SlidesState, st: *const model.RunStyle) Face {
    const out: Face = .{ .weight = if (st.bold) 700 else 400, .italic = st.italic };
    const name = st.font.slice();
    if (builtin(name) or !s.fonts.ready()) return out;
    const id = s.fonts.reg.find(name) orelse return out;
    var f = out;
    f.sys = s.fonts.face(id, st.bold, st.italic);
    return f;
}

pub fn advance(ts: *ui.Typesetter, face: Face, cp: u21, size: f32) f32 {
    if (face.sys) |ref| {
        const g = ref.font.glyphIndex(cp);
        if (g != 0) return ref.font.advance(g, size);
    }
    const prev = ts.useWeight(face.weight);
    defer ts.restoreFace(prev);
    return ts.charAdvance(cp, size);
}

pub fn metrics(ts: *ui.Typesetter, face: Face, size: f32) Metrics {
    if (face.sys) |ref| {
        const m = ref.font.metrics(size);
        return .{ .ascent = m.ascent, .descent = m.descent };
    }
    const prev = ts.useWeight(face.weight);
    defer ts.restoreFace(prev);
    const m = ts.font.metrics(size);
    return .{ .ascent = m.ascent, .descent = m.descent };
}

pub fn glyph(ts: *ui.Typesetter, rr: *gpu.Renderer, face: Face, cp: u21, size_px: f32) Glyph {
    if (face.sys) |ref| {
        const g = ref.font.glyphIndex(cp);
        if (g != 0) {
            const cg = ts.cachedFont(rr, ref.font, ref.font_id, g, size_px, ref.synthetic_italic);
            return .{
                .region = cg.region,
                .left = cg.left,
                .top = cg.top,
                .shift = cg.shift,
                .w = cg.w,
                .advance = ref.font.advance(g, size_px),
                .bold_dx = if (ref.synthetic_bold) @max(1, @round(size_px / 28)) else 0,
            };
        }
    }
    const prev = ts.useWeight(face.weight);
    defer ts.restoreFace(prev);
    const g = ts.glyphIndex(cp);
    const cg = ts.cachedStyled(rr, g, size_px, face.italic);
    return .{
        .region = cg.region,
        .left = cg.left,
        .top = cg.top,
        .shift = cg.shift,
        .w = cg.w,
        .advance = ts.font.advance(g, size_px),
    };
}
