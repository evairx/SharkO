//! Exports the board as a PNG or a one-page PDF. The board is drawn again on
//! the CPU at twice its size (shapes, lines, text, labels and the imported
//! images themselves), then encoded here with no outside library.
const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const picker = @import("../picker.zig");
const w = motor.win32;
const ui = motor.ui;
const BoardState = state_mod.BoardState;
const Item = model.Item;
const Vec = model.Vec;

pub const Format = enum(u8) { png, pdf };

extern "comdlg32" fn GetSaveFileNameW(*w.OPENFILENAMEW) callconv(.winapi) i32;
const OFN_OVERWRITEPROMPT: u32 = 0x2;

const paper: u32 = 0xFFF8FAFC;
const pad_world: f32 = 32;
const max_side: f32 = 8000;
const max_pixels: f32 = 40_000_000;

// ---- request from the toolbar ---------------------------------------------

pub fn start(s: *BoardState, format: Format) void {
    if (s.export_busy.load(.acquire)) return;
    if (s.scene.items.items.len == 0) {
        s.toast("La pizarra está vacía: no hay nada que exportar.");
        return;
    }
    if (s.export_thread) |t| t.join();
    s.export_thread = null;
    s.export_busy.store(true, .release);
    s.export_thread = std.Thread.spawn(.{}, ask, .{ s, format, picker.appWindow() }) catch {
        s.export_busy.store(false, .release);
        return;
    };
}

fn ask(s: *BoardState, format: Format, owner: ?w.HWND) void {
    const path = saveDialog(s.a, owner, format) catch null;
    s.export_mutex.lock();
    defer s.export_mutex.unlock();
    if (path) |p| {
        if (s.export_path) |old| s.a.free(old);
        s.export_path = p;
        s.export_format = format;
    } else s.export_busy.store(false, .release);
}

fn saveDialog(a: std.mem.Allocator, owner: ?w.HWND, format: Format) !?[]u8 {
    var file_path = [_]u16{0} ** 4096;
    const name = std.unicode.utf8ToUtf16LeStringLiteral("pizarra");
    @memcpy(file_path[0..name.len], name);
    var dialog = w.OPENFILENAMEW{
        .lStructSize = @sizeOf(w.OPENFILENAMEW),
        .hwndOwner = owner,
        .hInstance = null,
        .lpstrFilter = switch (format) {
            .png => std.unicode.utf8ToUtf16LeStringLiteral("Imagen PNG\x00*.png\x00\x00"),
            .pdf => std.unicode.utf8ToUtf16LeStringLiteral("Documento PDF\x00*.pdf\x00\x00"),
        },
        .lpstrCustomFilter = null,
        .nMaxCustFilter = 0,
        .nFilterIndex = 1,
        .lpstrFile = file_path[0..].ptr,
        .nMaxFile = @intCast(file_path.len),
        .lpstrFileTitle = null,
        .nMaxFileTitle = 0,
        .lpstrInitialDir = null,
        .lpstrTitle = switch (format) {
            .png => w.utf16z("Exportar como imagen"),
            .pdf => w.utf16z("Exportar como PDF"),
        },
        .Flags = OFN_OVERWRITEPROMPT | w.OFN_PATHMUSTEXIST | w.OFN_NOCHANGEDIR | w.OFN_EXPLORER,
        .nFileOffset = 0,
        .nFileExtension = 0,
        .lpstrDefExt = switch (format) {
            .png => w.utf16z("png"),
            .pdf => w.utf16z("pdf"),
        },
        .lCustData = 0,
        .lpfnHook = null,
        .lpTemplateName = null,
        .pvReserved = null,
        .dwReserved = 0,
        .FlagsEx = 0,
    };
    if (GetSaveFileNameW(&dialog) == 0) return null;
    const end = std.mem.indexOfScalar(u16, &file_path, 0) orelse return null;
    if (end == 0) return null;
    return try std.unicode.utf16LeToUtf8Alloc(a, file_path[0..end]);
}

/// Called from paint, where the text engine is at hand.
pub fn poll(s: *BoardState, ts: *ui.Typesetter) void {
    if (!s.export_mutex.tryLock()) return;
    const path = s.export_path orelse {
        s.export_mutex.unlock();
        return;
    };
    s.export_path = null;
    const format = s.export_format;
    s.export_mutex.unlock();
    defer s.a.free(path);
    defer s.export_busy.store(false, .release);
    run(s, ts, path, format) catch {
        s.toast("No se pudo exportar la pizarra.");
        return;
    };
    var buf: [200]u8 = undefined;
    const base = std.fs.path.basenameWindows(path);
    s.toast(std.fmt.bufPrint(&buf, "Exportado: {s}", .{base}) catch "Exportado.");
}

