const std = @import("std");
const motor = @import("motor");
const sysfonts = @import("sysfonts.zig");
const fontpick = @import("fontpick.zig");
const app_view = @import("../view.zig");
const ui = motor.ui;
const gpu = motor.renderer;
const Fonts = fontpick.Fonts;

pub const list_h: f32 = 352;
const row_h: f32 = 30;
const name_size: f32 = 15;
const note_size: f32 = 12;
const head_size: f32 = 11;
const pad_x: f32 = 10;
const wheel_step: f32 = 90;
const loads_per_frame: u32 = 6;
const load_budget_ns: i64 = 8 * std.time.ns_per_ms;
const max_preview_loads: u32 = 240;

const name_color: u32 = 0xFFE8F4FA;
const muted_color: u32 = 0xFF8FB3CC;
const head_color: u32 = 0xFF6F98B8;
const current_bg: u32 = 0xFF1F5C8E;
const thumb_color: u32 = 0x8C8CB3D1;

pub const Kind = enum(u8) { lato, head_fav, head_all, family, loading, empty };

pub const Row = struct { kind: Kind, id: u16 = 0 };

const Clip = struct { x0: f32, y0: f32, x1: f32, y1: f32 };

fn matches(name: []const u8, q: []const u8) bool {
    return q.len == 0 or std.ascii.indexOfIgnoreCase(name, q) != null;
}

pub fn rebuild(fonts: *Fonts) void {
    const a = fonts.a;
    fonts.rows.clearRetainingCapacity();
    const q = fonts.queryText();
    if (matches("Lato", q)) fonts.rows.append(a, .{ .kind = .lato }) catch return;
    if (!fonts.ready()) {
        fonts.rows.append(a, .{ .kind = .loading }) catch {};
        return;
    }
    var head = false;
    for (sysfonts.favorites) |name| {
        const id = fonts.reg.find(name) orelse continue;
        if (!matches(fonts.reg.idName(id) orelse continue, q)) continue;
        if (!head) {
            fonts.rows.append(a, .{ .kind = .head_fav }) catch return;
            head = true;
        }
        fonts.rows.append(a, .{ .kind = .family, .id = id }) catch return;
    }
    fonts.reg.filter(q, &fonts.matches);
    if (fonts.matches.items.len > 0) {
        fonts.rows.ensureUnusedCapacity(a, fonts.matches.items.len + 1) catch return;
        fonts.rows.appendAssumeCapacity(.{ .kind = .head_all });
        for (fonts.matches.items) |id| fonts.rows.appendAssumeCapacity(.{ .kind = .family, .id = id });
    }
    if (fonts.rows.items.len == 0) fonts.rows.append(a, .{ .kind = .empty }) catch {};
}

fn fontValue(row: Row) ?u14 {
    return switch (row.kind) {
        .lato => 0,
        .family => if (row.id <= std.math.maxInt(u14)) @intCast(row.id) else null,
        else => null,
    };
}

fn isCurrent(fonts: *Fonts, row: Row) bool {
    const v = fontValue(row) orelse return false;
    return v == fonts.current.font;
}

fn rowAt(fonts: *Fonts, y: f32) ?usize {
    const v = y + fonts.scroll;
    if (v < 0) return null;
    const i: usize = @intFromFloat(@floor(v / row_h));
    return if (i < fonts.rows.items.len) i else null;
}

fn maxScroll(fonts: *Fonts) f32 {
    const total = @as(f32, @floatFromInt(fonts.rows.items.len)) * row_h;
    const view = if (fonts.view_h > 0) fonts.view_h else list_h;
    return @max(0, total - view);
}

pub fn scrollToCurrent(fonts: *Fonts) void {
    fonts.scroll = 0;
    for (fonts.rows.items, 0..) |row, i| {
        if (!isCurrent(fonts, row)) continue;
        const top = @as(f32, @floatFromInt(i)) * row_h;
        fonts.scroll = std.math.clamp(top - (list_h - row_h) / 2, 0, maxScroll(fonts));
        return;
    }
}

pub fn firstChoice(fonts: *Fonts) ?u14 {
    if (fonts.hover_y) |hy| {
        if (rowAt(fonts, hy)) |i| {
            if (fontValue(fonts.rows.items[i])) |v| return v;
        }
    }
    for (fonts.rows.items) |row| {
        if (row.kind == .family) return fontValue(row);
    }
    for (fonts.rows.items) |row| {
        if (fontValue(row)) |v| return v;
    }
    return null;
}

pub fn onMove(_: f32, y: f32, ctx: ?*anyopaque) bool {
    const fonts: *Fonts = @ptrCast(@alignCast(ctx.?));
    fonts.hover_y = y;
    return true;
}

