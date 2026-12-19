//! The agent's questions, in a card that rises above the chat's message
//! box (the Codex CLI's request_user_input, as a question, never a
//! permission): the header, the question, its options as rows to click, and
//! "Omitir". The user can also type an answer in the message box and send
//! it; a lone number picks that option.
//!
//! Painted on one canvas, as the chat's messages are. The card's height is
//! a spring that pushes the list up as it grows, the card rises from behind
//! the message box while it fades in, and its rows come in one after the
//! other, like the menu of a slide element (`slides/toolbar/anim.zig`).
//! Picking a row lights it, then the card sinks back and closes.
//!
//! Any agent can ask through it: it answers whatever `ask.Ask` it was given.

const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const ask = @import("../ask.zig");
const chat_log = @import("chat_log.zig");
const chat_icons = @import("chat_icons.zig");
const chat_list = @import("chat_list.zig");
const fx = @import("fx.zig");
const ui = motor.ui;
const gpu = motor.renderer;
const w = motor.win32;
const Icon = chat_icons.Icon;

const pad: f32 = 14;
const header_h: f32 = 20;
const header_gap: f32 = 8;
const question_size: f32 = 15;
const question_lh: f32 = 21;
const question_gap: f32 = 12;
const row_inset: f32 = 8;
const row_px: f32 = 12;
const row_py: f32 = 10;
const row_gap: f32 = 6;
const badge: f32 = 22;
const badge_gap: f32 = 10;
const label_size: f32 = 14;
const label_lh: f32 = 20;
const desc_size: f32 = 12.5;
const desc_lh: f32 = 18;
const pill_h: f32 = 18;
const footer_gap: f32 = 10;
const footer_h: f32 = 26;
const skip_px: f32 = 11;

const card_bg: u32 = 0xFF0A2840;
const card_border: u32 = 0xFF1E5584;
const accent: u32 = 0xFF4FC3F7;
const header_text: u32 = 0xFF9EC3DC;
const text_main: u32 = 0xFFF2FAFD;
const text_muted: u32 = 0xFF8FB4CF;
const meta_text: u32 = 0xFF6F93AE;
const row_bg: u32 = 0xFF0D3352;
const row_hover_bg: u32 = 0xFF134468;
const row_border: u32 = 0xFF1F5480;
const row_picked_bg: u32 = 0xFF145A86;
const badge_bg: u32 = 0xFF16507A;
const badge_text: u32 = 0xFFD4EBF9;
const pill_bg: u32 = 0x334FC3F7;
const skip_hover_bg: u32 = 0x2E8CC4EC;

/// How long a picked row stays lit before the card leaves, in ms.
const pick_hold_ms: f32 = 130;
const close_ms: f32 = 170;

const height_open = motion.SpringConfig.of(0.46, 0.14);
const height_close = motion.SpringConfig.of(0.3, 0);

/// The message box's placeholder while a question shows.
pub const answer_placeholder = "Escribe tu respuesta...";

const HitKind = enum(u8) { row, skip };
const Hit = struct { kind: HitKind, index: usize, x: f32, y: f32, w: f32, h: f32 };
const max_hits = ask.max_options + 1;

