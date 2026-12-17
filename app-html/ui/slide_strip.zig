//! Slide overview: a panel docked to the window's left edge, like the chat
//! sidebar on the right, with one painted canvas that lists the slides as
//! thumbnails (click to edit, drag to reorder, buttons on each thumbnail to
//! duplicate or delete it) and a "Nueva diapositiva" tile at the end.
//!
//! Everything on the canvas moves on springs from `../motion.zig`: rows flow
//! to their new slots after a reorder, add, duplicate or delete; new cards
//! pop in and deleted ones shrink away; hover lifts a card; the selection
//! ring and row highlight grow in; buttons and their tips scale in; presses
//! sink and bounce back; a dragged card floats above the list while the
//! others open a hole for it; rows cascade in when the strip opens; and the
//! wheel scrolls smoothly.

const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const app_state = @import("app_state.zig");
const slide = @import("slide.zig");
const slide_deck = @import("slide_deck.zig");
const slide_shapes = @import("slide_shapes.zig");
const slide_text = @import("slide_text.zig");
const view = @import("view.zig");
const topbar = @import("topbar.zig");
const panel_anim = @import("panel_anim.zig");
const ui = motor.ui;
const gpu = motor.renderer;
const svg = motor.svg;
const w = motor.win32;
const AppState = app_state.AppState;
const SlideState = slide.SlideState;
const Deck = slide_deck.Deck;
const PressKind = slide_deck.PressKind;
const StripIcon = slide_deck.StripIcon;

pub const strip_w: f32 = 208;
pub const head_h: f32 = 40;

// Canvas geometry, in logical pixels.
const left_pad: f32 = 8;
const num_w: f32 = 24;
const thumb_x: f32 = left_pad + num_w;
const right_pad: f32 = 16;
const row_gap: f32 = 18;
const top_pad: f32 = 10;
const bottom_pad: f32 = 16;
const add_h: f32 = 46;
const action_r: f32 = 11;
const action_inset: f32 = 5;
const action_gap: f32 = 4;
const icon_size: f32 = 13;
const wheel_step: f32 = 60;
const drag_start: f32 = 6;
const edge_scroll: f32 = 28;
const polygon_px: i32 = 72;

const head_text: u32 = 0xE8F4FA;
const num_color: u32 = 0xFF6F93AE;
const num_current: u32 = 0xFFF2FAFF;
const accent: u32 = 0xFF38BDF8;
const row_current_bg: u32 = 0x2238BDF8;
const row_hover_bg: u32 = 0x10FFFFFF;
const ring_hover: u32 = 0x995B8DB8;
const card_shadow: u32 = 0x66000610;
const action_bg: u32 = 0xC8061B2E;
const action_hover_bg: u32 = 0xF00E4A6B;
const add_bg: u32 = 0x08FFFFFF;
const add_hover_bg: u32 = 0x1A38BDF8;
const add_border: u32 = 0xFF1B4B72;
const add_text: u32 = 0xFFB5D3E8;
const tip_bg: u32 = 0xF2061B2E;
/// Outline of the slot a dragged card will drop into.
const insert_color: u32 = 0xFF38BDF8;
const empty_image: u32 = 0xFFE2E8F0;

const svg_head = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2.2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" />";

fn icon(comptime paths: []const u8) []const u8 {
    return svg_head ++ paths ++ "</svg>";
}

const copy_svg = icon("<path d=\"M7 9.667a2.667 2.667 0 0 1 2.667 -2.667h8.666a2.667 2.667 0 0 1 2.667 2.667v8.666a2.667 2.667 0 0 1 -2.667 2.667h-8.666a2.667 2.667 0 0 1 -2.667 -2.667l0 -8.666\" /><path d=\"M4.012 16.737a2.005 2.005 0 0 1 -1.012 -1.737v-10c0 -1.1 .9 -2 2 -2h10c.75 0 1.158 .385 1.5 1\" />");
const trash_svg = icon("<path d=\"M4 7l16 0\" /><path d=\"M10 11l0 6\" /><path d=\"M14 11l0 6\" /><path d=\"M5 7l1 12a2 2 0 0 0 2 2h8a2 2 0 0 0 2 -2l1 -12\" /><path d=\"M9 7v-3a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v3\" />");

fn slideOf(ctx: ?*anyopaque) *SlideState {
    const state: *AppState = @ptrCast(@alignCast(ctx.?));
    return &state.slide;
}

pub fn build(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const d = &state.slide.deck;

    const title = try ui.textNode(a, "Diapositivas");
    _ = title.fontSize(13).fontWeight(900).colorHex(head_text);
    const count = try ui.textStore(u32, a, &d.count_store, "", "");
    _ = count.fontSize(11).fontWeight(700).colorHex(view.chat_placeholder);
    const pill = try ui.div(a);
    _ = pill.flexShrink(0).px(8).py(2).rounded(999).bgColor(ui.rgba(view.chat_attach_bg)).children(&.{count});
    const head = try ui.div(a);
    _ = head.wFull().h(ui.px(head_h)).flexShrink(0).px(16).flex().itemsCenter()
        .with(.{ .justify = .space_between }).children(&.{ title, pill });

    const canvas = try ui.canvas(a);
    _ = canvas.wFull().flex1().minH(ui.px(0))
        .paintCanvasText(paint, state, true)
        .textSink(.{ .on_input = onInput, .on_pointer = onPointer, .on_wheel = onWheel, .on_focus = onFocus, .ctx = state });

    const panel = try ui.div(a);
    _ = panel.w(ui.px(strip_w)).hFull().flexShrink(0).p4(topbar.height, 0, 0, 0).flexCol()
        .bgColor(ui.rgba(view.chat_sidebar_bg))
        .with(.{ .shadow = .{ .offset_x = 6, .offset_y = 0, .blur = 24, .spread = -4, .color = .{ .r = 0, .g = 0.02, .b = 0.05, .a = 0.3 } } })
        .children(&.{ head, canvas });
    d.syncStores();
    return panel;
}

// Motion.
//
// Every value the strip animates is a spring from `motion.zig`. Per-slide
// values live in banks of 64 lanes (`motion.SpringN`), one lane per page
// index: a page keeps its index when it moves, so its lane follows it through
// reorders, and a whole bank steps with SIMD in one call. Each frame the
// lanes' targets are rebuilt from the deck (layout slot, hover, current
// slide, buttons); a bank whose targets didn't change and whose lanes are at
// rest costs one flag check.

const lanes = 64;

comptime {
    std.debug.assert(slide_deck.max_slides <= lanes);
}

const Bank = motion.SpringN(lanes);
const Lane = Bank.V;

/// Rows flowing to new slots (reorder, insert, delete): critically damped.
const flow_spring = motion.SpringConfig.of(0.36, 0).withRest(0.05, 0.5);
/// The dragged card chasing the pointer: tight and without overshoot.
const follow_spring = motion.SpringConfig.of(0.11, 0).withRest(0.05, 0.5);
/// The drop placeholder sliding between gaps.
const hole_spring = motion.SpringConfig.of(0.22, 0).withRest(0.05, 0.5);
/// A new or duplicated thumbnail popping in: a small overshoot.
const pop_spring = motion.SpringConfig.of(0.42, 0.45);
/// Hover lift and the drag lift.
const hover_spring = motion.springs.snappy;
/// Selection ring, row highlight and button colors: never overshoots.
const select_spring = motion.springs.color;
/// Thumbnail buttons scaling in.
const button_spring = motion.SpringConfig.of(0.26, 0.2);
/// Button tips unfolding.
const tip_spring = motion.SpringConfig.of(0.2, 0);
/// A deleted thumbnail shrinking away while the gap closes.
const exit_spring = motion.SpringConfig.of(0.24, 0);

