//! The agent's questions, in a compact card that sits on top of the chat's
//! message box (the Codex CLI's request_user_input, as a question, never a
//! permission). One question at a time: a header row with the question
//! icon, the "1/3" pager with its arrows, fold and close; the question; its
//! options as tight numbered rows; and a last row for a written answer with
//! "Omitir" and "Continuar". The user can also type an answer in the message
//! box and send it; a lone number picks that option. Every icon is Tabler's.
//!
//! Painted on one canvas, as the chat's messages are. The card's height is
//! a spring that pushes the list up as it grows, the card rises from behind
//! the message box while it fades in, and its rows come in one after the
//! other, like the menu of a slide element (`slides/toolbar/anim.zig`).
//! Folding springs the card down to its header row. Picking a row lights
//! it, then the next question slides in, or the card sinks back and closes.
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

/// The card is inset from the message box's sides and its bottom edge hides
/// behind the box, so it reads as one piece with it.
const side: f32 = 12;
const tuck: f32 = 24;
const pad: f32 = 12;
const top_pad: f32 = 9;
const head_h: f32 = 22;
const head_icon: f32 = 16;
const ctl: f32 = 22;
const ctl_icon: f32 = 15;
const head_gap: f32 = 4;
const question_size: f32 = 14;
const question_lh: f32 = 19;
const question_gap: f32 = 6;
const row_inset: f32 = 6;
const row_py: f32 = 5;
const badge: f32 = 18;
const badge_gap: f32 = 9;
const label_size: f32 = 13.5;
const label_lh: f32 = 18;
const desc_size: f32 = 12;
const desc_lh: f32 = 16;
const pill_h: f32 = 16;
const foot_h: f32 = 28;
const bottom_pad: f32 = 8;
const cont_h: f32 = 24;
const cont_px: f32 = 11;
const skip_px: f32 = 9;

const card_bg: u32 = 0xFF0A2840;
const card_border: u32 = 0xFF1E5584;
const accent: u32 = 0xFF4FC3F7;
const accent_hover: u32 = 0xFF8AD8FA;
const on_accent: u32 = 0xFF06243A;
const header_text: u32 = 0xFF9EC3DC;
const text_main: u32 = 0xFFF2FAFD;
const text_muted: u32 = 0xFF8FB4CF;
const meta_text: u32 = 0xFF6F93AE;
const row_hover_bg: u32 = 0xFF113D60;
const row_picked_bg: u32 = 0xFF145A86;
const badge_bg: u32 = 0xFF123F62;
const badge_text: u32 = 0xFFD4EBF9;
const pill_bg: u32 = 0x334FC3F7;
const ctl_hover_bg: u32 = 0x2E8CC4EC;

/// How long a picked row stays lit before the card moves on, in ms.
const pick_hold_ms: f32 = 130;
const close_ms: f32 = 170;

const height_open = motion.SpringConfig.of(0.46, 0.14);
const height_close = motion.SpringConfig.of(0.3, 0);
const fold_spring = motion.SpringConfig.of(0.34, 0.06);

/// The message box's placeholder while a question shows.
pub const answer_placeholder = "Escribe tu respuesta...";

const HitKind = enum(u8) { row, other, skip, cont, prev, next, fold, close };
const Hit = struct { kind: HitKind, index: usize, x: f32, y: f32, w: f32, h: f32 };
const hover_slots = ask.max_options + 7;
const max_hits = hover_slots;

