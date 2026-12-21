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
const chat_chip = @import("chat_chip.zig");
const chat_scroll = @import("chat_scroll.zig");
const chat_fx = @import("chat_fx.zig");
const chat_actions = @import("chat_actions.zig");
const chat_steps = @import("chat_steps.zig");
const chat_resize = @import("chat_resize.zig");
const status_mod = @import("codex_status.zig");
const codex_live = @import("codex_live.zig");
const view = @import("view.zig");
const topbar = @import("topbar.zig");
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
const step_gap: f32 = 10;
const answer_gap: f32 = 12;
const small_size: f32 = 13.5;
const small_line_h: f32 = 20;
const step_icon: f32 = 16;
const step_icon_gap: f32 = 9;
const plan_icon: f32 = 15;
const sep_line_gap: f32 = 10;

const meta_color: u32 = 0xFF6F93AE;
const icon_color: u32 = 0xFF9EC3DC;
const btn_hover_bg: u32 = 0x2E8CC4EC;
const chip_text: u32 = 0xFFD4EBF9;
/// A chip inside the user's bubble: darker than the bubble, so it reads as
/// a thing of its own among the words.
const bubble_chip: chat_chip.Colors = .{ .fill = 0xFF072B40, .border = 0xFF155A80, .text = 0xFFE6F4FB };
const action_text: u32 = 0xFFA9CDE6;
const failed_text: u32 = 0xFFF0A8A8;
const plan_text: u32 = 0xFFCFE6F5;
const plan_done_text: u32 = 0xFF7FA6C2;
const plan_now: u32 = 0xFF4FC3F7;
const sep_color: u32 = 0x334F86AE;

/// The "back to the newest" chevron at the bottom of the list: the icon
/// alone (no circle, no background), white, over the bottom fade, bobbing
/// gently. `jump_size` is the square it is centered in and that takes the
/// click.
const jump_size: f32 = 46;
const jump_icon: f32 = 34;
const jump_mb: f32 = 4;
const jump_rise: f32 = 10;
/// One full bob (down and back up), and how far it travels.
const jump_bob_s: f32 = 1.6;
const jump_bob_px: f32 = 4;
const jump_color: u32 = 0xFFFFFFFF;
/// Below this much scroll a fade is only partly in, so the first message's
/// top margin and the last line at the bottom never get faded at rest.
const fade_ramp: f32 = 28;

pub const Action = enum(u8) { copy, undo, regenerate };

const Hit = struct { msg: usize, action: Action, x: f32, y: f32 };
const max_hits = 96;

/// A line that opens or folds part of an agent's turn: the actions of a
/// step (`key` = the step keeping its state) or its older steps.
const Toggle = struct { msg: usize, key: u16, x: f32, y: f32, w: f32, h: f32 };
const older_key: u16 = 0xFFFF;
const max_toggles = 64;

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
    /// The "back to the newest" button: how far it is in (0..1), whether
    /// the pointer is on it, and where it was last drawn (list px).
    jump_in: motion.Spring = motion.Spring.init(0, motion.springs.smooth),
    jump_hover: motion.Spring = motion.Spring.init(0, motion.springs.color),
    jump_on: bool = false,
    jump_at: [2]f32 = .{ 0, 0 },
    toggles: [max_toggles]Toggle = undefined,
    toggle_count: usize = 0,
    toggle_hot: ?Toggle = null,
    toggle_glow: motion.Spring = motion.Spring.init(0, motion.springs.color),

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

fn onJump(v: *const View, x: f32, y: f32) bool {
    if (v.jump_in.value() < 0.5) return false;
    return x >= v.jump_at[0] and x <= v.jump_at[0] + jump_size and
        y >= v.jump_at[1] - jump_bob_px and y <= v.jump_at[1] + jump_size + jump_bob_px;
}

fn hitAt(v: *const View, x: f32, y: f32) ?Hit {
    for (v.hits[0..v.hit_count]) |h| {
        if (x >= h.x and x <= h.x + action_btn and y >= h.y and y <= h.y + action_btn) return h;
    }
    return null;
}

fn toggleAt(v: *const View, x: f32, y: f32) ?Toggle {
    for (v.toggles[0..v.toggle_count]) |t| {
        if (x >= t.x and x <= t.x + t.w and y >= t.y and y <= t.y + t.h) return t;
    }
    return null;
}

/// Opens or folds what the line `t` holds.
fn flip(log: *chat_log.Log, t: Toggle) void {
    if (t.msg >= log.len()) return;
    const m = log.at(t.msg);
    if (t.key == older_key) {
        m.older_expanded = !m.older_expanded;
        m.older.to(if (m.older_expanded) 1 else 0);
        return;
    }
    if (t.key >= m.steps.items.len) return;
    const st = &m.steps.items[t.key];
    st.expanded = !st.expanded;
    st.open.to(if (st.expanded) 1 else 0);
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
    v.jump_on = onJump(v, x, y);
    v.hovered = messageAt(&state.chat_log, y);
    const h = hitAt(v, x, y);
    if (!std.meta.eql(h, v.btn)) {
        v.btn = h;
        v.btn_glow.snap(0);
        if (h != null) v.btn_glow.to(1);
    }
    const t = toggleAt(v, x, y);
    const same = if (t) |a| if (v.toggle_hot) |b| a.msg == b.msg and a.key == b.key else false else v.toggle_hot == null;
    if (!same) {
        v.toggle_hot = t;
        v.toggle_glow.snap(0);
        if (t != null) v.toggle_glow.to(1);
    }
    return true;
}

fn onHover(hovered: bool, ctx: ?*anyopaque) void {
    if (hovered) return;
    const v = &of(ctx).chat_view;
    v.mouse = null;
    v.hovered = null;
    v.btn = null;
    v.jump_on = false;
    v.toggle_hot = null;
}

fn onClick(ctx: ?*anyopaque) void {
    const state = of(ctx);
    const v = &state.chat_view;
    const m = v.mouse orelse return;
    if (onJump(v, m[0], m[1])) {
        chat_scroll.jumpToLatest();
        return;
    }
    if (toggleAt(v, m[0], m[1])) |t| {
        flip(&state.chat_log, t);
        return;
    }
    const h = hitAt(v, m[0], m[1]) orelse return;
    v.btn = null;
    switch (h.action) {
        .copy => chat_actions.copy(state, h.msg),
        .undo => chat_actions.undo(state, h.msg),
        .regenerate => chat_actions.regenerate(state, h.msg),
    }
}

