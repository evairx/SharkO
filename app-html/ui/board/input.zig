const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const export_mod = @import("export.zig");
const library = @import("library.zig");
const w = motor.win32;
const ui = motor.ui;
const BoardState = state_mod.BoardState;
const Item = model.Item;
const Vec = model.Vec;

const vk_a: u32 = 0x41;
const vk_c: u32 = 0x43;
const vk_d: u32 = 0x44;
const vk_v: u32 = 0x56;
const vk_x: u32 = 0x58;
const vk_y: u32 = 0x59;
const vk_z: u32 = 0x5A;
const vk_0: u32 = 0x30;
const vk_1: u32 = 0x31;
const vk_space: i32 = 0x20;
const vk_plus: u32 = 0xBB;
const vk_minus: u32 = 0xBD;
const vk_add: u32 = 0x6B;
const vk_sub: u32 = 0x6D;
const vk_quote: u32 = 0xDE;
const vk_open: u32 = 0xDB;
const vk_close: u32 = 0xDD;
const wheel_step: f32 = 60;
const handle_px: f32 = 7;

fn stateOf(ctx: ?*anyopaque) *BoardState {
    return @ptrCast(@alignCast(ctx.?));
}

pub fn sink(s: *BoardState) ui.TextSink {
    return .{ .on_input = onInput, .on_pointer = onPointer, .on_wheel = onWheel, .on_focus = onFocus, .ctx = s };
}

fn keyDown(vk: i32) bool {
    return (@as(u16, @bitCast(w.GetKeyState(vk))) & 0x8000) != 0;
}

fn onFocus(focused: bool, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    s.focused = focused;
    s.touch();
}

fn onWheel(notches: f32, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    if (library.frame(s)) |r| {
        if (r.has(s.mouse[0], s.mouse[1])) return library.scroll(s, notches);
    }
    if (keyDown(w.VK_CONTROL)) {
        s.zoomAt(s.mouse[0], s.mouse[1], s.zoom * std.math.pow(f32, 1.1, notches));
        return;
    }
    if (keyDown(w.VK_SHIFT)) {
        s.scroll_x -= notches * wheel_step / s.zoom;
    } else {
        s.scroll_y -= notches * wheel_step / s.zoom;
    }
}

/// Which handle of the single selected item sits under (lx, ly), if any.
fn handleAt(s: *BoardState, lx: f32, ly: f32) ?struct { item: *Item, handle: model.Handle, point: ?usize } {
    if (s.scene.selectedCount() != 1) return null;
    const it = s.scene.firstSelected() orelse return null;
    const tol = (handle_px + 3) / s.zoom;
    const p = s.toWorld(lx, ly);
    if (it.kind == .line or it.kind == .arrow) {
        var i: usize = 0;
        while (i < it.points.items.len) : (i += 1) {
            if (model.dist2(it.point(i), p) <= tol * tol) return .{ .item = it, .handle = .none, .point = i };
        }
        return null;
    }
    if (it.kind == .draw and it.points.items.len < 2) return null;
    const b = it.box().grow(4 / s.zoom);
    for (model.all_handles) |hd| {
        if (it.kind == .text and hd != .nw and hd != .ne and hd != .se and hd != .sw) continue;
        const hp = model.handlePos(b, hd);
        if (@abs(hp[0] - p[0]) <= tol and @abs(hp[1] - p[1]) <= tol) return .{ .item = it, .handle = hd, .point = null };
    }
    return null;
}

fn onPointer(kind: ui.TextPointerKind, x: f32, y: f32, shift: bool, clicks: u8, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    if (!s.inited) return;
    s.mouse = .{ x, y };
    if (kind == .down and library.click(s, x, y)) return;
    switch (kind) {
        .down => down(s, x, y, shift, clicks),
        .drag => move(s, x, y, shift),
        .up => up(s, x, y, shift),
    }
    s.touch();
}