pub fn onHover(hovered: bool, ctx: ?*anyopaque) void {
    const fonts: *Fonts = @ptrCast(@alignCast(ctx.?));
    if (!hovered) fonts.hover_y = null;
}

pub fn onWheel(delta: f32, ctx: ?*anyopaque) void {
    const fonts: *Fonts = @ptrCast(@alignCast(ctx.?));
    fonts.scroll = std.math.clamp(fonts.scroll - delta * wheel_step, 0, maxScroll(fonts));
}

pub fn onClick(ctx: ?*anyopaque) void {
    const fonts: *Fonts = @ptrCast(@alignCast(ctx.?));
    const hy = fonts.hover_y orelse return;
    const i = rowAt(fonts, hy) orelse return;
    const v = fontValue(fonts.rows.items[i]) orelse return;
    fontpick.apply(fonts, v);
}

fn col(hex: u32) gpu.Color {
    const a = @as(f32, @floatFromInt((hex >> 24) & 0xFF)) / 255;
    return .{
        .r = @as(f32, @floatFromInt((hex >> 16) & 0xFF)) / 255 * a,
        .g = @as(f32, @floatFromInt((hex >> 8) & 0xFF)) / 255 * a,
        .b = @as(f32, @floatFromInt(hex & 0xFF)) / 255 * a,
        .a = a,
    };
}

fn fill(rr: *gpu.Renderer, clip: Clip, x: f32, y: f32, w: f32, h: f32, radius: f32, c: gpu.Color) void {
    const y0 = @max(y, clip.y0);
    const y1 = @min(y + h, clip.y1);
    if (y1 <= y0 or w <= 0) return;
    const r = if (y0 == y and y1 == y + h) radius else 0;
    rr.rect(x, y0, w, y1 - y0, r, 0, c, .{});
}

fn put(rr: *gpu.Renderer, cg: anytype, pen: f32, baseline: f32, c: gpu.Color, clip: Clip) void {
    if (cg.w > 0) rr.glyphClipped(@round(pen - cg.shift) + cg.left, baseline + cg.top, cg.region, c, clip.x0, clip.y0, clip.x1, clip.y1);
}

fn drawText(rr: *gpu.Renderer, ts: *ui.Typesetter, ref: ?sysfonts.FaceRef, text: []const u8, x: f32, baseline: f32, size: f32, c: gpu.Color, clip: Clip) f32 {
    var pen = x;
    var view = std.unicode.Utf8View.init(text) catch return pen;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        if (pen >= clip.x1) break;
        const own: u16 = if (ref) |r| r.font.glyphIndex(cp) else 0;
        if (own != 0) {
            const r = ref.?;
            put(rr, ts.cachedFont(rr, r.font, r.font_id, own, size, false), pen, baseline, c, clip);
            pen += r.font.advance(own, size);
        } else {
            const g = ts.glyphIndex(cp);
            put(rr, ts.cachedStyled(rr, g, size, false), pen, baseline, c, clip);
            pen += ts.font.advance(g, size);
        }
    }
    return pen;
}

fn baselineFor(ts: *ui.Typesetter, ref: ?sysfonts.FaceRef, size: f32, top: f32, h: f32) f32 {
    const m = if (ref) |r| r.font.metrics(size) else ts.font.metrics(size);
    const asc = @max(m.ascent, 1);
    return @round(top + (h - (asc + @max(m.descent, 0))) / 2 + asc);
}

const Loader = struct {
    t0: i64,
    loads: u32 = 0,

    fn preview(self: *Loader, fonts: *Fonts, id: u16) ?sysfonts.FaceRef {
        if (fonts.cached(id, false, false)) |hit| return hit.*;
        if (self.loads >= loads_per_frame or fonts.preview_loads >= max_preview_loads) return null;
        if (self.loads > 0 and motor.win32.clockNow() - self.t0 > load_budget_ns) return null;
        self.loads += 1;
        fonts.preview_loads += 1;
        return fonts.face(id, false, false);
    }
};

