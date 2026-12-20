const std = @import("std");
const motor = @import("motor");
const ids = @import("ids.zig");
const st = @import("state.zig");
const actions = @import("actions.zig");
const wd = @import("widgets.zig");
const color = @import("color.zig");
const field_mod = @import("field.zig");
const picker = @import("picker.zig");
const grad = @import("picker_grad.zig");
const popovers = @import("popovers.zig");
const menus = @import("menus.zig");
const state = @import("../state.zig");

const Id = ids.Id;
const BarState = st.BarState;
const SlidesState = state.SlidesState;

pub fn current(s: *SlidesState, b: *BarState, h: u32, buf: []u8) []const u8 {
    const i = ids.indexOf(h);
    const p = &b.picker;
    return switch (ids.idOf(h)) {
        .size => wd.fmtInt(buf, actions.sizeNow(s)),
        .svg_size => wd.fmtInt(buf, actions.elemW(s)),
        .table_count => wd.fmtInt(buf, @floatFromInt(b.table_count)),
        .link_input => actions.linkNow(s) orelse "",
        .bw => popovers.stepperValue(b, s, buf),
        .svg_sw => popovers.svgStrokeValue(s, b, buf),
        .rad_global => if (actions.radiiNow(s).uniform()) |u| wd.fmtInt(buf, u) else "",
        .rad_corner => blk: {
            const r = actions.radiiNow(s);
            break :blk wd.fmtInt(buf, switch (i) {
                0 => r.tl,
                1 => r.tr,
                2 => r.bl,
                else => r.br,
            });
        },
        .hex => color.hex(p.current(), buf[0..7]),
        .alpha_input => wd.fmtInt(buf, p.alpha * 100),
        .angle => wd.fmtInt(buf, p.grad.angle),
        .stop_pos => wd.fmtInt(buf, p.grad.stops[@min(i, p.grad.count -| 1)].pos * 100),
        .stop_hex => color.hex(p.grad.stops[@min(i, p.grad.count -| 1)].color, buf[0..7]),
        else => "",
    };
}

fn maxLen(id: Id) usize {
    return switch (id) {
        .link_input => 160,
        .font_search => 48,
        .hex, .stop_hex => 7,
        .bw, .svg_sw => 4,
        else => 6,
    };
}

pub fn focus(s: *SlidesState, b: *BarState, h: u32) void {
    if (b.field.is(h)) return;
    var buf: [32]u8 = undefined;
    const id = ids.idOf(h);
    const init = if (id == .font_search) "" else current(s, b, h, &buf);
    b.field.focus(h, init, maxLen(id), b.now);
    if (id == .link_input or id == .font_search) b.field.all = false;
}

pub fn accepts(id: Id, cp: u21) bool {
    return switch (id) {
        .link_input, .font_search => true,
        .hex, .stop_hex => cp == '#' or (cp < 128 and std.ascii.isHex(@intCast(cp))),
        else => (cp >= '0' and cp <= '9') or cp == '.' or cp == ',' or cp == '-',
    };
}

pub fn live(s: *SlidesState, b: *BarState, final: bool) void {
    const h = b.field.owner;
    if (h == 0) return;
    const txt = b.field.text();
    const i = ids.indexOf(h);
    const p = &b.picker;
    const num = color.parseNumber(txt);
    switch (ids.idOf(h)) {
        .size => if (num) |v| if (v >= 1) actions.setSize(s, v),
        .svg_size => if (num) |v| if (v >= 1) actions.setSvgSize(s, v),
        .table_count => if (num) |v| {
            b.table_count = @intFromFloat(std.math.clamp(@round(v), 1, 50));
            if (final) actions.addRows(s, b.table_count);
        },
        .link_input => if (final) {
            actions.setLink(s, txt);
            b.link_mode = false;
        },
        .font_search => {
            b.font_scroll = 0;
            if (final) if (menus.fontAt(s, b, 0)) |name| {
                actions.setFont(s, name);
                b.pop(.font).hide(b.now);
            };
        },
        .bw => if (num) |v| popovers.setWidth(s, b, v),
        .svg_sw => if (num) |v| popovers.setSvgStroke(s, v),
        .rad_global => if (num) |v| popovers.setAll(s, v),
        .rad_corner => if (num) |v| popovers.setCorner(s, i, v),
        .hex => if (color.parseHex(txt)) |c| {
            picker.setFrom(p, c, true);
            picker.apply(s, b);
            if (final) s.rememberColor(c);
        },
        .alpha_input => if (num) |v| {
            p.alpha = std.math.clamp(v, 0, 100) / 100;
            picker.apply(s, b);
        },
        .angle => if (num) |v| {
            p.grad.angle = @mod(@round(v), 360);
            grad.applyGradient(s, b);
        },
        .stop_pos => if (num) |v| if (i < p.grad.count) {
            p.grad.stops[i].pos = std.math.clamp(v, 0, 100) / 100;
            grad.applyGradient(s, b);
        },
        .stop_hex => if (color.parseHex(txt)) |c| if (i < p.grad.count) {
            p.grad.stops[i].color = (p.grad.stops[i].color & 0xFF000000) | (c & 0x00FFFFFF);
            grad.applyGradient(s, b);
        },
        else => {},
    }
}

