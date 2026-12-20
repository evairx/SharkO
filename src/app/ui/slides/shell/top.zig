const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const kit = @import("../kit.zig");
const insert = @import("insert.zig");
const layers = @import("layers.zig");
const export_menu = @import("export_menu.zig");
const present = @import("present.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

/// Play button icon: Tabler player-play for now. The user will send their
/// own SVG; swap it here (24×24 view box, `currentColor` strokes or fills).
pub const svg_play = kit.icon("<path d=\"M7 4v16l13 -8z\" />");
/// Layers button icon (Tabler stack-2).
pub const svg_layers = kit.svg_decks;

fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

fn button(a: std.mem.Allocator, s: *SlidesState, svg: []const u8, tip: []const u8, f: *const fn (?*anyopaque) void) !*ui.Element {
    const b = try kit.pillIcon(a, svg, null);
    _ = kit.act(b, f, s);
    if (s.canvas) |c| _ = b.focusTo(c);
    return kit.tipBelow(a, s, b, tip, null);
}

/// The presentation's pill in the top bar, beside the window pill: layers,
/// slide background, play, undo and redo, and export with its menu.
pub fn build(a: std.mem.Allocator, s: *SlidesState) !*ui.Element {
    const p = try kit.pill(a);
    _ = p.children(&.{
        try layers.button(a, s),
        try button(a, s, kit.svg_background, "Fondo de la diapositiva", insert.openBackground),
        try button(a, s, svg_play, "Presentar desde esta diapositiva (F5)", onPlay),
        try kit.pillSep(a),
        try button(a, s, kit.svg_undo, "Deshacer (Ctrl+Z)", onUndo),
        try button(a, s, kit.svg_redo, "Rehacer (Ctrl+Y)", onRedo),
        try kit.pillSep(a),
        try export_menu.button(a, s),
    });
    _ = p.flexShrink(0).h(ui.px(kit.pill_h));
    return p;
}

fn onPlay(ctx: ?*anyopaque) void {
    present.start(of(ctx));
}

fn onUndo(ctx: ?*anyopaque) void {
    of(ctx).undo();
}

fn onRedo(ctx: ?*anyopaque) void {
    of(ctx).redo();
}
