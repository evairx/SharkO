const std = @import("std");
const w = @import("win32");
const sea = @import("sea.zig");
const sharks = @import("sharks.zig");
const splash_label = @import("splash_label.zig");
const splash = @import("splash.zig");
const splash_bar = @import("splash_bar.zig");
const Label = splash_label.Label;
const Mask = splash_label.Mask;
const Placed = splash_label.Placed;
const Box = splash_label.Box;
const currentMode = splash.currentMode;
const secondsAt = splash.secondsAt;

const loader_right: f32 = 28;
const loader_bottom: f32 = 24;
const loader_gap: f32 = 10;
const spinner_size: f32 = 18;
const spinner_turn_ns: f64 = 0.9 * std.time.ns_per_s;
const label_rgb = [3]f32{ 0xDC, 0xEF, 0xFB };
const button_rgb = [3]f32{ 0x0B, 0x2A, 0x3D };
const button_pad_x: f32 = 14;
const button_pad_y: f32 = 7;
const button_gap: f32 = 14;
const button_radius: f32 = 7;

pub fn drawFrame() void {
    @memcpy(splash.frame, splash.backdrop);
    const now = w.clockNow();
    if (!sharks.isReady()) sharks.init(@bitCast(now), @floatFromInt(splash.width), @floatFromInt(splash.height));
    const t = secondsAt(now);
    sea.draw(.{ .px = splash.frame, .width = splash.width, .height = splash.height, .scale = splash.scale }, t);
    sharks.draw(.{ .px = splash.frame, .width = splash.width, .height = splash.height }, t);
    switch (currentMode()) {
        .updating, .loading => {
            drawLabel(now);
            drawSpinner();
        },
        .offline => drawMask(splash.text2, label_rgb),
        .restart => {
            drawMask(splash.text2, label_rgb);
            drawButton();
            drawMask(splash.button_text, button_rgb);
        },
    }
    splash_bar.draw();
}

pub fn layoutLoader() void {
    const lw = @as(f32, @floatFromInt(splash.width)) / splash.scale;
    const lh = @as(f32, @floatFromInt(splash.height)) / splash.scale;
    switch (currentMode()) {
        .updating, .loading => {},
        .offline => {
            const l = &splash.offline_label;
            const row_h = l.line_h;
            splash.text2 = place(l, lw - loader_right - l.width, lh - loader_bottom - row_h);
            return;
        },
        .restart => {
            const t = &splash.restart_label;
            const bl = &splash.button_label;
            const bw = bl.width + button_pad_x * 2;
            const bh = bl.line_h + button_pad_y * 2;
            const bx = lw - loader_right - bw;
            const by = lh - loader_bottom - bh;
            splash.button_box = .{
                .x0 = @intFromFloat(@round(bx * splash.scale)),
                .y0 = @intFromFloat(@round(by * splash.scale)),
                .x1 = @intFromFloat(@round((bx + bw) * splash.scale)),
                .y1 = @intFromFloat(@round((by + bh) * splash.scale)),
            };
            clampBox(&splash.button_box);
            splash.button_text = place(bl, bx + button_pad_x, by + button_pad_y);
            splash.text2 = place(t, bx - button_gap - t.width, by + (bh - t.line_h) * 0.5);
            return;
        },
    }
    const row_h = @max(spinner_size, splash.label.line_h);
    const left = lw - loader_right - spinner_size;
    const top = lh - loader_bottom - row_h;
    const sy = top + (row_h - spinner_size) * 0.5;
    splash.spin_left = left;
    splash.spin_top = sy;
    splash.spin_box = .{
        .x0 = @intFromFloat(@floor(left * splash.scale) - 1),
        .y0 = @intFromFloat(@floor(sy * splash.scale) - 1),
        .x1 = @intFromFloat(@ceil((left + spinner_size) * splash.scale) + 1),
        .y1 = @intFromFloat(@ceil((sy + spinner_size) * splash.scale) + 1),
    };
    clampBox(&splash.spin_box);

    splash.label_mask = pickMask();
    const m = splash.label_mask orelse return;
    const k = @as(f32, @floatFromInt(m.pct)) / 100.0;
    const text_x = left - loader_gap - splash.label.width;
    const text_y = top + (row_h - splash.label.line_h) * 0.5;
    const pen: i32 = @intFromFloat(@round(text_x * splash.scale));
    const baseline: i32 = @intFromFloat(@round(text_y * splash.scale + splash.label.ascent * k));
    splash.label_x = pen + m.left;
    splash.label_y = baseline + m.top;
}

