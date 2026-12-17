//! Layout of the side drawer drawn on the right of the board: the imported
//! images (click one to place it again) or the list of saved boards. Shared
//! by paint (drawing) and input (clicks and wheel), in logical pixels.
const std = @import("std");
const state_mod = @import("state.zig");
const BoardState = state_mod.BoardState;

pub const width: f32 = 224;
pub const margin: f32 = 12;
pub const pad: f32 = 12;
pub const title_h: f32 = 40;
pub const tile: f32 = 94;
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
    const h = s.view_h - 2 * margin - 70;
    if (h < 120) return null;
    return .{ .x = s.view_w - margin - width, .y = margin + 44, .w = width, .h = h - 44 };
}

/// The scrolled list area under the title.
pub fn body(r: Rect) Rect {
    return .{ .x = r.x, .y = r.y + title_h, .w = r.w, .h = r.h - title_h - 6 };
}

/// Entry 0 is "Importar" / "Nueva pizarra"; the others follow the lists.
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

pub fn closeRect(r: Rect) Rect {
    return .{ .x = r.x + r.w - 34, .y = r.y + 8, .w = 26, .h = 26 };
}

/// Handles a press inside the drawer. Returns false when the point is outside it.
pub fn click(s: *BoardState, px: f32, py: f32) bool {
    const r = frame(s) orelse return false;
    if (!r.has(px, py)) return false;
    if (closeRect(r).has(px, py)) {
        s.toggleDrawer(s.drawer);
        return true;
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
                    s.openBoard(null);
                } else if (s.boards) |l| {
                    if (i - 1 < l.len) s.openBoard(l[i - 1]);
                }
            },
            .none => {},
        }
        return true;
    }
    return true;
}