const hover_lift: f32 = 0.03;
const drag_lift: f32 = 0.045;
const press_card: f32 = 0.97;
const press_button: f32 = 0.8;
const pop_from: f32 = 0.9;
const exit_to: f32 = 0.86;
const button_from: f32 = 0.55;
const scroll_half_life: f32 = 0.045;
/// Drag auto-scroll speed, per second, per pixel past the edge zone.
const edge_speed: f32 = 21;

// Rows entering when the strip opens: slide in from the left and fade.
const enter_ms: f32 = 420;
const enter_lead_ms: f32 = 60;
const enter_each_ms: f32 = 26;
const enter_rows: usize = 14;
const enter_shift: f32 = 18;

const Ghost = struct {
    live: bool = false,
    /// Content y of the card's top when it was deleted.
    y: f32 = 0,
    t: motion.Spring = motion.Spring.init(0, exit_spring),
};

const Motion = struct {
    clock: motion.Clock = .{},
    primed: bool = false,
    step_seen: f32 = 0,
    /// Pages that were in the deck last frame, by page index.
    seen: [lanes]bool = [_]bool{false} ** lanes,

    /// Content y of each card's top.
    y: Bank = Bank.init(@splat(0), flow_spring),
    pop: Bank = Bank.init(@splat(1), pop_spring),
    hover: Bank = Bank.init(@splat(0), hover_spring),
    sel: Bank = Bank.init(@splat(0), select_spring),
    /// Per button (duplicate, delete): shown, hovered, tip shown.
    button: [2]Bank = [_]Bank{Bank.init(@splat(0), button_spring)} ** 2,
    button_hot: [2]Bank = [_]Bank{Bank.init(@splat(0), select_spring)} ** 2,
    tip: [2]Bank = [_]Bank{Bank.init(@splat(0), tip_spring)} ** 2,

    add_y: motion.Spring = motion.Spring.init(top_pad, flow_spring),
    add_hover: motion.Spring = motion.Spring.init(0, hover_spring),

    press: motion.Spring = motion.Spring.init(1, motion.springs.press),
    press_kind: PressKind = .row,
    press_page: u8 = 0,

    dragging: bool = false,
    /// Where the pointer grabbed the card, from the card's top.
    grab: f32 = 0,
    drag: motion.Spring = motion.Spring.init(0, follow_spring),
    lift: motion.Spring = motion.Spring.init(0, hover_spring),
    lift_page: u8 = 0,
    hole: motion.Spring = motion.Spring.init(0, hole_spring),
    hole_shown: motion.Spring = motion.Spring.init(0, hover_spring),

    ghosts: [4]Ghost = [_]Ghost{.{}} ** 4,
    scroll_to: f32 = 0,

    shown: bool = false,
    entering: bool = false,
    enter_ns: i64 = 0,
    enter_first: usize = 0,
    /// Rows on screen when the strip opened (sets the cascade's spacing).
    enter_count: usize = 1,
    /// The strip's open/close motion (top bar), read for the cascade.
    panel: ?*const panel_anim.Panel = null,
};

/// The strip's motion state. There is one strip, so it lives here as plain
/// numbers with no allocation; the deck stays the source of truth.
var anim: Motion = .{};

fn clamp01(v: f32) f32 {
    return std.math.clamp(v, 0, 1);
}

fn snapLane(b: *Bank, i: usize, v: f32) void {
    b.value[i] = v;
    b.target[i] = v;
    b.velocity[i] = 0;
}

/// Starts the open cascade: rows slide in one after another from the first
/// one on screen.
fn startEnter(d: *const Deck, now: i64) void {
    anim.entering = true;
    anim.enter_ns = now;
    const step = rowStep(d);
    anim.enter_first = if (step > 0) @intFromFloat(@max(0, (anim.scroll_to - top_pad) / step)) else 0;
    const visible: usize = if (step > 0) @intFromFloat(@max(1, @ceil(d.view_h / step))) else 1;
    anim.enter_count = @min(visible + 1, enter_rows + 1);
}

fn enterMs(now: i64) f32 {
    return @floatCast(@as(f64, @floatFromInt(now - anim.enter_ns)) / std.time.ns_per_ms);
}

const Enter = struct { shift: f32 = 0, alpha: f32 = 1 };

/// Where row `index` (or the add tile, at index `count`) is in the open cascade.
fn enterAt(index: usize, now: i64) Enter {
    _ = now;
    const p = anim.panel orelse return .{};
    if (!p.moving()) return .{};
    // Same cascade as the chat (panel_anim): items fade in sliding from the
    // left one after another, and slip back out together when it closes.
    const j = @min(index -| anim.enter_first, enter_rows);
    const it = p.item(j, anim.enter_count);
    return .{ .shift = it.shift, .alpha = it.alpha };
}

fn ghostAdd(y: f32) void {
    var slot: *Ghost = &anim.ghosts[0];
    for (&anim.ghosts) |*g| {
        if (!g.live) {
            slot = g;
            break;
        }
        if (g.t.value() < slot.t.value()) slot = g;
    }
    slot.* = .{ .live = true, .y = y, .t = motion.Spring.init(1, exit_spring) };
    slot.t.to(0);
}

/// Notices slides that appeared (pop in at their slot) or went away (leave
/// a ghost that shrinks out while the others close the gap).
fn syncMembership(d: *const Deck) void {
    var present = [_]bool{false} ** lanes;
    for (d.order[0..d.count]) |p| present[p] = true;
    const step = rowStep(d);
    const relayout = !anim.primed or step != anim.step_seen;
    for (0..lanes) |p| {
        if (present[p] and !anim.seen[p]) {
            snapLane(&anim.hover, p, 0);
            snapLane(&anim.sel, p, 0);
            for (0..2) |i| {
                snapLane(&anim.button[i], p, 0);
                snapLane(&anim.button_hot[i], p, 0);
                snapLane(&anim.tip[i], p, 0);
            }
            for (d.order[0..d.count], 0..) |q, pos| {
                if (q == p) snapLane(&anim.y, p, slotY(d, pos));
            }
            if (anim.primed and !anim.entering) {
                anim.pop.value[p] = 0;
                anim.pop.velocity[p] = 0;
                anim.pop.target[p] = 1;
                anim.pop.active = true;
            } else {
                snapLane(&anim.pop, p, 1);
            }
        } else if (!present[p] and anim.seen[p]) {
            if (anim.primed) ghostAdd(anim.y.value[p]);
            snapLane(&anim.pop, p, 1);
        }
        anim.seen[p] = present[p];
    }
    if (relayout) {
        // First frame or a new thumbnail size: land everything in place.
        for (d.order[0..d.count], 0..) |p, pos| snapLane(&anim.y, p, slotY(d, pos));
        anim.add_y.snap(slotY(d, d.count));
        if (!anim.primed and d.current < d.count) snapLane(&anim.sel, d.order[d.current], 1);
    }
    anim.primed = true;
    anim.step_seen = step;
}

/// Picks a card up when a drag starts and hands its motion back to its row
/// lane when it is dropped, so it settles from where it was let go.
fn followDrag(d: *const Deck) void {
    if (d.dragging and !anim.dragging) {
        if (d.press) |from| {
            const page = d.order[from];
            anim.lift_page = page;
            anim.drag.snap(anim.y.value[page]);
            anim.drag.inner.velocity[0] = anim.y.velocity[page];
            anim.lift.to(1);
            anim.hole.snap(slotY(d, from));
            anim.hole_shown.to(1);
        }
    } else if (!d.dragging and anim.dragging) {
        const p: usize = anim.lift_page;
        anim.y.value[p] = anim.drag.value();
        anim.y.velocity[p] = anim.drag.velocity();
        anim.y.active = true;
        anim.lift.to(0);
        anim.hole_shown.to(0);
    }
    anim.dragging = d.dragging and d.press != null;
    if (anim.dragging) {
        anim.drag.to(dragTop(d, anim.grab));
        anim.hole.to(slotY(d, dropSlot(d, anim.grab)));
    }
}