fn run(s: *BoardState, ts: *ui.Typesetter, path: []const u8, format: Format) !void {
    const a = s.a;
    var r = try render(s, ts);
    defer r.deinit();
    const bytes = switch (format) {
        .png => try encodePng(a, &r),
        .pdf => try encodePdf(a, &r),
    };
    defer a.free(bytes);
    try writeFile(a, path, bytes);
}

fn writeFile(a: std.mem.Allocator, path: []const u8, bytes: []const u8) !void {
    const path_w = try std.unicode.utf8ToUtf16LeAllocZ(a, path);
    defer a.free(path_w);
    const h = w.createFileWriteW(path_w) orelse return error.WriteFailed;
    defer _ = w.CloseHandle(h);
    w.writeAllHandle(h, bytes);
}

// ---- raster ----------------------------------------------------------------

pub const Raster = struct {
    a: std.mem.Allocator,
    w: usize,
    h: usize,
    /// Premultiplied RGBA, 0..1.
    px: [][4]f32,
    mask: []f32,
    ox: f32,
    oy: f32,
    k: f32,

    pub fn deinit(self: *Raster) void {
        self.a.free(self.px);
        self.a.free(self.mask);
    }

    fn sp(self: *const Raster, v: Vec) Vec {
        return .{ (v[0] - self.ox) * self.k, (v[1] - self.oy) * self.k };
    }

    fn put(self: *Raster, x: usize, y: usize, c: [4]f32, cov: f32) void {
        if (cov <= 0) return;
        const d = &self.px[y * self.w + x];
        const inv = 1 - c[3] * cov;
        inline for (0..4) |i| d[i] = c[i] * cov + d[i] * inv;
    }

    fn clampBox(self: *const Raster, x0: f32, y0: f32, x1: f32, y1: f32) ?[4]usize {
        const fw: f32 = @floatFromInt(self.w);
        const fh: f32 = @floatFromInt(self.h);
        const bx0 = @max(@floor(x0), 0);
        const by0 = @max(@floor(y0), 0);
        const bx1 = @min(@ceil(x1), fw);
        const by1 = @min(@ceil(y1), fh);
        if (bx1 <= bx0 or by1 <= by0) return null;
        return .{ @intFromFloat(bx0), @intFromFloat(by0), @intFromFloat(bx1), @intFromFloat(by1) };
    }

    fn fillRect(self: *Raster, x0: f32, y0: f32, x1: f32, y1: f32, c: [4]f32) void {
        const b = self.clampBox(x0, y0, x1, y1) orelse return;
        var y = b[1];
        while (y < b[3]) : (y += 1) {
            const fy: f32 = @floatFromInt(y);
            const cy = std.math.clamp(@min(fy + 1, y1) - @max(fy, y0), 0, 1);
            var x = b[0];
            while (x < b[2]) : (x += 1) {
                const fx: f32 = @floatFromInt(x);
                const cx = std.math.clamp(@min(fx + 1, x1) - @max(fx, x0), 0, 1);
                self.put(x, y, c, cx * cy);
            }
        }
    }

    /// Antialiased fill of a closed polygon given in pixel space.
    fn fillPoly(self: *Raster, pts: []const Vec, c: [4]f32) void {
        if (pts.len < 3 or c[3] <= 0) return;
        var x0: f32 = pts[0][0];
        var y0: f32 = pts[0][1];
        var x1 = x0;
        var y1 = y0;
        for (pts) |p| {
            x0 = @min(x0, p[0]);
            y0 = @min(y0, p[1]);
            x1 = @max(x1, p[0]);
            y1 = @max(y1, p[1]);
        }
        const b = self.clampBox(x0 - 1, y0 - 1, x1 + 1, y1 + 1) orelse return;
        var y = b[1];
        while (y < b[3]) : (y += 1) {
            var x = b[0];
            while (x < b[2]) : (x += 1) {
                const p = Vec{ @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5 };
                var d: f32 = std.math.floatMax(f32);
                var i: usize = 0;
                while (i < pts.len) : (i += 1) d = @min(d, model.segDist(p, pts[i], pts[(i + 1) % pts.len]));
                const inside = model.insidePolygon(pts, p[0], p[1]);
                const cov = std.math.clamp(if (inside) 0.5 + d else 0.5 - d, 0, 1);
                self.put(x, y, c, cov);
            }
        }
    }

    // A stroke is drawn into the mask (max of capsules) and then laid down
    // once, so overlapping segments do not darken their joints.

    fn maskBegin(self: *Raster) void {
        @memset(self.mask, 0);
    }

    fn maskSegment(self: *Raster, p0: Vec, p1: Vec, r: f32, box: *[4]f32) void {
        const x0 = @min(p0[0], p1[0]) - r - 1;
        const y0 = @min(p0[1], p1[1]) - r - 1;
        const x1 = @max(p0[0], p1[0]) + r + 1;
        const y1 = @max(p0[1], p1[1]) + r + 1;
        box[0] = @min(box[0], x0);
        box[1] = @min(box[1], y0);
        box[2] = @max(box[2], x1);
        box[3] = @max(box[3], y1);
        const b = self.clampBox(x0, y0, x1, y1) orelse return;
        var y = b[1];
        while (y < b[3]) : (y += 1) {
            var x = b[0];
            while (x < b[2]) : (x += 1) {
                const p = Vec{ @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5 };
                const cov = std.math.clamp(r + 0.5 - model.segDist(p, p0, p1), 0, 1);
                const m = &self.mask[y * self.w + x];
                if (cov > m.*) m.* = cov;
            }
        }
    }

    fn maskFlush(self: *Raster, box: [4]f32, c: [4]f32) void {
        const b = self.clampBox(box[0], box[1], box[2], box[3]) orelse return;
        var y = b[1];
        while (y < b[3]) : (y += 1) {
            var x = b[0];
            while (x < b[2]) : (x += 1) {
                const m = &self.mask[y * self.w + x];
                self.put(x, y, c, m.*);
                m.* = 0;
            }
        }
    }

    /// Polyline in pixel space with the item's line style.
    fn stroke(self: *Raster, pts: []const Vec, closed: bool, width: f32, style: model.StrokeStyle, c: [4]f32) void {
        if (pts.len == 0 or c[3] <= 0) return;
        const r = @max(width / 2, 0.5);
        var box = [4]f32{ std.math.floatMax(f32), std.math.floatMax(f32), -std.math.floatMax(f32), -std.math.floatMax(f32) };
        var on: f32 = 0;
        var off: f32 = 0;
        switch (style) {
            .solid => {},
            .dashed => {
                on = @max(8 * self.k, width * 2);
                off = @max(8 * self.k + width, width * 2);
            },
            .dotted => {
                on = 0;
                off = @max(5 * self.k + width * 1.5, width * 2.5);
            },
        }
        if (pts.len == 1) self.maskSegment(pts[0], pts[0], r, &box);
        var phase: f32 = 0;
        const n = if (closed) pts.len else pts.len - 1;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const a = pts[i];
            const b = pts[(i + 1) % pts.len];
            if (style == .solid) {
                self.maskSegment(a, b, r, &box);
                continue;
            }
            const dx = b[0] - a[0];
            const dy = b[1] - a[1];
            const len = @sqrt(dx * dx + dy * dy);
            if (len <= 0) continue;
            const period = on + off;
            var t: f32 = 0;
            var guard: u32 = 0;
            while (t < len and guard < 100_000) : (guard += 1) {
                const ph = @mod(phase, period);
                if (ph < on or (on == 0 and ph == 0)) {
                    const run_len = @max(@min(on - ph, len - t), 0);
                    const s0 = Vec{ a[0] + dx * t / len, a[1] + dy * t / len };
                    const t1 = t + run_len;
                    const s1 = Vec{ a[0] + dx * t1 / len, a[1] + dy * t1 / len };
                    self.maskSegment(s0, s1, r, &box);
                    const step = if (run_len <= 0) @min(off, len - t) else run_len;
                    t += step;
                    phase += step;
                } else {
                    const run_len = @min(period - ph, len - t);
                    t += run_len;
                    phase += run_len;
                }
            }
        }
        self.maskFlush(box, c);
    }

    fn image(self: *Raster, im: *const state_mod.BoardImage, x0: f32, y0: f32, dw: f32, dh: f32, alpha: f32) void {
        const iw: usize = @intCast(@max(im.img.w, 1));
        const ih: usize = @intCast(@max(im.img.h, 1));
        if (im.bgra.len < iw * ih * 4 or dw <= 0 or dh <= 0) return;
        const b = self.clampBox(x0, y0, x0 + dw, y0 + dh) orelse return;
        const fiw: f32 = @floatFromInt(iw);
        const fih: f32 = @floatFromInt(ih);
        var y = b[1];
        while (y < b[3]) : (y += 1) {
            const v = ((@as(f32, @floatFromInt(y)) + 0.5 - y0) / dh) * fih - 0.5;
            const vy0: usize = @intFromFloat(std.math.clamp(@floor(v), 0, fih - 1));
            const vy1 = @min(vy0 + 1, ih - 1);
            const fy = std.math.clamp(v - @floor(v), 0, 1);
            var x = b[0];
            while (x < b[2]) : (x += 1) {
                const u = ((@as(f32, @floatFromInt(x)) + 0.5 - x0) / dw) * fiw - 0.5;
                const ux0: usize = @intFromFloat(std.math.clamp(@floor(u), 0, fiw - 1));
                const ux1 = @min(ux0 + 1, iw - 1);
                const fx = std.math.clamp(u - @floor(u), 0, 1);
                var c: [4]f32 = undefined;
                inline for (0..4) |ch| {
                    // bgra -> rgba
                    const src: usize = switch (ch) {
                        0 => 2,
                        1 => 1,
                        2 => 0,
                        else => 3,
                    };
                    const p00: f32 = @floatFromInt(im.bgra[(vy0 * iw + ux0) * 4 + src]);
                    const p10: f32 = @floatFromInt(im.bgra[(vy0 * iw + ux1) * 4 + src]);
                    const p01: f32 = @floatFromInt(im.bgra[(vy1 * iw + ux0) * 4 + src]);
                    const p11: f32 = @floatFromInt(im.bgra[(vy1 * iw + ux1) * 4 + src]);
                    const top = p00 + (p10 - p00) * fx;
                    const bot = p01 + (p11 - p01) * fx;
                    c[ch] = (top + (bot - top) * fy) / 255;
                }
                // Edge pixels cover only part of the frame.
                const fxp: f32 = @floatFromInt(x);
                const fyp: f32 = @floatFromInt(y);
                const cov = std.math.clamp(@min(fxp + 1, x0 + dw) - @max(fxp, x0), 0, 1) * std.math.clamp(@min(fyp + 1, y0 + dh) - @max(fyp, y0), 0, 1);
                self.put(x, y, c, cov * alpha);
            }
        }
    }

    /// An image drawn into the frame (x0, y0, dw, dh) turned by `ang`
    /// around its centre.
    fn imageTurned(self: *Raster, im: *const state_mod.BoardImage, x0: f32, y0: f32, dw: f32, dh: f32, ang: f32, alpha: f32) void {
        const iw: usize = @intCast(@max(im.img.w, 1));
        const ih: usize = @intCast(@max(im.img.h, 1));
        if (im.bgra.len < iw * ih * 4 or dw <= 0 or dh <= 0) return;
        const cx = x0 + dw / 2;
        const cy = y0 + dh / 2;
        const co = @cos(ang);
        const sn = @sin(ang);
        const ex = @abs(co) * dw / 2 + @abs(sn) * dh / 2;
        const ey = @abs(sn) * dw / 2 + @abs(co) * dh / 2;
        const b = self.clampBox(cx - ex - 1, cy - ey - 1, cx + ex + 1, cy + ey + 1) orelse return;
        const fiw: f32 = @floatFromInt(iw);
        const fih: f32 = @floatFromInt(ih);
        var y = b[1];
        while (y < b[3]) : (y += 1) {
            var x = b[0];
            while (x < b[2]) : (x += 1) {
                const px = @as(f32, @floatFromInt(x)) + 0.5 - cx;
                const py = @as(f32, @floatFromInt(y)) + 0.5 - cy;
                // Back into the image's own frame.
                const lx = px * co + py * sn;
                const ly = -px * sn + py * co;
                const cov = std.math.clamp(dw / 2 - @abs(lx) + 0.5, 0, 1) * std.math.clamp(dh / 2 - @abs(ly) + 0.5, 0, 1);
                if (cov <= 0) continue;
                const u = ((lx + dw / 2) / dw) * fiw - 0.5;
                const v = ((ly + dh / 2) / dh) * fih - 0.5;
                const ux0: usize = @intFromFloat(std.math.clamp(@floor(u), 0, fiw - 1));
                const vy0: usize = @intFromFloat(std.math.clamp(@floor(v), 0, fih - 1));
                const ux1 = @min(ux0 + 1, iw - 1);
                const vy1 = @min(vy0 + 1, ih - 1);
                const fx = std.math.clamp(u - @floor(u), 0, 1);
                const fy = std.math.clamp(v - @floor(v), 0, 1);
                var c: [4]f32 = undefined;
                inline for (0..4) |ch| {
                    const src: usize = switch (ch) {
                        0 => 2,
                        1 => 1,
                        2 => 0,
                        else => 3,
                    };
                    const p00: f32 = @floatFromInt(im.bgra[(vy0 * iw + ux0) * 4 + src]);
                    const p10: f32 = @floatFromInt(im.bgra[(vy0 * iw + ux1) * 4 + src]);
                    const p01: f32 = @floatFromInt(im.bgra[(vy1 * iw + ux0) * 4 + src]);
                    const p11: f32 = @floatFromInt(im.bgra[(vy1 * iw + ux1) * 4 + src]);
                    const top = p00 + (p10 - p00) * fx;
                    const bot = p01 + (p11 - p01) * fx;
                    c[ch] = (top + (bot - top) * fy) / 255;
                }
                self.put(x, y, c, cov * alpha);
            }
        }
    }

    fn glyph(self: *Raster, g: anytype, gx: i32, gy: i32, c: [4]f32) void {
        var y: u32 = 0;
        while (y < g.h) : (y += 1) {
            const py = gy + @as(i32, @intCast(y));
            if (py < 0 or py >= @as(i32, @intCast(self.h))) continue;
            var x: u32 = 0;
            while (x < g.w) : (x += 1) {
                const px = gx + @as(i32, @intCast(x));
                if (px < 0 or px >= @as(i32, @intCast(self.w))) continue;
                const cov = @as(f32, @floatFromInt(g.alpha[y * g.w + x])) / 255;
                self.put(@intCast(px), @intCast(py), c, cov);
            }
        }
    }

    /// Draws one line of text with its baseline at `baseline`; returns the pen end.
    fn text(self: *Raster, ts: *ui.Typesetter, str: []const u8, x: f32, baseline: f32, size: f32, c: [4]f32) f32 {
        var pen = x;
        var view = std.unicode.Utf8View.init(str) catch return pen;
        var iter = view.iterator();
        while (iter.nextCodepoint()) |cp| {
            const gi = ts.glyphIndex(cp);
            if (ts.font.rasterize(self.a, gi, size)) |g| {
                defer if (g.alpha.len > 0) self.a.free(g.alpha);
                if (g.w > 0) self.glyph(g, @as(i32, @intFromFloat(@round(pen - g.shift))) + g.left, @as(i32, @intFromFloat(baseline)) + g.top, c);
            } else |_| {}
            pen += ts.font.advance(gi, size);
        }
        return pen;
    }
};