pub const Panel = struct {
    a: std.mem.Allocator = undefined,
    icons: chat_icons.Cache = .{},
    height: ui.Store(f32) = undefined,
    canvas: ?*ui.Element = null,
    /// The message box, whose placeholder asks for the answer while a
    /// question shows.
    input: ?*ui.Element = null,
    placeholder: []const u8 = "",

    target: ?*ask.Ask = null,
    seq: u32 = 0,
    req: ?ask.Request = null,
    /// The question on screen.
    q: usize = 0,
    choices: [ask.max_questions]ask.Choice = [_]ask.Choice{.skipped} ** ask.max_questions,
    typed: [ask.max_questions]?[]u8 = [_]?[]u8{null} ** ask.max_questions,

    question: chat_log.Para = .{},
    labels: [ask.max_options]chat_log.Para = [_]chat_log.Para{.{}} ** ask.max_options,
    descs: [ask.max_options]chat_log.Para = [_]chat_log.Para{.{}} ** ask.max_options,

    clock: motion.Clock = .{},
    h: motion.Spring = motion.Spring.init(0, height_open),
    natural_h: f32 = 0,
    open_t0: i64 = 0,
    /// The rows came in again for the next question, from this side.
    swap_t0: i64 = 0,
    close_t0: i64 = 0,
    closing: bool = false,
    picked: ?usize = null,
    pick_t0: i64 = 0,

    mouse: ?[2]f32 = null,
    hover: [max_hits]motion.Spring = [_]motion.Spring{motion.Spring.init(0, motion.springs.color)} ** max_hits,
    hits: [max_hits]Hit = undefined,
    hit_count: usize = 0,

    pub fn init(self: *Panel, a: std.mem.Allocator) void {
        self.* = .{ .a = a, .icons = chat_icons.Cache.init(a), .height = ui.stores(f32, a, 0) };
    }

    pub fn deinit(self: *Panel) void {
        self.drop();
        self.question.deinit(self.a);
        for (&self.labels) |*p| p.deinit(self.a);
        for (&self.descs) |*p| p.deinit(self.a);
        self.icons.deinit();
        self.height.deinit();
    }

    fn drop(self: *Panel) void {
        if (self.req) |*r| r.deinit();
        self.req = null;
        self.target = null;
        for (&self.typed) |*t| {
            if (t.*) |s| self.a.free(s);
            t.* = null;
        }
    }

    /// A question is on screen and waits for its answer.
    pub fn isOpen(self: *const Panel) bool {
        return self.req != null and !self.closing;
    }

    fn current(self: *const Panel) ?*const ask.Question {
        const r = &(self.req orelse return null);
        if (self.q >= r.questions.len) return null;
        return &r.questions[self.q];
    }

    fn loadQuestion(self: *Panel) void {
        const q = self.current() orelse return;
        self.question.set(self.a, q.question);
        for (q.options, 0..) |o, i| {
            self.labels[i].set(self.a, o.label);
            self.descs[i].set(self.a, o.description);
        }
        for (&self.hover) |*h| h.snap(0);
        self.picked = null;
    }

    /// Shows a request taken from `target` (UI thread).
    pub fn show(self: *Panel, target: *ask.Ask, taken: ask.Ask.Taken) void {
        self.drop();
        self.target = target;
        self.seq = taken.seq;
        self.req = taken.request;
        self.q = 0;
        self.choices = [_]ask.Choice{.skipped} ** ask.max_questions;
        self.closing = false;
        self.close_t0 = 0;
        self.swap_t0 = 0;
        self.natural_h = 0;
        self.open_t0 = w.clockNow();
        self.h.setConfig(height_open);
        self.loadQuestion();
        if (self.input) |input| _ = input.placeholder(answer_placeholder);
    }

    /// The agent stopped waiting (the turn was stopped): the card leaves.
    pub fn sync(self: *Panel) void {
        const t = self.target orelse return;
        if (self.closing) return;
        if (!t.open(self.seq)) self.startClose(0);
    }

    fn startClose(self: *Panel, delay_ms: f32) void {
        self.closing = true;
        self.close_t0 = w.clockNow() + @as(i64, @intFromFloat(delay_ms * std.time.ns_per_ms));
        if (self.input) |input| _ = input.placeholder(self.placeholder);
    }

    /// Answers the question on screen; the next one comes in, or the
    /// answers go to the agent.
    fn answer(self: *Panel, c: ask.Choice) void {
        if (!self.isOpen()) return;
        const r = &self.req.?;
        self.choices[self.q] = c;
        if (self.q + 1 < r.questions.len) {
            self.q += 1;
            self.swap_t0 = w.clockNow();
            self.loadQuestion();
            return;
        }
        const choices = self.choices[0..r.questions.len];
        const result = ask.answerJson(self.a, r, choices) catch return;
        const summary = ask.summaryJson(self.a, r, choices) catch {
            self.a.free(result);
            return;
        };
        const reply = ask.Reply{ .result = result, .summary = summary };
        const t = self.target orelse {
            reply.deinit(self.a);
            return;
        };
        if (!t.complete(self.seq, reply)) reply.deinit(self.a);
        self.startClose(if (c == .option) pick_hold_ms else 0);
    }

    fn pick(self: *Panel, index: usize) void {
        self.picked = index;
        self.pick_t0 = w.clockNow();
        self.answer(.{ .option = index });
    }

    /// The text the user sent from the message box answers the question
    /// on screen. False when no question shows (it is a new message).
    pub fn answerText(self: *Panel, text: []const u8) bool {
        if (!self.isOpen()) return false;
        const q = self.current() orelse return false;
        const trimmed = std.mem.trim(u8, text, " \t\r\n");
        if (trimmed.len == 0) return true;
        const c = ask.choiceForText(q, trimmed);
        switch (c) {
            .text => |t| {
                const owned = self.a.dupe(u8, t) catch return true;
                if (self.typed[self.q]) |old| self.a.free(old);
                self.typed[self.q] = owned;
                self.answer(.{ .text = owned });
            },
            .option => |i| self.pick(i),
            .skipped => self.answer(.skipped),
        }
        return true;
    }

    pub fn skip(self: *Panel) void {
        self.answer(.skipped);
    }
};