pub fn commit(s: *SlidesState, b: *BarState) void {
    if (!b.field.active()) return;
    live(s, b, true);
    b.field.blur();
}

fn step(s: *SlidesState, b: *BarState, dir: f32) void {
    const h = b.field.owner;
    var buf: [32]u8 = undefined;
    const cur = color.parseNumber(current(s, b, h, &buf)) orelse 0;
    const id = ids.idOf(h);
    const inc: f32 = if (id == .svg_sw) popovers.svg_stroke_step else if (id == .bw and popovers.isSvg(b)) 0.5 else 1;
    var out: [32]u8 = undefined;
    b.field.set(wd.fmtNum(&out, cur + dir * inc));
    live(s, b, false);
    b.field.set(current(s, b, h, &buf));
    b.field.all = true;
}

pub fn key(s: *SlidesState, b: *BarState, k: motor.window.KeyEvent) bool {
    if (!b.field.active()) return false;
    const w = motor.win32;
    if (k.ctrl and k.vk == 'V') {
        if (w.getClipboardUtf8(b.a)) |txt| {
            defer b.a.free(txt);
            var clean: [field_mod.cap]u8 = undefined;
            var n: usize = 0;
            const id = ids.idOf(b.field.owner);
            for (txt) |ch| {
                if (n >= clean.len) break;
                if (ch >= 0x80 or accepts(id, ch)) {
                    clean[n] = ch;
                    n += 1;
                }
            }
            if (b.field.paste(clean[0..n])) live(s, b, false);
        }
        return true;
    }
    const fk: field_mod.Key = if (k.ctrl and k.vk == 'A') .select_all else switch (k.vk) {
        w.VK_RETURN => .enter,
        w.VK_ESCAPE => .escape,
        w.VK_BACK => .backspace,
        w.VK_DELETE => .delete,
        w.VK_LEFT => .left,
        w.VK_RIGHT => .right,
        w.VK_HOME => .home,
        w.VK_END => .end,
        w.VK_UP => .up,
        w.VK_DOWN => .down,
        else => .other,
    };
    b.field.t0 = b.now;
    const id = ids.idOf(b.field.owner);
    switch (b.field.key(fk)) {
        .none => {},
        .edited => live(s, b, false),
        .commit => commit(s, b),
        .cancel => b.field.blur(),
        .step_up => if (id != .link_input and id != .font_search and id != .hex and id != .stop_hex) step(s, b, 1),
        .step_down => if (id != .link_input and id != .font_search and id != .hex and id != .stop_hex) step(s, b, -1),
    }
    return true;
}

pub fn char(s: *SlidesState, b: *BarState, cp: u21) bool {
    if (!b.field.active()) return false;
    const id = ids.idOf(b.field.owner);
    b.field.t0 = b.now;
    if (!accepts(id, cp)) return true;
    if (b.field.insert(cp)) live(s, b, false);
    return true;
}

test "numeric fields filter letters" {
    try std.testing.expect(accepts(.size, '7'));
    try std.testing.expect(!accepts(.size, 'a'));
    try std.testing.expect(accepts(.hex, 'F'));
    try std.testing.expect(accepts(.link_input, 'q'));
}