pub fn place(l: *const Label, x: f32, y: f32) Placed {
    const m = pickMaskOf(l) orelse return .{};
    const k = @as(f32, @floatFromInt(m.pct)) / 100.0;
    const pen: i32 = @intFromFloat(@round(x * splash.scale));
    const baseline: i32 = @intFromFloat(@round(y * splash.scale + l.ascent * k));
    return .{ .mask = m, .x = pen + m.left, .y = baseline + m.top };
}

fn drawLabel(now: i64) void {
    const since = now - splash.label_since.load(.acquire);
    const k = clamp01(@as(f32, @floatFromInt(since)) / @as(f32, @floatFromInt(splash.label_fade_ns)));
    const eased = k * k * (3 - 2 * k);
    const a = if (splash.label_on.load(.acquire)) eased else 1 - eased;
    if (a <= 0) return;
    drawMaskA(.{ .mask = splash.label_mask, .x = splash.label_x, .y = splash.label_y }, label_rgb, a);
}

fn drawMask(p: Placed, rgb: [3]f32) void {
    drawMaskA(p, rgb, 1);
}

fn drawMaskA(p: Placed, rgb: [3]f32, alpha: f32) void {
    const m = p.mask orelse return;
    const ox = p.x;
    const oy = p.y;
    var row: i32 = 0;
    while (row < m.h) : (row += 1) {
        const y = oy + row;
        if (y < 0 or y >= splash.height) continue;
        var col: i32 = 0;
        while (col < m.w) : (col += 1) {
            const x = ox + col;
            if (x < 0 or x >= splash.width) continue;
            const cov = m.px[@intCast(row * m.w + col)];
            if (cov == 0) continue;
            const i: usize = @intCast(y * splash.width + x);
            const a = alpha * @as(f32, @floatFromInt(cov)) / 255.0;
            splash.frame[i] = blend(splash.frame[i], rgb, a);
        }
    }
}

fn pickMask() ?*const Mask {
    return pickMaskOf(&splash.label);
}

fn pickMaskOf(l: *const Label) ?*const Mask {
    var best: ?*const Mask = null;
    var best_d: f32 = std.math.inf(f32);
    for (l.masks[0..l.count]) |*m| {
        const d = @abs(@as(f32, @floatFromInt(m.pct)) / 100.0 - splash.scale);
        if (d < best_d) {
            best_d = d;
            best = m;
        }
    }
    return best;
}

fn clampBox(b: *Box) void {
    b.x0 = std.math.clamp(b.x0, 0, splash.width);
    b.x1 = std.math.clamp(b.x1, 0, splash.width);
    b.y0 = std.math.clamp(b.y0, 0, splash.height);
    b.y1 = std.math.clamp(b.y1, 0, splash.height);
}