pub fn build(a: std.mem.Allocator, p: *Panel) !*ui.Element {
    const canvas = try ui.canvas(a);
    _ = canvas.wFull().h(ui.px(0)).flexShrink(0)
        .paintCanvasText(paint, p, true)
        .on_pointer_move_fn(onMove, p)
        .on_hover_fn(onHover, p)
        .on_click_fn(onClick, p)
        .cursorAt(cursorAt, p);
    try ui.heightStore(a, canvas, &p.height);
    p.canvas = canvas;
    try fx.custom(a, p, stepFn);
    return canvas;
}

fn of(ctx: ?*anyopaque) *Panel {
    return @ptrCast(@alignCast(ctx.?));
}

fn hitAt(p: *const Panel, x: f32, y: f32) ?Hit {
    if (!p.isOpen()) return null;
    for (p.hits[0..p.hit_count]) |h| {
        if (x >= h.x and x <= h.x + h.w and y >= h.y and y <= h.y + h.h) return h;
    }
    return null;
}

fn hoverSlot(h: Hit) usize {
    return if (h.kind == .skip) ask.max_options else h.index;
}

fn onMove(x: f32, y: f32, ctx: ?*anyopaque) bool {
    of(ctx).mouse = .{ x, y };
    return true;
}

fn onHover(hovered: bool, ctx: ?*anyopaque) void {
    if (!hovered) of(ctx).mouse = null;
}

fn onClick(ctx: ?*anyopaque) void {
    const p = of(ctx);
    const m = p.mouse orelse return;
    const h = hitAt(p, m[0], m[1]) orelse return;
    switch (h.kind) {
        .row => p.pick(h.index),
        .skip => p.skip(),
    }
}

fn cursorAt(x: f32, y: f32, ctx: ?*anyopaque) gpu.Cursor {
    return if (hitAt(of(ctx), x, y) != null) .pointer else .arrow;
}

fn elapsedMs(now: i64, t0: i64) f32 {
    return @as(f32, @floatFromInt(now - t0)) / std.time.ns_per_ms;
}

fn eased(kind: motion.Ease, now: i64, t0: i64, delay_ms: f32, dur_ms: f32) f32 {
    if (t0 == 0) return 1;
    return motion.ease(kind, std.math.clamp((elapsedMs(now, t0) - delay_ms) / dur_ms, 0, 1));
}

/// Moves the card's height toward its content (open) or to nothing
/// (closed), and lets the request go once the card is gone.
fn stepFn(raw: *anyopaque, dt: f32, now: i64) bool {
    const p: *Panel = @ptrCast(@alignCast(raw));
    if (p.req == null and p.h.value() <= 0.01 and !p.h.active()) return false;
    var want: f32 = p.natural_h;
    if (p.closing and now >= p.close_t0) {
        if (p.h.target() != 0) {
            p.h.setConfig(height_close);
            p.h.to(0);
        }
        want = 0;
    } else {
        p.h.to(want);
    }
    for (&p.hover) |*hv| _ = hv.step(dt);
    _ = p.h.step(dt);
    var h = @max(p.h.value(), 0);
    if (p.closing and now >= p.close_t0 and elapsedMs(now, p.close_t0) >= close_ms and h < 0.5) {
        p.h.snap(0);
        h = 0;
        p.drop();
        p.closing = false;
        p.natural_h = 0;
    }
    // One pixel while a question waits to be measured, so the canvas paints.
    if (p.req != null and h < 1) h = 1;
    p.height.set(@round(h * 4) / 4);
    return true;
}