fn rgba(argb: u32, mul: f32) [4]f32 {
    const a = @as(f32, @floatFromInt(argb >> 24)) / 255 * mul;
    return .{
        @as(f32, @floatFromInt((argb >> 16) & 0xFF)) / 255 * a,
        @as(f32, @floatFromInt((argb >> 8) & 0xFF)) / 255 * a,
        @as(f32, @floatFromInt(argb & 0xFF)) / 255 * a,
        a,
    };
}

fn contentBox(s: *BoardState) model.Box {
    var b = model.Box{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 };
    var first = true;
    for (s.scene.items.items) |*it| {
        const ib = it.bounds();
        if (first) {
            b = ib;
            first = false;
        } else {
            b.x0 = @min(b.x0, ib.x0);
            b.y0 = @min(b.y0, ib.y0);
            b.x1 = @max(b.x1, ib.x1);
            b.y1 = @max(b.y1, ib.y1);
        }
    }
    return b;
}

pub fn render(s: *BoardState, ts: *ui.Typesetter) !Raster {
    const a = s.a;
    const box = contentBox(s);
    var ox = box.x0 - pad_world;
    var oy = box.y0 - pad_world;
    var ww = box.w() + 2 * pad_world;
    var wh = box.h() + 2 * pad_world;
    if (s.grid_on) {
        // Keep whole cells so the grid lines up with the edges.
        ox = @floor(ox / s.grid) * s.grid;
        oy = @floor(oy / s.grid) * s.grid;
        ww = @ceil((box.x1 + pad_world - ox) / s.grid) * s.grid;
        wh = @ceil((box.y1 + pad_world - oy) / s.grid) * s.grid;
    }
    var k: f32 = 2;
    k = @min(k, max_side / @max(ww, wh));
    k = @min(k, @sqrt(max_pixels / @max(ww * wh, 1)));
    k = @max(k, 0.05);
    const pw: usize = @intFromFloat(@max(@ceil(ww * k), 1));
    const ph: usize = @intFromFloat(@max(@ceil(wh * k), 1));
    const px = try a.alloc([4]f32, pw * ph);
    errdefer a.free(px);
    const mask = try a.alloc(f32, pw * ph);
    @memset(mask, 0);
    var r = Raster{ .a = a, .w = pw, .h = ph, .px = px, .mask = mask, .ox = ox, .oy = oy, .k = k };
    @memset(px, rgba(paper, 1));

    if (s.grid_on and s.grid * k >= 4) drawGrid(&r, s);

    const prev = ts.useWeight(400);
    defer ts.restoreFace(prev);
    var pts: std.ArrayListUnmanaged(Vec) = .{};
    defer pts.deinit(a);
    for (s.scene.items.items) |*it| try drawItem(&r, s, ts, it, &pts);
    return r;
}

