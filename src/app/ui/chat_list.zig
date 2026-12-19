//! The chat's messages, painted on one canvas: the user's bubbles on the
//! right (their files and slide elements above, the time, copy and undo
//! under them when the pointer is on the message), Codex's replies on the
//! left (how long it worked, the text, then copy, regenerate and the time).
//! Nothing is built per message, so a long chat costs only its text.

const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const app_state = @import("app_state.zig");
const chat_log = @import("chat_log.zig");
const chat_icons = @import("chat_icons.zig");
const chat_scroll = @import("chat_scroll.zig");
const chat_fx = @import("chat_fx.zig");
const chat_actions = @import("chat_actions.zig");
const status_mod = @import("codex_status.zig");
const codex_live = @import("codex_live.zig");
const view = @import("view.zig");
const ui_file = @import("../ui.zig");
const ui = motor.ui;
const gpu = motor.renderer;
const w = motor.win32;
const AppState = app_state.AppState;
const Message = chat_log.Message;
const Icon = chat_icons.Icon;

pub const text_size: f32 = 15;
pub const line_h: f32 = 22;
const pad_x: f32 = 20;
const message_gap: f32 = 18;
const bubble_px: f32 = 16;
const bubble_py: f32 = 10;
const bubble_share: f32 = 0.85;
const chip_h: f32 = 30;
const thumb: f32 = 64;
const row_gap: f32 = 8;
const user_actions_mt: f32 = 8;
const agent_actions_mt: f32 = 12;
const action_btn: f32 = 26;
const action_icon: f32 = 16;
const action_step: f32 = 28;
const meta_size: f32 = 12;
const status_h: f32 = 24;
const copied_ms: i64 = 1400;

const meta_color: u32 = 0xFF6F93AE;
const icon_color: u32 = 0xFF9EC3DC;
const btn_hover_bg: u32 = 0x2E8CC4EC;
const chip_text: u32 = 0xFFD4EBF9;

pub const Action = enum(u8) { copy, undo, regenerate };

const Hit = struct { msg: usize, action: Action, x: f32, y: f32 };
const max_hits = 96;

pub const View = struct {
    a: std.mem.Allocator = undefined,
    icons: chat_icons.Cache = .{},
    clock: motion.Clock = .{},
    mouse: ?[2]f32 = null,
    hovered: ?usize = null,
    hits: [max_hits]Hit = undefined,
    hit_count: usize = 0,
    btn: ?Hit = null,
    btn_glow: motion.Spring = motion.Spring.init(0, motion.springs.color),
    content_h: f32 = 0,
    view_h: f32 = 0,
    seen_count: usize = 0,

    pub fn init(self: *View, a: std.mem.Allocator) void {
        self.* = .{ .a = a, .icons = chat_icons.Cache.init(a) };
    }

    pub fn deinit(self: *View) void {
        self.icons.deinit();
    }
};

pub fn build(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const canvas = try ui.canvas(a);
    _ = canvas.absolute().inset(0)
        .paintCanvasText(paint, state, true)
        .on_pointer_move_fn(onMove, state)
        .on_hover_fn(onHover, state)
        .on_click_fn(onClick, state)
        .on_wheel_fn(chat_scroll.onWheel, null)
        .cursorAt(cursorAt, state);
    return canvas;
}

fn of(ctx: ?*anyopaque) *AppState {
    return @ptrCast(@alignCast(ctx.?));
}

fn hitAt(v: *const View, x: f32, y: f32) ?Hit {
    for (v.hits[0..v.hit_count]) |h| {
        if (x >= h.x and x <= h.x + action_btn and y >= h.y and y <= h.y + action_btn) return h;
    }
    return null;
}

fn messageAt(log: *chat_log.Log, y: f32) ?usize {
    const cy = y + chat_scroll.offset();
    for (log.items.items, 0..) |*m, i| {
        if (cy >= m.top - message_gap / 2 and cy <= m.top + m.height + message_gap / 2) return i;
    }
    return null;
}

fn onMove(x: f32, y: f32, ctx: ?*anyopaque) bool {
    const state = of(ctx);
    const v = &state.chat_view;
    v.mouse = .{ x, y };
    v.hovered = messageAt(&state.chat_log, y);
    const h = hitAt(v, x, y);
    if (!std.meta.eql(h, v.btn)) {
        v.btn = h;
        v.btn_glow.snap(0);
        if (h != null) v.btn_glow.to(1);
    }
    return true;
}