/// Rebuilds every lane's target from the deck. `to` keeps each lane's value
/// and velocity, so a retarget mid-flight bends the motion instead of
/// restarting it.
fn aim(d: *const Deck, hover: ?Hit) void {
    const from: ?usize = if (anim.dragging) d.press else null;
    const hole = if (from != null) dropSlot(d, anim.grab) else 0;
    const zero: Lane = @splat(0);
    var yt = anim.y.target;
    var ht = zero;
    var st = zero;
    var bt = [2]Lane{ zero, zero };
    var hot = [2]Lane{ zero, zero };
    var tt = [2]Lane{ zero, zero };
    const hover_pos: ?usize = if (hover) |h| (if (h.kind != .add) h.pos else null) else null;
    for (d.order[0..d.count], 0..) |page, pos| {
        const p: usize = page;
        if (from) |f| if (pos == f) continue;
        yt[p] = slotY(d, layoutSlot(pos, from, hole));
        const hovered = hover_pos == pos;
        const current = pos == d.current;
        if (hovered) ht[p] = 1;
        if (current) st[p] = 1;
        if ((current or hovered) and from == null) {
            bt[0][p] = 1;
            if (d.count > 1) bt[1][p] = 1;
        }
    }
    if (hover) |h| {
        const which: ?usize = switch (h.kind) {
            .duplicate => 0,
            .delete => 1,
            else => null,
        };
        if (which) |i| {
            const p: usize = d.order[h.pos];
            hot[i][p] = 1;
            tt[i][p] = 1;
        }
    }
    anim.y.to(yt);
    anim.hover.to(ht);
    anim.sel.to(st);
    for (0..2) |i| {
        anim.button[i].to(bt[i]);
        anim.button_hot[i].to(hot[i]);
        anim.tip[i].to(tt[i]);
    }
    anim.add_y.to(slotY(d, d.count));
    anim.add_hover.to(if (hover) |h| (if (h.kind == .add) 1 else 0) else 0);
}

fn stepAll(dt: f32, now: i64) void {
    _ = anim.y.step(dt);
    _ = anim.pop.step(dt);
    _ = anim.hover.step(dt);
    _ = anim.sel.step(dt);
    for (0..2) |i| {
        _ = anim.button[i].step(dt);
        _ = anim.button_hot[i].step(dt);
        _ = anim.tip[i].step(dt);
    }
    _ = anim.add_y.step(dt);
    _ = anim.add_hover.step(dt);
    _ = anim.press.step(dt);
    _ = anim.drag.step(dt);
    _ = anim.lift.step(dt);
    _ = anim.hole.step(dt);
    _ = anim.hole_shown.step(dt);
    for (&anim.ghosts) |*g| {
        if (!g.live) continue;
        _ = g.t.step(dt);
        if (!g.t.active()) g.live = false;
    }
    if (anim.entering and enterMs(now) > enter_lead_ms + @as(f32, @floatFromInt(enter_rows)) * enter_each_ms + enter_ms) anim.entering = false;
}

/// The press scale of the thing `kind`/`page` names (1 when it isn't pressed).
fn pressOf(kind: PressKind, page: u8) f32 {
    if (anim.press_kind != kind) return 1;
    if (kind != .add and anim.press_page != page) return 1;
    return anim.press.value();
}

// Geometry, in the canvas's own logical pixels. Hit testing always uses the
// layout slots below (where every row settles), never the animated poses,
// so a click lands on the row it was aimed at even while rows are moving.

const Row = struct { x: f32, y: f32, w: f32, h: f32 };

fn thumbW(d: *const Deck) f32 {
    return @max(40, d.view_w - thumb_x - right_pad);
}

fn thumbH(d: *const Deck) f32 {
    return thumbW(d) / slide.ratio;
}

fn rowStep(d: *const Deck) f32 {
    return thumbH(d) + row_gap;
}

fn contentH(d: *const Deck) f32 {
    return top_pad + @as(f32, @floatFromInt(d.count)) * rowStep(d) + add_h + bottom_pad;
}

/// Top of layout slot `slot`, in content pixels (scroll not applied).
fn slotY(d: *const Deck, slot: usize) f32 {
    return top_pad + @as(f32, @floatFromInt(slot)) * rowStep(d);
}

fn rowAt(d: *const Deck, pos: usize) Row {
    return .{ .x = thumb_x, .y = slotY(d, pos) - d.scroll, .w = thumbW(d), .h = thumbH(d) };
}

fn addTile(d: *const Deck) Row {
    return .{ .x = thumb_x, .y = slotY(d, d.count) - d.scroll, .w = thumbW(d), .h = add_h };
}

fn inside(r: Row, x: f32, y: f32) bool {
    return x >= r.x and x <= r.x + r.w and y >= r.y and y <= r.y + r.h;
}

fn hitRow(d: *const Deck, y: f32) ?usize {
    const fy = y + d.scroll - top_pad + row_gap / 2;
    if (fy < 0) return null;
    const i: usize = @intFromFloat(fy / rowStep(d));
    if (i >= d.count) return null;
    return i;
}

fn gapAt(d: *const Deck, y: f32) usize {
    const fy = y + d.scroll - top_pad + row_gap / 2;
    if (fy <= 0) return 0;
    const g: usize = @intFromFloat(@round(fy / rowStep(d)));
    return @min(g, d.count);
}

/// Top of the dragged card, in content pixels: the pointer minus where the
/// card was grabbed, kept within half a card of the list's ends.
fn dragTop(d: *const Deck, grab: f32) f32 {
    const top = d.drag_y + d.scroll - grab;
    const half = thumbH(d) / 2;
    return std.math.clamp(top, top_pad - half, slotY(d, d.count -| 1) + half);
}

/// The slot (0..count-1) the dragged card would drop into: the nearest one.
fn dropSlot(d: *const Deck, grab: f32) usize {
    if (d.count == 0) return 0;
    const f = (dragTop(d, grab) - top_pad) / rowStep(d);
    const i: usize = @intFromFloat(@max(0, @round(f)));
    return @min(i, d.count - 1);
}

/// The gap for `slide_deck.moveToGap` that lands the slide at `from` in `slot`.
fn gapFor(from: usize, slot: usize) usize {
    return if (slot >= from) slot + 1 else slot;
}

/// Where the row at `pos` is laid out: its own slot, or, while the row at
/// `from` is dragged, the slot that leaves a hole at `hole` for it.
fn layoutSlot(pos: usize, from: ?usize, hole: usize) usize {
    const f = from orelse return pos;
    const i = if (pos < f) pos else pos - 1;
    return if (i >= hole) i + 1 else i;
}

fn clampScroll(d: *Deck) void {
    const max = @max(0, contentH(d) - d.view_h);
    d.scroll = std.math.clamp(d.scroll, 0, max);
    anim.scroll_to = std.math.clamp(anim.scroll_to, 0, max);
}

/// Centre of a thumbnail's button, or null when that button isn't shown
/// (delete is hidden while only one slide is left).
fn actionCenter(d: *const Deck, pos: usize, which: StripIcon) ?[2]f32 {
    const r = rowAt(d, pos);
    const cy = r.y + action_inset + action_r;
    const right = r.x + r.w - action_inset - action_r;
    return switch (which) {
        .delete => if (d.count > 1) .{ right, cy } else null,
        .duplicate => .{ if (d.count > 1) right - 2 * action_r - action_gap else right, cy },
    };
}

fn actionAt(d: *const Deck, pos: usize, x: f32, y: f32) ?StripIcon {
    for ([_]StripIcon{ .duplicate, .delete }) |which| {
        const c = actionCenter(d, pos, which) orelse continue;
        const dx = x - c[0];
        const dy = y - c[1];
        if (dx * dx + dy * dy <= (action_r + 1) * (action_r + 1)) return which;
    }
    return null;
}

/// What sits under (x, y): a thumbnail, one of its buttons or the add tile.
const Hit = struct { kind: PressKind, pos: usize };