fn drawGrid(r: *Raster, s: *BoardState) void {
    const minor = rgba(0xFFE4ECF3, 1);
    const major = rgba(0xFFCCD9E6, 1);
    const fw: f32 = @floatFromInt(r.w);
    const fh: f32 = @floatFromInt(r.h);
    const lw = @max(1, @round(r.k * 0.75));
    var gx = @ceil(r.ox / s.grid) * s.grid;
    while ((gx - r.ox) * r.k < fw) : (gx += s.grid) {
        const x = @round((gx - r.ox) * r.k);
        const big = @mod(@round(gx / s.grid), 5) == 0;
        r.fillRect(x, 0, x + lw, fh, if (big) major else minor);
    }
    var gy = @ceil(r.oy / s.grid) * s.grid;
    while ((gy - r.oy) * r.k < fh) : (gy += s.grid) {
        const y = @round((gy - r.oy) * r.k);
        const big = @mod(@round(gy / s.grid), 5) == 0;
        r.fillRect(0, y, fw, y + lw, if (big) major else minor);
    }
}

fn drawItem(r: *Raster, s: *BoardState, ts: *ui.Typesetter, it: *const Item, pts: *std.ArrayListUnmanaged(Vec)) !void {
    const a = r.a;
    const st = it.style;
    const op = std.math.clamp(st.opacity, 0, 1);
    if (op <= 0.001) return;
    const stroke_c = rgba(st.stroke, op);
    const fill_c = rgba(st.fill, op);
    const bw = @max(st.width * r.k, 0.75);
    const ang: f32 = if (it.canRotate()) it.rot else 0;
    pts.clearRetainingCapacity();
    switch (it.kind) {
        .rect, .diamond, .ellipse => {
            const b = it.box();
            const p0 = r.sp(.{ b.x0, b.y0 });
            const sw = b.w() * r.k;
            const sh = b.h() * r.k;
            switch (it.kind) {
                .rect => {
                    const rad = it.cornerRadius() * r.k;
                    try roundedRect(a, pts, p0[0], p0[1], sw, sh, rad);
                },
                .diamond => {
                    try pts.append(a, .{ p0[0] + sw / 2, p0[1] });
                    try pts.append(a, .{ p0[0] + sw, p0[1] + sh / 2 });
                    try pts.append(a, .{ p0[0] + sw / 2, p0[1] + sh });
                    try pts.append(a, .{ p0[0], p0[1] + sh / 2 });
                },
                else => {
                    const n: usize = 96;
                    var i: usize = 0;
                    while (i < n) : (i += 1) {
                        const t_ang = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)) * std.math.tau;
                        try pts.append(a, .{ p0[0] + sw / 2 + sw / 2 * @cos(t_ang), p0[1] + sh / 2 + sh / 2 * @sin(t_ang) });
                    }
                },
            }
            if (ang != 0) {
                const c = Vec{ p0[0] + sw / 2, p0[1] + sh / 2 };
                for (pts.items) |*q| q.* = model.rotateAround(q.*, c, ang);
            }
            if (st.fill != 0) r.fillPoly(pts.items, fill_c);
            r.stroke(pts.items, true, bw, st.stroke_style, stroke_c);
        },
        .line, .arrow, .draw => {
            if (it.points.items.len == 0) return;
            var i: usize = 0;
            while (i < it.points.items.len) : (i += 1) try pts.append(a, r.sp(it.point(i)));
            const width = if (it.kind == .draw) bw * 1.5 else bw;
            r.stroke(pts.items, false, width, if (it.kind == .draw) .solid else st.stroke_style, stroke_c);
            const n = it.points.items.len;
            if (it.kind == .arrow and n >= 2) {
                const from = it.point(n - 2);
                const tip = it.point(n - 1);
                const dx = tip[0] - from[0];
                const dy = tip[1] - from[1];
                const len = @sqrt(dx * dx + dy * dy);
                if (len > 0.001) {
                    const head = @min(len * 0.45, 14 + st.width * 3);
                    const ux = dx / len;
                    const uy = dy / len;
                    const c = @cos(@as(f32, 0.45));
                    const sn = @sin(@as(f32, 0.45));
                    const l1 = Vec{ tip[0] - head * (ux * c - uy * sn), tip[1] - head * (uy * c + ux * sn) };
                    const l2 = Vec{ tip[0] - head * (ux * c + uy * sn), tip[1] - head * (uy * c - ux * sn) };
                    const head_pts = [_]Vec{ r.sp(l1), r.sp(tip), r.sp(l2) };
                    r.stroke(&head_pts, false, width, .solid, stroke_c);
                }
            }
        },
        .text => {
            const size = st.font_size * r.k;
            if (size < 2) return;
            const m = ts.font.metrics(size);
            const lh = m.ascent + m.descent + m.line_gap;
            var top = (it.y - r.oy) * r.k;
            var rest: []const u8 = it.text.items;
            while (true) {
                const nl = std.mem.indexOfScalar(u8, rest, '\n');
                const line = if (nl) |n| rest[0..n] else rest;
                _ = r.text(ts, line, (it.x - r.ox) * r.k, @round(top + m.ascent), size, stroke_c);
                top += lh;
                if (nl) |n| rest = rest[n + 1 ..] else break;
            }
        },
        .image => {
            if (s.image(it.image)) |im| {
                const p0 = r.sp(.{ it.x, it.y });
                if (ang == 0) {
                    r.image(im, p0[0], p0[1], it.w * r.k, it.h * r.k, op);
                } else {
                    r.imageTurned(im, p0[0], p0[1], it.w * r.k, it.h * r.k, ang, op);
                }
            }
        },
    }
    if (it.kind == .image or it.kind == .rect) drawLabel(r, s, ts, it);
}