fn cursorAt(x: f32, y: f32, ctx: ?*anyopaque) gpu.Cursor {
    const v = &of(ctx).chat_view;
    // The arrow everywhere else: the canvas takes clicks, so without it the
    // whole list would show the hand.
    return if (onJump(v, x, y) or hitAt(v, x, y) != null or toggleAt(v, x, y) != null) .pointer else .arrow;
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
    /// How far the column of messages sits from the list's left edge (it
    /// is centered once the chat is wider than its column); hit boxes are
    /// kept in the list's own coordinates.
    ox: f32 = 0,
    /// Over the glass the list's edges fade what crosses them instead of
    /// painting a color over them (a color would show as a band on the
    /// glass): how strong each fade is (0..1) and how tall, in device px.
    top_s: f32 = 0,
    top_h: f32 = 1,
    bot_s: f32 = 0,
    bot_h: f32 = 1,
    /// The list's own top and bottom (device px) the fades measure from:
    /// never `clip`, which a reveal narrows for a moment (developer,
    /// 2026-12-20: opened steps of an older turn vanished, faded by the
    /// reveal's own bottom).
    edge_top: f32 = 0,
    edge_bottom: f32 = 0,

    /// How much of something whose visible part spans `sy`..`sy + sh`
    /// (device px) shows at the list's faded edges.
    fn edge(p: *const P, sy: f32, sh: f32) f32 {
        if (p.top_s <= 0.001 and p.bot_s <= 0.001) return 1;
        const c = sy + sh / 2;
        const t = motion.ease(.sine_in_out, std.math.clamp((c - p.edge_top) / p.top_h, 0, 1));
        const b = motion.ease(.sine_in_out, std.math.clamp((p.edge_bottom - c) / p.bot_h, 0, 1));
        return (1 - p.top_s * (1 - t)) * (1 - p.bot_s * (1 - b));
    }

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
        const top = p.Y(y);
        const r: gpu.Radii = .{ .tl = radii.tl * k, .tr = radii.tr * k, .br = radii.br * k, .bl = radii.bl * k };
        const c = clipBox(top, bh * k, p.clip[1], p.clip[3], r) orelse return;
        const mul_e = mul * p.edge(c.y, c.h);
        if (!c.cut_top and !c.cut_bottom) {
            p.rr.rectRounded(p.X(x), top, bw * k, bh * k, r, if (border != 0) k else 0, p.col(fill, mul_e), p.col(border, mul_e));
            return;
        }
        // Cut by the list's edge: the part inside, with no border drawn
        // along the cut (the edge hides the rest, as a mask would).
        const left = p.X(x);
        const wd = bw * k;
        if (border == 0) {
            p.rr.rectRounded(left, c.y, wd, c.h, c.radii, 0, p.col(fill, mul_e), p.col(fill, mul_e));
            return;
        }
        p.rr.rectRounded(left, c.y, wd, c.h, c.radii, 0, p.col(border, mul_e), p.col(border, mul_e));
        const it: f32 = if (c.cut_top) 0 else k;
        const ib: f32 = if (c.cut_bottom) 0 else k;
        const inner: gpu.Radii = .{ .tl = @max(0, c.radii.tl - k), .tr = @max(0, c.radii.tr - k), .br = @max(0, c.radii.br - k), .bl = @max(0, c.radii.bl - k) };
        p.rr.rectRounded(left + k, c.y + it, wd - 2 * k, c.h - it - ib, inner, 0, p.col(fill, mul_e), p.col(fill, mul_e));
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
        const end = p.ts.drawRunClipped(p.rr, s, px, p.X(x), baseline, p.col(argb, mul * p.edge(p.Y(y), h * p.k)), p.clip[0], p.clip[1], p.clip[2], p.clip[3]);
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
        p.rr.drawImageClippedAlpha(p.X(x), p.Y(y), size * p.k, size * p.k, img, p.clip[0], p.clip[1], p.clip[2], p.clip[3], std.math.clamp(mul * p.alpha * p.edge(p.Y(y), size * p.k), 0, 1));
    }

    fn image(p: *const P, img: *gpu.Image, x: f32, y: f32, side: f32, radius: f32) void {
        if (!p.visible(y, side)) return;
        const k = p.k;
        const top = p.Y(y);
        const a = p.alpha * p.edge(top, side * k);
        if (a > 0.99 and top >= p.clip[1] and top + side * k <= p.clip[3]) {
            const r = radius * k;
            p.rr.drawImageRounded(p.X(x), top, side * k, side * k, img, .{ .tl = r, .tr = r, .br = r, .bl = r });
            return;
        }
        p.rr.drawImageClippedAlpha(p.X(x), top, side * k, side * k, img, p.clip[0], p.clip[1], p.clip[2], p.clip[3], a);
    }

    /// Text broken into the message's lines, first line box at `y`.
    fn lines(p: *const P, m: *const Message, x: f32, y: f32, argb: u32) void {
        if (m.agent or m.ref_count == 0) return p.wrapped(m.words.items, m.lines.items, x, y, text_size, line_h, argb, 1);
        // The user's words with the slide elements they named, as chips
        // where they put them.
        const px = text_size * p.k;
        const space = p.ts.width(" ", px);
        const words = m.words.items;
        for (m.lines.items, 0..) |l, li| {
            const ly = y + @as(f32, @floatFromInt(li)) * line_h;
            if (!p.visible(ly, line_h)) continue;
            const fm = p.ts.font.metrics(px);
            const nat = fm.ascent + fm.descent + fm.line_gap;
            const baseline = @round(p.Y(ly) + (line_h * p.k - nat) / 2 + fm.ascent);
            const e = p.edge(p.Y(ly), line_h * p.k);
            var pen = p.X(x);
            var wi = l.start;
            while (wi < l.end) : (wi += 1) {
                if (wi > l.start) pen += space;
                if (chat_chip.atomOf(words[wi].s)) |k| {
                    const cw = words[wi].w * p.k;
                    if (k < m.ref_count) {
                        const r = &m.refs[k];
                        chat_chip.paint(p.rr, p.ts, &p.v.icons, .{ .kind = r.kind, .label = r.label, .svg = r.svg }, pen, p.Y(ly), cw, line_h * p.k, text_size, p.k, p.clip, bubble_chip, p.alpha * e);
                    }
                    pen += cw;
                    continue;
                }
                pen = p.ts.drawRunClipped(p.rr, l.piece(words, wi), px, pen, baseline, p.col(argb, e), p.clip[0], p.clip[1], p.clip[2], p.clip[3]);
            }
        }
    }

    fn para(p: *const P, t: *const chat_log.Para, x: f32, y: f32, size: f32, lh: f32, argb: u32, mul: f32) void {
        p.wrapped(t.words.items, t.lines.items, x, y, size, lh, argb, mul);
    }

    fn wrapped(p: *const P, words: []const ui.TextWord, spans: []const ui.TextSpan, x: f32, y: f32, size: f32, lh: f32, argb: u32, mul: f32) void {
        const px = size * p.k;
        const space = p.ts.width(" ", px);
        for (spans, 0..) |l, li| {
            const ly = y + @as(f32, @floatFromInt(li)) * lh;
            if (!p.visible(ly, lh)) continue;
            const fm = p.ts.font.metrics(px);
            const nat = fm.ascent + fm.descent + fm.line_gap;
            const baseline = @round(p.Y(ly) + (lh * p.k - nat) / 2 + fm.ascent);
            const line_mul = mul * p.edge(p.Y(ly), lh * p.k);
            var pen = p.X(x);
            var wi = l.start;
            while (wi < l.end) : (wi += 1) {
                if (wi > l.start) pen += space;
                pen = p.ts.drawRunClipped(p.rr, l.piece(words, wi), px, pen, baseline, p.col(argb, line_mul), p.clip[0], p.clip[1], p.clip[2], p.clip[3]);
            }
        }
    }

    /// A shimmering label (the status while the agent works), letter by
    /// letter, whole characters only. Returns where it ends.
    fn shimmer(p: *const P, label: []const u8, x: f32, y: f32, h: f32, size: f32, weight: u16, argb: u32, t: f32) f32 {
        return p.shimmerFaded(label, x, y, h, size, weight, argb, t, 1);
    }

    fn shimmerFaded(p: *const P, label: []const u8, x: f32, y: f32, h: f32, size: f32, weight: u16, argb: u32, t: f32, fade: f32) f32 {
        const n = std.unicode.utf8CountCodepoints(label) catch label.len;
        var pen = x;
        var at: usize = 0;
        var i: usize = 0;
        while (at < label.len) : (i += 1) {
            const len = @min(std.unicode.utf8ByteSequenceLength(label[at]) catch 1, label.len - at);
            pen = p.text(label[at .. at + len], pen, y, h, size, weight, argb, fade * status_mod.letterOpacity(i, n, t));
            at += len;
        }
        return pen;
    }

    /// The live status: a new label rises into place over the one before,
    /// which rises away as it fades (developer, 2026-12-20: "que sea
    /// hermoso").
    fn status(p: *const P, st: *const status_mod.Status, x: f32, y: f32, h: f32, size: f32, weight: u16, t: f32, now: i64) void {
        const b = st.blend(now);
        const rise = h * 0.5;
        if (b < 1) _ = p.shimmerFaded(st.previous(), x, y - b * rise, h, size, weight, status_mod.status_color, t, 1 - b);
        _ = p.shimmerFaded(st.text(), x, y + (1 - b) * rise, h, size, weight, status_mod.status_color, t, b);
    }
};