fn hitAt(d: *const Deck, x: f32, y: f32) ?Hit {
    if (inside(addTile(d), x, y)) return .{ .kind = .add, .pos = d.count };
    const pos = hitRow(d, y) orelse return null;
    const r = rowAt(d, pos);
    if (x < left_pad or x > r.x + r.w + right_pad / 2) return null;
    if (inside(r, x, y)) {
        if (actionAt(d, pos, x, y)) |which| {
            return .{ .kind = switch (which) {
                .duplicate => .duplicate,
                .delete => .delete,
            }, .pos = pos };
        }
    }
    return .{ .kind = .row, .pos = pos };
}

// Input.

fn stateOf(ctx: ?*anyopaque) *SlideState {
    return slideOf(ctx);
}

fn onFocus(_: bool, _: ?*anyopaque) void {}

fn onWheel(notches: f32, ctx: ?*anyopaque) void {
    const d = &stateOf(ctx).deck;
    anim.scroll_to -= notches * wheel_step;
    clampScroll(d);
}

/// Sinks whatever was pressed (a card or the add tile a little, a button
/// more) on a stiff spring, so the press reads as physical.
fn pressStart(d: *const Deck, hit: Hit) void {
    anim.press_kind = hit.kind;
    anim.press_page = if (hit.kind == .add) 0 else d.order[hit.pos];
    if (hit.kind == .row) anim.grab = d.press_y + d.scroll - slotY(d, hit.pos);
    anim.press.setConfig(motion.springs.press);
    anim.press.to(switch (hit.kind) {
        .row, .add => press_card,
        .duplicate, .delete => press_button,
    });
}

/// Lets go of the press: back to full size on a bouncy spring.
fn pressRelease() void {
    anim.press.setConfig(motion.springs.bouncy);
    anim.press.to(1);
}

fn onPointer(kind: ui.TextPointerKind, x: f32, y: f32, _: bool, _: u8, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    const d = &s.deck;
    d.mouse = .{ x, y };
    switch (kind) {
        .down => {
            d.dragging = false;
            d.press_y = y;
            d.drag_y = y;
            const hit = hitAt(d, x, y) orelse {
                d.press = null;
                return;
            };
            d.press = hit.pos;
            d.press_kind = hit.kind;
            pressStart(d, hit);
        },
        .drag => {
            if (d.press == null or d.press_kind != .row) return;
            d.drag_y = y;
            if (!d.dragging and @abs(y - d.press_y) > drag_start and d.count > 1) {
                d.dragging = true;
                pressRelease();
            }
        },
        .up => {
            pressRelease();
            const pressed = d.press orelse return;
            d.press = null;
            if (d.dragging) {
                d.drag_y = y;
                const slot = dropSlot(d, anim.grab);
                d.dragging = false;
                slide_deck.moveToGap(s, pressed, gapFor(pressed, slot));
                return;
            }
            const hit = hitAt(d, x, y) orelse return;
            if (hit.kind != d.press_kind or hit.pos != pressed) return;
            switch (hit.kind) {
                .row => slide_deck.select(s, pressed),
                .duplicate => slide_deck.duplicateSlideAt(s, pressed),
                .delete => slide_deck.deleteSlideAt(s, pressed),
                .add => slide_deck.addSlideAt(s, d.count),
            }
        },
    }
}

fn onInput(ev: motor.window.InputEvent, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    const d = &s.deck;
    const k = switch (ev) {
        .key => |key| key,
        else => return,
    };
    if (k.ctrl) {
        switch (k.vk) {
            w.VK_UP => if (d.current > 0) slide_deck.moveCurrent(s, d.current - 1),
            w.VK_DOWN => slide_deck.moveCurrent(s, d.current + 1),
            'D' => if (!k.repeat) slide_deck.duplicateSlide(s),
            'M' => if (!k.repeat) slide_deck.addSlide(s),
            else => {},
        }
        return;
    }
    switch (k.vk) {
        w.VK_UP => if (d.current > 0) slide_deck.select(s, d.current - 1),
        w.VK_DOWN => slide_deck.select(s, d.current + 1),
        w.VK_HOME => slide_deck.select(s, 0),
        w.VK_END => slide_deck.select(s, d.count - 1),
        w.VK_RETURN => if (!k.repeat) slide_deck.addSlide(s),
        w.VK_DELETE, w.VK_BACK => if (!k.repeat) slide_deck.deleteSlide(s),
        else => {},
    }
}

// Painting.

const Clip = struct { x0: f32, y0: f32, x1: f32, y1: f32 };

const Frame = struct {
    rr: *gpu.Renderer,
    ts: *ui.Typesetter,
    clip: Clip,
    k: f32,
    ox: f32,
    oy: f32,
};

fn color(argb: u32, mul: f32) gpu.Color {
    const a = @as(f32, @floatFromInt((argb >> 24) & 0xFF)) / 255 * mul;
    return .{
        .r = @as(f32, @floatFromInt((argb >> 16) & 0xFF)) / 255 * a,
        .g = @as(f32, @floatFromInt((argb >> 8) & 0xFF)) / 255 * a,
        .b = @as(f32, @floatFromInt(argb & 0xFF)) / 255 * a,
        .a = a,
    };
}

fn solid(rgb: u32) u32 {
    return 0xFF000000 | (rgb & 0xFFFFFF);
}

fn cq(f: *const Frame, x0: f32, y0: f32, x1: f32, y1: f32, lx0: f32, ly0: f32, lx1: f32, ly1: f32, size: [4]f32, radii: [4]f32, fill: gpu.Color, border: gpu.Color, extra: [4]f32) void {
    if (!(x1 > x0 and y1 > y0)) return;
    const cx0 = @max(x0, f.clip.x0);
    const cy0 = @max(y0, f.clip.y0);
    const cx1 = @min(x1, f.clip.x1);
    const cy1 = @min(y1, f.clip.y1);
    if (cx1 <= cx0 or cy1 <= cy0) return;
    const kx = (lx1 - lx0) / (x1 - x0);
    const ky = (ly1 - ly0) / (y1 - y0);
    f.rr.quadEx(cx0, cy0, cx1, cy1, lx0 + (cx0 - x0) * kx, ly0 + (cy0 - y0) * ky, lx0 + (cx1 - x0) * kx, ly0 + (cy1 - y0) * ky, size, radii, fill, border, .{ 1, 0, 0, 0 }, extra);
}

/// Rounded box in device pixels, cropped to the frame's clip.
fn box(f: *const Frame, x: f32, y: f32, bw: f32, bh: f32, radius: f32, ring: f32, fill: gpu.Color, border: gpu.Color) void {
    if (!(bw > 0 and bh > 0)) return;
    const hw = bw / 2;
    const hh = bh / 2;
    const r = @min(radius, @min(hw, hh));
    const b = @min(ring, @min(hw, hh));
    const pad: f32 = 1;
    cq(f, x - pad, y - pad, x + bw + pad, y + bh + pad, -hw - pad, -hh - pad, hw + pad, hh + pad, .{ hw, hh, b, gpu.mode_rect }, .{ r, r, r, r }, fill, border, .{ 0, 0, 0, 0 });
}

fn ellipse(f: *const Frame, x: f32, y: f32, ew: f32, eh: f32, fill: gpu.Color) void {
    const rx = ew / 2;
    const ry = eh / 2;
    if (!(rx > 0 and ry > 0)) return;
    const cx = x + rx;
    const cy = y + ry;
    const pad: f32 = 1.5;
    cq(f, cx - rx - pad, cy - ry - pad, cx + rx + pad, cy + ry + pad, -rx - pad, -ry - pad, rx + pad, ry + pad, .{ rx, ry, 0, gpu.mode_ellipse }, .{ 0, 0, 0, 0 }, fill, .{}, .{ 0, 0, rx, ry });
}

const Kind = enum { image, shape, text };