fn onHover(hovered: bool, ctx: ?*anyopaque) void {
    if (hovered) return;
    const v = &of(ctx).chat_view;
    v.mouse = null;
    v.hovered = null;
    v.btn = null;
}

fn onClick(ctx: ?*anyopaque) void {
    const state = of(ctx);
    const v = &state.chat_view;
    const m = v.mouse orelse return;
    const h = hitAt(v, m[0], m[1]) orelse return;
    v.btn = null;
    switch (h.action) {
        .copy => chat_actions.copy(state, h.msg),
        .undo => chat_actions.undo(state, h.msg),
        .regenerate => chat_actions.regenerate(state, h.msg),
    }
}

fn cursorAt(x: f32, y: f32, ctx: ?*anyopaque) gpu.Cursor {
    return if (hitAt(&of(ctx).chat_view, x, y) != null) .pointer else .default;
}

/// Draws in logical px: (x, y) is a point of the list, scrolled.
const P = struct {
    rr: *gpu.Renderer,
    ts: *ui.Typesetter,
    v: *View,
    x0: f32,
    y0: f32,
    k: f32,
    scroll: f32,
    clip: [4]f32,
    alpha: f32 = 1,
    dx: f32 = 0,
    dy: f32 = 0,

    fn X(p: *const P, x: f32) f32 {
        return p.x0 + (x + p.dx) * p.k;
    }

    fn Y(p: *const P, y: f32) f32 {
        return p.y0 + (y + p.dy - p.scroll) * p.k;
    }

    fn col(p: *const P, argb: u32, mul: f32) gpu.Color {
        const a = @as(f32, @floatFromInt((argb >> 24) & 0xFF)) / 255 * std.math.clamp(mul * p.alpha, 0, 1);
        return .{
            .r = @as(f32, @floatFromInt((argb >> 16) & 0xFF)) / 255 * a,
            .g = @as(f32, @floatFromInt((argb >> 8) & 0xFF)) / 255 * a,
            .b = @as(f32, @floatFromInt(argb & 0xFF)) / 255 * a,
            .a = a,
        };
    }

    fn visible(p: *const P, y: f32, h: f32) bool {
        const top = p.Y(y);
        return top + h * p.k >= p.clip[1] and top <= p.clip[3];
    }

    fn box(p: *const P, x: f32, y: f32, bw: f32, bh: f32, radii: gpu.Radii, fill: u32, border: u32, mul: f32) void {
        if (!p.visible(y, bh)) return;
        const k = p.k;
        p.rr.rectRounded(p.X(x), p.Y(y), bw * k, bh * k, .{ .tl = radii.tl * k, .tr = radii.tr * k, .br = radii.br * k, .bl = radii.bl * k }, if (border != 0) k else 0, p.col(fill, mul), p.col(border, mul));
    }

    /// One line of text whose box starts at `y`, `h` tall.
    fn text(p: *const P, s: []const u8, x: f32, y: f32, h: f32, size: f32, weight: u16, argb: u32, mul: f32) f32 {
        if (!p.visible(y, h) or s.len == 0) return x + p.ts.width(s, size);
        const prev = p.ts.useWeight(weight);
        defer p.ts.restoreFace(prev);
        const px = size * p.k;
        const m = p.ts.font.metrics(px);
        const nat = m.ascent + m.descent + m.line_gap;
        const baseline = @round(p.Y(y) + (h * p.k - nat) / 2 + m.ascent);
        const end = p.ts.drawRunClipped(p.rr, s, px, p.X(x), baseline, p.col(argb, mul), p.clip[0], p.clip[1], p.clip[2], p.clip[3]);
        return (end - p.x0) / p.k - p.dx;
    }

    fn width(p: *const P, s: []const u8, size: f32, weight: u16) f32 {
        const prev = p.ts.useWeight(weight);
        defer p.ts.restoreFace(prev);
        return p.ts.width(s, size);
    }

    fn icon(p: *const P, ic: Icon, x: f32, y: f32, size: f32, argb: u32, mul: f32) void {
        if (!p.visible(y, size)) return;
        const img = p.v.icons.get(p.rr, ic, size * p.k, argb) orelse return;
        p.rr.drawImageClippedAlpha(p.X(x), p.Y(y), size * p.k, size * p.k, img, p.clip[0], p.clip[1], p.clip[2], p.clip[3], std.math.clamp(mul * p.alpha, 0, 1));
    }

    fn image(p: *const P, img: *gpu.Image, x: f32, y: f32, side: f32, radius: f32) void {
        if (!p.visible(y, side)) return;
        const k = p.k;
        const top = p.Y(y);
        if (p.alpha > 0.99 and top >= p.clip[1] and top + side * k <= p.clip[3]) {
            const r = radius * k;
            p.rr.drawImageRounded(p.X(x), top, side * k, side * k, img, .{ .tl = r, .tr = r, .br = r, .bl = r });
            return;
        }
        p.rr.drawImageClippedAlpha(p.X(x), top, side * k, side * k, img, p.clip[0], p.clip[1], p.clip[2], p.clip[3], p.alpha);
    }

    /// Text broken into the message's lines, first line box at `y`.
    fn lines(p: *const P, m: *const Message, x: f32, y: f32, argb: u32) void {
        const space = p.ts.width(" ", text_size * p.k);
        for (m.lines.items, 0..) |l, li| {
            const ly = y + @as(f32, @floatFromInt(li)) * line_h;
            if (!p.visible(ly, line_h)) continue;
            const px = text_size * p.k;
            const fm = p.ts.font.metrics(px);
            const nat = fm.ascent + fm.descent + fm.line_gap;
            const baseline = @round(p.Y(ly) + (line_h * p.k - nat) / 2 + fm.ascent);
            var pen = p.X(x);
            var wi = l.start;
            while (wi < l.end) : (wi += 1) {
                if (wi > l.start) pen += space;
                pen = p.ts.drawRunClipped(p.rr, l.piece(m.words.items, wi), px, pen, baseline, p.col(argb, 1), p.clip[0], p.clip[1], p.clip[2], p.clip[3]);
            }
        }
    }
};