/// Draws in logical px from the card's top-left corner, clipped to the
/// canvas.
const Pt = struct {
    rr: *gpu.Renderer,
    ts: *ui.Typesetter,
    icons: *chat_icons.Cache,
    x0: f32,
    y0: f32,
    k: f32,
    clip: [4]f32,
    alpha: f32 = 1,
    dx: f32 = 0,
    dy: f32 = 0,

    fn X(p: *const Pt, x: f32) f32 {
        return p.x0 + (x + p.dx) * p.k;
    }

    fn Y(p: *const Pt, y: f32) f32 {
        return p.y0 + (y + p.dy) * p.k;
    }

    fn col(p: *const Pt, argb: u32, mul: f32) gpu.Color {
        const a = @as(f32, @floatFromInt((argb >> 24) & 0xFF)) / 255 * std.math.clamp(mul * p.alpha, 0, 1);
        return .{
            .r = @as(f32, @floatFromInt((argb >> 16) & 0xFF)) / 255 * a,
            .g = @as(f32, @floatFromInt((argb >> 8) & 0xFF)) / 255 * a,
            .b = @as(f32, @floatFromInt(argb & 0xFF)) / 255 * a,
            .a = a,
        };
    }

    fn box(p: *const Pt, x: f32, y: f32, bw: f32, bh: f32, radius: f32, fill: u32, border: u32, mul: f32) void {
        const k = p.k;
        const r: gpu.Radii = .{ .tl = radius * k, .tr = radius * k, .br = radius * k, .bl = radius * k };
        const c = chat_list.clipBox(p.Y(y), bh * k, p.clip[1], p.clip[3], r) orelse return;
        const left = p.X(x);
        const wd = bw * k;
        if (border == 0) {
            p.rr.rectRounded(left, c.y, wd, c.h, c.radii, 0, p.col(fill, mul), p.col(fill, mul));
            return;
        }
        if (!c.cut_top and !c.cut_bottom) {
            p.rr.rectRounded(left, c.y, wd, c.h, c.radii, k, p.col(fill, mul), p.col(border, mul));
            return;
        }
        p.rr.rectRounded(left, c.y, wd, c.h, c.radii, 0, p.col(border, mul), p.col(border, mul));
        const it: f32 = if (c.cut_top) 0 else k;
        const ib: f32 = if (c.cut_bottom) 0 else k;
        const inner: gpu.Radii = .{ .tl = @max(0, c.radii.tl - k), .tr = @max(0, c.radii.tr - k), .br = @max(0, c.radii.br - k), .bl = @max(0, c.radii.bl - k) };
        p.rr.rectRounded(left + k, c.y + it, wd - 2 * k, c.h - it - ib, inner, 0, p.col(fill, mul), p.col(fill, mul));
    }

    fn visible(p: *const Pt, y: f32, h: f32) bool {
        const top = p.Y(y);
        return top + h * p.k >= p.clip[1] and top <= p.clip[3];
    }

    fn text(p: *const Pt, s: []const u8, x: f32, y: f32, h: f32, size: f32, weight: u16, argb: u32, mul: f32) f32 {
        if (!p.visible(y, h) or s.len == 0) return x + p.width(s, size, weight);
        const prev = p.ts.useWeight(weight);
        defer p.ts.restoreFace(prev);
        const px = size * p.k;
        const m = p.ts.font.metrics(px);
        const nat = m.ascent + m.descent + m.line_gap;
        const baseline = @round(p.Y(y) + (h * p.k - nat) / 2 + m.ascent);
        const end = p.ts.drawRunClipped(p.rr, s, px, p.X(x), baseline, p.col(argb, mul), p.clip[0], p.clip[1], p.clip[2], p.clip[3]);
        return (end - p.x0) / p.k - p.dx;
    }

    fn width(p: *const Pt, s: []const u8, size: f32, weight: u16) f32 {
        const prev = p.ts.useWeight(weight);
        defer p.ts.restoreFace(prev);
        return p.ts.width(s, size);
    }

    fn para(p: *const Pt, t: *const chat_log.Para, x: f32, y: f32, size: f32, lh: f32, weight: u16, argb: u32, mul: f32) void {
        const prev = p.ts.useWeight(weight);
        defer p.ts.restoreFace(prev);
        const px = size * p.k;
        const space = p.ts.width(" ", px);
        const fm = p.ts.font.metrics(px);
        const nat = fm.ascent + fm.descent + fm.line_gap;
        for (t.lines.items, 0..) |l, li| {
            const ly = y + @as(f32, @floatFromInt(li)) * lh;
            if (!p.visible(ly, lh)) continue;
            const baseline = @round(p.Y(ly) + (lh * p.k - nat) / 2 + fm.ascent);
            var pen = p.X(x);
            var wi = l.start;
            while (wi < l.end) : (wi += 1) {
                if (wi > l.start) pen += space;
                pen = p.ts.drawRunClipped(p.rr, l.piece(t.words.items, wi), px, pen, baseline, p.col(argb, mul), p.clip[0], p.clip[1], p.clip[2], p.clip[3]);
            }
        }
    }

    fn icon(p: *const Pt, ic: Icon, x: f32, y: f32, size: f32, argb: u32, mul: f32) void {
        if (!p.visible(y, size)) return;
        const img = p.icons.get(p.rr, ic, size * p.k, argb) orelse return;
        p.rr.drawImageClippedAlpha(p.X(x), p.Y(y), size * p.k, size * p.k, img, p.clip[0], p.clip[1], p.clip[2], p.clip[3], std.math.clamp(mul * p.alpha, 0, 1));
    }
};