pub const Clipped = struct { y: f32, h: f32, radii: gpu.Radii, cut_top: bool, cut_bottom: bool };

/// The part of a box (device px) between the list's top and bottom edges,
/// with the corners that the cut went through made smaller by the cut.
pub fn clipBox(top: f32, h: f32, c0: f32, c1: f32, r: gpu.Radii) ?Clipped {
    const y0 = @max(top, c0);
    const y1 = @min(top + h, c1);
    if (y1 - y0 <= 0) return null;
    const cut_t = y0 - top;
    const cut_b = top + h - y1;
    return .{
        .y = y0,
        .h = y1 - y0,
        .cut_top = cut_t > 0,
        .cut_bottom = cut_b > 0,
        .radii = .{ .tl = @max(0, r.tl - cut_t), .tr = @max(0, r.tr - cut_t), .br = @max(0, r.br - cut_b), .bl = @max(0, r.bl - cut_b) },
    };
}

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
    if (live_hits and p.visible(y, action_btn)) addHit(v, .{ .msg = msg, .action = action, .x = x + p.dx + p.ox, .y = y - p.scroll });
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
        // A chip the user put among the words shows there, not here.
        if (i >= m.file_count and m.refs[i - m.file_count].in_text) continue;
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
            // Over the glass (the chat at the whole window) the bubble takes
            // the top bar's dark blue (developer, 2026-12-20).
            const bubble = mixArgb(view.chat_bubble_bg, topbar.pill_bg, chat_resize.glassAmount());
            p.box(right - bw, y + h, bw, bh, .{ .tl = 18, .tr = 7, .br = 18, .bl = 18 }, bubble, 0, 1);
            p.lines(m, right - bw + bubble_px, y + h + bubble_py, 0xFF000000 | view.chat_bubble_text);
        }
        h += bh;
    }
    // The row under the bubble takes room only while it shows: its height
    // follows the reveal spring, so the reply below glides with it.
    const open = std.math.clamp(m.reveal.value(), 0, 1);
    const row_h = (user_actions_mt + action_btn) * open;
    if (draw) {
        const fade = m.hover.value() * motion.ease(.power2_out, open);
        if (fade > 0.01) {
            const ry = y + h + user_actions_mt * open - (1 - open) * 6;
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
    return h + row_h;
}

/// "Trabajó durante 12 s" with a thin line after it, on top of the turn:
/// the agent's actions and its answer under it are one group. `g` (0..1) is
/// how far it has come in once the turn ended: it takes that share of its
/// room, so the turn glides down under it instead of jumping.
fn workedLine(p: *P, m: *const Message, cw: f32, y: f32, draw: bool, g: f32) f32 {
    if (draw and g > 0.01) {
        const base_alpha = p.alpha;
        const base_dy = p.dy;
        defer {
            p.alpha = base_alpha;
            p.dy = base_dy;
        }
        p.alpha = base_alpha * g;
        p.dy = base_dy - (1 - g) * 6;
        var buf: [48]u8 = undefined;
        const end = p.text(chat_log.worked(&buf, m.worked_s), pad_x, y, status_h, 13, 400, meta_color, 1);
        const lx = end + sep_line_gap;
        const right = pad_x + cw;
        if (right - lx > 8) p.box(lx, y + status_h / 2, right - lx, 1, .{}, sep_color, 0, 1);
    }
    return status_h * g;
}

// ------------------------------------------------------------ the agent's turn
//
// The turn reads as a short timeline (developer, 2026-12-20, after the
// reference pictures they sent): each note the agent wrote to the user is a step
// with a check (a spinner while it is the step at work), and the actions it
// took after that note fold under it into one line that opens on a click.
// A long turn folds its older steps into "N pasos anteriores". The answer
// follows the timeline as plain text.

/// Text of the timeline starts this far right of the rail's icon.
const rail_text: f32 = 26;
const rail_icon: f32 = 16;
const rail_color: u32 = 0x4A5B8DB5;
const done_color: u32 = 0xFF63B2DC;
const group_gap: f32 = 18;
const fold_h: f32 = 24;
const fold_size: f32 = 13;
/// The fold line's arrow sits on the rail, alone, about as big as the copy
/// icon (developer, 2026-12-20).
const fold_icon: f32 = 18;
const fold_text: u32 = 0xFF86ADC9;
const fold_hot_text: u32 = 0xFFCFE6F5;
const row_icon: f32 = 15;
const row_gap_small: f32 = 4;
const spinner_r: f32 = 6;
const spinner_dot: f32 = 2.8;
/// After a timeline, the answer to the user sits in a soft card of its own
/// (as in the developer's reference pictures).
const answer_px: f32 = 16;
const answer_py: f32 = 12;
const answer_radius: f32 = 18;
const answer_bg: u32 = 0xFF0A2439;
const answer_border: u32 = 0xFF123754;

fn stepAlpha(st: *const chat_log.Step) f32 {
    return motion.ease(.power2_out, std.math.clamp(st.pop.value(), 0, 1));
}

fn seconds(now: i64) f32 {
    return @floatCast(@as(f64, @floatFromInt(@mod(now, 60 * std.time.ns_per_s))) / std.time.ns_per_s);
}

/// The rail's spinner: eight dots on a ring, the bright one going round.
fn spinner(p: *const P, cx: f32, cy: f32, now: i64) void {
    const t = seconds(now) * 1.15;
    const head = (t - @floor(t)) * 8;
    for (0..8) |k| {
        const kf: f32 = @floatFromInt(k);
        const ang = kf / 8 * 2 * std.math.pi - std.math.pi / 2.0;
        const behind = @mod(head - kf + 8, 8) / 8;
        const lit = 0.25 + 0.75 * (1 - behind) * (1 - behind);
        const x = cx + @cos(ang) * spinner_r - spinner_dot / 2;
        const y = cy + @sin(ang) * spinner_r - spinner_dot / 2;
        const r = spinner_dot / 2;
        p.box(x, y, spinner_dot, spinner_dot, .{ .tl = r, .tr = r, .br = r, .bl = r }, status_mod.status_color, 0, lit);
    }
}

const Mark = enum { done, running, plan };

/// The rail's mark for a step whose first line is `lh` tall at `y`.
/// Returns the mark's center line.
fn railMark(p: *const P, mark: Mark, y: f32, lh: f32, now: i64) f32 {
    const cy = y + lh / 2;
    const ix = pad_x;
    switch (mark) {
        .running => spinner(p, ix + rail_icon / 2, cy, now),
        .done => p.icon(.circle_check, ix, cy - rail_icon / 2, rail_icon, done_color, 1),
        .plan => p.icon(.list_check, ix, cy - rail_icon / 2, rail_icon, done_color, 1),
    }
    return cy;
}

/// The rail's thin line between two marks.
fn railLine(p: *const P, from_cy: f32, to_cy: f32) void {
    const top = from_cy + rail_icon / 2 + 4;
    const bottom = to_cy - rail_icon / 2 - 4;
    if (bottom - top < 2) return;
    p.box(pad_x + rail_icon / 2 - 0.5, top, 1, bottom - top, .{}, rail_color, 0, 1);
}

fn addToggle(p: *const P, v: *View, t: Toggle) void {
    if (v.toggle_count >= max_toggles or !p.visible(t.y, t.h)) return;
    if (p.alpha < 0.5) return;
    var hit = t;
    hit.x += p.dx + p.ox;
    hit.y -= p.scroll;
    v.toggles[v.toggle_count] = hit;
    v.toggle_count += 1;
}

fn toggleHot(v: *const View, msg: usize, key: u16) bool {
    const t = v.toggle_hot orelse return false;
    return t.msg == msg and t.key == key;
}

/// The line that folds a step's actions: a chevron (right when folded, down
/// when open) and `label`. Its whole width takes the click.
fn foldRow(p: *const P, v: *View, msg: usize, key: u16, label: []const u8, open: f32, tx: f32, y: f32, draw: bool) f32 {
    if (!draw) return fold_h;
    const hot = toggleHot(v, msg, key);
    const glow = if (hot) v.toggle_glow.value() else 0;
    const color = mixArgb(fold_text, fold_hot_text, glow);
    // The arrow is the line's only mark, centered on the rail.
    const x = pad_x + rail_icon / 2 - fold_icon / 2;
    const iy = y + (fold_h - fold_icon) / 2;
    const o = motion.ease(.power2_out, std.math.clamp(open, 0, 1));
    // Icons are cached per color: two colors, crossfaded, never a blend.
    p.icon(.chevron_right, x, iy, fold_icon, fold_text, (1 - o) * (1 - glow));
    p.icon(.chevron_right, x, iy, fold_icon, fold_hot_text, (1 - o) * glow);
    p.icon(.chevron_down, x, iy, fold_icon, fold_text, o * (1 - glow));
    p.icon(.chevron_down, x, iy, fold_icon, fold_hot_text, o * glow);
    const end = p.text(label, tx, y, fold_h, fold_size, 400, color, 1);
    addToggle(p, v, .{ .msg = msg, .key = key, .x = x - 4, .y = y, .w = end - x + 10, .h = fold_h });
    return fold_h;
}

/// One action as a row: its icon and what it did.
fn actionRow(p: *const P, c: Ctx, st: *chat_log.Step, x: f32, room: f32, y: f32, draw: bool, now: i64) f32 {
    const tx = x + row_icon + 8;
    st.para.layout(c.a, p.ts, room - (tx - x), small_size);
    const th = @as(f32, @floatFromInt(st.para.lineCount())) * small_line_h;
    if (draw) {
        const failed = st.state == .failed;
        const ic: Icon = if (failed) .x else chat_icons.forAction(st.icon);
        const color: u32 = if (failed) failed_text else action_text;
        p.icon(ic, x, y + (small_line_h - row_icon) / 2, row_icon, color, 0.85);
        if (st.state == .running) {
            _ = p.shimmer(st.para.str(), tx, y, small_line_h, small_size, 400, color, seconds(now));
        } else {
            p.para(&st.para, tx, y, small_size, small_line_h, color, 1);
        }
    }
    return th;
}

/// The group's actions one under the other, revealed `open` (0..1) of the
/// way down: what is past the reveal is clipped, so opening slides them out
/// from under the line above.
fn actionRows(p: *P, c: Ctx, m: *Message, g: chat_steps.Group, x: f32, room: f32, y: f32, open: f32, draw: bool, now: i64) f32 {
    var full: f32 = 0;
    var i: usize = g.start;
    while (i < g.end) : (i += 1) {
        const st = &m.steps.items[i];
        if (st.kind != .action or chat_steps.hidden(st)) continue;
        full += row_gap_small + actionRow(p, c, st, x, room, y + full + row_gap_small, false, now);
    }
    const shown = full * motion.ease(.power3_out, std.math.clamp(open, 0, 1));
    if (!draw or shown < 0.5) return shown;
    const base_alpha = p.alpha;
    const old_clip = p.clip[3];
    defer {
        p.alpha = base_alpha;
        p.clip[3] = old_clip;
    }
    p.clip[3] = @min(old_clip, p.Y(y + shown));
    p.alpha = base_alpha * std.math.clamp(open * 1.4, 0, 1);
    var at: f32 = 0;
    i = g.start;
    while (i < g.end) : (i += 1) {
        const st = &m.steps.items[i];
        if (st.kind != .action or chat_steps.hidden(st)) continue;
        if (at > shown) break;
        at += row_gap_small;
        at += actionRow(p, c, st, x, room, y + at, true, now);
    }
    return shown;
}

/// The plan's items under its title.
fn planItems(p: *const P, c: Ctx, st: *chat_log.Step, x: f32, room: f32, y: f32, draw: bool) f32 {
    var h: f32 = 0;
    for (st.items.items) |*it| {
        h += 4;
        const ix = x + plan_icon + 8;
        it.para.layout(c.a, p.ts, room - (ix - x), small_size);
        if (draw) {
            const ic: Icon = switch (it.status) {
                .pending => .circle,
                .in_progress => .circle_dot,
                .completed => .circle_check,
            };
            const ic_color: u32 = switch (it.status) {
                .pending => plan_done_text,
                .in_progress => plan_now,
                .completed => action_text,
            };
            const tc: u32 = if (it.status == .completed) plan_done_text else plan_text;
            p.icon(ic, x, y + h + (small_line_h - plan_icon) / 2, plan_icon, ic_color, 1);
            p.para(&it.para, ix, y + h, small_size, small_line_h, tc, 1);
        }
        h += @as(f32, @floatFromInt(it.para.lineCount())) * small_line_h;
    }
    return h;
}

/// Text of a step that is done (the one at work is white and bold).
const step_done_text: u32 = 0xFFAFC6D8;

/// One step of the timeline (a note the agent wrote to the user, or its
/// plan): a check on the rail when done, a spinner and bold text while it is
/// the step at work. Its actions are never shown (developer, 2026-12-20:
/// "solo el círculo cargando"). `cy` gets the center line of its mark.
fn groupBlock(p: *P, c: Ctx, m: *Message, g: chat_steps.Group, running: bool, cw: f32, y: f32, draw: bool, now: i64, cy: *f32) f32 {
    const steps = m.steps.items;
    const head = &steps[g.head.?];
    const tx = pad_x + rail_text;
    const room = cw - rail_text;
    const base_alpha = p.alpha;
    const base_dy = p.dy;
    defer {
        p.alpha = base_alpha;
        p.dy = base_dy;
    }
    if (draw) {
        p.alpha = base_alpha * stepAlpha(head);
        p.dy = base_dy + (1 - std.math.clamp(head.pop.value(), 0, 1)) * 6;
    }
    if (head.kind == .plan) {
        if (draw) {
            cy.* = railMark(p, .plan, y, small_line_h, now);
            _ = p.text("Plan", tx, y, small_line_h, small_size, 700, action_text, 1);
        } else cy.* = y + small_line_h / 2;
        return small_line_h + planItems(p, c, head, tx, room, y + small_line_h, draw);
    }
    const weight: u16 = if (running) 700 else 400;
    head.para.layoutWeight(c.a, p.ts, room, text_size, weight);
    if (draw) {
        cy.* = railMark(p, if (running) .running else .done, y, line_h, now);
        const color: u32 = if (running) 0xFF000000 | view.chat_bubble_text else step_done_text;
        const prev = p.ts.useWeight(weight);
        defer p.ts.restoreFace(prev);
        p.para(&head.para, tx, y, text_size, line_h, color, 1);
    } else cy.* = y + line_h / 2;
    return @as(f32, @floatFromInt(head.para.lineCount())) * line_h;
}

/// Text of a plan step not started yet.
const pending_text: u32 = 0xFF6F93B0;
const pending_mark: u32 = 0xFF4F7594;

/// The turn's plan, once the agent has made one: its steps are the turn's
/// timeline (developer, 2026-12-20: the whole list shows at once, the step
/// at work has the spinner, then a check, and on to the next).
fn planOf(m: *Message) ?*chat_log.Step {
    var i = m.steps.items.len;
    while (i > 0) {
        i -= 1;
        const st = &m.steps.items[i];
        if (st.kind == .plan and st.items.items.len > 0) return st;
    }
    return null;
}

/// How many of the turn's first steps are its opening words: the notes it
/// writes before its plan or its first change (reading the deck aside).
/// They stay as plain text at the top of the turn, never a step that comes
/// and goes (developer, 2026-12-20: texts must not vanish).
fn introCount(m: *const Message, groups: []const chat_steps.Group) usize {
    const steps = m.steps.items;
    var n: usize = 0;
    for (groups) |g| {
        const head = &steps[g.head.?];
        if (head.kind != .note) break;
        // An action before this note that changed something ends the
        // opening.
        for (steps[0..g.head.?]) |st| {
            if (st.kind == .plan or (st.kind == .action and st.icon != .read)) return n;
        }
        n += 1;
    }
    return n;
}

fn planAtWork(plan: *const chat_log.Step) bool {
    for (plan.items.items) |it| {
        if (it.status == .in_progress) return true;
    }
    return false;
}

/// One step of the plan on the rail: a spinner and bold white text while it
/// is at work, a check when done, a faint ring while it waits.
fn planRow(p: *const P, c: Ctx, it: *chat_log.PlanItem, live: bool, cw: f32, y: f32, draw: bool, now: i64, cy: *f32) f32 {
    const running = live and it.status == .in_progress;
    const weight: u16 = if (running) 700 else 400;
    it.para.layoutWeight(c.a, p.ts, cw - rail_text, text_size, weight);
    cy.* = y + line_h / 2;
    if (draw) {
        switch (it.status) {
            .completed => _ = railMark(p, .done, y, line_h, now),
            .in_progress => if (running) {
                _ = railMark(p, .running, y, line_h, now);
            } else p.icon(.circle, pad_x, cy.* - rail_icon / 2, rail_icon, pending_mark, 1),
            .pending => p.icon(.circle, pad_x, cy.* - rail_icon / 2, rail_icon, pending_mark, 1),
        }
        const color: u32 = if (running) 0xFF000000 | view.chat_bubble_text else if (it.status == .completed) step_done_text else pending_text;
        const prev = p.ts.useWeight(weight);
        defer p.ts.restoreFace(prev);
        p.para(&it.para, pad_x + rail_text, y, text_size, line_h, color, 1);
    }
    return @as(f32, @floatFromInt(it.para.lineCount())) * line_h;
}

/// The plan's steps one under the other, joined by the rail, each with what
/// the agent told the user while it was at work on it. Returns their
/// height; `prev_cy` carries the rail's last mark.
fn planRows(p: *const P, c: Ctx, m: *Message, plan: *chat_log.Step, live: bool, cw: f32, y: f32, draw: bool, now: i64, prev_cy: *?f32) f32 {
    var h: f32 = 0;
    for (plan.items.items, 0..) |*it, k| {
        if (k > 0) h += group_gap;
        var cy: f32 = 0;
        const rh = planRow(p, c, it, live, cw, y + h, draw, now, &cy);
        if (draw) {
            if (prev_cy.*) |pc| railLine(p, pc, cy);
        }
        prev_cy.* = cy;
        h += rh;
        h += planTalk(p, c, m, k, live and it.status == .in_progress, cw, y + h, draw, now);
    }
    return h;
}

/// Space between a plan step and each line of talk under it.
const talk_gap: f32 = 4;
const talk_text: u32 = 0xFFAFC6D8;

/// Under plan step `k`, what the agent told the user while that step was at
/// work (developer, 2026-12-20: the agent talks as it goes, the chat must
/// feel alive). Under the step at work of a running turn, then, the words
/// being written, and always the status ("Trabajando", "Pensando",
/// "Editando"), from the moment the list shows (developer, 2026-12-20: it
/// came late, only once the edits arrived). Nothing vanishes: the words
/// being written stay in the same place once they become a note.
fn planTalk(p: *const P, c: Ctx, m: *Message, k: usize, at_work: bool, cw: f32, y: f32, draw: bool, now: i64) f32 {
    const tx = pad_x + rail_text;
    const room = cw - rail_text;
    var h: f32 = 0;
    for (m.steps.items) |*st| {
        if (st.kind != .note) continue;
        const at = st.plan_at orelse continue;
        if (at != k) continue;
        h += talk_gap;
        st.para.layoutWeight(c.a, p.ts, room, text_size, 400);
        if (draw) {
            const prev = p.ts.useWeight(400);
            defer p.ts.restoreFace(prev);
            p.para(&st.para, tx, y + h, text_size, line_h, talk_text, stepAlpha(st));
        }
        h += @as(f32, @floatFromInt(st.para.lineCount())) * line_h;
    }
    if (!at_work) return h;
    if (m.str().len > 0) {
        h += talk_gap;
        m.layout(c.a, p.ts, room, text_size);
        if (draw) p.lines(m, tx, y + h, talk_text);
        h += @as(f32, @floatFromInt(@max(m.lines.items.len, 1))) * line_h;
    }
    h += talk_gap;
    if (draw) p.status(&c.live.status, tx, y + h, small_line_h, small_size, 400, c.live.workSeconds(now), now);
    return h + small_line_h;
}

fn agentBlock(p: *P, v: *View, c: Ctx, i: usize, m: *Message, cw: f32, y: f32, draw: bool, now: i64) f32 {
    var h: f32 = 0;
    // Something above needs a gap before the next piece.
    var any = false;
    const l = c.live;
    const last = i + 1 == c.log.len();
    // Only the notes and the plan are steps; actions stay out of the chat.
    var gbuf: [chat_log.max_steps]chat_steps.Group = undefined;
    var all = chat_steps.group(m.steps.items, &gbuf);
    var n: usize = 0;
    for (all) |g| {
        if (g.head == null) continue;
        gbuf[n] = g;
        n += 1;
    }
    all = gbuf[0..n];
    // The opening words lead the turn as plain text; the rest are steps.
    const intro = all[0..introCount(m, all)];
    const groups = all[intro.len..];
    const worked = !m.live and m.worked_s >= 1;
    // The work time leads the whole turn (its steps and its answer), and
    // comes in on a spring when the turn ends.
    if (worked) {
        const g = motion.ease(.power2_out, std.math.clamp(m.worked_in.value(), 0, 1));
        h += workedLine(p, m, cw, y, draw, g);
        if (groups.len > 0 or intro.len > 0 or m.str().len > 0) h += (if (groups.len > 0) step_gap else 4) * g;
    }
    for (intro) |g| {
        if (any) h += answer_gap;
        const head = &m.steps.items[g.head.?];
        head.para.layoutWeight(c.a, p.ts, cw, text_size, 400);
        if (draw) {
            const base_alpha = p.alpha;
            p.alpha = base_alpha * stepAlpha(head);
            const prev = p.ts.useWeight(400);
            p.para(&head.para, pad_x, y + h, text_size, line_h, 0xFF000000 | view.chat_bubble_text, 1);
            p.ts.restoreFace(prev);
            p.alpha = base_alpha;
        }
        h += @as(f32, @floatFromInt(head.para.lineCount())) * line_h;
        any = true;
    }
    // While the turn runs, what the agent writes is one more step of the
    // timeline (it never reads as the end while the agent still works), and
    // the status follows it as the step at work while the agent thinks or
    // works quietly (developer, 2026-12-20).
    const live = m.live and last;
    // A plain answer (no step yet) types out as the answer itself, with no
    // spinner beside it: the agent is answering, not thinking (developer,
    // 2026-12-20). The status shows alone before its first word.
    // With a plan, its steps are the timeline: each note shows under the
    // step it was written for (planTalk), and the status shows on its own
    // row only while no step of the plan is at work.
    const plan = planOf(m);
    // With a plan at work, what the agent is writing types in under the step
    // at work (planTalk), where it stays once it becomes a note; it is not
    // the answer. Its words are the answer once every step is done (the
    // final message), or when the turn ends.
    const hold_text = live and if (plan) |ps| planAtWork(ps) else false;
    const live_text = plan == null and live and m.str().len > 0 and groups.len > 0;
    const status_row = live and (if (plan) |ps| l.status_on and !planAtWork(ps) else if (groups.len == 0) m.str().len == 0 else l.status_on);
    var prev_cy: ?f32 = null;
    if (plan) |ps| {
        if (any) h += answer_gap;
        const base_alpha = p.alpha;
        if (draw) p.alpha = base_alpha * stepAlpha(ps);
        defer p.alpha = base_alpha;
        if (live) {
            h += planRows(p, c, m, ps, true, cw, y + h, draw, now, &prev_cy);
            any = true;
        } else {
            // Done: every step folds behind "N pasos", which opens them.
            var ob: [40]u8 = undefined;
            prev_cy = y + h + fold_h / 2;
            h += foldRow(p, v, i, older_key, chat_steps.stepsLabel(&ob, ps.items.items.len), m.older.value(), pad_x + rail_text, y + h, draw);
            any = true;
            const open = std.math.clamp(m.older.value(), 0, 1);
            if (open > 0.001) {
                var none: ?f32 = null;
                const full = group_gap + planRows(p, c, m, ps, false, cw, y + h + group_gap, false, now, &none);
                const shown = full * motion.ease(.power3_out, open);
                if (draw) {
                    const old_clip = p.clip[3];
                    p.clip[3] = @min(old_clip, p.Y(y + h + shown));
                    const a = p.alpha;
                    p.alpha = a * std.math.clamp(open * 1.3, 0, 1);
                    _ = planRows(p, c, m, ps, false, cw, y + h + group_gap, true, now, &prev_cy);
                    p.alpha = a;
                    p.clip[3] = old_clip;
                    prev_cy = @min(prev_cy.?, y + h + shown - rail_icon / 2 - 4);
                }
                h += shown;
            }
        }
    }
    // A finished turn folds all its steps behind one line, under the work
    // time; a long running one folds its older steps.
    const older = if (plan != null) groups.len else if (m.live) chat_steps.olderCount(groups.len) else groups.len;
    if (plan == null and older > 0) {
        if (any) h += answer_gap;
        var ob: [40]u8 = undefined;
        const label = if (m.live) chat_steps.olderLabel(&ob, older) else chat_steps.stepsLabel(&ob, older);
        prev_cy = y + h + fold_h / 2;
        h += foldRow(p, v, i, older_key, label, m.older.value(), pad_x + rail_text, y + h, draw);
        any = true;
        // The older steps, revealed under their line as it opens.
        const open = std.math.clamp(m.older.value(), 0, 1);
        if (open > 0.001) {
            var full: f32 = 0;
            var tmp: f32 = 0;
            for (groups[0..older]) |g| full += group_gap + groupBlock(p, c, m, g, false, cw, y + h + full + group_gap, false, now, &tmp);
            const shown = full * motion.ease(.power3_out, open);
            if (draw) {
                const base_alpha = p.alpha;
                const old_clip = p.clip[3];
                p.clip[3] = @min(old_clip, p.Y(y + h + shown));
                p.alpha = base_alpha * std.math.clamp(open * 1.3, 0, 1);
                var at: f32 = 0;
                for (groups[0..older]) |g| {
                    if (at > shown) break;
                    at += group_gap;
                    var cy: f32 = 0;
                    const gh = groupBlock(p, c, m, g, false, cw, y + h + at, true, now, &cy);
                    if (prev_cy) |pc| railLine(p, pc, cy);
                    prev_cy = cy;
                    at += gh;
                }
                p.alpha = base_alpha;
                p.clip[3] = old_clip;
                // The line under the reveal joins what follows.
                prev_cy = @min(prev_cy.?, y + h + shown - rail_icon / 2 - 4);
            }
            h += shown;
        }
    }
    for (groups[older..], older..) |g, gi| {
        if (any) h += group_gap;
        const at_work = live and gi + 1 == groups.len and !status_row and !live_text;
        var cy: f32 = 0;
        const gh = groupBlock(p, c, m, g, at_work, cw, y + h, draw, now, &cy);
        if (draw) {
            if (prev_cy) |pc| railLine(p, pc, cy);
        }
        prev_cy = cy;
        h += gh;
        any = true;
    }
    if (live_text) {
        if (any) h += group_gap;
        m.layout(c.a, p.ts, cw - rail_text, text_size);
        if (draw) {
            const cy = railMark(p, if (status_row) .done else .running, y + h, line_h, now);
            if (prev_cy) |pc| railLine(p, pc, cy);
            prev_cy = cy;
            p.lines(m, pad_x + rail_text, y + h, 0xFF000000 | view.chat_bubble_text);
        } else prev_cy = y + h + line_h / 2;
        h += @as(f32, @floatFromInt(@max(m.lines.items.len, 1))) * line_h;
        any = true;
    }
    if (status_row) {
        if (any) h += group_gap;
        if (draw) {
            const cy = railMark(p, .running, y + h, status_h, now);
            if (prev_cy) |pc| railLine(p, pc, cy);
            // The status alone, no seconds beside it (developer, 2026-12-20).
            p.status(&l.status, pad_x + rail_text, y + h, status_h, text_size, 700, l.statusSeconds(now), now);
        }
        h += status_h;
        any = true;
    }
    // The answer is plain text on the chat's background, never in a bubble
    // or a card (developer, 2026-12-20).
    if (m.str().len > 0 and !live_text and !hold_text) {
        if (any) h += answer_gap + 2;
        m.layout(c.a, p.ts, cw, text_size);
        const th = @as(f32, @floatFromInt(m.lines.items.len)) * line_h;
        if (draw) p.lines(m, pad_x, y + h, 0xFF000000 | view.chat_bubble_text);
        h += th;
        any = true;
    }
    if (m.stopped and !m.live) {
        if (any) h += 6;
        if (draw) {
            p.icon(.circle_x, pad_x, y + h + (status_h - 14) / 2, 14, meta_color, 1);
            _ = p.text("Detuviste la respuesta", pad_x + 20, y + h, status_h, 13, 400, meta_color, 1);
        }
        h += status_h;
        any = true;
    }
    if (!m.live and (m.str().len > 0 or groups.len > 0 or intro.len > 0)) {
        h += agent_actions_mt;
        if (draw) {
            const copied = now - m.copied_ns < copied_ms * std.time.ns_per_ms;
            // Copy and the time; no regenerate: a reply is not retried here.
            var bx = pad_x - 5;
            if (m.str().len > 0) {
                button(p, v, i, .copy, if (copied) .check else .copy, bx, y + h, 1, true);
                bx += action_step;
            }
            var buf: [48]u8 = undefined;
            const label = if (copied) "Copiado" else ago(&buf, m, now);
            _ = p.text(label, bx + 4, y + h, action_btn, meta_size, 400, meta_color, 1);
        }
        h += action_btn;
    }
    return @max(h, status_h);
}

/// What the painter reads: the log, the reply being written and the view.
pub const Ctx = struct {
    a: std.mem.Allocator,
    view: *View,
    log: *chat_log.Log,
    live: *const codex_live.Live,
    /// The reader is up in the history: the "back to the newest" button
    /// shows, with a dot when something new arrived below.
    jump: bool = false,
    unseen: bool = false,
};

fn paint(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, wpx: f32, hpx: f32, k: f32, ctx: ?*anyopaque) void {
    const state = of(ctx);
    paintWith(rr, ts, x, y, wpx, hpx, k, .{
        .a = state.a,
        .view = &state.chat_view,
        .log = &state.chat_log,
        .live = &state.codex_ui.live,
        .jump = chat_scroll.showsJump(),
        .unseen = chat_scroll.unseen(),
    }, w.clockNow(), chat_scroll.offset());
}

pub fn paintWith(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, wpx: f32, hpx: f32, k: f32, c: Ctx, now: i64, scroll: f32) void {
    const v = c.view;
    if (!(wpx > 0 and hpx > 0 and k > 0)) return;
    const dt = v.clock.tick(now);
    _ = v.btn_glow.step(dt);
    _ = v.toggle_glow.step(dt);
    const lw = wpx / k;
    v.view_h = hpx / k;
    // The messages keep to the message box's column: as wide as the chat
    // up to `chat_content_max`, centered when the chat is wider (pulled to
    // the whole window), like the Codex app.
    const col = column(lw);
    const cw = col.w;
    // Nothing is drawn under the top bar's pill: the list clips there.
    const mask = @min(ui_file.chat_list_mask_h * k, hpx);
    var p = P{ .rr = rr, .ts = ts, .v = v, .x0 = x + col.off * k, .y0 = y, .k = k, .scroll = scroll, .ox = col.off, .clip = .{ x, y + mask, x + wpx, y + hpx } };
    // Over the glass the edges fade the messages themselves (developer,
    // 2026-12-20: at the whole window the text was cut hard at the top and
    // the bottom). How much is hidden below comes from the last frame.
    const glass = chat_resize.glassAmount();
    if (glass > 0.001) {
        const below_was = @max(chat_scroll.maxScroll(v.content_h, v.view_h) - scroll, 0);
        p.top_s = glass * fadeIn(scroll);
        p.bot_s = glass * fadeIn(below_was);
        p.top_h = @max(ui_file.chat_list_fade_top * k, 1);
        p.bot_h = @max(ui_file.chat_list_fade_bottom * k, 1);
        p.edge_top = p.clip[1];
        p.edge_bottom = p.clip[3];
    }
    v.hit_count = 0;
    v.toggle_count = 0;
    if (v.mouse) |mm| v.hovered = messageAt(c.log, mm[1]);
    const log = c.log;
    var cy: f32 = ui_file.chat_list_pad_top;
    var shown: usize = 0;
    for (log.items.items, 0..) |*m, i| {
        _ = m.pop.step(dt);
        const hot = v.hovered == i;
        m.hover.to(if (hot) 1 else 0);
        _ = m.hover.step(dt);
        if (!m.agent) {
            const want: f32 = if (hot) 1 else 0;
            if (m.reveal.target() != want) {
                m.reveal.setConfig(if (hot) chat_log.reveal_open_cfg else chat_log.reveal_close_cfg);
                m.reveal.to(want);
            }
            _ = m.reveal.step(dt);
        }
        for (m.steps.items) |*st| {
            _ = st.pop.step(dt);
            _ = st.open.step(dt);
        }
        if (m.agent) {
            _ = m.worked_in.step(dt);
            _ = m.older.step(dt);
        }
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
    const below = chat_scroll.maxScroll(v.content_h, v.view_h) - scroll;
    // Over the glass (the chat pulled to the whole window) a solid fade
    // would paint a band: they thin out with the sidebar's own color.
    const solid = 1 - chat_resize.glassAmount();
    edgeFades(rr, x, y, wpx, hpx, k, mask, fadeIn(scroll) * solid, fadeIn(below) * solid);
    p.x0 = x;
    p.ox = 0;
    p.top_s = 0;
    p.bot_s = 0;
    jumpButton(&p, v, c, lw, dt, now);
}

/// How far a fade is in (0..1) for `px` of chat hidden behind its edge.
pub fn fadeIn(px: f32) f32 {
    return motion.ease(.sine_in_out, std.math.clamp(px / fade_ramp, 0, 1));
}

/// The sidebar color over the list's edges: from the clip line under the
/// top bar down to clear, and from clear down to the message box. Each one
/// shows only while chat is hidden behind its edge (`top`, `bottom` 0..1),
/// so a message slides away softly instead of being cut by a hard line.
fn edgeFades(rr: *gpu.Renderer, x: f32, y: f32, wpx: f32, hpx: f32, k: f32, mask: f32, top: f32, bottom: f32) void {
    const clear: gpu.Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
    const down = std.math.pi * 0.5;
    if (top > 0.002) {
        const fh = @min(ui_file.chat_list_fade_top * k, @max(hpx - mask, 0));
        rr.linearGradient(x, y + mask, wpx, fh, .{}, premul(view.chat_sidebar_bg, top), clear, down);
    }
    if (bottom > 0.002) {
        const fh = @min(ui_file.chat_list_fade_bottom * k, @max(hpx - mask, 0));
        rr.linearGradient(x, y + hpx - fh, wpx, fh, .{}, clear, premul(view.chat_sidebar_bg, bottom), down);
    }
}

pub const Column = struct { w: f32, off: f32 };

/// The width of the messages' text and how far it moves right to sit in
/// the middle, for a list `lw` logical px wide: the message box's column
/// (`chat_content_max`, `chat_footer_side` padding on each side) less 4 px
/// on each side, so text lines up just inside the box.
pub fn column(lw: f32) Column {
    const room = lw - 2 * ui_file.chat_footer_side;
    const box = @min(room, ui_file.chat_content_max);
    return .{ .w = @max(box - 8, 40), .off = @max(0, (room - box) / 2) };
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

/// Up-and-down offset of the chevron at time `now`: a slow sine-eased swing
/// between 0 and `jump_bob_px`, so it looks alive without pulling the eye.
pub fn bob(now: i64) f32 {
    const period: i64 = @intFromFloat(jump_bob_s * std.time.ns_per_s);
    const t = @as(f32, @floatFromInt(@mod(now, period))) / @as(f32, @floatFromInt(period));
    const swing = if (t < 0.5) t * 2 else 2 - t * 2;
    return motion.ease(.sine_in_out, swing) * jump_bob_px;
}

/// The chevron that brings the list back to the newest message, at the
/// bottom center while the reader is up in the history, drawn over the
/// bottom fade. It rises and fades in on a spring and bobs while it shows.
fn jumpButton(p: *P, v: *View, c: Ctx, lw: f32, dt: f32, now: i64) void {
    v.jump_in.to(if (c.jump) 1 else 0);
    _ = v.jump_in.step(dt);
    v.jump_hover.to(if (v.jump_on and c.jump) 1 else 0);
    _ = v.jump_hover.step(dt);
    const g = std.math.clamp(v.jump_in.value(), 0, 1);
    v.jump_at = .{ (lw - jump_size) / 2, v.view_h - jump_mb - jump_size };
    if (g < 0.01) return;
    p.scroll = 0;
    p.dx = 0;
    p.dy = (1 - g) * jump_rise + bob(now);
    p.alpha = g;
    const hv = std.math.clamp(v.jump_hover.value(), 0, 1);
    const ix = v.jump_at[0] + (jump_size - jump_icon) / 2;
    const iy = v.jump_at[1] + (jump_size - jump_icon) / 2;
    p.icon(.chevron_down, ix, iy, jump_icon, jump_color, 0.88 + 0.12 * hv);
}

pub fn mixArgb(a: u32, b: u32, t: f32) u32 {
    var out: u32 = 0;
    var shift: u5 = 0;
    while (true) : (shift += 8) {
        const ca: f32 = @floatFromInt((a >> shift) & 0xFF);
        const cb: f32 = @floatFromInt((b >> shift) & 0xFF);
        const v: u32 = @intFromFloat(@round(ca + (cb - ca) * t));
        out |= v << shift;
        if (shift == 24) break;
    }
    return out;
}

test "a box cut by the list's edges keeps the part inside, corners shrunk by the cut" {
    const r: gpu.Radii = .{ .tl = 18, .tr = 7, .br = 18, .bl = 18 };
    const whole = clipBox(100, 50, 80, 400, r).?;
    try std.testing.expect(!whole.cut_top and !whole.cut_bottom);
    try std.testing.expectEqual(@as(f32, 50), whole.h);
    const top = clipBox(100, 50, 110, 400, r).?;
    try std.testing.expect(top.cut_top and !top.cut_bottom);
    try std.testing.expectEqual(@as(f32, 110), top.y);
    try std.testing.expectEqual(@as(f32, 40), top.h);
    try std.testing.expectEqual(@as(f32, 8), top.radii.tl);
    try std.testing.expectEqual(@as(f32, 0), top.radii.tr);
    try std.testing.expectEqual(@as(f32, 18), top.radii.bl);
    const bottom = clipBox(100, 50, 0, 130, r).?;
    try std.testing.expect(bottom.cut_bottom and !bottom.cut_top);
    try std.testing.expectEqual(@as(f32, 30), bottom.h);
    try std.testing.expectEqual(@as(f32, 0), bottom.radii.br);
    try std.testing.expect(clipBox(100, 50, 160, 400, r) == null);
}

test "the button color blends channel by channel" {
    try std.testing.expectEqual(@as(u32, 0xFF0B2E49), mixArgb(0xFF0B2E49, 0xFF134468, 0));
    try std.testing.expectEqual(@as(u32, 0xFF134468), mixArgb(0xFF0B2E49, 0xFF134468, 1));
    try std.testing.expectEqual(@as(u32, 0xFF808080), mixArgb(0xFF000000, 0xFFFFFFFF, 0.5025));
}

test "the edge fades stay out at rest and come in over the first px of hidden chat" {
    try std.testing.expectEqual(@as(f32, 0), fadeIn(0));
    try std.testing.expectEqual(@as(f32, 0), fadeIn(-5));
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), fadeIn(fade_ramp / 2), 0.001);
    try std.testing.expectEqual(@as(f32, 1), fadeIn(fade_ramp));
    try std.testing.expectEqual(@as(f32, 1), fadeIn(fade_ramp * 10));
}

test "the chevron bobs between rest and its full travel, and back" {
    const period: i64 = @intFromFloat(jump_bob_s * std.time.ns_per_s);
    try std.testing.expectApproxEqAbs(@as(f32, 0), bob(0), 0.001);
    try std.testing.expectApproxEqAbs(jump_bob_px, bob(@divFloor(period, 2)), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0), bob(period), 0.001);
    var t: i64 = 0;
    while (t < period) : (t += @divFloor(period, 37)) {
        const b = bob(t);
        try std.testing.expect(b >= -0.001 and b <= jump_bob_px + 0.001);
    }
}

test "the messages keep to a centered column once the chat is wide" {
    const narrow = column(360);
    try std.testing.expectEqual(@as(f32, 360 - 2 * pad_x), narrow.w);
    try std.testing.expectEqual(@as(f32, 0), narrow.off);
    const wide = column(1366);
    try std.testing.expectEqual(ui_file.chat_content_max - 8, wide.w);
    try std.testing.expectEqual((1366 - 32 - ui_file.chat_content_max) / 2, wide.off);
}
