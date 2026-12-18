//! Layout of the side panel docked to the left of the board, like a design
//! tool's sidebar: a "Páginas" tab with the saved boards and an "Imágenes"
//! tab with the imported pictures. Shared by paint (drawing) and input
//! (clicks and wheel), in logical pixels.
const std = @import("std");
const state_mod = @import("state.zig");
const BoardState = state_mod.BoardState;

pub const width: f32 = 236;
pub const margin: f32 = 12;
pub const pad: f32 = 12;
pub const title_h: f32 = 84;
pub const tab_y: f32 = 12;
pub const tab_h: f32 = 32;
pub const tile: f32 = 100;
pub const gap: f32 = 8;
pub const row_h: f32 = 36;

pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn has(r: Rect, px: f32, py: f32) bool {
        return px >= r.x and py >= r.y and px <= r.x + r.w and py <= r.y + r.h;
    }
};

pub fn frame(s: *const BoardState) ?Rect {
    if (s.drawer == .none) return null;
    if (s.view_h < 120) return null;
    return .{ .x = 0, .y = 0, .w = width, .h = s.view_h };
}

/// The two tabs at the top: 0 pages, 1 images.
pub fn tabRect(r: Rect, i: usize) Rect {
    const tw = (r.w - 2 * pad - 4) / 2;
    const fi: f32 = @floatFromInt(i);
    return .{ .x = r.x + pad + fi * (tw + 4), .y = r.y + tab_y, .w = tw, .h = tab_h };
}



/// The scrolled list area under the title.
pub fn body(r: Rect) Rect {
    return .{ .x = r.x, .y = r.y + title_h, .w = r.w, .h = r.h - title_h - 6 };
}

/// Entry 0 is "Importar" / "Nueva página"; the others follow the lists.
pub fn count(s: *const BoardState) usize {
    return 1 + switch (s.drawer) {
        .images => s.images.items.len,
        .boards => if (s.boards) |l| l.len else 0,
        .none => 0,
    };
}

pub fn entry(s: *const BoardState, r: Rect, i: usize) Rect {
    const b = body(r);
    const fi: f32 = @floatFromInt(i);
    switch (s.drawer) {
        .images => {
            const col: f32 = @floatFromInt(i % 2);
            const rw: f32 = @floatFromInt(i / 2);
            return .{ .x = b.x + pad + col * (tile + gap), .y = b.y + rw * (tile + gap) - s.drawer_scroll, .w = tile, .h = tile };
        },
        else => return .{ .x = b.x + pad, .y = b.y + fi * (row_h + 4) - s.drawer_scroll, .w = b.w - 2 * pad, .h = row_h },
    }
}

pub fn contentHeight(s: *const BoardState) f32 {
    const n: f32 = @floatFromInt(count(s));
    return switch (s.drawer) {
        .images => @ceil(n / 2) * (tile + gap),
        else => n * (row_h + 4),
    };
}

pub fn scroll(s: *BoardState, notches: f32) void {
    const r = frame(s) orelse return;
    const max = @max(0, contentHeight(s) - body(r).h);
    s.drawer_scroll = std.math.clamp(s.drawer_scroll - notches * 60, 0, max);
}


/// True over something in the drawer that reacts to a click: a tab or an
/// entry of the list (the hand shows there, like over a button).
pub fn clickable(s: *const BoardState, px: f32, py: f32) bool {
    const r = frame(s) orelse return false;
    if (!r.has(px, py)) return false;
    if (tabRect(r, 0).has(px, py) or tabRect(r, 1).has(px, py)) return true;
    if (!body(r).has(px, py)) return false;
    var i: usize = 0;
    const n = count(s);
    while (i < n) : (i += 1) {
        if (entry(s, r, i).has(px, py)) return true;
    }
    return false;
}

/// Handles a press inside the drawer. Returns false when the point is outside it.
pub fn click(s: *BoardState, px: f32, py: f32, clicks: u8) bool {
    const r = frame(s) orelse return false;
    if (!r.has(px, py)) return false;
    var t: usize = 0;
    while (t < 2) : (t += 1) {
        if (tabRect(r, t).has(px, py)) {
            s.finishRename(true);
            s.showTab(if (t == 0) .boards else .images);
            return true;
        }
    }
    const b = body(r);
    if (!b.has(px, py)) return true;
    var i: usize = 0;
    const n = count(s);
    while (i < n) : (i += 1) {
        if (!entry(s, r, i).has(px, py)) continue;
        switch (s.drawer) {
            .images => {
                if (i == 0) {
                    s.setTool(.image);
                } else {
                    const im = s.images.items[i - 1];
                    if (im.img.w > 1) {
                        s.image_at = s.viewCenter();
                        s.placeImage(@intCast(i));
                    }
                }
            },
            .boards => {
                if (i == 0) {
                    s.finishRename(true);
                    s.openBoard(null);
                } else if (s.boards) |l| {
                    if (i - 1 >= l.len) return true;
                    const name = l[i - 1];
                    // A click on the page being renamed keeps editing it.
                    if (s.renaming and std.mem.eql(u8, name, s.renamingName())) return true;
                    s.finishRename(true);
                    // The list may have been rebuilt by the rename.
                    const list = s.boards orelse return true;
                    if (i - 1 >= list.len) return true;
                    const pick = list[i - 1];
                    if (clicks >= 2) {
                        s.startRename(pick);
                    } else {
                        s.openBoard(pick);
                    }
                }
            },
            .none => {},
        }
        return true;
    }
    return true;
}