fn addHit(p: *Panel, h: Hit) void {
    if (p.hit_count >= max_hits) return;
    p.hits[p.hit_count] = h;
    p.hit_count += 1;
}

/// How a piece of the card comes in: the `i`-th piece fades up a little
/// later than the one before (the slide element menu's stagger); after a
/// new question it also slides in from the right.
fn piece(p: *const Panel, now: i64, i: usize) struct { alpha: f32, dx: f32, dy: f32 } {
    const fi: f32 = @floatFromInt(i);
    const t = eased(.power3_out, now, p.open_t0, 60 + 34 * fi, 260);
    const s = eased(.power3_out, now, p.swap_t0, 20 * fi, 240);
    return .{ .alpha = t * s, .dx = 16 * (1 - s), .dy = 8 * (1 - t) };
}

const pill_label = "Recomendada";
const hint = "O escribe tu respuesta abajo";
const skip_label = "Omitir";

/// Lays the question out (and draws it when `draw`). Returns the card's
/// height.
fn layoutCard(p: *Panel, pt: *Pt, cw: f32, now: i64, draw: bool) f32 {
    const q = p.current() orelse return 0;
    const r = &p.req.?;
    const base_alpha = pt.alpha;
    defer {
        pt.alpha = base_alpha;
        pt.dx = 0;
        pt.dy = 0;
    }
    var y: f32 = pad;
    var n: usize = 0;
    // Header: icon, the agent's short label, and which question this is.
    if (draw) {
        const pc = piece(p, now, n);
        pt.alpha = base_alpha * pc.alpha;
        pt.dx = pc.dx;
        pt.dy = pc.dy;
        pt.icon(.message_question, pad, y + (header_h - 16) / 2, 16, accent, 1);
        const head = if (q.header.len > 0) q.header else "Pregunta";
        _ = pt.text(head, pad + 16 + 8, y, header_h, 12.5, 700, header_text, 1);
        if (r.questions.len > 1) {
            var buf: [24]u8 = undefined;
            const count = std.fmt.bufPrint(&buf, "{d} de {d}", .{ p.q + 1, r.questions.len }) catch "";
            const tw = pt.width(count, 12, 400);
            _ = pt.text(count, cw - pad - tw, y, header_h, 12, 400, meta_text, 1);
        }
    }
    n += 1;
    y += header_h + header_gap;

    p.question.layoutWeight(p.a, pt.ts, cw - 2 * pad, question_size, 700);
    if (draw) {
        const pc = piece(p, now, n);
        pt.alpha = base_alpha * pc.alpha;
        pt.dx = pc.dx;
        pt.dy = pc.dy;
        pt.para(&p.question, pad, y, question_size, question_lh, 700, text_main, 1);
    }
    n += 1;
    y += @as(f32, @floatFromInt(p.question.lineCount())) * question_lh + question_gap;

    // The options, one row each.
    const rx = row_inset;
    const rw = cw - 2 * row_inset;
    const tx = rx + row_px + badge + badge_gap;
    for (q.options, 0..) |o, i| {
        const pill_w = if (o.recommended) pt.width(pill_label, 11, 700) + 14 else 0;
        const label_w = rw - (tx - rx) - row_px - (if (pill_w > 0) pill_w + 8 else 0);
        p.labels[i].layoutWeight(p.a, pt.ts, @max(label_w, 40), label_size, 700);
        const has_desc = o.description.len > 0;
        if (has_desc) p.descs[i].layout(p.a, pt.ts, @max(rw - (tx - rx) - row_px, 40), desc_size);
        const label_h = @as(f32, @floatFromInt(p.labels[i].lineCount())) * label_lh;
        const desc_h = if (has_desc) 2 + @as(f32, @floatFromInt(p.descs[i].lineCount())) * desc_lh else 0;
        const rh = row_py * 2 + label_h + desc_h;
        if (draw) {
            const pc = piece(p, now, n);
            pt.alpha = base_alpha * pc.alpha;
            pt.dx = pc.dx;
            pt.dy = pc.dy;
            const hv = std.math.clamp(p.hover[i].value(), 0, 1);
            const lit = p.picked != null and p.picked.? == i;
            const flash = if (lit) 1 - 0.35 * eased(.power2_out, now, p.pick_t0, 0, 260) else 0;
            var bg = chat_list.mixArgb(row_bg, row_hover_bg, hv);
            if (lit) bg = chat_list.mixArgb(bg, row_picked_bg, flash);
            const border = if (lit or o.recommended) chat_list.mixArgb(row_border, accent, if (lit) 1 else 0.55) else row_border;
            // A hovered row lifts by a pixel; the picked one sinks back.
            const lift = hv * 1 - (if (lit) 1 - eased(.back_out, now, p.pick_t0, 0, 220) else 0) * 1.5;
            pt.dy -= lift;
            pt.box(rx, y, rw, rh, 11, bg, border, 1);
            const by = y + row_py + (label_lh - badge) / 2;
            pt.box(rx + row_px, by, badge, badge, 999, if (lit) accent else badge_bg, 0, 1);
            var nb: [4]u8 = undefined;
            const num = std.fmt.bufPrint(&nb, "{d}", .{i + 1}) catch "";
            const nw = pt.width(num, 12, 700);
            _ = pt.text(num, rx + row_px + (badge - nw) / 2, by, badge, 12, 700, if (lit) 0xFF06243A else badge_text, 1);
            pt.para(&p.labels[i], tx, y + row_py, label_size, label_lh, 700, text_main, 1);
            if (pill_w > 0) {
                const px_ = rx + rw - row_px - pill_w;
                const py_ = y + row_py + (label_lh - pill_h) / 2;
                pt.box(px_, py_, pill_w, pill_h, 999, pill_bg, 0, 1);
                _ = pt.text(pill_label, px_ + 7, py_, pill_h, 11, 700, accent, 1);
            }
            if (has_desc) pt.para(&p.descs[i], tx, y + row_py + label_h + 2, desc_size, desc_lh, 400, text_muted, 1);
            if (!p.closing) addHit(p, .{ .kind = .row, .index = i, .x = rx, .y = y + pt.dy, .w = rw, .h = rh });
        }
        n += 1;
        y += rh + row_gap;
    }
    y += footer_gap - row_gap;

    // The hint and "Omitir".
    if (draw) {
        const pc = piece(p, now, n);
        pt.alpha = base_alpha * pc.alpha;
        pt.dx = pc.dx;
        pt.dy = pc.dy;
        _ = pt.text(hint, pad, y, footer_h, 12, 400, meta_text, 1);
        const sw = pt.width(skip_label, 12.5, 700) + 2 * skip_px;
        const sx = cw - pad + 4 - sw;
        const hv = std.math.clamp(p.hover[ask.max_options].value(), 0, 1);
        if (hv > 0.01) pt.box(sx, y, sw, footer_h, 999, skip_hover_bg, 0, hv);
        _ = pt.text(skip_label, sx + skip_px, y, footer_h, 12.5, 700, chat_list.mixArgb(header_text, text_main, hv), 1);
        if (!p.closing) addHit(p, .{ .kind = .skip, .index = 0, .x = sx, .y = y + pt.dy, .w = sw, .h = footer_h });
    }
    y += footer_h + pad;
    return y;
}