fn addHit(v: *View, h: Hit) void {
    if (v.hit_count >= max_hits) return;
    v.hits[v.hit_count] = h;
    v.hit_count += 1;
}

fn button(p: *const P, v: *View, msg: usize, action: Action, ic: Icon, x: f32, y: f32, mul: f32, live_hits: bool) void {
    const hot = if (v.btn) |b| b.msg == msg and b.action == action else false;
    if (hot) p.box(x, y, action_btn, action_btn, .{ .tl = 8, .tr = 8, .br = 8, .bl = 8 }, btn_hover_bg, 0, mul * v.btn_glow.value());
    const off = (action_btn - action_icon) / 2;
    p.icon(ic, x + off, y + off, action_icon, icon_color, mul * (if (hot) @as(f32, 1) else 0.82));
    if (live_hits and p.visible(y, action_btn)) addHit(v, .{ .msg = msg, .action = action, .x = x + p.dx, .y = y - p.scroll });
}

fn ago(buf: []u8, m: *const Message, now: i64) []const u8 {
    return chat_log.ago(buf, @divFloor(now - m.sent_ns, std.time.ns_per_s));
}

/// The chips above a user's bubble: pictures, files and slide elements,
/// right-aligned and wrapping. Returns their height.
fn chips(p: *const P, m: *const Message, right: f32, max_w: f32, y: f32, draw: bool) f32 {
    var row_y = y;
    var row_h: f32 = 0;
    var x = right;
    const left_limit = right - max_w;
    var any = false;
    const n = @as(usize, m.file_count) + m.ref_count;
    for (0..n) |i| {
        var cw: f32 = undefined;
        var ch: f32 = undefined;
        var name: []const u8 = "";
        var ic: ?Icon = null;
        var pic: ?*gpu.Image = null;
        if (i < m.file_count) {
            const f = &m.files[i];
            if (f.thumb) |t| {
                pic = &t.img;
                cw = thumb;
                ch = thumb;
            } else {
                name = f.name;
                ic = .file;
            }
        } else {
            const r = &m.refs[i - m.file_count];
            name = r.label;
            ic = chat_icons.forRef(r.kind);
        }
        if (pic == null) {
            cw = @min(12 + 16 + 7 + p.width(name, 13, 400) + 12, max_w);
            ch = chip_h;
        }
        if (any and x - cw < left_limit) {
            row_y += row_h + row_gap;
            row_h = 0;
            x = right;
        }
        x -= cw;
        if (draw) {
            if (pic) |img| {
                p.box(x, row_y, cw, ch, .{ .tl = 12, .tr = 12, .br = 12, .bl = 12 }, ui_file.chat_box_bg, ui_file.chat_box_border, 1);
                p.image(img, x, row_y, thumb, 12);
            } else {
                p.box(x, row_y, cw, ch, .{ .tl = 999, .tr = 999, .br = 999, .bl = 999 }, ui_file.chat_attach_bg, ui_file.chat_attach_border, 1);
                p.icon(ic.?, x + 12, row_y + (ch - 16) / 2, 16, chip_text, 1);
                _ = p.text(fitName(p, name, cw - 12 - 16 - 7 - 12), x + 12 + 16 + 7, row_y, ch, 13, 400, chip_text, 1);
            }
        }
        x -= row_gap;
        row_h = @max(row_h, ch);
        any = true;
    }
    return if (any) row_y + row_h - y else 0;
}