fn down(s: *BoardState, x: f32, y: f32, shift: bool, clicks: u8) void {
    s.cancelDrag();
    const p = s.toWorld(x, y);
    s.start = p;
    s.last_screen = .{ x, y };
    s.applied = .{ 0, 0 };
    const tol = 6 / s.zoom;

    if (s.editing()) |ed| {
        if (ed.box().grow(tol).contains(.{ .x0 = p[0], .y0 = p[1], .x1 = p[0], .y1 = p[1] }) and clicks < 2) return;
        s.finishEdit();
    }

    if (s.tool == .hand or keyDown(vk_space)) {
        s.drag = .pan;
        return;
    }

    switch (s.tool) {
        .select => {
            if (handleAt(s, x, y)) |h| {
                s.before = s.snapshot();
                s.active_id = h.item.id;
                s.setOrig(h.item);
                s.orig_box = h.item.box();
                if (h.point) |pi| {
                    s.drag = .point;
                    s.point_index = pi;
                } else {
                    s.drag = .resize;
                    s.handle = h.handle;
                }
                return;
            }
            if (s.scene.topAt(p[0], p[1], tol)) |it| {
                if (clicks >= 2 and (it.kind == .text or it.kind == .image or it.kind == .rect)) {
                    s.startEdit(it, null);
                    return;
                }
                if (shift) {
                    it.selected = !it.selected;
                } else if (!it.selected) {
                    s.scene.clearSelection();
                    it.selected = true;
                }
                s.orig_box = s.scene.selectionBox() orelse it.box();
                s.drag = if (it.selected) .move else .none;
                s.sync();
                return;
            }
            if (clicks >= 2) {
                s.scene.clearSelection();
                s.newText(s.snapP(p));
                return;
            }
            if (!shift) s.scene.clearSelection();
            s.drag = .band;
            s.band = model.Box.from(p, p);
            s.sync();
        },
        .rect, .diamond, .ellipse, .line, .arrow, .draw => {
            s.before = s.snapshot();
            s.scene.clearSelection();
            const at = if (s.tool == .draw) p else s.snapP(p);
            var item = Item{
                .kind = switch (s.tool) {
                    .rect => .rect,
                    .diamond => .diamond,
                    .ellipse => .ellipse,
                    .line => .line,
                    .arrow => .arrow,
                    else => .draw,
                },
                .x = at[0],
                .y = at[1],
                .style = s.style,
                .selected = true,
            };
            if (item.kind == .line or item.kind == .draw) item.style.arrow_end = false;
            if (item.isPath()) {
                item.style.fill = 0;
                item.points.append(s.a, .{ 0, 0 }) catch return;
                if (item.kind != .draw) item.points.append(s.a, .{ 0, 0 }) catch {};
            }
            const added = s.scene.add(s.a, item) catch {
                item.deinit(s.a);
                return;
            };
            s.active_id = added.id;
            s.drag = if (s.tool == .draw) .draw else .create;
        },
        .text => {
            if (s.scene.topAt(p[0], p[1], tol)) |it| {
                if (it.kind == .text) {
                    s.startEdit(it, null);
                    s.afterDraw();
                    return;
                }
            }
            s.scene.clearSelection();
            s.newText(s.snapP(p));
            s.afterDraw();
            s.sync();
        },
        .eraser => {
            s.drag = .erase;
            s.before = s.snapshot();
            markErase(s, p);
        },
        .image => {
            s.setTool(.image);
        },
        .hand => {},
    }
}

fn markErase(s: *BoardState, p: Vec) void {
    const tol = 8 / s.zoom;
    for (s.scene.items.items) |*it| {
        if (!it.erasing and it.hit(p[0], p[1], tol)) it.erasing = true;
    }
}