fn paint(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, wpx: f32, hpx: f32, k: f32, ctx: ?*anyopaque) void {
    const p = of(ctx);
    // Hover follows the pointer over the rows drawn last frame.
    const hot: ?usize = if (p.mouse) |m| if (hitAt(p, m[0], m[1])) |h| hoverSlot(h) else null else null;
    for (&p.hover, 0..) |*hv, i| hv.to(if (hot != null and hot.? == i) 1 else 0);
    p.hit_count = 0;
    if (p.req == null or !(wpx > 0 and hpx > 0 and k > 0)) return;
    const now = w.clockNow();
    const cw = wpx / k;
    var pt = Pt{ .rr = rr, .ts = ts, .icons = &p.icons, .x0 = x, .y0 = y, .k = k, .clip = .{ x, y, x + wpx, y + hpx } };
    // Measure, then draw the card anchored to the canvas's bottom, so it
    // rises from behind the message box as the canvas grows.
    const card_h = layoutCard(p, &pt, cw, now, false);
    p.natural_h = card_h + 10;
    const top = hpx / k - p.natural_h;
    const enter = eased(.power2_out, now, p.open_t0, 0, 200);
    const leave = if (p.closing) eased(.power2_in, now, p.close_t0, 0, close_ms) else 0;
    pt.alpha = enter * (1 - leave);
    if (pt.alpha <= 0.002) return;
    pt.y0 = y + top * k + leave * 6 * k;
    const rise = (1 - eased(.back_out_soft, now, p.open_t0, 0, 420)) * 14;
    pt.y0 += rise * k;
    pt.box(0, 0, cw, card_h, 16, card_bg, card_border, 1);
    // Hits are kept in canvas px (the card's offset added).
    const off_y = (pt.y0 - y) / k;
    const before = p.hit_count;
    _ = layoutCard(p, &pt, cw, now, true);
    for (p.hits[before..p.hit_count]) |*h| h.y += off_y;
}