const Draw = struct {
    kind: Kind,
    order: u16,
    z: i32,
    fx: f32,
    fy: f32,
    fw: f32,
    fh: f32,
    shape: slide_shapes.Shape = .square,
    color: usize = 0,
    text: []const u8 = "",
    img: ?*gpu.Image = null,
};

fn lessByZ(_: void, a: Draw, b: Draw) bool {
    if (a.z != b.z) return a.z < b.z;
    return a.order < b.order;
}

fn polygonImage(d: *Deck, shape: slide_shapes.Shape, color_index: usize) ?*gpu.Image {
    const si = @intFromEnum(shape);
    const img = &d.polygons[si][color_index];
    if (img.w > 0) return img;
    const source = slide_shapes.polygon(shape) orelse return null;
    var doc = svg.parse(d.a, source) catch return null;
    defer doc.deinit();
    const n: usize = @intCast(polygon_px * polygon_px * 4);
    const buf = d.a.alloc(u8, n) catch return null;
    svg.rasterizeInto(&doc, buf, polygon_px, polygon_px, ui.rgb(slide_shapes.colors[color_index]), 1);
    d.polygon_px[si][color_index] = buf;
    img.* = .{ .id = ui.newImageId(), .w = polygon_px, .h = polygon_px, .bgra = buf };
    return img;
}

/// Collects what one slide shows, as fractions of the slide.
fn collect(s: *SlideState, pos: usize, out: []Draw) []Draw {
    const d = &s.deck;
    var n: usize = 0;
    var order: u16 = 0;
    if (pos == d.current) {
        const el = s.elem orelse return out[0..0];
        const r = el.node.getRect();
        if (!(r.w > 1 and r.h > 1)) return out[0..0];
        for (s.groups(), 0..) |group, gi| {
            for (group, 0..) |*item, j| {
                order += 1;
                if (!item.shown.get()) continue;
                const ir = item.elem.node.getRect();
                var dr = Draw{ .kind = .shape, .order = order, .z = item.z, .fx = (ir.x - r.x) / r.w, .fy = (ir.y - r.y) / r.h, .fw = ir.w / r.w, .fh = ir.h / r.h };
                fillDraw(s, &dr, gi, j, item, null);
                out[n] = dr;
                n += 1;
            }
        }
        return out[0..n];
    }
    const p = d.pageAt(pos);
    var idx: usize = 0;
    for (s.groups(), 0..) |group, gi| {
        for (group, 0..) |*item, j| {
            const sv = p.items[idx];
            idx += 1;
            order += 1;
            if (!sv.shown) continue;
            var dr = Draw{ .kind = .shape, .order = order, .z = sv.z, .fx = sv.fx, .fy = sv.fy, .fw = sv.fw, .fh = sv.fh };
            fillDraw(s, &dr, gi, j, item, p);
            out[n] = dr;
            n += 1;
        }
    }
    return out[0..n];
}

fn fillDraw(s: *SlideState, dr: *Draw, gi: usize, j: usize, item: *slide.Item, page: ?*slide_deck.Page) void {
    if (gi == 0) {
        dr.kind = .image;
        const holder = if (page) |p| p.stash[j] else item.elem;
        if (holder) |e| {
            if (e.media_state) |ms| {
                if (ms.img.w > 0) dr.img = &ms.img;
            }
        }
        return;
    }
    if (gi == slide.shape_kinds + 1) {
        dr.kind = .text;
        dr.text = if (page) |p| p.texts[j].items else if (item.input) |inp| inp.getValue() else "";
        return;
    }
    _ = s;
    dr.kind = .shape;
    dr.shape = slide_shapes.all[gi - 1];
    dr.color = j % slide_shapes.colors.len;
}