fn roundedRect(a: std.mem.Allocator, pts: *std.ArrayListUnmanaged(Vec), x: f32, y: f32, sw: f32, sh: f32, rad: f32) !void {
    if (rad <= 0.5) {
        try pts.append(a, .{ x, y });
        try pts.append(a, .{ x + sw, y });
        try pts.append(a, .{ x + sw, y + sh });
        try pts.append(a, .{ x, y + sh });
        return;
    }
    const corners = [_][3]f32{
        .{ x + sw - rad, y + rad, -0.25 },
        .{ x + sw - rad, y + sh - rad, 0 },
        .{ x + rad, y + sh - rad, 0.25 },
        .{ x + rad, y + rad, 0.5 },
    };
    for (corners) |cr| {
        var i: usize = 0;
        while (i <= 8) : (i += 1) {
            const ang = (cr[2] + @as(f32, @floatFromInt(i)) / 32) * std.math.tau;
            try pts.append(a, .{ cr[0] + rad * @cos(ang), cr[1] + rad * @sin(ang) });
        }
    }
}

fn drawLabel(r: *Raster, s: *BoardState, ts: *ui.Typesetter, it: *const Item) void {
    var buf: [48]u8 = undefined;
    const prefix: []const u8 = if (s.grid_on) (std.fmt.bufPrint(&buf, "({d},{d}) ", .{ s.cell(it.x), s.cell(it.y) }) catch "") else "";
    if (prefix.len == 0 and it.text.items.len == 0) return;
    const size = 12 * r.k;
    const prev = ts.useWeight(700);
    defer ts.restoreFace(prev);
    const m = ts.font.metrics(size);
    const pad = 3 * r.k;
    const tw = ts.width(prefix, size) + ts.width(it.text.items, size);
    const corner = it.toWorld(.{ it.x, it.y + it.h });
    const x0 = (corner[0] - r.ox) * r.k + pad;
    const bottom = (corner[1] - r.oy) * r.k - pad;
    const h = m.ascent + m.descent + 2 * r.k;
    r.fillRect(x0 - 2 * r.k, bottom - h, x0 + tw + 2 * r.k, bottom, rgba(0xB0061B2E, 1));
    const baseline = @round(bottom - m.descent - r.k);
    const pen = r.text(ts, prefix, x0, baseline, size, rgba(0xFFBFE2FA, 1));
    _ = r.text(ts, it.text.items, pen, baseline, size, rgba(0xFFFFFFFF, 1));
}