fn move(s: *BoardState, x: f32, y: f32, shift: bool) void {
    const p = s.toWorld(x, y);
    switch (s.drag) {
        .none => {},
        .pan => {
            s.scroll_x -= (x - s.last_screen[0]) / s.zoom;
            s.scroll_y -= (y - s.last_screen[1]) / s.zoom;
        },
        .create => {
            const it = s.scene.byId(s.active_id) orelse return;
            if (it.kind == .line or it.kind == .arrow) {
                var end = s.snapP(p);
                if (shift) end = model.snapAngle(.{ it.x, it.y }, p);
                it.points.items[1] = .{ end[0] - it.x, end[1] - it.y };
            } else {
                const q = s.snapP(p);
                var dw = q[0] - it.x;
                var dh = q[1] - it.y;
                if (shift) {
                    const m = @max(@abs(dw), @abs(dh));
                    dw = std.math.copysign(m, dw);
                    dh = std.math.copysign(m, dh);
                }
                it.w = dw;
                it.h = dh;
            }
        },
        .draw => {
            const it = s.scene.byId(s.active_id) orelse return;
            const rel = Vec{ p[0] - it.x, p[1] - it.y };
            const last = it.points.items[it.points.items.len - 1];
            const min_d = 1.5 / s.zoom;
            if (model.dist2(rel, last) >= min_d * min_d) it.points.append(s.a, rel) catch {};
        },
        .move => {
            if (s.before == null) s.before = s.snapshot();
            var dx = p[0] - s.start[0];
            var dy = p[1] - s.start[1];
            if (s.grid_on) {
                dx = s.snapV(s.orig_box.x0 + dx) - s.orig_box.x0;
                dy = s.snapV(s.orig_box.y0 + dy) - s.orig_box.y0;
            }
            s.scene.moveSelected(dx - s.applied[0], dy - s.applied[1]);
            s.applied = .{ dx, dy };
            return;
        },
        .resize => resize(s, p, shift),
        .point => {
            const it = s.scene.byId(s.active_id) orelse return;
            const o = s.orig orelse return;
            if (s.point_index >= it.points.items.len) return;
            var q = s.snapP(p);
            if (shift and it.points.items.len == 2) {
                const other = o.point(1 - s.point_index);
                q = model.snapAngle(other, p);
            }
            // Keep x/y at the first point so the origin stays meaningful.
            for (it.points.items, 0..) |*pt, i| {
                const abs_pt = if (i == s.point_index) q else o.point(i);
                pt.* = abs_pt;
            }
            const first = it.points.items[0];
            it.x = first[0];
            it.y = first[1];
            for (it.points.items) |*pt| pt.* = .{ pt[0] - it.x, pt[1] - it.y };
        },
        .band => {
            const b = model.Box.from(s.start, p);
            s.band = b;
            for (s.scene.items.items) |*it| {
                if (b.contains(it.box())) it.selected = true else if (!shift) it.selected = false;
            }
        },
        .erase => markErase(s, p),
    }
    s.last_screen = .{ x, y };
}

fn resize(s: *BoardState, p: Vec, shift: bool) void {
    const it = s.scene.byId(s.active_id) orelse return;
    const o = s.orig orelse return;
    const ob = s.orig_box;
    const q = s.snapP(p);
    const keep = shift or it.kind == .text or it.kind == .image;
    var nb = model.resizeBox(ob, s.handle, q[0], q[1], keep);
    if (nb.x1 < nb.x0) std.mem.swap(f32, &nb.x0, &nb.x1);
    if (nb.y1 < nb.y0) std.mem.swap(f32, &nb.y0, &nb.y1);
    const sx = if (ob.w() > 0.001) nb.w() / ob.w() else 1;
    const sy = if (ob.h() > 0.001) nb.h() / ob.h() else 1;
    switch (it.kind) {
        .draw, .line, .arrow => {
            for (it.points.items, 0..) |*pt, i| {
                const a = o.point(i);
                pt.* = .{ nb.x0 + (a[0] - ob.x0) * sx, nb.y0 + (a[1] - ob.y0) * sy };
            }
            it.x = 0;
            it.y = 0;
        },
        .text => {
            it.style.font_size = std.math.clamp(o.style.font_size * sy, 4, 400);
            it.x = nb.x0;
            it.y = nb.y0;
            s.measureText(it);
        },
        else => {
            it.x = nb.x0;
            it.y = nb.y0;
            it.w = @max(nb.w(), 1);
            it.h = @max(nb.h(), 1);
        },
    }
}