pub fn paint(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, w: f32, h: f32, k: f32, ctx: ?*anyopaque) void {
    const fonts: *Fonts = @ptrCast(@alignCast(ctx.?));
    if (!fonts.inited or !(w > 0 and h > 0 and k > 0)) return;
    fonts.ts = ts;
    fonts.view_h = h / k;
    fonts.scroll = std.math.clamp(fonts.scroll, 0, maxScroll(fonts));
    const prev = ts.useWeight(400);
    defer ts.restoreFace(prev);
    const clip = Clip{ .x0 = x, .y0 = y, .x1 = x + w, .y1 = y + h };
    const text_clip = Clip{ .x0 = x, .y0 = y, .x1 = x + w - pad_x * k, .y1 = y + h };
    const hover = if (fonts.hover_y) |hy| rowAt(fonts, hy) else null;
    var loader = Loader{ .t0 = motor.win32.clockNow() };
    const rows = fonts.rows.items;
    var i: usize = @intFromFloat(@floor(fonts.scroll / row_h));
    while (i < rows.len) : (i += 1) {
        const top_l = @as(f32, @floatFromInt(i)) * row_h - fonts.scroll;
        if (top_l >= fonts.view_h) break;
        const row = rows[i];
        const ry = y + top_l * k;
        const rh = row_h * k;
        const pick = fontValue(row) != null;
        if (isCurrent(fonts, row)) {
            fill(rr, clip, x, ry + k, w, rh - 2 * k, 7 * k, col(current_bg));
        } else if (pick and hover == i) {
            fill(rr, clip, x, ry + k, w, rh - 2 * k, 7 * k, col(0xFF000000 | app_view.chat_attach_hover_bg));
        }
        const tx = x + pad_x * k;
        switch (row.kind) {
            .lato => {
                const size = name_size * k;
                const base = baselineFor(ts, null, size, ry, rh);
                const end = drawText(rr, ts, null, "Lato", tx, base, size, col(name_color), text_clip);
                _ = drawText(rr, ts, null, "  (fuente de la app)", end, base, note_size * k, col(muted_color), text_clip);
            },
            .family => {
                const ref = loader.preview(fonts, row.id);
                const size = name_size * k;
                const name = fonts.reg.idName(row.id) orelse "";
                _ = drawText(rr, ts, ref, name, tx, baselineFor(ts, ref, size, ry, rh), size, col(name_color), text_clip);
            },
            .head_fav, .head_all => {
                const size = head_size * k;
                const label = if (row.kind == .head_fav) "FAVORITAS" else "TODAS LAS FUENTES";
                _ = ts.useWeight(700);
                _ = drawText(rr, ts, null, label, tx, @round(ry + rh - 8 * k), size, col(head_color), text_clip);
                _ = ts.useWeight(400);
            },
            .loading, .empty => {
                const size = note_size * k;
                const label = if (row.kind == .loading) "Cargando fuentes…" else "Sin resultados";
                _ = drawText(rr, ts, null, label, tx, baselineFor(ts, null, size, ry, rh), size, col(muted_color), text_clip);
            },
        }
    }
    const ms = maxScroll(fonts);
    if (ms > 0) {
        const view_h = h;
        const total = (@as(f32, @floatFromInt(rows.len)) * row_h) * k;
        const th = @max(28 * k, view_h * view_h / total);
        const ty = y + (view_h - th) * (fonts.scroll / ms);
        const tw = 4 * k;
        rr.rect(x + w - tw - 2 * k, ty, tw, th, tw / 2, 0, col(thumb_color), .{});
    }
}

test "rows list Lato, then a loading row while the scan runs" {
    var f = Fonts{};
    f.a = std.testing.allocator;
    f.inited = true;
    f.reg.init(std.testing.allocator);
    defer {
        f.rows.deinit(std.testing.allocator);
        f.matches.deinit(std.testing.allocator);
        f.reg.deinit();
    }
    rebuild(&f);
    try std.testing.expectEqual(@as(usize, 2), f.rows.items.len);
    try std.testing.expectEqual(Kind.lato, f.rows.items[0].kind);
    try std.testing.expectEqual(Kind.loading, f.rows.items[1].kind);
}

test "rows with the Liberation fonts: search filters and picks the first family" {
    const dir = "/usr/share/fonts/truetype/liberation";
    std.fs.cwd().access(dir, .{}) catch return error.SkipZigTest;
    var f = Fonts{};
    f.a = std.testing.allocator;
    f.inited = true;
    f.reg.init(std.testing.allocator);
    defer {
        f.rows.deinit(std.testing.allocator);
        f.matches.deinit(std.testing.allocator);
        f.faces.deinit(std.testing.allocator);
        f.reg.deinit();
    }
    f.reg.scanPaths(&.{dir});
    rebuild(&f);
    try std.testing.expectEqual(Kind.lato, f.rows.items[0].kind);
    try std.testing.expectEqual(Kind.head_all, f.rows.items[1].kind);
    @memcpy(f.query[0..4], "mono");
    f.query_len = 4;
    rebuild(&f);
    try std.testing.expectEqual(@as(usize, 2), f.rows.items.len);
    const v = firstChoice(&f) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("Liberation Mono", f.reg.idName(v).?);
    @memcpy(f.query[0..4], "zzzz");
    rebuild(&f);
    try std.testing.expectEqual(Kind.empty, f.rows.items[0].kind);
    const ref = f.face(v, false, false) orelse return error.TestUnexpectedResult;
    try std.testing.expect(ref.font.glyphIndex('A') != 0);
    try std.testing.expect(f.cached(v, false, false) != null);
}