// ---- encoders --------------------------------------------------------------

fn toByte(v: f32) u8 {
    return @intFromFloat(std.math.clamp(@round(v * 255), 0, 255));
}

/// Rows of RGB (or RGBA) bytes, each row starting with a PNG filter byte when
/// `filter_byte` is set.
fn packRows(a: std.mem.Allocator, r: *const Raster, alpha: bool, filter_byte: bool) ![]u8 {
    const ch: usize = if (alpha) 4 else 3;
    const row = r.w * ch + @intFromBool(filter_byte);
    const out = try a.alloc(u8, row * r.h);
    var y: usize = 0;
    while (y < r.h) : (y += 1) {
        var o = y * row;
        if (filter_byte) {
            out[o] = 0;
            o += 1;
        }
        var x: usize = 0;
        while (x < r.w) : (x += 1) {
            const p = r.px[y * r.w + x];
            const av = p[3];
            if (alpha) {
                const inv: f32 = if (av > 0) 1 / av else 0;
                out[o] = toByte(p[0] * inv);
                out[o + 1] = toByte(p[1] * inv);
                out[o + 2] = toByte(p[2] * inv);
                out[o + 3] = toByte(av);
            } else {
                // Over white.
                out[o] = toByte(p[0] + (1 - av));
                out[o + 1] = toByte(p[1] + (1 - av));
                out[o + 2] = toByte(p[2] + (1 - av));
            }
            o += ch;
        }
    }
    return out;
}