fn up(s: *BoardState, x: f32, y: f32, shift: bool) void {
    _ = x;
    _ = y;
    _ = shift;
    switch (s.drag) {
        .create, .draw => {
            if (s.scene.byId(s.active_id)) |it| {
                it.normalize();
                if (it.kind == .draw and it.points.items.len == 1) {
                    const p0 = it.points.items[0];
                    it.points.append(s.a, .{ p0[0] + 0.1, p0[1] }) catch {};
                }
                if (it.tooSmall()) s.scene.removeId(s.a, s.active_id);
            }
            const before = s.before;
            s.before = null;
            s.commit(before);
            if (s.tool != .draw) s.afterDraw();
        },
        .move, .resize, .point => {
            if (s.scene.byId(s.active_id)) |it| it.normalize();
            const before = s.before;
            s.before = null;
            s.commit(before);
        },
        .erase => {
            var any = false;
            for (s.scene.items.items) |it| {
                if (it.erasing) any = true;
            }
            if (any) {
                const before = s.before;
                s.before = null;
                _ = s.scene.removeWhere(s.a, "erasing");
                s.commit(before);
            }
        },
        else => {},
    }
    s.cancelDrag();
    s.sync();
}

fn onInput(ev: motor.window.InputEvent, ctx: ?*anyopaque) void {
    const s = stateOf(ctx);
    if (!s.inited) return;
    switch (ev) {
        .char => |cp| onChar(s, cp),
        .key => |k| onKey(s, k),
        .blur => return,
    }
    s.touch();
}

fn onChar(s: *BoardState, cp: u21) void {
    if (cp < 0x20 or cp == 0x7F) return;
    if (s.edit_id != null) {
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &buf) catch return;
        s.typeText(buf[0..n]);
        return;
    }
    if (keyDown(w.VK_CONTROL)) return;
    const t: ?state_mod.Tool = switch (cp) {
        'v', 'V', '1' => .select,
        'h', 'H' => .hand,
        'r', 'R', '2' => .rect,
        'd', 'D', '3' => .diamond,
        'o', 'O', '4' => .ellipse,
        'a', 'A', '5' => .arrow,
        'l', 'L', '6' => .line,
        'p', 'P', '7' => .draw,
        't', 'T', '8' => .text,
        '9' => .image,
        'e', 'E', '0' => .eraser,
        else => null,
    };
    if (t) |tool| return s.setTool(tool);
    if (cp == 'q' or cp == 'Q') return s.toggleLock();
    if (cp == '!') return s.zoomFit();
}

fn onKey(s: *BoardState, k: motor.window.KeyEvent) void {
    const vk = k.vk;
    if (s.edit_id != null) {
        switch (vk) {
            w.VK_BACK => s.backspace(),
            w.VK_RETURN => {
                const it = s.editing() orelse return;
                if (it.kind == .text) s.typeText("\n") else s.finishEdit();
            },
            w.VK_ESCAPE => s.finishEdit(),
            else => {},
        }
        return;
    }
    if (k.ctrl and k.shift and vk == 'E') return export_mod.start(s, .png);
    if (k.ctrl and k.shift and vk == 'P') return export_mod.start(s, .pdf);
    if (k.ctrl) {
        switch (vk) {
            vk_z => return s.undo(!k.shift),
            vk_y => return s.undo(false),
            vk_a => return s.selectAll(),
            vk_d => return s.duplicate(),
            vk_c => return s.copy(false),
            vk_x => return s.copy(true),
            vk_v => return s.paste(),
            vk_quote => return s.toggleGrid(),
            vk_plus, vk_add => return s.zoomStep(true),
            vk_minus, vk_sub => return s.zoomStep(false),
            vk_0 => return s.zoomReset(),
            vk_close => return s.restack(true),
            vk_open => return s.restack(false),
            else => {},
        }
        return;
    }
    if (k.shift and vk == vk_1) return s.zoomFit();
    const step: f32 = if (s.grid_on) s.grid else if (k.shift) 10 else 1;
    switch (vk) {
        w.VK_DELETE, w.VK_BACK => s.deleteSelected(),
        w.VK_ESCAPE => {
            s.cancelDrag();
            s.scene.clearSelection();
            s.tool = .select;
            s.sync();
        },
        w.VK_RETURN => {
            if (s.scene.selectedCount() == 1) {
                if (s.scene.firstSelected()) |it| {
                    if (it.kind == .text or it.kind == .image or it.kind == .rect) s.startEdit(it, null);
                }
            }
        },
        w.VK_LEFT => s.nudge(-step, 0),
        w.VK_RIGHT => s.nudge(step, 0),
        w.VK_UP => s.nudge(0, -step),
        w.VK_DOWN => s.nudge(0, step),
        else => {},
    }
}