fn fitName(p: *const P, name: []const u8, room: f32) []const u8 {
    if (p.width(name, 13, 400) <= room) return name;
    var end = name.len;
    while (end > 0 and p.width(name[0..end], 13, 400) > room) {
        end -= 1;
        while (end > 0 and (name[end] & 0xC0) == 0x80) end -= 1;
    }
    return name[0..end];
}

fn userBlock(p: *const P, v: *View, c: Ctx, i: usize, m: *Message, cw: f32, y: f32, draw: bool, now: i64) f32 {
    const right = pad_x + cw;
    const max_w = cw * bubble_share;
    var h = chips(p, m, right, max_w, y, draw);
    if (m.str().len > 0) {
        if (h > 0) h += row_gap;
        m.layout(c.a, p.ts, max_w - 2 * bubble_px, text_size);
        const bw = m.text_w + 2 * bubble_px;
        const bh = @as(f32, @floatFromInt(@max(m.lines.items.len, 1))) * line_h + 2 * bubble_py;
        if (draw) {
            p.box(right - bw, y + h, bw, bh, .{ .tl = 18, .tr = 7, .br = 18, .bl = 18 }, view.chat_bubble_bg, 0, 1);
            p.lines(m, right - bw + bubble_px, y + h + bubble_py, 0xFF000000 | view.chat_bubble_text);
        }
        h += bh;
    }
    h += user_actions_mt;
    if (draw) {
        const fade = m.hover.value();
        if (fade > 0.01) {
            const ry = y + h;
            const undo_x = right - action_btn + 5;
            const copy_x = undo_x - action_step;
            button(p, v, i, .undo, .undo, undo_x, ry, fade, fade > 0.5);
            const copied = now - m.copied_ns < copied_ms * std.time.ns_per_ms;
            if (m.str().len > 0) button(p, v, i, .copy, if (copied) .check else .copy, copy_x, ry, fade, fade > 0.5);
            var buf: [48]u8 = undefined;
            const label = if (copied) "Copiado" else ago(&buf, m, now);
            const tw = p.width(label, meta_size, 400);
            const tx = (if (m.str().len > 0) copy_x else undo_x) - 4 - tw;
            _ = p.text(label, tx, ry, action_btn, meta_size, 400, meta_color, fade);
        }
    }
    return h + action_btn;
}