fn zlibBytes(a: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out = std.ArrayList(u8).init(a);
    errdefer out.deinit();
    var stream = std.io.fixedBufferStream(raw);
    try std.compress.zlib.compress(stream.reader(), out.writer(), .{});
    return out.toOwnedSlice();
}

fn chunk(out: *std.ArrayList(u8), kind: *const [4]u8, data: []const u8) !void {
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(data.len), .big);
    try out.appendSlice(&len);
    try out.appendSlice(kind);
    try out.appendSlice(data);
    var crc = std.hash.Crc32.init();
    crc.update(kind);
    crc.update(data);
    var c: [4]u8 = undefined;
    std.mem.writeInt(u32, &c, crc.final(), .big);
    try out.appendSlice(&c);
}

pub fn encodePng(a: std.mem.Allocator, r: *const Raster) ![]u8 {
    const raw = try packRows(a, r, true, true);
    defer a.free(raw);
    const z = try zlibBytes(a, raw);
    defer a.free(z);
    var out = std.ArrayList(u8).init(a);
    errdefer out.deinit();
    try out.appendSlice("\x89PNG\r\n\x1a\n");
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], @intCast(r.w), .big);
    std.mem.writeInt(u32, ihdr[4..8], @intCast(r.h), .big);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // RGBA
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = 0;
    try chunk(&out, "IHDR", &ihdr);
    var phys: [9]u8 = undefined;
    const ppm: u32 = @intFromFloat(@round(96 * r.k / 0.0254));
    std.mem.writeInt(u32, phys[0..4], ppm, .big);
    std.mem.writeInt(u32, phys[4..8], ppm, .big);
    phys[8] = 1;
    try chunk(&out, "pHYs", &phys);
    try chunk(&out, "IDAT", z);
    try chunk(&out, "IEND", "");
    return out.toOwnedSlice();
}

