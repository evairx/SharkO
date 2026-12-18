const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const w = motor.win32;
const DocState = state_mod.DocState;
const Pos = model.Pos;

var blocks: std.ArrayListUnmanaged(model.Block) = .{};
var plain: std.ArrayListUnmanaged(u8) = .{};
var owner: ?std.mem.Allocator = null;

fn reset() void {
    const a = owner orelse return;
    for (blocks.items) |*b| b.deinit(a);
    blocks.clearRetainingCapacity();
    plain.clearRetainingCapacity();
}

fn sameText(x: []const u8, y: []const u8) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (true) {
        while (i < x.len and x[i] == '\r') i += 1;
        while (j < y.len and y[j] == '\r') j += 1;
        if (i >= x.len or j >= y.len) return i >= x.len and j >= y.len;
        if (x[i] != y[j]) return false;
        i += 1;
        j += 1;
    }
}

pub fn copy(s: *DocState) void {
    if (!s.hasSel()) return;
    reset();
    owner = s.a;
    const r = s.sel();
    var bi = r[0].block;
    while (bi <= r[1].block) : (bi += 1) {
        const b = s.doc.block(bi);
        const s0 = if (bi == r[0].block) r[0].off else 0;
        const e0 = if (bi == r[1].block) r[1].off else b.len();
        var nb = b.props();
        nb.text.appendSlice(s.a, b.text.items[s0..e0]) catch return;
        nb.attrs.appendSlice(s.a, b.attrs.items[s0..e0]) catch return;
        blocks.append(s.a, nb) catch {
            nb.deinit(s.a);
            return;
        };
    }
    const text = s.doc.plainText(s.a, r[0], r[1]) catch return;
    defer s.a.free(text);
    plain.appendSlice(s.a, text) catch return;
    _ = w.setClipboardUtf8(s.a, text);
}

pub fn paste(s: *DocState) void {
    const text = w.getClipboardUtf8(s.a) orelse return;
    defer s.a.free(text);
    if (blocks.items.len == 0 or !sameText(text, plain.items)) {
        s.insertText(text);
        s.typing = null;
        return;
    }
    s.record(.other);
    _ = s.deleteSel();
    s.takePending(true);
    var p = s.caret;
    for (blocks.items, 0..) |*b, i| {
        if (i > 0) {
            p = s.doc.split(p) catch break;
            const nb = s.doc.block(p.block);
            nb.kind = b.kind;
            nb.alignment = b.alignment;
            nb.list = b.list;
            nb.indent = b.indent;
            nb.spacing = b.spacing;
        }
        if (b.len() > 0) p = s.doc.insertRun(p, b.text.items, b.attrs.items) catch break;
    }
    s.caret = p;
    s.anchor = p;
    s.typing = null;
    s.goal_x = null;
    s.touch();
}
