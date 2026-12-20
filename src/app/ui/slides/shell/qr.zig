//! The QR button in the bar under the slide and its menu: one field for
//! what the QR holds (a link, an email, a phone number or text, told apart
//! as it is typed), the shape of the modules, of the eyes' frame and
//! center, the colors (a gradient too, from the same color picker as the
//! element bar), no background, and mirrored eyes. The QR is drawn by our
//! own encoder and styles (`motor.qr`), with no internet, and lands on the
//! slide as an SVG element the moment there is something to encode; every
//! change after that redraws the same element. The SVG keeps the settings
//! and text in a comment, so selecting a QR and opening the menu edits it.

const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const model = motor.deck.model;
const ops = motor.deck.ops;
const qr = motor.qr;
const style = qr.style;
const fx = @import("../../fx.zig");
const kit = @import("../kit.zig");
const anchor = @import("anchor.zig");
const qr_color = @import("qr_color.zig");
const qr_build = @import("qr_build.zig");
const tb_state = @import("../toolbar/state.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;
const Target = tb_state.Target;

/// The developer's Tabler qrcode icon, exactly as given, stroke 1.5.
pub const svg_qr = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\" class=\"icon icon-tabler icons-tabler-outline icon-tabler-qrcode\"><path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" /><path d=\"M4 5a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v4a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1l0 -4\" /><path d=\"M7 17l0 .01\" /><path d=\"M14 5a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v4a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1l0 -4\" /><path d=\"M7 7l0 .01\" /><path d=\"M4 15a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v4a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1l0 -4\" /><path d=\"M17 7l0 .01\" /><path d=\"M14 14l3 0\" /><path d=\"M20 14l0 .01\" /><path d=\"M14 14l0 3\" /><path d=\"M14 20l3 0\" /><path d=\"M17 17l3 0\" /><path d=\"M20 17l0 3\" /></svg>";
pub const svg_flip_h = kit.icon("<path d=\"M12 3l0 18\" /><path d=\"M16 7l0 10l5 0l-5 -10\" /><path d=\"M8 7l0 10l-5 0l5 -10\" />");
pub const svg_flip_v = kit.icon("<path d=\"M3 12l18 0\" /><path d=\"M7 16l10 0l-10 5l0 -5\" /><path d=\"M7 8l10 0l-10 -5l0 5\" />");
pub const svg_link = kit.icon("<path d=\"M9 15l6 -6\" /><path d=\"M11 6l.463 -.536a5 5 0 0 1 7.071 7.072l-.534 .464\" /><path d=\"M13 18l-.397 .534a5.068 5.068 0 0 1 -7.127 0a4.972 4.972 0 0 1 0 -7.071l.524 -.463\" />");

pub const bodies = std.meta.fields(style.Body).len;
pub const frames = std.meta.fields(style.Frame).len;
pub const balls = std.meta.fields(style.Ball).len;

pub const body_names = [bodies][]const u8{ "Cuadrados", "Redondeados", "Puntos", "Puntos pequeños", "Unidos", "Hojas", "Rombos", "Cruces", "Barras horizontales", "Barras verticales" };
pub const frame_names = [frames][]const u8{ "Cuadrado", "Redondeado", "Círculo", "Hoja", "Gota", "Esquinas cortadas", "Puntos" };
pub const ball_names = [balls][]const u8{ "Cuadrado", "Redondeado", "Círculo", "Hoja", "Gota", "Rombo", "Esquinas cortadas", "Puntos", "Barras verticales", "Barras horizontales", "Estrella" };
pub const eye_names = [3][]const u8{ "de arriba a la izquierda", "de arriba a la derecha", "de abajo a la izquierda" };

pub const per_row = 7;
pub const grid_w: f32 = per_row * kit.button_h + (per_row - 1) * 4;
pub const side_w: f32 = 216;
pub const menu_w: f32 = grid_w + 14 + side_w + 24;
pub const default_side: f32 = 300;

pub const Group = enum(u8) { body, frame, ball, flip_h, flip_v };
pub const Pick = struct { s: *SlidesState, g: Group, i: usize };
pub const Swatch = struct { s: *SlidesState, t: Target };

pub const Qr = struct {
    open: ui.Store(bool) = undefined,
    keep: bool = false,
    anchor: anchor.Anchor = .{},
    cfg: style.Config = .{},
    text: std.ArrayListUnmanaged(u8) = .{},
    matrix: qr.Matrix = .{},
    /// The QR element this menu draws into, on the slide it was made on.
    target: ?u32 = null,
    target_slide: usize = 0,
    input: ?*ui.Element = null,
    body_on: [bodies]ui.Store(bool) = undefined,
    frame_on: [frames]ui.Store(bool) = undefined,
    ball_on: [balls]ui.Store(bool) = undefined,
    flip_on: [3][2]ui.Store(bool) = undefined,
    like_on: ui.Store(bool) = undefined,
    eyes_own: ui.Store(bool) = undefined,
    clear_on: ui.Store(bool) = undefined,
    kind: ui.Store([]const u8) = undefined,
    kind_shown: ui.Store(bool) = undefined,
    note: ui.Store([]const u8) = undefined,
    swatch: [4]ui.Store(ui.Motion) = undefined,
    picks: [bodies + frames + balls + 6]Pick = undefined,
    swatches: [4]Swatch = undefined,
    /// The menu was open last frame: its closing hands the keys back to the
    /// slide, so typing no longer goes into the hidden field.
    was_open: bool = false,
    inited: bool = false,

    pub fn init(self: *Qr, a: std.mem.Allocator) void {
        self.* = .{ .inited = true };
        self.open = ui.Store(bool).init(a, false);
        self.anchor.init(a);
        for (&self.body_on) |*st| st.* = ui.Store(bool).init(a, false);
        for (&self.frame_on) |*st| st.* = ui.Store(bool).init(a, false);
        for (&self.ball_on) |*st| st.* = ui.Store(bool).init(a, false);
        for (&self.flip_on) |*pair| for (pair) |*st| {
            st.* = ui.Store(bool).init(a, false);
        };
        self.like_on = ui.Store(bool).init(a, true);
        self.eyes_own = ui.Store(bool).init(a, false);
        self.clear_on = ui.Store(bool).init(a, false);
        self.kind = ui.Store([]const u8).init(a, "");
        self.kind_shown = ui.Store(bool).init(a, false);
        self.note = ui.Store([]const u8).init(a, hint_empty);
        for (&self.swatch) |*st| st.* = ui.Store(ui.Motion).init(a, .{ .bg = ui.rgba(0xFF000000) });
        self.syncStores();
    }

    pub fn deinit(self: *Qr, a: std.mem.Allocator) void {
        if (!self.inited) return;
        for (&self.swatch) |*st| st.deinit();
        self.note.deinit();
        self.kind_shown.deinit();
        self.kind.deinit();
        self.clear_on.deinit();
        self.eyes_own.deinit();
        self.like_on.deinit();
        for (&self.flip_on) |*pair| for (pair) |*st| st.deinit();
        for (&self.ball_on) |*st| st.deinit();
        for (&self.frame_on) |*st| st.deinit();
        for (&self.body_on) |*st| st.deinit();
        self.anchor.deinit();
        self.open.deinit();
        self.text.deinit(a);
        self.inited = false;
    }

    /// Shows the settings in the menu's buttons and swatches.
    pub fn syncStores(self: *Qr) void {
        const c = &self.cfg;
        for (&self.body_on, 0..) |*st, i| st.set(i == @intFromEnum(c.body));
        for (&self.frame_on, 0..) |*st, i| st.set(i == @intFromEnum(c.frame));
        for (&self.ball_on, 0..) |*st, i| st.set(i == @intFromEnum(c.ball));
        for (&self.flip_on, 0..) |*pair, i| {
            pair[0].set(c.flips[i].h);
            pair[1].set(c.flips[i].v);
        }
        self.like_on.set(c.eyes_like_body);
        self.eyes_own.set(!c.eyes_like_body);
        self.clear_on.set((c.bg >> 24) == 0);
        const body_c: u32 = if (c.paint.isGradient()) c.paint.stops[0].color else c.paint.color;
        const colors = [4]u32{ body_c, c.bg, c.frame_color, c.ball_color };
        for (&self.swatch, colors) |*st, col| st.set(.{ .bg = ui.rgba(0xFF000000 | (col & 0xFFFFFF)) });
    }

    pub fn close(self: *Qr) bool {
        if (!self.inited) return false;
        if (self.keep) {
            self.keep = false;
            return false;
        }
        if (!self.open.get()) return false;
        self.open.set(false);
        return true;
    }
};

const hint_empty = "Escribe un enlace, correo, teléfono o texto";
const hint_long = "Es demasiado largo para un código QR";
const hint_ready = "El QR ya está en la diapositiva";

fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

/// The QR button for the bar under the slide.
pub fn button(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const q = &s.frame.qr;
    const b = try kit.pillIcon(a, svg_qr, &q.open);
    _ = kit.act(b, onToggle, s);
    if (s.canvas) |c| _ = b.focusTo(c);
    q.anchor.button = b;
    return kit.tip(a, s, b, "Código QR", &q.open);
}

fn onToggle(ctx: ?*anyopaque) void {
    toggle(of(ctx));
}

/// Opens the menu (on the selected QR, if one is selected) or closes it.
pub fn toggle(s: *SlidesState) void {
    const q = &s.frame.qr;
    q.keep = true;
    s.frame.insert.shapes_open.set(false);
    s.frame.export_menu.open.set(false);
    s.frame.layers.open.set(false);
    if (q.open.get()) {
        q.open.set(false);
        qr_color.hide(s);
        return;
    }
    loadSelected(s);
    q.open.set(true);
    if (q.input) |inp| ui.requestFocus(inp);
}

/// Whether an SVG's markup is one of our QR codes (the settings comment
/// sits right after the opening tag).
pub fn isQr(source: []const u8) bool {
    return std.mem.indexOf(u8, source[0..@min(source.len, 400)], "<!--" ++ style.meta_tag) != null;
}

fn selectedQr(s: *SlidesState) ?*model.Element {
    if (s.selected().len != 1) return null;
    const e = s.first() orelse return null;
    return switch (e.body) {
        .svg => |*v| if (isQr(v.source.items)) e else null,
        else => null,
    };
}

/// The element bar's swatches: the selected QR's body or background.
pub fn selectedFill(s: *SlidesState, t: Target) model.Fill {
    const q = &s.frame.qr;
    const e = selectedQr(s) orelse return .none;
    if (q.target != null and q.target.? == e.id and q.target_slide == s.current) return fillOf(s, t);
    var cfg: style.Config = .{};
    var buf: [8]u8 = undefined;
    _ = style.readMeta(e.body.svg.source.items, &cfg, &buf);
    return fillWith(&cfg, t);
}

/// Before the element bar's picker edits the selected QR, the menu's
/// settings become that QR's.
pub fn adoptSelected(s: *SlidesState) void {
    const q = &s.frame.qr;
    const e = selectedQr(s) orelse return;
    if (q.target != null and q.target.? == e.id and q.target_slide == s.current) return;
    loadSelected(s);
}

/// Every frame: when the menu closes, the keys go back to the slide.
pub fn tick(s: *SlidesState) void {
    const q = &s.frame.qr;
    if (!q.inited) return;
    const open = q.open.get();
    if (q.was_open and !open) {
        if (s.canvas) |c| ui.requestFocus(c);
    }
    q.was_open = open;
}

/// Takes the selected QR's settings and text, so the menu edits it; with
/// no QR selected the menu starts empty with the last settings.
fn loadSelected(s: *SlidesState) void {
    const q = &s.frame.qr;
    q.target = null;
    q.text.clearRetainingCapacity();
    if (s.selected().len == 1) if (s.first()) |e| switch (e.body) {
        .svg => |*v| {
            var cfg: style.Config = .{};
            var buf: [qr.encode.max_bytes]u8 = undefined;
            if (style.readMeta(v.source.items, &cfg, &buf)) |text| {
                q.cfg = cfg;
                q.text.appendSlice(s.a, text) catch {};
                q.target = e.id;
                q.target_slide = s.current;
            }
        },
        else => {},
    };
    if (q.input) |inp| _ = inp.value(q.text.items);
    q.syncStores();
    showKind(s);
    q.note.set(if (q.target != null) hint_ready else hint_empty);
}

fn showKind(s: *SlidesState) void {
    const q = &s.frame.qr;
    const k = qr.content.detect(q.text.items);
    q.kind.set(qr.content.label(k));
    q.kind_shown.set(k != .empty);
}

pub fn onText(text: []const u8, ctx: ?*anyopaque) void {
    const s = of(ctx);
    const q = &s.frame.qr;
    // The field keeps its text while hidden; with the menu closed it no
    // longer changes the QR.
    if (!q.open.get()) return;
    q.text.clearRetainingCapacity();
    q.text.appendSlice(s.a, text[0..@min(text.len, qr.encode.max_bytes)]) catch return;
    showKind(s);
    redraw(s, true);
}

/// Encodes the text with the settings and puts the QR on the slide: a new
/// element the first time, the same element after that. `typing` merges
/// the edits into one undo step per element.
pub fn redraw(s: *SlidesState, typing: bool) void {
    const q = &s.frame.qr;
    var buf: [qr.encode.max_bytes + 16]u8 = undefined;
    const data = qr.content.payload(q.text.items, &buf);
    if (data.len == 0) {
        q.note.set(hint_empty);
        return;
    }
    qr.encode.encode(&q.matrix, data, .{}) catch {
        q.note.set(hint_long);
        return;
    };
    const meta = style.writeMeta(s.a, &q.cfg, q.text.items) catch return;
    defer s.a.free(meta);
    const src = style.svg(s.a, &q.matrix, &q.cfg, meta) catch return;
    defer s.a.free(src);
    const sl = s.slide() orelse return;
    const existing: ?*model.Element = if (q.target) |id| (if (q.target_slide == s.current) sl.find(id) else null) else null;
    if (existing) |e| switch (e.body) {
        .svg => |*v| {
            s.record(if (typing) state.editKey("qr", e.id) else 0);
            v.source.clearRetainingCapacity();
            v.source.appendSlice(s.a, src) catch return;
        },
        else => return,
    } else {
        s.record(0);
        const side = @min(default_side, @min(s.doc.canvas_w, s.doc.canvas_h) * 0.6);
        const id = ops.addSvg(s.a, sl, src, s.doc.theme.ink, (s.doc.canvas_w - side) / 2, (s.doc.canvas_h - side) / 2, side, side) catch return;
        q.target = id;
        q.target_slide = s.current;
        s.selectOnly(id);
    }
    q.note.set(hint_ready);
    s.changed();
}

pub fn onPick(ctx: ?*anyopaque) void {
    const p: *Pick = @ptrCast(@alignCast(ctx.?));
    const s = p.s;
    const q = &s.frame.qr;
    q.keep = true;
    const c = &q.cfg;
    switch (p.g) {
        .body => c.body = @enumFromInt(p.i),
        .frame => c.frame = @enumFromInt(p.i),
        .ball => c.ball = @enumFromInt(p.i),
        .flip_h => c.flips[p.i].h = !c.flips[p.i].h,
        .flip_v => c.flips[p.i].v = !c.flips[p.i].v,
    }
    q.syncStores();
    redraw(s, false);
}

pub fn onLike(ctx: ?*anyopaque) void {
    const s = of(ctx);
    const q = &s.frame.qr;
    q.keep = true;
    q.cfg.eyes_like_body = !q.cfg.eyes_like_body;
    q.syncStores();
    redraw(s, false);
}

pub fn onClear(ctx: ?*anyopaque) void {
    const s = of(ctx);
    const q = &s.frame.qr;
    q.keep = true;
    q.cfg.bg = if ((q.cfg.bg >> 24) == 0) 0xFF000000 | q.cfg.bg else q.cfg.bg & 0xFFFFFF;
    q.syncStores();
    redraw(s, false);
}

pub fn onSwatch(ctx: ?*anyopaque) void {
    const sw: *Swatch = @ptrCast(@alignCast(ctx.?));
    sw.s.frame.qr.keep = true;
    qr_color.toggle(sw.s, sw.t);
}

pub fn onMenu(ctx: ?*anyopaque) void {
    of(ctx).frame.qr.keep = true;
}

// The color picker's side: what it shows and what it changes.

fn toModel(p: *const style.Paint) model.Fill {
    if (!p.isGradient()) return .{ .solid = p.color };
    var g: model.Gradient = .{ .kind = if (p.kind == .radial) .radial else .linear, .angle = p.angle };
    const n = @min(p.count, model.max_stops);
    for (p.stops[0..n], 0..) |st, i| g.stops[i] = .{ .pos = st.pos, .color = st.color };
    g.count = @intCast(n);
    return .{ .gradient = g };
}

fn fromModel(f: model.Fill, keep: style.Paint) style.Paint {
    return switch (f) {
        .none => keep,
        .solid => |c| style.Paint.solid(c),
        .gradient => |g| blk: {
            if (g.count < 2) break :blk keep;
            var p: style.Paint = .{ .kind = if (g.kind == .radial) .radial else .linear, .angle = g.angle, .color = g.stops[0].color };
            const n = @min(g.count, style.max_stops);
            for (g.stops[0..n], 0..) |st, i| p.stops[i] = .{ .pos = st.pos, .color = st.color };
            p.count = @intCast(n);
            break :blk p;
        },
    };
}

pub fn fillOf(s: *SlidesState, t: Target) model.Fill {
    return fillWith(&s.frame.qr.cfg, t);
}

fn fillWith(c: *const style.Config, t: Target) model.Fill {
    return switch (t) {
        .qr_body => toModel(&c.paint),
        .qr_bg => if ((c.bg >> 24) == 0) .none else .{ .solid = c.bg },
        .qr_frame => .{ .solid = c.frame_color },
        .qr_ball => .{ .solid = c.ball_color },
        else => .none,
    };
}

pub fn colorOf(s: *SlidesState, t: Target) u32 {
    return switch (fillOf(s, t)) {
        .none => 0x00FFFFFF,
        .solid => |c| c,
        .gradient => |g| if (g.count > 0) g.stops[0].color else 0xFF000000,
    };
}

pub fn setFill(s: *SlidesState, t: Target, f: model.Fill) void {
    const q = &s.frame.qr;
    const c = &q.cfg;
    const solid: ?u32 = switch (f) {
        .solid => |v| v,
        else => null,
    };
    switch (t) {
        .qr_body => c.paint = fromModel(f, c.paint),
        .qr_bg => c.bg = switch (f) {
            .none => c.bg & 0xFFFFFF,
            .solid => |v| v,
            .gradient => |g| if (g.count > 0) g.stops[0].color else c.bg,
        },
        .qr_frame => if (solid) |v| if ((v >> 24) != 0) {
            c.frame_color = v;
        },
        .qr_ball => if (solid) |v| if ((v >> 24) != 0) {
            c.ball_color = v;
        },
        else => return,
    }
    q.syncStores();
    redraw(s, true);
}

pub const buildMenu = qr_build.buildMenu;

test "the QR menu fits a laptop slide area" {
    try std.testing.expect(menu_w < 560);
    try std.testing.expectEqual(@as(usize, bodies + frames + balls + 6), (Qr{}).picks.len);
}