fn slotOf(kind: HitKind, index: usize) usize {
    return switch (kind) {
        .row => index,
        else => ask.max_options + @as(usize, @intFromEnum(kind)) - 1,
    };
}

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
    /// Which questions the user answered (picked, typed or skipped).
    answered: [ask.max_questions]bool = [_]bool{false} ** ask.max_questions,
    typed: [ask.max_questions]?[]u8 = [_]?[]u8{null} ** ask.max_questions,

    question: chat_log.Para = .{},
    labels: [ask.max_options]chat_log.Para = [_]chat_log.Para{.{}} ** ask.max_options,

    clock: motion.Clock = .{},
    h: motion.Spring = motion.Spring.init(0, height_open),
    natural_h: f32 = 0,
    /// 0 open, 1 folded to the header row.
    fold: motion.Spring = motion.Spring.init(0, fold_spring),
    folded: bool = false,
    open_t0: i64 = 0,
    /// The rows came in again for another question, from this side
    /// (1 from the right, -1 from the left).
    swap_t0: i64 = 0,
    swap_dir: f32 = 1,
    close_t0: i64 = 0,
    closing: bool = false,
    picked: ?usize = null,
    pick_t0: i64 = 0,
    /// A picked row moves on to the next question once it has been lit.
    advance_at: i64 = 0,

    mouse: ?[2]f32 = null,
    hover: [hover_slots]motion.Spring = [_]motion.Spring{motion.Spring.init(0, motion.springs.color)} ** hover_slots,
    hits: [max_hits]Hit = undefined,
    hit_count: usize = 0,

    pub fn init(self: *Panel, a: std.mem.Allocator) void {
        self.* = .{ .a = a, .icons = chat_icons.Cache.init(a), .height = ui.stores(f32, a, 0) };
    }

    pub fn deinit(self: *Panel) void {
        self.drop();
        self.question.deinit(self.a);
        for (&self.labels) |*p| p.deinit(self.a);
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

    fn count(self: *const Panel) usize {
        return if (self.req) |r| r.questions.len else 0;
    }

    fn current(self: *const Panel) ?*const ask.Question {
        const r = &(self.req orelse return null);
        if (self.q >= r.questions.len) return null;
        return &r.questions[self.q];
    }

    fn loadQuestion(self: *Panel) void {
        const q = self.current() orelse return;
        self.question.set(self.a, q.question);
        for (q.options, 0..) |o, i| self.labels[i].set(self.a, o.label);
        for (&self.hover) |*h| h.snap(0);
        self.picked = null;
        self.advance_at = 0;
    }

    /// Shows a request taken from `target` (UI thread).
    pub fn show(self: *Panel, target: *ask.Ask, taken: ask.Ask.Taken) void {
        self.drop();
        self.target = target;
        self.seq = taken.seq;
        self.req = taken.request;
        self.q = 0;
        self.choices = [_]ask.Choice{.skipped} ** ask.max_questions;
        self.answered = [_]bool{false} ** ask.max_questions;
        self.closing = false;
        self.close_t0 = 0;
        self.swap_t0 = 0;
        self.swap_dir = 1;
        self.natural_h = 0;
        self.folded = false;
        self.fold.snap(0);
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

    /// Goes to another question, sliding its rows in from `dir`'s side.
    fn goTo(self: *Panel, index: usize, dir: f32) void {
        if (index >= self.count() or index == self.q) return;
        self.q = index;
        self.swap_t0 = w.clockNow();
        self.swap_dir = dir;
        self.loadQuestion();
        // Folded, a new question opens the card so its options show.
        self.setFolded(false);
    }

    /// The first question after the one on screen that has no answer yet,
    /// or null when every one is answered.
    fn nextOpen(self: *const Panel) ?usize {
        const n = self.count();
        var i = self.q + 1;
        while (i < n) : (i += 1) if (!self.answered[i]) return i;
        i = 0;
        while (i < self.q) : (i += 1) if (!self.answered[i]) return i;
        return null;
    }

    /// Records the answer to the question on screen; the next unanswered
    /// one comes in, or the answers go to the agent.
    fn answer(self: *Panel, c: ask.Choice) void {
        if (!self.isOpen()) return;
        self.choices[self.q] = c;
        self.answered[self.q] = true;
        self.moveOn(if (c == .option) pick_hold_ms else 0);
    }

    fn moveOn(self: *Panel, hold_ms: f32) void {
        if (self.nextOpen()) |i| {
            if (hold_ms > 0) {
                self.advance_at = w.clockNow() + @as(i64, @intFromFloat(hold_ms * std.time.ns_per_ms));
                return;
            }
            self.goTo(i, if (i > self.q) 1 else -1);
            return;
        }
        self.submit(hold_ms);
    }

    /// Sends every answer to the agent (an unanswered question counts as
    /// skipped) and the card leaves.
    fn submit(self: *Panel, hold_ms: f32) void {
        if (!self.isOpen()) return;
        const r = &self.req.?;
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
        self.advance_at = 0;
        self.startClose(hold_ms);
    }

    fn pick(self: *Panel, index: usize) void {
        if (self.advance_at != 0) return;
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
        if (self.advance_at != 0) return;
        self.answer(.skipped);
    }

    /// "Continuar": what is written in the message box answers the
    /// question on screen; with nothing written it keeps its answer (or
    /// counts as skipped) and the next question comes in, or the answers go.
    pub fn proceed(self: *Panel) void {
        if (!self.isOpen() or self.advance_at != 0) return;
        if (self.input) |input| {
            const typed = std.mem.trim(u8, input.getValue(), " \t\r\n");
            if (typed.len > 0) {
                _ = self.answerText(typed);
                _ = input.value("");
                return;
            }
        }
        self.answered[self.q] = true;
        self.moveOn(0);
    }

    /// The close button: every unanswered question counts as skipped and
    /// the answers go to the agent.
    pub fn dismiss(self: *Panel) void {
        self.submit(0);
    }

    fn setFolded(self: *Panel, folded: bool) void {
        self.folded = folded;
        self.fold.to(if (folded) 1 else 0);
    }

    /// "Otra respuesta": the answer is written in the message box.
    fn writeOther(self: *Panel) void {
        if (self.input) |input| ui.requestFocus(input);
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
    // A click on the card leaves the message box focused, so a written
    // answer can be typed right away.
    if (p.input) |input| _ = canvas.focusTo(input);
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
        .other => p.writeOther(),
        .skip => p.skip(),
        .cont => p.proceed(),
        .prev => if (p.q > 0) p.goTo(p.q - 1, -1),
        .next => p.goTo(p.q + 1, 1),
        .fold => p.setFolded(!p.folded),
        .close => p.dismiss(),
    }
}

fn cursorAt(x: f32, y: f32, ctx: ?*anyopaque) gpu.Cursor {
    const h = hitAt(of(ctx), x, y) orelse return .arrow;
    return if (h.kind == .other) .ibeam else .pointer;
}

fn elapsedMs(now: i64, t0: i64) f32 {
    return @as(f32, @floatFromInt(now - t0)) / std.time.ns_per_ms;
}

fn eased(kind: motion.Ease, now: i64, t0: i64, delay_ms: f32, dur_ms: f32) f32 {
    if (t0 == 0) return 1;
    return motion.ease(kind, std.math.clamp((elapsedMs(now, t0) - delay_ms) / dur_ms, 0, 1));
}

/// Moves the card's height toward its content (open) or to nothing
/// (closed), moves on after a picked row was lit, and lets the request go
/// once the card is gone.
fn stepFn(raw: *anyopaque, dt: f32, now: i64) bool {
    const p: *Panel = @ptrCast(@alignCast(raw));
    if (p.req == null and p.h.value() <= 0.01 and !p.h.active()) return false;
    if (p.advance_at != 0 and now >= p.advance_at and p.isOpen()) {
        p.advance_at = 0;
        if (p.nextOpen()) |i| p.goTo(i, if (i > p.q) 1 else -1) else p.submit(0);
    }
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
    const folding = p.fold.step(dt);
    _ = p.h.step(dt);
    // While the card folds or unfolds, its own height already moves on a
    // spring: the canvas follows it exactly instead of lagging behind.
    if ((folding or p.fold.active()) and !p.closing) p.h.snap(want);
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

    /// One line of text cut to `max_w`, ending in "..." when it is cut.
    fn textFit(p: *const Pt, s: []const u8, x: f32, y: f32, h: f32, size: f32, weight: u16, argb: u32, mul: f32, max_w: f32) void {
        if (max_w <= 0) return;
        if (p.width(s, size, weight) <= max_w) {
            _ = p.text(s, x, y, h, size, weight, argb, mul);
            return;
        }
        const dots = "...";
        const room = max_w - p.width(dots, size, weight);
        var end = s.len;
        while (end > 0) {
            end -= 1;
            while (end > 0 and (s[end] & 0xC0) == 0x80) end -= 1;
            if (p.width(s[0..end], size, weight) <= room) break;
        }
        const cut = std.mem.trimRight(u8, s[0..end], " ");
        const after = p.text(cut, x, y, h, size, weight, argb, mul);
        _ = p.text(dots, after, y, h, size, weight, argb, mul);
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

fn hoverOf(p: *const Panel, kind: HitKind, index: usize) f32 {
    return std.math.clamp(p.hover[slotOf(kind, index)].value(), 0, 1);
}

/// How a piece of the card comes in: the `i`-th piece fades up a little
/// later than the one before (the slide element menu's stagger); after
/// another question it also slides in from the side it came from.
fn piece(p: *const Panel, now: i64, i: usize) struct { alpha: f32, dx: f32, dy: f32 } {
    const fi: f32 = @floatFromInt(i);
    const t = eased(.power3_out, now, p.open_t0, 60 + 30 * fi, 260);
    const s = eased(.power3_out, now, p.swap_t0, 18 * fi, 240);
    return .{ .alpha = t * s, .dx = 14 * p.swap_dir * (1 - s), .dy = 6 * (1 - t) };
}

const pill_label = "Recomendada";
const other_label = "Otra respuesta";
const skip_label = "Omitir";
const next_label = "Continuar";
const send_label = "Enviar";

fn usePiece(p: *const Panel, pt: *Pt, base: f32, now: i64, i: usize, extra: f32) void {
    const pc = piece(p, now, i);
    pt.alpha = base * pc.alpha * extra;
    pt.dx = pc.dx;
    pt.dy = pc.dy;
}

/// A round icon button of the header; `enabled` false draws it dimmed and
/// gives it no hit.
fn ctlButton(p: *Panel, pt: *Pt, kind: HitKind, ic: Icon, x: f32, y: f32, enabled: bool) void {
    const hv = if (enabled) hoverOf(p, kind, 0) else 0;
    if (hv > 0.01) pt.box(x, y, ctl, ctl, 999, ctl_hover_bg, 0, hv);
    const off = (ctl - ctl_icon) / 2;
    pt.icon(ic, x + off, y + off, ctl_icon, text_main, if (enabled) 0.62 + 0.38 * hv else 0.25);
    if (enabled and !p.closing) addHit(p, .{ .kind = kind, .index = 0, .x = x, .y = y + pt.dy, .w = ctl, .h = ctl });
}

/// The header row: question icon, a label, the pager, fold and close.
/// `f` is how folded the card is.
fn drawHeader(p: *Panel, pt: *Pt, q: *const ask.Question, cw: f32, y: f32, f: f32) void {
    const n = p.count();
    pt.icon(.help_circle, pad, y + (head_h - head_icon) / 2, head_icon, accent, 1);
    var x = cw - pad + 4 - ctl;
    ctlButton(p, pt, .close, .x, x, y, true);
    x -= ctl;
    // The fold arrow turns over as the card folds: down while open, up
    // while folded.
    const fold_hv = hoverOf(p, .fold, 0);
    if (fold_hv > 0.01) pt.box(x, y, ctl, ctl, 999, ctl_hover_bg, 0, fold_hv);
    const off = (ctl - ctl_icon) / 2;
    const fold_mul = 0.62 + 0.38 * fold_hv;
    pt.icon(.chevron_down, x + off, y + off + 2 * f, ctl_icon, text_main, fold_mul * (1 - f));
    pt.icon(.chevron_up, x + off, y + off - 2 * (1 - f), ctl_icon, text_main, fold_mul * f);
    if (!p.closing) addHit(p, .{ .kind = .fold, .index = 0, .x = x, .y = y + pt.dy, .w = ctl, .h = ctl });
    if (n > 1) {
        x -= ctl + 4;
        ctlButton(p, pt, .next, .chevron_right, x, y, p.q + 1 < n);
        var buf: [16]u8 = undefined;
        const page = std.fmt.bufPrint(&buf, "{d}/{d}", .{ p.q + 1, n }) catch "";
        const tw = pt.width(page, 12.5, 700);
        x -= tw + 4;
        _ = pt.text(page, x, y, head_h, 12.5, 700, header_text, 1);
        x -= ctl + 2;
        ctlButton(p, pt, .prev, .chevron_left, x, y, p.q > 0);
    }
    // Open, the label is the agent's short header; folded, the question
    // itself, cut to one line.
    const lx = pad + head_icon + 8;
    const room = x - 6 - lx;
    const head = if (q.header.len > 0) q.header else "Pregunta";
    const base = pt.alpha;
    pt.alpha = base * (1 - f);
    pt.textFit(head, lx, y, head_h, 12.5, 700, header_text, 1, room);
    pt.alpha = base * f;
    pt.textFit(q.question, lx, y, head_h, 13.5, 700, text_main, 1, room);
    pt.alpha = base;
}

/// The card's height folded to its header row.
const folded_h: f32 = top_pad + head_h + top_pad;

/// Lays the open card out (and draws it when `draw`). Returns its height.
fn layoutCard(p: *Panel, pt: *Pt, cw: f32, now: i64, draw: bool, f: f32) f32 {
    const q = p.current() orelse return 0;
    const n_q = p.count();
    const base_alpha = pt.alpha;
    defer {
        pt.alpha = base_alpha;
        pt.dx = 0;
        pt.dy = 0;
    }
    const open = 1 - f;
    var y: f32 = top_pad;
    var n: usize = 0;
    if (draw) {
        usePiece(p, pt, base_alpha, now, n, 1);
        drawHeader(p, pt, q, cw, y, f);
    }
    n += 1;
    y += head_h + head_gap;

    p.question.layoutWeight(p.a, pt.ts, cw - 2 * pad, question_size, 700);
    if (draw and open > 0.01) {
        usePiece(p, pt, base_alpha, now, n, open);
        pt.para(&p.question, pad, y, question_size, question_lh, 700, text_main, 1);
    }
    n += 1;
    y += @as(f32, @floatFromInt(p.question.lineCount())) * question_lh + question_gap;

    // The options, one tight row each: number, label, and the description
    // cut to one line under it.
    const rx = pad - row_inset;
    const rw = cw - 2 * rx;
    const bx = rx + row_inset;
    const tx = bx + badge + badge_gap;
    const text_w = rx + rw - row_inset - tx;
    const chosen: ?usize = if (p.answered[p.q]) switch (p.choices[p.q]) {
        .option => |i| i,
        else => null,
    } else null;
    for (q.options, 0..) |o, i| {
        const pill_w = if (o.recommended) pt.width(pill_label, 10.5, 700) + 12 else 0;
        const label_w = text_w - (if (pill_w > 0) pill_w + 6 else 0);
        p.labels[i].layoutWeight(p.a, pt.ts, @max(label_w, 40), label_size, 400);
        const has_desc = o.description.len > 0;
        const label_h = @as(f32, @floatFromInt(p.labels[i].lineCount())) * label_lh;
        const rh = row_py * 2 + label_h + (if (has_desc) desc_lh else 0);
        if (draw and open > 0.01) {
            usePiece(p, pt, base_alpha, now, n, open);
            const hv = hoverOf(p, .row, i);
            const lit = p.picked != null and p.picked.? == i;
            const sel = lit or (chosen != null and chosen.? == i);
            const flash = if (lit) 1 - 0.4 * eased(.power2_out, now, p.pick_t0, 0, 260) else 0;
            if (hv > 0.01 or lit) {
                var bg = row_hover_bg;
                if (lit) bg = chat_list.mixArgb(bg, row_picked_bg, flash);
                pt.box(rx, y, rw, rh, 8, bg, 0, if (lit) 1 else hv);
            }
            // A picked row's number pops a little.
            const pop = if (lit) (1 - eased(.back_out, now, p.pick_t0, 0, 240)) * -1.5 else 0;
            const by = y + row_py + (label_lh - badge) / 2;
            pt.box(bx - pop / 2, by - pop / 2, badge + pop, badge + pop, 5, if (sel) accent else badge_bg, 0, 1);
            var nb: [4]u8 = undefined;
            const num = std.fmt.bufPrint(&nb, "{d}", .{i + 1}) catch "";
            const nw = pt.width(num, 11.5, 700);
            _ = pt.text(num, bx + (badge - nw) / 2, by, badge, 11.5, 700, if (sel) on_accent else badge_text, 1);
            pt.para(&p.labels[i], tx, y + row_py, label_size, label_lh, 400, text_main, 1);
            if (pill_w > 0) {
                const px_ = rx + rw - row_inset - pill_w;
                const py_ = y + row_py + (label_lh - pill_h) / 2;
                pt.box(px_, py_, pill_w, pill_h, 999, pill_bg, 0, 1);
                _ = pt.text(pill_label, px_ + 6, py_, pill_h, 10.5, 700, accent, 1);
            }
            if (has_desc) pt.textFit(o.description, tx, y + row_py + label_h, desc_lh, desc_size, 400, text_muted, 1, text_w);
            if (!p.closing and open > 0.5) addHit(p, .{ .kind = .row, .index = i, .x = rx, .y = y + pt.dy, .w = rw, .h = rh });
        }
        n += 1;
        y += rh;
    }
    y += 2;

    // The last row: a written answer (in the message box), "Omitir" and
    // "Continuar" ("Enviar" when nothing else is left to answer).
    if (draw and open > 0.01) {
        usePiece(p, pt, base_alpha, now, n, open);
        const last = p.nextOpen() == null or (n_q == 1);
        const cl = if (last) send_label else next_label;
        const cont_w = pt.width(cl, 12.5, 700) + 2 * cont_px + 4 + 14;
        const cx = cw - pad + 2 - cont_w;
        const cy = y + (foot_h - cont_h) / 2;
        const chv = hoverOf(p, .cont, 0);
        pt.dy -= chv;
        pt.box(cx, cy, cont_w, cont_h, 999, chat_list.mixArgb(accent, accent_hover, chv), 0, 1);
        const after = pt.text(cl, cx + cont_px, cy, cont_h, 12.5, 700, on_accent, 1);
        pt.icon(.arrow_right, after + 4 + 2 * chv, cy + (cont_h - 14) / 2, 14, on_accent, 1);
        if (!p.closing and open > 0.5) addHit(p, .{ .kind = .cont, .index = 0, .x = cx, .y = cy + pt.dy, .w = cont_w, .h = cont_h });
        pt.dy += chv;

        const sw = pt.width(skip_label, 12.5, 700) + 2 * skip_px;
        const sx = cx - 4 - sw;
        const shv = hoverOf(p, .skip, 0);
        if (shv > 0.01) pt.box(sx, cy, sw, cont_h, 999, ctl_hover_bg, 0, shv);
        _ = pt.text(skip_label, sx + skip_px, cy, cont_h, 12.5, 700, chat_list.mixArgb(header_text, text_main, shv), 1);
        if (!p.closing and open > 0.5) addHit(p, .{ .kind = .skip, .index = 0, .x = sx, .y = cy + pt.dy, .w = sw, .h = cont_h });

        const ohv = hoverOf(p, .other, 0);
        const by = y + (foot_h - badge) / 2;
        pt.box(bx, by, badge, badge, 5, badge_bg, 0, 1);
        var nb: [4]u8 = undefined;
        const num = std.fmt.bufPrint(&nb, "{d}", .{q.options.len + 1}) catch "";
        const nw = pt.width(num, 11.5, 700);
        _ = pt.text(num, bx + (badge - nw) / 2, by, badge, 11.5, 700, badge_text, 1);
        const ow = sx - 6 - tx;
        pt.textFit(other_label, tx, y, foot_h, 13, 400, chat_list.mixArgb(meta_text, text_muted, ohv), 1, ow);
        if (!p.closing and open > 0.5) addHit(p, .{ .kind = .other, .index = 0, .x = rx, .y = y + pt.dy, .w = sx - 4 - rx, .h = foot_h });
    }
    y += foot_h + bottom_pad;
    return y;
}

fn paint(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, wpx: f32, hpx: f32, k: f32, ctx: ?*anyopaque) void {
    const p = of(ctx);
    // Hover follows the pointer over the hits drawn last frame.
    const hot: ?usize = if (p.mouse) |m| if (hitAt(p, m[0], m[1])) |h| slotOf(h.kind, h.index) else null else null;
    for (&p.hover, 0..) |*hv, i| hv.to(if (hot != null and hot.? == i) 1 else 0);
    p.hit_count = 0;
    if (p.req == null or !(wpx > 0 and hpx > 0 and k > 0)) return;
    const now = w.clockNow();
    const cw = wpx / k - 2 * side;
    if (cw <= 40) return;
    const f = std.math.clamp(p.fold.value(), 0, 1);
    var pt = Pt{ .rr = rr, .ts = ts, .icons = &p.icons, .x0 = x + side * k, .y0 = y, .k = k, .clip = .{ x, y, x + wpx, y + hpx } };
    // Measure, then draw the card anchored to the canvas's bottom, so it
    // rises from behind the message box as the canvas grows. Folding
    // springs its height down to the header row.
    const open_h = layoutCard(p, &pt, cw, now, false, f);
    const card_h = open_h + (folded_h - open_h) * f;
    p.natural_h = card_h;
    const top = hpx / k - card_h;
    const enter = eased(.power2_out, now, p.open_t0, 0, 200);
    const leave = if (p.closing) eased(.power2_in, now, p.close_t0, 0, close_ms) else 0;
    pt.alpha = enter * (1 - leave);
    if (pt.alpha <= 0.002) return;
    pt.y0 = y + top * k + leave * 6 * k;
    const rise = (1 - eased(.back_out_soft, now, p.open_t0, 0, 420)) * 12;
    pt.y0 += rise * k;
    // The bottom edge runs on behind the message box (cut by the canvas),
    // so the card has no bottom border and sits on the box.
    pt.box(0, 0, cw, card_h + tuck, 14, card_bg, card_border, 1);
    // The rows under a folding card stay inside it.
    pt.clip[3] = @min(pt.clip[3], pt.y0 + card_h * k);
    // Hits are kept in canvas px (the card's offset added).
    const off_y = (pt.y0 - y) / k;
    const before = p.hit_count;
    _ = layoutCard(p, &pt, cw, now, true, f);
    for (p.hits[before..p.hit_count]) |*h| {
        h.y += off_y;
        h.x += side;
    }
}

test "a typed answer, a picked row and a skip each answer their question" {
    const a = std.testing.allocator;
    var p = Panel{ .a = a };
    defer {
        p.drop();
        p.question.deinit(a);
        for (&p.labels) |*l| l.deinit(a);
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
    // A picked row stays lit a moment before the next question comes in.
    try std.testing.expectEqual(@as(usize, 0), p.q);
    try std.testing.expect(p.advance_at != 0);
    p.advance_at = 0;
    p.goTo(p.nextOpen().?, 1);
    try std.testing.expectEqual(@as(usize, 1), p.q);
    try std.testing.expectEqual(@as(usize, 1), p.choices[0].option);
    try std.testing.expect(p.answerText("verde agua"));
    try std.testing.expect(!p.isOpen());
    const reply = target.reply.?;
    defer reply.deinit(a);
    try std.testing.expectEqualStrings("{\"answers\":{\"t\":{\"answers\":[\"B\"]},\"c\":{\"answers\":[\"user_note: verde agua\"]}}}", reply.result);
    try std.testing.expect(!p.answerText("otra cosa"));
}

test "the pager goes back, and closing skips what is left" {
    const a = std.testing.allocator;
    var p = Panel{ .a = a };
    defer {
        p.drop();
        p.question.deinit(a);
        for (&p.labels) |*l| l.deinit(a);
    }
    var target = ask.Ask{};
    var req = try ask.parse(a,
        \\{"questions":[{"id":"t","question":"¿Cuál?","options":["A","B"]},{"id":"c","question":"¿Color?","options":["Rojo","Azul"]}]}
    );
    defer req.deinit();
    target.stage = .shown;
    target.seq = 9;
    p.show(&target, .{ .seq = 9, .request = try req.clone(a) });
    p.goTo(1, 1);
    try std.testing.expectEqual(@as(usize, 1), p.q);
    try std.testing.expect(p.answerText("frío"));
    // The first question had no answer yet, so it comes back.
    try std.testing.expectEqual(@as(usize, 0), p.q);
    try std.testing.expect(p.isOpen());
    p.dismiss();
    try std.testing.expect(!p.isOpen());
    const reply = target.reply.?;
    defer reply.deinit(a);
    try std.testing.expectEqualStrings("{\"answers\":{\"t\":{\"answers\":[]},\"c\":{\"answers\":[\"user_note: frío\"]}}}", reply.result);
}