/// One page the size of the board, holding the drawing as one image.
pub fn encodePdf(a: std.mem.Allocator, r: *const Raster) ![]u8 {
    const raw = try packRows(a, r, false, false);
    defer a.free(raw);
    const z = try zlibBytes(a, raw);
    defer a.free(z);
    // 1 board unit = 0.75 pt, like a 96 dpi screen.
    const pw = @as(f32, @floatFromInt(r.w)) / r.k * 0.75;
    const ph = @as(f32, @floatFromInt(r.h)) / r.k * 0.75;

    var out = std.ArrayList(u8).init(a);
    errdefer out.deinit();
    const wr = out.writer();
    var offsets: [6]usize = undefined;
    try wr.writeAll("%PDF-1.4\n%\xE2\xE3\xCF\xD3\n");
    offsets[1] = out.items.len;
    try wr.writeAll("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");
    offsets[2] = out.items.len;
    try wr.writeAll("2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n");
    offsets[3] = out.items.len;
    try wr.print("3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {d:.2} {d:.2}] /Resources << /XObject << /Im1 4 0 R >> >> /Contents 5 0 R >>\nendobj\n", .{ pw, ph });
    offsets[4] = out.items.len;
    try wr.print("4 0 obj\n<< /Type /XObject /Subtype /Image /Width {d} /Height {d} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Length {d} >>\nstream\n", .{ r.w, r.h, z.len });
    try wr.writeAll(z);
    try wr.writeAll("\nendstream\nendobj\n");
    var content_buf: [128]u8 = undefined;
    const content = try std.fmt.bufPrint(&content_buf, "q {d:.2} 0 0 {d:.2} 0 0 cm /Im1 Do Q", .{ pw, ph });
    offsets[5] = out.items.len;
    try wr.print("5 0 obj\n<< /Length {d} >>\nstream\n{s}\nendstream\nendobj\n", .{ content.len, content });
    const xref = out.items.len;
    try wr.writeAll("xref\n0 6\n0000000000 65535 f \n");
    for (offsets[1..]) |off| try wr.print("{d:0>10} 00000 n \n", .{off});
    try wr.print("trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n{d}\n%%EOF\n", .{xref});
    return out.toOwnedSlice();
}

test "png and pdf encoders produce their signatures" {
    const a = std.testing.allocator;
    const px = try a.alloc([4]f32, 4);
    const mask = try a.alloc(f32, 4);
    var r = Raster{ .a = a, .w = 2, .h = 2, .px = px, .mask = mask, .ox = 0, .oy = 0, .k = 1 };
    defer r.deinit();
    @memset(px, .{ 0.5, 0, 0, 1 });
    const png = try encodePng(a, &r);
    defer a.free(png);
    try std.testing.expect(std.mem.startsWith(u8, png, "\x89PNG"));
    const pdf = try encodePdf(a, &r);
    defer a.free(pdf);
    try std.testing.expect(std.mem.startsWith(u8, pdf, "%PDF-1.4"));
    try std.testing.expect(std.mem.endsWith(u8, pdf, "%%EOF\n"));
}