/// Draws the slide at `pos` into (x, y, tw, th). Text is sized for `text_w`
/// (the card's resting width), so a card that scales while it animates
/// keeps its glyph sizes and doesn't churn the glyph cache.
fn drawSlide(f: *const Frame, s: *SlideState, pos: usize, x: f32, y: f32, tw: f32, th: f32, text_w: f32) void {
    var buf: [slide_deck.item_count]Draw = undefined;
    const list = collect(s, pos, &buf);
    std.sort.insertion(Draw, list, {}, lessByZ);
    const d = &s.deck;
    const sc = tw / @max(1, d.slide_w);
    const text_sc = text_w / @max(1, d.slide_w);
    for (list) |dr| {
        const ix = x + dr.fx * tw;
        const iy = y + dr.fy * th;
        const iw = dr.fw * tw;
        const ih = dr.fh * th;
        switch (dr.kind) {
            .image => {
                if (dr.img) |img| {
                    f.rr.drawImageClipped(ix, iy, iw, ih, img, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
                } else {
                    box(f, ix, iy, iw, ih, 6 * sc, 0, color(empty_image, 1), .{});
                }
            },
            .shape => switch (dr.shape) {
                .circle => ellipse(f, ix, iy, iw, ih, color(solid(slide_shapes.colors[dr.color]), 1)),
                .square => box(f, ix, iy, iw, ih, 8 * sc, 0, color(solid(slide_shapes.colors[dr.color]), 1), .{}),
                else => if (polygonImage(d, dr.shape, dr.color)) |img| {
                    f.rr.drawImageClipped(ix, iy, iw, ih, img, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
                },
            },
            .text => {
                if (dr.text.len == 0) continue;
                const size = @max(1.5, @round(slide.text_size * text_sc * 2) / 2);
                slide_text.wrapped(f.rr, f.ts, dr.text, ix + 10 * sc, iy + 14 * sc, @max(4, dr.fw * text_w - 20 * text_sc), size, size * 1.3, color(solid(slide.text_color), 1), .{ f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1 });
            },
        }
    }
}

/// The white icon for a thumbnail button, rasterized for the current scale.
fn iconImage(d: *Deck, which: StripIcon, k: f32) ?*gpu.Image {
    const i = @intFromEnum(which);
    const px: i32 = @intFromFloat(std.math.clamp(@round(icon_size * k), 8, 64));
    const img = &d.icons[i];
    if (img.w == px and d.icon_px[i].len > 0) return img;
    var doc = svg.parse(d.a, if (which == .duplicate) copy_svg else trash_svg) catch return null;
    defer doc.deinit();
    const n: usize = @intCast(px * px * 4);
    const buf = d.a.alloc(u8, n) catch return null;
    @memset(buf, 0);
    svg.rasterizeInto(&doc, buf, px, px, ui.rgb(0xFFFFFF), 1);
    if (d.icon_px[i].len > 0) d.a.free(d.icon_px[i]);
    d.icon_px[i] = buf;
    img.* = .{ .id = ui.newImageId(), .w = px, .h = px, .bgra = buf };
    return img;
}

fn clipOf(c: Clip) [4]f32 {
    return .{ c.x0, c.y0, c.x1, c.y1 };
}

/// Straight blend of two `0xAARRGGBB` colors, premultiplied, times `mul`.
fn mix(a: u32, b: u32, t: f32, mul: f32) gpu.Color {
    const ca = color(a, mul);
    const cb = color(b, mul);
    return .{
        .r = motion.lerp(ca.r, cb.r, t),
        .g = motion.lerp(ca.g, cb.g, t),
        .b = motion.lerp(ca.b, cb.b, t),
        .a = motion.lerp(ca.a, cb.a, t),
    };
}

/// Soft drop shadow in device pixels, cropped to the frame's clip.
fn shadow(f: *const Frame, x: f32, y: f32, bw: f32, bh: f32, radius: f32, blur: f32, alpha: f32) void {
    if (!(bw > 0 and bh > 0 and alpha > 0)) return;
    const hw = bw / 2;
    const hh = bh / 2;
    const r = @min(radius, @min(hw, hh));
    const sigma = @max(blur / 3, 0.5);
    const pad = @max(blur, 1) + 1;
    cq(f, x - pad, y - pad, x + bw + pad, y + bh + pad, -hw - pad, -hh - pad, hw + pad, hh + pad, .{ hw, hh, 0, gpu.mode_shadow }, .{ r, r, r, r }, color(0xFF000610, alpha), .{}, .{ sigma, 0, 0, 0 });
}

/// A ring `gap` outside the box (x, y, bw, bh), `width` thick.
fn ringAround(f: *const Frame, x: f32, y: f32, bw: f32, bh: f32, gap: f32, width: f32, col: gpu.Color) void {
    box(f, x - gap, y - gap, bw + 2 * gap, bh + 2 * gap, 5 * f.k + gap, width, .{}, col);
}

/// How a thumbnail is drawn this frame, in device pixels: its centre and
/// size after every scale (pop, hover, lift, press), its opacity and the
/// open cascade's sideways offset.
const Pose = struct { cx: f32, cy: f32, w: f32, h: f32, alpha: f32, shift: f32, lift: f32 };

fn poseOf(d: *const Deck, pos: usize, f: *const Frame, now: i64) Pose {
    const page = d.order[pos];
    const p: usize = page;
    const k = f.k;
    const tw = thumbW(d);
    const th = thumbH(d);
    const floating = anim.dragging and d.press == pos;
    const lift: f32 = if (page == anim.lift_page) @max(0, anim.lift.value()) else 0;
    const pop = anim.pop.value[p];
    const en: Enter = if (floating) .{} else enterAt(pos, now);
    const scale = (pop_from + (1 - pop_from) * pop) * (1 + hover_lift * anim.hover.value[p] + drag_lift * lift) * pressOf(.row, page);
    const top = if (floating) anim.drag.value() else anim.y.value[p];
    return .{
        .cx = f.ox + (thumb_x + tw / 2 + en.shift) * k,
        .cy = f.oy + (top - d.scroll + th / 2) * k,
        .w = tw * k * scale,
        .h = th * k * scale,
        .alpha = clamp01(pop * 1.6) * clamp01(en.alpha),
        .shift = en.shift * k,
        .lift = lift,
    };
}

/// Centre of a thumbnail button on the card as drawn. `del_shown` slides
/// the duplicate button over as the delete button goes away.
fn buttonCenter(pose: Pose, which: StripIcon, del_shown: f32, k: f32) [2]f32 {
    const right = pose.cx + pose.w / 2 - (action_inset + action_r) * k;
    const cy = pose.cy - pose.h / 2 + (action_inset + action_r) * k;
    return switch (which) {
        .delete => .{ right, cy },
        .duplicate => .{ right - (2 * action_r + action_gap) * k * del_shown, cy },
    };
}

fn drawAction(f: *const Frame, d: *Deck, c: [2]f32, which: StripIcon, shown: f32, hot: f32, press: f32) void {
    const k = f.k;
    const sc = (button_from + (1 - button_from) * shown) * press;
    if (!(sc > 0.01)) return;
    const prev = f.rr.alpha_mul;
    f.rr.alpha_mul = prev * clamp01(shown * 1.4);
    defer f.rr.alpha_mul = prev;
    const r = action_r * k * sc;
    ellipse(f, c[0] - r, c[1] - r, 2 * r, 2 * r, mix(action_bg, action_hover_bg, clamp01(hot), 1));
    if (iconImage(d, which, k)) |img| {
        const s: f32 = @as(f32, @floatFromInt(img.w)) * sc;
        const settled = @abs(sc - 1) < 0.002;
        const ix = if (settled) @round(c[0] - s / 2) else c[0] - s / 2;
        const iy = if (settled) @round(c[1] - s / 2) else c[1] - s / 2;
        f.rr.drawImageClipped(ix, iy, s, s, img, f.clip.x0, f.clip.y0, f.clip.x1, f.clip.y1);
    }
}

/// The tip under a button unfolds downward from it while it fades in.
fn drawTip(f: *const Frame, c: [2]f32, which: StripIcon, t: f32, alpha: f32) void {
    const k = f.k;
    const ts = f.ts;
    const text = if (which == .duplicate) "Duplicar  ·  Ctrl+D" else "Eliminar  ·  Supr";
    const prev = ts.useWeight(700);
    defer ts.restoreFace(prev);
    const size = @round(12 * k);
    const tw = ts.width(text, size);
    const bw = tw + 18 * k;
    const bh = 26 * k * (0.78 + 0.22 * t);
    const right = @min(c[0] + action_r * k, f.clip.x1 - 4 * k);
    const bx = @max(f.clip.x0 + 4 * k, right - bw);
    const by = c[1] + (action_r + 6) * k - (1 - t) * 5 * k;
    const prev_alpha = f.rr.alpha_mul;
    defer f.rr.alpha_mul = prev_alpha;
    f.rr.alpha_mul = prev_alpha * clamp01(t) * alpha;
    box(f, bx, by, bw, bh, 7 * k, 0, color(tip_bg, 1), .{});
    f.rr.alpha_mul = prev_alpha * clamp01(t * t) * alpha;
    slide_text.run(f.rr, ts, text, @round(bx + 9 * k), by + bh / 2 + size * 0.36, size, color(0xFFFFFFFF, 1), clipOf(f.clip));
}

fn drawAddTile(f: *const Frame, d: *Deck, now: i64) void {
    const k = f.k;
    const hov = clamp01(anim.add_hover.value());
    const en = enterAt(d.count, now);
    const sc = (1 + 0.015 * anim.add_hover.value()) * pressOf(.add, 0);
    const tw = thumbW(d) * k * sc;
    const th = add_h * k * sc;
    const cx = f.ox + (thumb_x + thumbW(d) / 2 + en.shift) * k;
    const cy = f.oy + (anim.add_y.value() - d.scroll + add_h / 2) * k;
    if (cy + th < f.clip.y0 or cy - th > f.clip.y1) return;
    const x = cx - tw / 2;
    const y = cy - th / 2;
    const prev_alpha = f.rr.alpha_mul;
    defer f.rr.alpha_mul = prev_alpha;
    f.rr.alpha_mul = prev_alpha * clamp01(en.alpha);
    box(f, x, y, tw, th, 10 * k, 1 * k, mix(add_bg, add_hover_bg, hov, 1), mix(add_border, accent, hov, 1));
    const ts = f.ts;
    const prev = ts.useWeight(700);
    defer ts.restoreFace(prev);
    const size = @round(12.5 * k);
    const label = "Nueva diapositiva";
    const lw = ts.width(label, size);
    const plus = 11 * k;
    const gap = 7 * k;
    const total = plus + gap + lw;
    const sx = @round(x + (tw - total) / 2);
    const col = mix(add_text, 0xFFFFFFFF, hov, 1);
    const bar = @max(1.5, @round(2 * k));
    box(f, sx, @round(cy - bar / 2), plus, bar, bar / 2, 0, col, .{});
    box(f, @round(sx + plus / 2 - bar / 2), @round(cy - plus / 2), bar, plus, bar / 2, 0, col, .{});
    slide_text.run(f.rr, ts, label, sx + plus + gap, @round(cy + size * 0.36), size, col, clipOf(f.clip));
}

/// The card itself: a crisp edge, the slide background and the slide.
fn drawCard(f: *const Frame, s: *SlideState, pos: usize, rx: f32, ry: f32, tw: f32, th: f32, text_w: f32, whole: Clip) void {
    const k = f.k;
    var g = f.*;
    g.clip = whole;
    box(&g, rx - 1 * k, ry + 1 * k, tw + 2 * k, th + 2 * k, 7 * k, 0, color(card_shadow, 1), .{});
    box(&g, rx, ry, tw, th, 6 * k, 0, color(solid(slide.slide_bg), 1), .{});
    g.clip = .{ .x0 = @max(rx, whole.x0), .y0 = @max(ry, whole.y0), .x1 = @min(rx + tw, whole.x1), .y1 = @min(ry + th, whole.y1) };
    if (g.clip.x1 > g.clip.x0 and g.clip.y1 > g.clip.y0) drawSlide(&g, s, pos, rx, ry, tw, th, text_w);
}

/// One row: highlight band, number, card with its shadow and rings, and the
/// card's buttons. `floating` is the card being dragged, drawn alone.
fn drawRow(f: *const Frame, s: *SlideState, pos: usize, cw: f32, now: i64) void {
    const d = &s.deck;
    const k = f.k;
    const rr = f.rr;
    const page = d.order[pos];
    const p: usize = page;
    const pose = poseOf(d, pos, f, now);
    const rest_h = thumbH(d) * k;
    if (pose.cy + rest_h < f.clip.y0 - 24 * k or pose.cy - rest_h > f.clip.y1 + 24 * k) return;
    if (pose.alpha <= 0.002) return;
    const floating = anim.dragging and d.press == pos;
    const sel = clamp01(anim.sel.value[p]);
    const hov = clamp01(anim.hover.value[p]);
    const prev_alpha = rr.alpha_mul;
    defer rr.alpha_mul = prev_alpha;
    rr.alpha_mul = prev_alpha * pose.alpha;

    if (!floating) {
        // Row highlight: grows out from the card as it fades in.
        const band_x = f.ox + 6 * k + pose.shift;
        const band_w = cw - 12 * k;
        const band_h = rest_h + 16 * k;
        if (sel > 0.002) {
            const hh = band_h * (0.84 + 0.16 * sel);
            box(f, band_x, pose.cy - hh / 2, band_w, hh, 10 * k, 0, color(row_current_bg, sel), .{});
        }
        const hb = hov * (1 - sel);
        if (hb > 0.002) {
            const hh = band_h * (0.84 + 0.16 * hov);
            box(f, band_x, pose.cy - hh / 2, band_w, hh, 10 * k, 0, color(row_hover_bg, hb), .{});
        }

        const ts = f.ts;
        const prev_face = ts.useWeight(if (sel > 0.5) 900 else 700);
        const num_size = @round(12 * k);
        var num_buf: [8]u8 = undefined;
        const label = std.fmt.bufPrint(&num_buf, "{d}", .{pos + 1}) catch "";
        const lw = ts.width(label, num_size);
        slide_text.run(rr, ts, label, @round(f.ox + (thumb_x - 7) * k + pose.shift - lw), pose.cy + num_size * 0.36, num_size, mix(num_color, num_current, sel, 1), clipOf(f.clip));
        ts.restoreFace(prev_face);
    }

    const rx = pose.cx - pose.w / 2;
    const ry = pose.cy - pose.h / 2;
    // Soft shadow that deepens and drops as the card lifts.
    shadow(f, rx, ry + (2 + 3 * hov + 8 * pose.lift) * k, pose.w, pose.h, 7 * k, (6 + 8 * hov + 18 * pose.lift) * k, 0.3 + 0.12 * hov + 0.18 * pose.lift);
    const hr = hov * (1 - sel);
    if (hr > 0.002) ringAround(f, rx, ry, pose.w, pose.h, (3 + hov) * k, 1.5 * k, color(ring_hover, hr));
    // Selection ring, drawn out from the card's edge as it fades in.
    const sr = @max(sel, clamp01(pose.lift));
    if (sr > 0.002) ringAround(f, rx, ry, pose.w, pose.h, (1 + 3 * sr) * k, 2 * k, color(accent, sr));
    drawCard(f, s, pos, rx, ry, pose.w, pose.h, thumbW(d) * k, f.clip);

    const del_shown = clamp01(anim.button[1].value[p]);
    for ([_]StripIcon{ .duplicate, .delete }, 0..) |which, i| {
        const shown = anim.button[i].value[p];
        if (shown <= 0.01) continue;
        const kind: PressKind = if (which == .duplicate) .duplicate else .delete;
        drawAction(f, d, buttonCenter(pose, which, del_shown, k), which, shown, anim.button_hot[i].value[p], pressOf(kind, page));
    }
}

/// A deleted card: a blank card that shrinks and fades in place while the
/// rows below flow up over it.
fn drawGhost(f: *const Frame, d: *const Deck, g: *const Ghost) void {
    const k = f.k;
    const t = clamp01(g.t.value());
    if (t <= 0.002) return;
    const sc = exit_to + (1 - exit_to) * t;
    const bw = thumbW(d) * k * sc;
    const bh = thumbH(d) * k * sc;
    const cx = f.ox + (thumb_x + thumbW(d) / 2) * k;
    const cy = f.oy + (g.y - d.scroll + thumbH(d) / 2) * k;
    const prev = f.rr.alpha_mul;
    defer f.rr.alpha_mul = prev;
    f.rr.alpha_mul = prev * t;
    shadow(f, cx - bw / 2, cy - bh / 2 + 2 * k, bw, bh, 7 * k, 6 * k, 0.3);
    box(f, cx - bw / 2, cy - bh / 2, bw, bh, 6 * k, 0, color(solid(slide.slide_bg), 1), .{});
}

/// The slot the dragged card will drop into: a soft outlined well.
fn drawHole(f: *const Frame, d: *const Deck) void {
    const a = clamp01(anim.hole_shown.value());
    if (a <= 0.01) return;
    const k = f.k;
    const sc = 0.94 + 0.06 * a;
    const bw = thumbW(d) * k * sc;
    const bh = thumbH(d) * k * sc;
    const cx = f.ox + (thumb_x + thumbW(d) / 2) * k;
    const cy = f.oy + (anim.hole.value() - d.scroll + thumbH(d) / 2) * k;
    box(f, cx - bw / 2, cy - bh / 2, bw, bh, 7 * k, 1.5 * k, color(insert_color, 0.1 * a), color(insert_color, 0.6 * a));
}

fn drawTips(f: *const Frame, d: *const Deck, now: i64) void {
    for (d.order[0..d.count], 0..) |page, pos| {
        const p: usize = page;
        for ([_]StripIcon{ .duplicate, .delete }, 0..) |which, i| {
            const t = anim.tip[i].value[p];
            if (t <= 0.01) continue;
            const pose = poseOf(d, pos, f, now);
            const c = buttonCenter(pose, which, clamp01(anim.button[1].value[p]), f.k);
            drawTip(f, c, which, t, pose.alpha);
        }
    }
}

pub fn paint(rr: *gpu.Renderer, ts: *ui.Typesetter, x: f32, y: f32, cw: f32, ch: f32, k: f32, ctx: ?*anyopaque) void {
    const state: *AppState = @ptrCast(@alignCast(ctx orelse return));
    const s = &state.slide;
    const d = &s.deck;
    if (d.pages.len == 0 or !(cw > 0 and ch > 0 and k > 0)) return;
    d.view_w = cw / k;
    d.view_h = ch / k;
    const size = slide_deck.slideSize(s);
    d.slide_w = size[0];
    d.slide_h = size[1];
    const m = rr.getMouse();
    d.mouse_in = m.inside and m.x >= x and m.y >= y and m.x <= x + cw and m.y <= y + ch;
    if (d.mouse_in) d.mouse = .{ (m.x - x) / k, (m.y - y) / k };

    const now = w.clockNow();
    const dt = anim.clock.tick(now);
    const shown = state.top_bar.strip_shown.get();
    anim.panel = &state.top_bar.strip_panel;
    if (shown and !anim.shown) startEnter(d, now);
    anim.shown = shown;

    if (d.dragging) {
        var push: f32 = 0;
        if (d.drag_y < edge_scroll) push = d.drag_y - edge_scroll;
        if (d.drag_y > d.view_h - edge_scroll) push = d.drag_y - (d.view_h - edge_scroll);
        const delta = push * edge_speed * dt;
        d.scroll += delta;
        anim.scroll_to += delta;
    }
    if (d.reveal) {
        d.reveal = false;
        const top = slotY(d, d.current) - anim.scroll_to;
        if (top < top_pad) anim.scroll_to += top - top_pad;
        if (top + thumbH(d) > d.view_h - top_pad) anim.scroll_to += top + thumbH(d) - (d.view_h - top_pad);
    }
    clampScroll(d);
    d.scroll = motion.damp(d.scroll, anim.scroll_to, scroll_half_life, dt);

    const hover: ?Hit = if (d.mouse_in and !d.dragging) hitAt(d, d.mouse[0], d.mouse[1]) else null;
    if (hover != null) rr.setCursorPointer(true);

    syncMembership(d);
    followDrag(d);
    aim(d, hover);
    stepAll(dt, now);

    const whole = Clip{ .x0 = x, .y0 = y, .x1 = x + cw, .y1 = y + ch };
    const f = Frame{ .rr = rr, .ts = ts, .clip = whole, .k = k, .ox = x, .oy = y };

    for (&anim.ghosts) |*g| {
        if (g.live) drawGhost(&f, d, g);
    }
    drawHole(&f, d);

    // The lifted card (dragged, or settling after a drop) draws last, above
    // the rows it passes over.
    var lifted: ?usize = null;
    if (anim.dragging or anim.lift.value() > 0.002) {
        for (d.order[0..d.count], 0..) |page, pos| {
            if (page == anim.lift_page) lifted = pos;
        }
    }
    for (0..d.count) |pos| {
        if (lifted == pos) continue;
        drawRow(&f, s, pos, cw, now);
    }
    drawAddTile(&f, d, now);
    if (lifted) |pos| drawRow(&f, s, pos, cw, now);
    drawTips(&f, d, now);
}

test "the strip maps a pointer to a slide, its buttons, the gaps and the add tile" {
    var d = Deck{};
    d.count = 3;
    d.view_w = strip_w;
    d.view_h = 400;
    const step = rowStep(&d);
    try std.testing.expectEqual(@as(?usize, 0), hitRow(&d, top_pad + 10));
    try std.testing.expectEqual(@as(?usize, 1), hitRow(&d, top_pad + step + 10));
    try std.testing.expectEqual(@as(?usize, null), hitRow(&d, top_pad + 3 * step + 10));
    try std.testing.expectEqual(@as(usize, 0), gapAt(&d, 0));
    try std.testing.expectEqual(@as(usize, 1), gapAt(&d, top_pad + step - row_gap / 2));
    try std.testing.expectEqual(@as(usize, 3), gapAt(&d, 2000));
    const del = actionCenter(&d, 0, .delete).?;
    try std.testing.expectEqual(PressKind.delete, hitAt(&d, del[0], del[1]).?.kind);
    const dup = actionCenter(&d, 1, .duplicate).?;
    const h = hitAt(&d, dup[0], dup[1]).?;
    try std.testing.expectEqual(PressKind.duplicate, h.kind);
    try std.testing.expectEqual(@as(usize, 1), h.pos);
    const t = addTile(&d);
    try std.testing.expectEqual(PressKind.add, hitAt(&d, t.x + 20, t.y + 10).?.kind);
    try std.testing.expectEqual(PressKind.row, hitAt(&d, thumb_x + 20, top_pad + 60).?.kind);
    d.count = 1;
    try std.testing.expectEqual(@as(?[2]f32, null), actionCenter(&d, 0, .delete));
}

test "a dragged card opens a hole where it would drop and lands there" {
    var d = Deck{};
    d.count = 4;
    d.view_w = strip_w;
    d.view_h = 400;
    const grab: f32 = 12;
    d.drag_y = slotY(&d, 3) + grab;
    try std.testing.expectEqual(@as(usize, 3), dropSlot(&d, grab));
    var order = [_]u8{ 0, 1, 2, 3 };
    slide_deck.moveInOrder(&order, 1, gapFor(1, 3) - 1);
    try std.testing.expectEqualSlices(u8, &.{ 0, 2, 3, 1 }, &order);
    try std.testing.expectEqual(@as(usize, 0), layoutSlot(0, 1, 3));
    try std.testing.expectEqual(@as(usize, 1), layoutSlot(2, 1, 3));
    try std.testing.expectEqual(@as(usize, 2), layoutSlot(3, 1, 3));
    try std.testing.expectEqual(@as(usize, 1), layoutSlot(0, 1, 0));
    try std.testing.expectEqual(@as(usize, 3), layoutSlot(3, null, 0));
    d.drag_y = -500;
    try std.testing.expectEqual(@as(usize, 0), dropSlot(&d, grab));
    try std.testing.expectEqual(@as(usize, 0), gapFor(2, 0));
    d.drag_y = 5000;
    try std.testing.expectEqual(@as(usize, 3), dropSlot(&d, grab));
}

fn settle(seconds: f32) void {
    var t: f32 = 0;
    while (t < seconds) : (t += 1.0 / 60.0) stepAll(1.0 / 60.0, 0);
}

test "rows flow to their new slots, new cards pop in and deleted ones leave a ghost" {
    anim = .{};
    defer anim = .{};
    var d = Deck{};
    d.view_w = strip_w;
    d.view_h = 400;
    d.count = 3;
    d.order[0..3].* = .{ 0, 1, 2 };
    syncMembership(&d);
    aim(&d, null);
    settle(0.1);
    try std.testing.expectEqual(slotY(&d, 2), anim.y.value[2]);
    try std.testing.expectEqual(@as(f32, 1), anim.sel.value[0]);

    // Page 2 moves to the front: it travels instead of jumping.
    d.order[0..3].* = .{ 2, 0, 1 };
    syncMembership(&d);
    aim(&d, null);
    stepAll(1.0 / 60.0, 0);
    try std.testing.expect(anim.y.value[2] < slotY(&d, 2) and anim.y.value[2] > slotY(&d, 0));
    settle(1.5);
    try std.testing.expectApproxEqAbs(slotY(&d, 0), anim.y.value[2], 0.05);
    try std.testing.expect(!anim.y.active);

    // A new page pops in from small and transparent.
    d.order[3] = 3;
    d.count = 4;
    syncMembership(&d);
    aim(&d, null);
    try std.testing.expectEqual(@as(f32, 0), anim.pop.value[3]);
    settle(1.5);
    try std.testing.expectApproxEqAbs(@as(f32, 1), anim.pop.value[3], 0.01);

    // Deleting page 0 leaves a ghost that fades while the gap closes.
    d.order[0..3].* = .{ 2, 1, 3 };
    d.count = 3;
    syncMembership(&d);
    aim(&d, null);
    try std.testing.expect(anim.ghosts[0].live);
    settle(1.5);
    try std.testing.expect(!anim.ghosts[0].live);
    try std.testing.expectApproxEqAbs(slotY(&d, 1), anim.y.value[1], 0.05);
}

test "a dropped card settles from where it was let go" {
    anim = .{};
    defer anim = .{};
    var d = Deck{};
    d.view_w = strip_w;
    d.view_h = 600;
    d.count = 3;
    d.order[0..3].* = .{ 0, 1, 2 };
    syncMembership(&d);
    aim(&d, null);
    d.press = 0;
    d.dragging = true;
    anim.grab = 0;
    d.drag_y = slotY(&d, 2);
    followDrag(&d);
    aim(&d, null);
    settle(1.0);
    try std.testing.expectApproxEqAbs(slotY(&d, 2), anim.drag.value(), 0.1);
    // The others close up around the hole at slot 2.
    try std.testing.expectApproxEqAbs(slotY(&d, 0), anim.y.value[1], 0.1);
    try std.testing.expectApproxEqAbs(slotY(&d, 1), anim.y.value[2], 0.1);

    const slot = dropSlot(&d, anim.grab);
    d.dragging = false;
    d.press = null;
    slide_deck.moveInOrder(d.order[0..3], 0, slot);
    followDrag(&d);
    try std.testing.expectApproxEqAbs(anim.drag.value(), anim.y.value[0], 0.001);
    aim(&d, null);
    settle(1.0);
    try std.testing.expectApproxEqAbs(slotY(&d, 2), anim.y.value[0], 0.1);
}