fn drawSpinner() void {
    const b = splash.spin_box;
    if (b.x1 <= b.x0 or b.y1 <= b.y0) return;
    var y = b.y0;

    const size = spinner_size * splash.scale;
    const thick = 2.0 * splash.scale;
    const radius = size * 0.5 - thick;
    if (!(radius > 0)) return;
    const cx = splash.spin_left * splash.scale + size * 0.5;
    const cy = splash.spin_top * splash.scale + size * 0.5;

    while (y < b.y1) : (y += 1) {
        var x = b.x0;
        while (x < b.x1) : (x += 1) {
            const dx = @as(f32, @floatFromInt(x)) + 0.5 - cx;
            const dy = @as(f32, @floatFromInt(y)) + 0.5 - cy;
            const d = @sqrt(dx * dx + dy * dy);
            const cov = clamp01(0.5 - (@abs(d - radius) - thick * 0.5));
            if (cov > 0) put(x, y, 0.16 * cov);
        }
    }

    const tau: f32 = 6.28318530718;
    const ns = @as(f64, @floatFromInt(@mod(w.clockNow(), 3600 * std.time.ns_per_s)));
    const turns: f32 = @floatCast(@mod(ns / spinner_turn_ns, 1.0));
    const head = turns * tau;
    const sweep = tau * 0.72;
    const dots = 30;
    const dot = thick * 0.5;
    var i: usize = 0;
    while (i < dots) : (i += 1) {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(dots - 1));
        const angle = head - sweep * (1.0 - t) - tau * 0.25;
        const px = cx + @cos(angle) * radius;
        const py = cy + @sin(angle) * radius;
        const alpha = 0.06 + 0.94 * t * t;
        const x0: i32 = @max(b.x0, @as(i32, @intFromFloat(@floor(px - dot - 1))));
        const x1: i32 = @min(b.x1, @as(i32, @intFromFloat(@ceil(px + dot + 1))));
        const y0: i32 = @max(b.y0, @as(i32, @intFromFloat(@floor(py - dot - 1))));
        const y1: i32 = @min(b.y1, @as(i32, @intFromFloat(@ceil(py + dot + 1))));
        var yy = y0;
        while (yy < y1) : (yy += 1) {
            var xx = x0;
            while (xx < x1) : (xx += 1) {
                const ddx = @as(f32, @floatFromInt(xx)) + 0.5 - px;
                const ddy = @as(f32, @floatFromInt(yy)) + 0.5 - py;
                const cov = clamp01(dot + 0.5 - @sqrt(ddx * ddx + ddy * ddy));
                if (cov > 0) put(xx, yy, alpha * cov);
            }
        }
    }
}

fn drawButton() void {
    const b = splash.button_box;
    if (b.x1 <= b.x0 or b.y1 <= b.y0) return;
    const r = button_radius * splash.scale;
    const x0: f32 = @floatFromInt(b.x0);
    const y0: f32 = @floatFromInt(b.y0);
    const x1: f32 = @floatFromInt(b.x1);
    const y1: f32 = @floatFromInt(b.y1);
    var y = b.y0;
    while (y < b.y1) : (y += 1) {
        var x = b.x0;
        while (x < b.x1) : (x += 1) {
            const px = @as(f32, @floatFromInt(x)) + 0.5;
            const py = @as(f32, @floatFromInt(y)) + 0.5;
            const qx = @max(@max(x0 + r - px, px - (x1 - r)), 0);
            const qy = @max(@max(y0 + r - py, py - (y1 - r)), 0);
            const d = @sqrt(qx * qx + qy * qy) - r;
            const cov = clamp01(0.5 - d);
            if (cov > 0) {
                const i: usize = @intCast(y * splash.width + x);
                splash.frame[i] = blend(splash.frame[i], label_rgb, 0.94 * cov);
            }
        }
    }
}

pub fn put(x: i32, y: i32, a: f32) void {
    const i: usize = @intCast(y * splash.width + x);
    splash.frame[i] = blend(splash.frame[i], .{ 0.80 * 255, 0.93 * 255, 255 }, a);
}

pub fn blend(dst: u32, rgb: [3]f32, a: f32) u32 {
    const r: f32 = @floatFromInt((dst >> 16) & 0xFF);
    const g: f32 = @floatFromInt((dst >> 8) & 0xFF);
    const bl: f32 = @floatFromInt(dst & 0xFF);
    const nr: u32 = @intFromFloat(@round(rgb[0] * a + r * (1 - a)));
    const ng: u32 = @intFromFloat(@round(rgb[1] * a + g * (1 - a)));
    const nb: u32 = @intFromFloat(@round(rgb[2] * a + bl * (1 - a)));
    return (nr << 16) | (ng << 8) | nb;
}

pub fn clamp01(v: f32) f32 {
    return std.math.clamp(v, 0, 1);
}