test "a typed answer, a picked row and a skip each answer their question" {
    const a = std.testing.allocator;
    var p = Panel{ .a = a };
    defer {
        p.drop();
        p.question.deinit(a);
        for (&p.labels) |*l| l.deinit(a);
        for (&p.descs) |*d| d.deinit(a);
    }
    var target = ask.Ask{};
    var req = try ask.parse(a,
        \\{"questions":[{"id":"t","question":"¿Cuál?","options":[{"label":"A","description":""},{"label":"B","description":""}]},
        \\{"id":"c","question":"¿Color?","options":["Rojo","Azul"]}]}
    );
    defer req.deinit();
    target.stage = .shown;
    target.seq = 4;
    p.show(&target, .{ .seq = 4, .request = try req.clone(a) });
    try std.testing.expect(p.isOpen());
    try std.testing.expect(p.answerText("2"));
    try std.testing.expectEqual(@as(usize, 1), p.q);
    try std.testing.expectEqual(@as(usize, 1), p.choices[0].option);
    try std.testing.expect(p.answerText("verde agua"));
    try std.testing.expect(!p.isOpen());
    const reply = target.reply.?;
    defer reply.deinit(a);
    try std.testing.expectEqualStrings("{\"answers\":{\"t\":{\"answers\":[\"B\"]},\"c\":{\"answers\":[\"user_note: verde agua\"]}}}", reply.result);
    try std.testing.expect(!p.answerText("otra cosa"));
}