fn agentBlock(p: *const P, v: *View, c: Ctx, i: usize, m: *Message, cw: f32, y: f32, draw: bool, now: i64) f32 {
    var h: f32 = 0;
    const l = c.live;
    const thinking = m.live and l.status_on and i + 1 == c.log.len();
    if (thinking) {
        if (draw) {
            const t = l.statusSeconds(now);
            const label = l.status.label;
            var x: f32 = pad_x;
            var at: usize = 0;
            while (at < label.len) : (at += 1) {
                const o = status_mod.letterOpacity(at, label.len, t);
                x = p.text(label[at .. at + 1], x, y, status_h, text_size, 700, status_mod.status_color, o);
            }
            const secs: i64 = @intFromFloat(@floor(t));
            if (secs >= 1) {
                var buf: [24]u8 = undefined;
                const s = std.fmt.bufPrint(&buf, "  {d} s", .{secs}) catch "";
                _ = p.text(s, x, y, status_h, 13, 400, status_mod.elapsed_color, 1);
            }
        }
        h += status_h;
    } else if (m.worked_s >= 1) {
        if (draw) {
            var buf: [48]u8 = undefined;
            _ = p.text(chat_log.worked(&buf, m.worked_s), pad_x, y, status_h - 4, 13, 400, meta_color, 1);
        }
        h += status_h;
    }
    if (m.str().len > 0) {
        m.layout(c.a, p.ts, cw, text_size);
        const th = @as(f32, @floatFromInt(m.lines.items.len)) * line_h;
        if (draw) p.lines(m, pad_x, y + h, 0xFF000000 | view.chat_bubble_text);
        h += th;
        if (!m.live) {
            h += agent_actions_mt;
            if (draw) {
                const copied = now - m.copied_ns < copied_ms * std.time.ns_per_ms;
                const bx = pad_x - 5;
                button(p, v, i, .copy, if (copied) .check else .copy, bx, y + h, 1, true);
                button(p, v, i, .regenerate, .refresh, bx + action_step, y + h, 1, true);
                var buf: [48]u8 = undefined;
                const label = if (copied) "Copiado" else ago(&buf, m, now);
                _ = p.text(label, bx + 2 * action_step + 4, y + h, action_btn, meta_size, 400, meta_color, 1);
            }
            h += action_btn;
        }
    }
    return @max(h, status_h);
}

/// What the painter reads: the log, the reply being written and the view.
pub const Ctx = struct {
    a: std.mem.Allocator,
    view: *View,
    log: *chat_log.Log,
    live: *const codex_live.Live,
};

fn paint(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, wpx: f32, hpx: f32, k: f32, ctx: ?*anyopaque) void {
    const state = of(ctx);
    paintWith(rr, ts, x, y, wpx, hpx, k, .{ .a = state.a, .view = &state.chat_view, .log = &state.chat_log, .live = &state.codex_ui.live }, w.clockNow(), chat_scroll.offset());
}

pub fn paintWith(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, wpx: f32, hpx: f32, k: f32, c: Ctx, now: i64, scroll: f32) void {
    const v = c.view;
    if (!(wpx > 0 and hpx > 0 and k > 0)) return;
    const dt = v.clock.tick(now);
    _ = v.btn_glow.step(dt);
    const lw = wpx / k;
    v.view_h = hpx / k;
    const cw = @max(lw - 2 * pad_x, 40);
    var p = P{ .rr = rr, .ts = ts, .v = v, .x0 = x, .y0 = y, .k = k, .scroll = scroll, .clip = .{ x, y, x + wpx, y + hpx } };
    v.hit_count = 0;
    if (v.mouse) |mm| v.hovered = messageAt(c.log, mm[1]);
    const log = c.log;
    var cy: f32 = ui_file.chat_list_pad_top;
    var shown: usize = 0;
    for (log.items.items, 0..) |*m, i| {
        _ = m.pop.step(dt);
        m.hover.to(if (v.hovered == i) 1 else 0);
        _ = m.hover.step(dt);
        const pop = std.math.clamp(m.pop.value(), 0, 1.2);
        // Measure first (no drawing), then draw where it lands.
        p.alpha = 1;
        p.dx = 0;
        p.dy = 0;
        const bh = if (m.agent) agentBlock(&p, v, c, i, m, cw, cy, false, now) else userBlock(&p, v, c, i, m, cw, cy, false, now);
        m.top = cy;
        m.height = bh;
        if (p.visible(cy, bh)) {
            const cas = chat_fx.cascade(shown, log.len());
            shown += 1;
            p.alpha = std.math.clamp(motion.ease(.power2_out, std.math.clamp(pop * 1.4, 0, 1)), 0, 1) * cas.alpha;
            p.dx = cas.shift;
            p.dy = (1 - std.math.clamp(pop, 0, 1)) * 10;
            _ = if (m.agent) agentBlock(&p, v, c, i, m, cw, cy, true, now) else userBlock(&p, v, c, i, m, cw, cy, true, now);
        }
        cy += bh + message_gap;
    }
    if (log.len() > 0) cy -= message_gap;
    v.content_h = cy + ui_file.chat_list_pad_bottom;
    chat_fx.reportShown(shown);
}