// ---- toolbar callbacks ---------------------------------------------------

pub fn onPick(ctx: ?*anyopaque) void {
    const c: *state_mod.PickCtx = @ptrCast(@alignCast(ctx.?));
    c.state.pick(c.what, c.idx);
}

pub fn onLock(ctx: ?*anyopaque) void {
    stateOf(ctx).toggleLock();
}

pub fn onExportPng(ctx: ?*anyopaque) void {
    export_mod.start(stateOf(ctx), .png);
}

pub fn onExportPdf(ctx: ?*anyopaque) void {
    export_mod.start(stateOf(ctx), .pdf);
}

pub fn onGrid(ctx: ?*anyopaque) void {
    stateOf(ctx).toggleGrid();
}

pub fn onGridSmaller(ctx: ?*anyopaque) void {
    stateOf(ctx).gridStep(false);
}

pub fn onGridBigger(ctx: ?*anyopaque) void {
    stateOf(ctx).gridStep(true);
}

pub fn onZoomIn(ctx: ?*anyopaque) void {
    stateOf(ctx).zoomStep(true);
}

pub fn onZoomOut(ctx: ?*anyopaque) void {
    stateOf(ctx).zoomStep(false);
}

pub fn onZoomReset(ctx: ?*anyopaque) void {
    stateOf(ctx).zoomReset();
}

pub fn onUndo(ctx: ?*anyopaque) void {
    stateOf(ctx).undo(true);
}

pub fn onRedo(ctx: ?*anyopaque) void {
    stateOf(ctx).undo(false);
}

pub fn onFront(ctx: ?*anyopaque) void {
    stateOf(ctx).restack(true);
}

pub fn onBack(ctx: ?*anyopaque) void {
    stateOf(ctx).restack(false);
}

pub fn onDuplicate(ctx: ?*anyopaque) void {
    stateOf(ctx).duplicate();
}

pub fn onTipHover(hovered: bool, ctx: ?*anyopaque) void {
    const t: *state_mod.Tip = @ptrCast(@alignCast(ctx.?));
    if (hovered) t.s.tip_label.set(t.text);
    t.s.tip_shown.set(hovered);
}

pub fn onImages(ctx: ?*anyopaque) void {
    stateOf(ctx).toggleDrawer(.images);
}

pub fn onBoards(ctx: ?*anyopaque) void {
    stateOf(ctx).toggleDrawer(.boards);
}

pub fn onFit(ctx: ?*anyopaque) void {
    stateOf(ctx).zoomFit();
}

pub fn onSelectAll(ctx: ?*anyopaque) void {
    stateOf(ctx).selectAll();
}

pub fn onCopy(ctx: ?*anyopaque) void {
    stateOf(ctx).copy(false);
}

pub fn onPaste(ctx: ?*anyopaque) void {
    stateOf(ctx).paste();
}

pub fn onDelete(ctx: ?*anyopaque) void {
    stateOf(ctx).deleteSelected();
}
